import AppKit
import Combine
import HIDraCore
import SwiftUI

enum FeatureState: Equatable {
    case on, off, paused, needsPermission, failed
}

/// 설정과 권한 상태를 보고 각 기능을 켜고 끄는 유일한 곳. 무엇이 바뀌든 `reconcile()` 하나로 수렴한다.
@MainActor
final class AppController: ObservableObject {
    static let configURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/hidra/config.json")

    @Published var config: Config { didSet { if config != oldValue { scheduleSave(); reconcile(); alarms.update(config.alarm) } } }
    @Published var paused = false { didSet { Log.info(paused ? "일시정지" : "재개"); reconcile() } }
    @Published private(set) var trusted = Permissions.accessibility
    @Published private(set) var partiallyTrusted = false
    @Published private(set) var keyboard = FeatureState.off
    @Published private(set) var mouse = FeatureState.off
    @Published private(set) var switcher = FeatureState.off
    @Published private(set) var devices: [PointingDevice] = []
    @Published private(set) var configError: String?
    @Published private(set) var inputSourceKey: Key?
    /// 이미 열려 있는 설정 창을 다른 화면으로 옮긴다.
    let showPage = PassthroughSubject<SettingsPage, Never>()

    let updater = Updater()
    let alarms = AlarmCenter()
    private let registry = DeviceRegistry()
    private let mapper = HIDKeyMapper()
    private(set) lazy var engine = HookEngine(registry: registry)
    private(set) lazy var switcherController = SwitcherController(index: WindowIndex(), engine: engine)
    private var saveTask: Task<Void, Never>?
    private var configModified: Date?
    private var timer: Timer?
    private var started = false
    /// 통합 점검이 엔진을 직접 다루는 동안 주기적 재조정을 멈춘다.
    var testing = false

    /// readOnly는 UI 스냅샷용. 설정 파일을 만들거나 고치지 않는다.
    init(readOnly: Bool = false) {
        config = Config()
        if readOnly {
            config = (try? Config.decode(Data(contentsOf: Self.configURL))) ?? Self.firstRunConfig(mapper.current)
            registry.refresh()
            devices = registry.devices
            inputSourceKey = InputSourceShortcut.key
            (keyboard, mouse, switcher, trusted) = (.on, .on, .on, true)
        } else {
            loadConfig()
        }
    }

    func start() {
        started = true
        engine.onSwitcher = { [weak self] c in MainActor.assumeIsolated { self?.switcherController.handle(c) } }
        engine.onPanic = { [weak self] in MainActor.assumeIsolated { self?.paused = true } }
        engine.onDisabled = { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        let missing = PrivateAPI.missing
        if !missing.isEmpty { Log.error("이 macOS에 없는 비공개 API: \(missing.joined(separator: ", "))") }

        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // 권한 변경, 장치 연결, 설정 파일 수정, 매핑 덮어쓰기를 한 번에 감지한다.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
        alarms.onFinish = { [weak self] in self?.config.alarm.finish($0) }
        alarms.start(config.alarm)
    }

    /// 종료 직전에 시스템에 남긴 것을 전부 되돌린다.
    func shutdown() {
        saveNow()
        alarms.shutdown()
        engine.stop()
        mapper.restore()
        registry.applyAcceleration(nil)
        Log.info("종료")
    }

    func refresh() { tick() }

    private func tick() {
        let now = Permissions.accessibility
        if now != trusted {
            trusted = now
            Log.info("\(Permissions.name) 권한: \(now ? "허용됨" : "없음")")
        }
        let partial = Permissions.isPartial
        if partial != partiallyTrusted {
            partiallyTrusted = partial
            if partial { Log.info("일부 앱만 허용됨: 전체 허용이 필요") }
        }
        alarms.check()
        registry.refresh()
        if registry.devices != devices { devices = registry.devices }
        let key = InputSourceShortcut.key
        if key != inputSourceKey { inputSourceKey = key }
        if saveTask == nil, let modified = Self.modificationDate(), modified != configModified { loadConfig() }
        reconcile()
    }

    /// 한/영 키에 필요한 것(키 매핑, macOS 입력 소스 단축키)을 한꺼번에 갖추거나 되돌린다.
    func setInputKey(_ on: Bool) {
        if on {
            if inputSourceKey == nil {
                guard InputSourceShortcut.useF18() else { return Log.error("입력 소스 단축키를 바꾸지 못함") }
                Log.info("입력 소스 단축키를 F18로 지정")
                inputSourceKey = InputSourceShortcut.key
            }
            guard let key = inputSourceKey else { return }
            var k = config.keyboard
            k.enabled = true
            if !k.mappings.contains(where: { $0.to == key.name }) {
                k.mappings = k.mappings.filter { $0.from != "right_command" } + [.init(from: "right_command", to: key.name)]
            }
            config.keyboard = k
        } else {
            config.keyboard.mappings.removeAll { $0.to == inputSourceKey?.name }
            InputSourceShortcut.restorePrevious()
            inputSourceKey = InputSourceShortcut.key
            reconcile()
        }
    }

    private func reconcile() {
        guard started, !testing else { return }
        func state(_ enabled: Bool, needsTrust: Bool) -> FeatureState {
            if !enabled { return .off }
            if paused { return .paused }
            return needsTrust && !trusted ? .needsPermission : .on
        }
        let k = state(config.keyboard.enabled, needsTrust: false)
        var m = state(config.mouse.enabled, needsTrust: true)
        var s = state(config.switcher.enabled, needsTrust: true)

        if k == .on { mapper.apply(config.keyboard.hidMappings) } else { mapper.restore() }
        registry.applyAcceleration(m == .on ? config.mouse : nil)

        var hooks: HookEngine.Settings?
        if trusted, !paused {
            hooks = .init(mouse: m == .on ? config.mouse : nil, switcher: s == .on ? config.switcher : nil,
                          tapTable: k == .on ? config.keyboard.tapTable : [:],
                          tapTimeout: Double(config.keyboard.tapTimeoutMs) / 1000,
                          inputSwitchKey: k == .on && config.keyboard.instantInputSwitch ? inputSourceKey?.keyCode : nil)
        }
        if !engine.update(hooks) {
            if m == .on { m = .failed }
            if s == .on { s = .failed }
        }
        switcherController.update(s == .on ? config.switcher : nil)
        if k != keyboard { keyboard = k }
        if m != mouse { mouse = m }
        if s != switcher { switcher = s }
    }

    // MARK: 설정 파일

    private static func modificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: configURL.path))?[.modificationDate] as? Date
    }

    private func loadConfig() {
        configModified = Self.modificationDate()
        guard configModified != nil else {
            config = Self.firstRunConfig(mapper.current)
            saveNow()
            return
        }
        do {
            let loaded = try Config.decode(Data(contentsOf: Self.configURL))
            configError = nil
            if loaded != config { config = loaded; saveTask?.cancel(); saveTask = nil; Log.info("설정 파일 읽음") }
        } catch {
            // 잘못된 파일을 덮어쓰지 않는다. 고칠 때까지 마지막 정상 설정으로 동작한다.
            configError = "\(error)"
            Log.error("설정 파일 해석 실패: \(error)")
        }
    }

    /// 이미 적용돼 있는 키 매핑을 그대로 가져온다.
    static func firstRunConfig(_ current: [HIDMapping]) -> Config {
        var c = Config()
        c.keyboard.mappings = current.map {
            KeyMapping(from: Keys.withUsage($0.source).name, to: Keys.withUsage($0.destination).name)
        }
        Log.info("첫 실행: 키 매핑 \(c.keyboard.mappings.count)개를 가져옴")
        return c
    }

    private func scheduleSave() {
        guard started else { return }
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { saveNow() }
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard configError == nil else { return }
        do {
            let data = try config.encoded()
            if (try? Data(contentsOf: Self.configURL)) != data {
                try FileManager.default.createDirectory(at: Self.configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: Self.configURL, options: .atomic)
            }
            configModified = Self.modificationDate()
        } catch { Log.error("설정 저장 실패: \(error.localizedDescription)") }
    }

    // MARK: 진단

    var diagnostics: String {
        let v = Bundle.main.infoDictionary
        return """
        HIDra \(v?["CFBundleShortVersionString"] ?? "dev") (\(v?["HIDraCommit"] ?? "-")) / macOS \(ProcessInfo.processInfo.operatingSystemVersionString)
        \(Permissions.name): \(trusted)\(partiallyTrusted ? " (일부 앱만 허용됨)" : "")  이벤트 탭: \(engine.isRunning)
        키보드: \(keyboard)  마우스: \(mouse)  창 전환: \(switcher)
        누락된 비공개 API: \(PrivateAPI.missing.isEmpty ? "없음" : PrivateAPI.missing.joined(separator: ", "))
        HID 매핑: \(mapper.current.map { "\(Keys.withUsage($0.source).name)→\(Keys.withUsage($0.destination).name)" }.joined(separator: ", "))
        입력 소스 단축키: \(inputSourceKey?.label ?? "단일 키 아님")
        포인팅 장치: \(devices.map { "\(String($0.vendorID, radix: 16)):\(String($0.productID, radix: 16))" }.joined(separator: ", "))
        알람: \(config.alarm.alarms.filter(\.enabled).count)/\(config.alarm.alarms.count)개 켜짐  잠자기 방지: \(config.alarm.keepAwake)
        설정 오류: \(configError ?? "없음")
        --- 최근 로그 ---
        \(Log.tail(60))
        """
    }
}
