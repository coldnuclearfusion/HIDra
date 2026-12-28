import AppKit
import HIDraCore
import SwiftUI

/// 앱을 띄우지 않고 상태를 확인하는 명령. 설정이나 시스템 상태를 바꾸지 않는다(selftest는 끝나면 되돌린다).
enum CommandLineTools {
    static func diagnose() {
        let registry = DeviceRegistry()
        registry.refresh()
        let missing = PrivateAPI.missing
        print("비공개 API 누락:", missing.isEmpty ? "없음" : missing.joined(separator: ", "))
        print("입력 소스 단축키:", InputSourceShortcut.key?.label ?? "단일 키 아님")
        print("HID 매핑:", HIDKeyMapper().current.map { "\(Keys.withUsage($0.source).label) → \(Keys.withUsage($0.destination).label)" })
        for d in registry.devices {
            print("장치: \(d.name) [\(String(d.vendorID, radix: 16)):\(String(d.productID, radix: 16))]\(d.isTrackpad ? " 트랙패드" : "")")
        }
        print("로그인할 때 자동 실행:", Permissions.launchAtLogin ? "켜짐" : "꺼짐")
        print("창 후보:", WindowIndex.candidateCount)
    }

    /// 쓰이지 않는 F20 → F19 매핑을 잠깐 추가해 보고, 적용과 복원이 실제로 되는지 확인한다.
    static func hidSelfTest() -> Bool {
        let suite = "hidra.selftest"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let mapper = HIDKeyMapper(defaults: defaults)
        let before = mapper.current
        let probe = HIDMapping(source: Keys.named("f20")!.usage, destination: Keys.named("f19")!.usage)
        mapper.apply(before + [probe])
        let applied = Set(mapper.current) == Set(before + [probe])
        mapper.restore()
        let restored = Set(mapper.current) == Set(before)
        print("적용:", applied ? "성공" : "실패", "/ 복원:", restored ? "성공" : "실패", "/ 기존 매핑:", before.count)
        return applied && restored
    }

    /// 앱 삭제 기능이 무엇을 고르는지 보기만 한다. 아무것도 지우지 않는다.
    static func scan(_ query: String) {
        let apps = Uninstaller.installedApps()
        print("설치된 앱 \(apps.count)개")
        for app in apps where !query.isEmpty && app.name.localizedCaseInsensitiveContains(query) {
            print("== \(app.name) [\(app.identity.bundleID)] 내부 \(app.identity.nestedIDs.count) 그룹 \(app.identity.groups.count)")
            for t in Uninstaller.traces(of: app, among: apps) {
                print(t.caution == nil ? "  [선택]" : "  [확인]", t.url.path, t.caution ?? "", t.needsAdmin ? "(관리자 암호 필요)" : "")
            }
        }
    }

    /// 화면 기록 권한 없이 UI를 PNG로 뽑는다. 레이아웃 확인용.
    @MainActor private static func uninstallerView() -> (String, NSSize, NSView) {
        let model = UninstallerModel()
        let app = InstalledApp(url: URL(filePath: "/System/Applications/Notes.app"), identity: AppIdentity(name: "예시 앱", bundleID: "com.example.sample"))
        model.apps = [app]
        model.selection = app
        let home = FileManager.default.homeDirectoryForCurrentUser
        func t(_ path: String, _ size: Int64?, _ caution: String? = nil, admin: Bool = false) -> Trace {
            Trace(url: path.hasPrefix("/") ? URL(filePath: path) : home.appending(path: path), size: size, caution: caution, needsAdmin: admin)
        }
        model.show([t("/Applications/예시 앱.app", 312_000_000), t("Library/Caches/com.example.sample", 48_000_000),
                    t("Library/Preferences/com.example.sample.plist", 4096), t("Library/Containers/com.example.sample", nil),
                    t("Library/Application Support/예시 앱", 9_000_000, "이름이 같은 항목"),
                    t("/Library/LaunchDaemons/com.example.sample.helper.plist", 4096, admin: true)])
        return ("uninstaller", NSSize(width: 760, height: 560), NSHostingView(rootView: UninstallerTab(model: model)))
    }

    @MainActor static func snapshot(to directory: URL) {
        _ = NSApplication.shared
        let controller = AppController(readOnly: true)
        // 저장되지 않는 예시. 두 번째는 안내문이 붙는 경우다.
        controller.config.keyboard.tapHold = [.init(from: "caps_lock", hold: "right_control", tap: "escape"), .init(from: "tab", hold: "left_shift", tap: "tab")]
        var weekday = Alarm(hour: 7, minute: 0), weekend = Alarm(hour: 9, minute: 30)
        (weekday.weekdays, weekday.label) = ([2, 3, 4, 5, 6], "일어나기")
        (weekend.weekdays, weekend.enabled) = ([1, 7], false)
        controller.config.alarm.alarms = [weekday, weekend]
        let model = SwitcherModel()
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        model.icons[1] = finder?.icon
        model.items = [
            WindowItem(id: 1, pid: 1, appName: "Finder", title: "다운로드", isMinimized: false, isHidden: false),
            WindowItem(id: 2, pid: 1, appName: "Finder", title: "아주 긴 제목을 가진 창은 가운데가 잘려서 앞과 뒤가 모두 보여야 한다 — 문서 최종본 (수정 3).pdf", isMinimized: false, isHidden: false),
            WindowItem(id: 3, pid: 1, appName: "Finder", title: "최소화된 창", isMinimized: true, isHidden: false),
        ]
        for (i, id) in ["com.apple.Safari", "com.apple.mail", "com.apple.Notes", "com.apple.Terminal"].enumerated() {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { continue }
            model.icons[pid_t(i + 2)] = NSWorkspace.shared.icon(forFile: url.path)
            model.items.append(WindowItem(id: CGWindowID(i + 10), pid: pid_t(i + 2), appName: id, title: id, isMinimized: false, isHidden: i == 3))
        }
        model.index = 1
        model.columns = SwitcherView.columns(count: model.items.count, available: 1500)
        let views: [(String, NSSize, NSView)] = [
            ("switcher", SwitcherView.size(count: model.items.count, columns: model.columns), NSHostingView(rootView: SwitcherView(model: model))),
            ("menubar", NSSize(width: 240, height: 60), NSHostingView(rootView: VStack(spacing: 0) {
                ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
                    HStack(spacing: 14) {
                        Image(nsImage: MenuBarIcon.image())
                        ForEach(["wifi", "battery.75percent", "magnifyingglass", "switch.2"], id: \.self) { Image(systemName: $0).font(.system(size: 14)) }
                    }
                    .frame(maxWidth: .infinity).frame(height: 30)
                    .foregroundStyle(scheme == .dark ? .white : .black).background(scheme == .dark ? .black : .white)
                }
            })),
        ] + [uninstallerView()] + [
            ("alarm-ringing", AnyView(AlarmPanelView(center: AlarmCenter(previewRinging: [weekday])))),
            ("alarm-missed", AnyView(AlarmPanelView(center: AlarmCenter(previewMissed: [weekday, weekend])))),
            ("alarm-edit", AnyView(AlarmTab(controller: controller, expanded: weekday.id).formStyle(.grouped).frame(width: 640, height: 780))),
        ].map { name, content in
            let view = NSHostingView(rootView: content)
            return (name, view.fittingSize, view)
        }
        for (name, size, view) in views {
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: .now + 0.4)
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: directory.appending(path: "\(name).png"))
        }
        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            // 밝은 쪽은 평소, 어두운 쪽은 새 버전이 나온 모습
            controller.updater.state = appearance == .aqua ? .idle : .available(Release(version: Version("9.9")!, download: Updater.page))
            for page in SettingsPage.allCases { captureSettings(controller, page, to: directory.appending(path: "settings-\(page.rawValue)\(suffix).png")) }
        }
    }

    /// 설정 창은 사이드바 재질과 제목 막대까지 봐야 하므로 화면에 잠깐 띄워 찍는다. 자기 창이라 화면 기록 권한이 필요 없다.
    @MainActor private static func captureSettings(_ controller: AppController, _ page: SettingsPage, to file: URL) {
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        let window = SettingsView.window(controller, page: page)
        window.isReleasedWhenClosed = false
        window.center()
        window.orderFrontRegardless()
        RunLoop.main.run(until: .now + 0.6)
        let image = unsafeBitCast(symbol, to: Create.self)(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue()
        window.close()
        guard let image else { return print("찍지 못함: \(page.rawValue)") }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file)
    }
}
