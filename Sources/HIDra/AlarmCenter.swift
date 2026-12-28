import AppKit
import AVFoundation
import CoreAudio
import HIDraCore
import IOKit.pwr_mgt

/// 정해진 시각에 알람을 울리고, 필요할 때 맥이 잠들지 않게 한다. 키보드·마우스 기능의 일시정지와 관계없이 동작한다.
@MainActor
final class AlarmCenter: ObservableObject {
    struct Ringing: Equatable { var alarms: [Alarm], since: Date }
    struct Snoozed: Equatable { var alarms: [Alarm], until: Date }
    struct Missed: Equatable, Identifiable {
        var alarm: Alarm, at: Date
        /// 울렸지만 아무도 끄지 않은 경우. 아니면 맥이 잠자거나 꺼져 있어 울리지 못한 것이다.
        var rang: Bool
        var id: String { "\(alarm.id) \(at.timeIntervalSinceReferenceDate)" }
    }

    /// 이만큼까지는 늦었어도 울린다. 더 지난 알람은 놀라게 하지 않고 놓쳤다고만 알린다.
    private static let lateLimit: TimeInterval = 10 * 60
    private static let ringLimit: TimeInterval = 15 * 60
    static let lastCheckKey = "alarm.lastCheck"

    @Published private(set) var ringing: Ringing?
    @Published private(set) var snoozed: Snoozed?
    @Published private(set) var missed: [Missed] = []
    /// 설정 화면에서 미리 듣고 있는 소리
    @Published private(set) var previewing: String?
    /// 울린 알람을 설정에서 끄거나 지우게 한다.
    var onFinish: ((Set<String>) -> Void)?

    private var config = AlarmConfig()
    private var started = false
    private var lastCheck = Date.now, savedCheck = Date.distantPast
    private var timer: Timer?, previewTimer: Timer?
    private var player: AVAudioPlayer?
    private var activity: NSObjectProtocol?
    private var awake: IOPMAssertionID?
    private(set) lazy var panel = AlarmPanel(center: self)

    init() {}

    /// 화면을 찍어 볼 때만 쓰는 상태. 소리를 내거나 창을 띄우지 않는다.
    init(previewRinging: [Alarm] = [], previewMissed: [Alarm] = []) {
        if !previewRinging.isEmpty { ringing = Ringing(alarms: previewRinging, since: .now) }
        missed = previewMissed.map { Missed(alarm: $0, at: .now, rang: false) }
    }

    // MARK: 설정과 일정

    func start(_ config: AlarmConfig) {
        started = true
        self.config = config
        // 꺼져 있는 동안(업데이트로 다시 시작하는 동안 포함) 지나간 알람도 놓치지 않는다.
        lastCheck = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date ?? .now
        check()
    }

    func update(_ config: AlarmConfig) {
        guard started, config != self.config else { return }
        self.config = config
        if ringing != nil || previewing != nil { player?.volume = Float(config.volume) }
        // 지웠거나 끈 알람은 다시 알리지 않는다. 한 번 울리는 알람은 울리는 순간 꺼지고 일회용은 사라지므로, 그것은 끈 것으로 보지 않는다.
        if var s = snoozed {
            s.alarms.removeAll { a in !a.temporary && !config.alarms.contains { $0.id == a.id && ($0.enabled || a.weekdays.isEmpty) } }
            if s != snoozed { snoozed = s.alarms.isEmpty ? nil : s }
        }
        schedule()
    }

    func shutdown() {
        player?.stop()
        if started { saveCheck() }
    }

    func check(now: Date = .now) {
        guard started else { return }
        if lastCheck > now { lastCheck = now } // 시계를 뒤로 돌린 경우
        let due = config.due(after: lastCheck, through: now)
        lastCheck = now
        if !due.isEmpty || now.timeIntervalSince(savedCheck) > 60 { saveCheck() }

        var ring = due.filter { now.timeIntervalSince($0.at) <= Self.lateLimit }.map(\.alarm)
        let late = due.filter { now.timeIntervalSince($0.at) > Self.lateLimit }.map { Missed(alarm: $0.alarm, at: $0.at, rang: false) }
        if let s = snoozed, s.until <= now {
            snoozed = nil
            ring = s.alarms + ring
        }
        if let r = ringing, now.timeIntervalSince(r.since) > Self.ringLimit {
            missed += r.alarms.map { Missed(alarm: $0, at: r.since, rang: true) }
            Log.info("알람: 응답이 없어 끔")
            silence()
        }
        missed += late
        if !late.isEmpty { Log.info("알람: 놓침 \(late.count)개") }
        if !ring.isEmpty { self.ring(ring, now: now) }
        if !due.isEmpty { onFinish?(Set(due.map(\.alarm.id))) }
        schedule()
    }

    private func saveCheck() {
        savedCheck = lastCheck
        UserDefaults.standard.set(lastCheck, forKey: Self.lastCheckKey)
    }

    /// 정각에 울리도록 다음 시각에 타이머를 하나만 걸어 둔다. 잠자기나 시계 변경은 `check()`를 주기적으로 불러 따라잡는다.
    private func schedule() {
        timer?.invalidate()
        timer = nil
        let next = [config.next(after: lastCheck), snoozed?.until].compactMap { $0 }.min()
        if let next {
            let t = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
            RunLoop.main.add(t, forMode: .common) // 메뉴가 열려 있어도 울린다
            timer = t
        }
        // 창이 없는 앱의 타이머는 macOS가 한참 미룰 수 있어, 알람이 있는 동안에는 미루지 못하게 한다.
        if next != nil || ringing != nil {
            if activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "알람 대기") }
        } else if let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
        keepAwake(config.keepAwake || ringing != nil || snoozed != nil)
        panel.update()
    }

    // MARK: 울리기

    var isPlaying: Bool { player?.isPlaying ?? false }

    private func ring(_ alarms: [Alarm], now: Date) {
        stopPreview()
        Log.info("알람: 울림 \(alarms.count)개")
        if ringing == nil {
            ringing = Ringing(alarms: alarms, since: now)
            player = AlarmSounds.player(for: alarms[0].sound)
            player?.numberOfLoops = -1
            player?.volume = Float(config.volume)
            if player?.play() != true { Log.error("알람 소리를 재생하지 못함"); NSSound.beep() }
        } else {
            ringing?.alarms += alarms
            ringing?.since = now
        }
        // 꺼진 화면을 켠다.
        var id = IOPMAssertionID(0)
        IOPMAssertionDeclareUserActivity("HIDra: alarm" as CFString, kIOPMUserActiveLocal, &id)
    }

    private func silence() {
        player?.stop()
        player = nil
        ringing = nil
    }

    func stop() {
        silence()
        schedule()
    }

    func snooze() {
        guard let r = ringing, let minutes = r.alarms.snoozeMinutes else { return }
        silence()
        snoozed = Snoozed(alarms: (snoozed?.alarms ?? []) + r.alarms, until: Date.now.addingTimeInterval(Double(minutes * 60)))
        schedule()
    }

    func cancelSnooze() {
        snoozed = nil
        schedule()
    }

    func dismissMissed() {
        missed = []
        panel.update()
    }

    // MARK: 미리 듣기

    func togglePreview(_ sound: String) {
        let same = previewing == sound
        stopPreview()
        guard !same, ringing == nil, let p = AlarmSounds.player(for: sound) else { return }
        p.volume = Float(config.volume)
        p.play()
        player = p
        previewing = sound
        previewTimer = Timer.scheduledTimer(withTimeInterval: min(p.duration, 30), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopPreview() }
        }
    }

    func stopPreview() {
        guard previewing != nil else { return }
        previewTimer?.invalidate()
        player?.stop()
        player = nil
        previewing = nil
    }

    // MARK: 잠자기 (이름은 `pmset -g assertions`에 나온다. 한글은 거기서 빈칸으로 보인다)

    private func keepAwake(_ on: Bool) {
        if on, awake == nil {
            var id = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "HIDra: keep awake" as CFString, &id)
            if result == kIOReturnSuccess { awake = id } else { Log.error("잠자기 방지 실패: \(result)") }
        } else if !on, let id = awake {
            IOPMAssertionRelease(id)
            awake = nil
        }
    }

    // MARK: 맥의 음량

    /// 지금 출력 장치의 소리가 꺼져 있어 알람이 들리지 않는 상태. 음량을 알 수 없는 장치(HDMI 등)는 들린다고 본다.
    static var outputIsSilent: Bool {
        func read<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ initial: T) -> T? {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var value = initial, size = UInt32(MemoryLayout<T>.size)
            return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
        }
        guard let device = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, AudioObjectID(0)) else { return false }
        if read(device, kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput, UInt32(0)) == 1 { return true }
        return read(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput, Float32(1)) == 0
    }
}
