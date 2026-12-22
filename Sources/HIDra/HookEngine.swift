import AppKit
import ApplicationServices
import Foundation
import HIDraCore

/// 입력 이벤트를 가로채는 유일한 지점.
///
/// 전용 스레드에서 돌아서 UI가 멈춰도 키보드·마우스는 멈추지 않는다.
/// 필요한 이벤트 종류만 구독한다: 창 전환기와 탭/홀드가 모두 꺼져 있으면 키보드 이벤트는 받지도 않는다.
final class HookEngine: @unchecked Sendable {
    struct Settings: Equatable {
        var mouse: MouseConfig?
        var switcher: SwitcherConfig?
        var tapTable: [Int64: Int64] = [:]
        var tapTimeout: TimeInterval = 0.2
        /// 누르는 순간 입력 소스를 바꿀 키 (보통 F18 = 오른쪽 ⌘)
        var inputSwitchKey: Int64?

        var mask: CGEventMask {
            var types: [CGEventType] = []
            if switcher != nil || !tapTable.isEmpty || inputSwitchKey != nil { types += [.keyDown, .keyUp, .flagsChanged] }
            if !tapTable.isEmpty { types += [.leftMouseDown, .rightMouseDown, .scrollWheel] }
            if let mouse {
                if mouse.devices.contains(where: \.changesScroll) { types.append(.scrollWheel) }
                if mouse.devices.contains(where: \.changesButtons) {
                    types += [.otherMouseDown, .otherMouseUp, .otherMouseDragged]
                }
            }
            return types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        }
    }

    /// 메인 스레드에서 호출된다.
    var onSwitcher: ((SwitcherCommand) -> Void)?
    var onPanic: (() -> Void)?
    var onDisabled: (() -> Void)?

    private static let ownEventMark: Int64 = 0x4849_4472 // "HIDr"
    /// 한/영 전환 동안 붙잡았다가 다시 보낸 키. 창 전환기 등 나머지 처리는 그대로 받는다.
    private static let replayMark: Int64 = 0x4849_4473
    private let registry: DeviceRegistry
    private let lock = NSLock()
    private var settings = Settings()
    private var machine = SwitcherKeyMachine()
    private var tapHold = TapHoldMachine()
    private var hold = KeyHold<CGEvent>()
    private var holdRound = 0
    /// 앱에 마지막으로 전달된 키가 Enter인가
    private var afterReturn = false
    private var pressedButtons = Set<Int64>()
    private var lastScrollDevice: PointingDevice?
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?

    init(registry: DeviceRegistry) { self.registry = registry }

    var isRunning: Bool { lock.withLock { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false } }

    /// nil이면 완전히 끈다. 반환값은 원하는 상태가 됐는지 여부.
    @discardableResult
    func update(_ new: Settings?) -> Bool {
        let new = new ?? Settings()
        lock.lock()
        let maskChanged = new.mask != settings.mask
        if new != settings {
            settings = new
            machine = SwitcherKeyMachine(modifier: new.switcher?.modifier ?? .option,
                                         sameAppShortcut: new.switcher?.sameAppShortcut ?? false)
            tapHold = TapHoldMachine(table: new.tapTable, timeout: new.tapTimeout)
        }
        let running = tap != nil
        lock.unlock()

        if running, maskChanged || new.mask == 0 { stop() }
        if new.mask == 0 { return true }
        return isRunning || start(mask: new.mask)
    }

    /// 통합 점검용: macOS가 탭을 꺼 버린 상황을 흉내 낸다.
    func simulateDisabled() { lock.withLock { if let tap { CGEvent.tapEnable(tap: tap, enable: false) } } }

    func deactivateSwitcher() { lock.withLock { machine.deactivate() } }

    private func start(mask: CGEventMask) -> Bool {
        stop()
        let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, info in
                Unmanaged<HookEngine>.fromOpaque(info!).takeUnretainedValue().handle(type, event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let port else {
            Log.error("이벤트 탭 생성 실패")
            return false
        }
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            let source = CFMachPortCreateRunLoopSource(nil, port, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            lock.withLock { tap = port; runLoop = CFRunLoopGetCurrent() }
            CGEvent.tapEnable(tap: port, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "hidra.eventtap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        Log.info("이벤트 탭 시작")
        return true
    }

    func stop() {
        releaseHeldKeys()
        let (port, loop) = lock.withLock { () -> (CFMachPort?, CFRunLoop?) in
            defer { tap = nil; runLoop = nil; pressedButtons.removeAll(); machine.deactivate() }
            return (tap, runLoop)
        }
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        if let loop { CFRunLoopStop(loop) }
        Log.info("이벤트 탭 중지")
    }

    // MARK: 이벤트 처리 (탭 스레드)

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // 권한이 회수된 상태에서 다시 켜면 입력 전체가 멈출 수 있다.
            if Permissions.accessibility {
                lock.withLock { if let tap { CGEvent.tapEnable(tap: tap, enable: true) } }
                Log.info("이벤트 탭 재활성화 (\(type == .tapDisabledByTimeout ? "시간 초과" : "사용자 입력"))")
            } else {
                DispatchQueue.main.async { self.onDisabled?() }
            }
            return pass
        case .keyDown, .keyUp, .flagsChanged:
            if event.getIntegerValueField(.eventSourceUserData) == Self.ownEventMark { return pass }
            return handleKey(type, event) ? nil : pass
        case .scrollWheel:
            lock.withLock { tapHold.otherInput() }
            transformScroll(event)
            return pass
        case .otherMouseDown, .otherMouseUp, .otherMouseDragged:
            return handleButton(type, event) ? nil : pass
        default:
            lock.withLock { tapHold.otherInput() }
            return pass
        }
    }

    private func handleKey(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags.rawValue
        let now = ProcessInfo.processInfo.systemUptime
        var tapKey: Int64?

        if type != .flagsChanged {
            if event.getIntegerValueField(.eventSourceUserData) == Self.replayMark {
                // 이 키가 먼저 지나간 뒤에 다음 키를 보내야 한다. 이미 순서는 정해졌으므로 여기서 보내도 뒤에 줄을 선다.
                noteKey(type, code)
                perform(lock.withLock { hold.replayedKeyArrived() })
            } else {
                let isSwitchKey = lock.withLock { settings.inputSwitchKey == code }
                if isSwitchKey, type == .keyUp || event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return true }
                let verdict = lock.withLock { () -> KeyHold<CGEvent>.Verdict in
                    if isSwitchKey { return hold.switchKeyDown() }
                    guard !hold.isIdle, let copy = event.copy() else { return .pass }
                    return hold.key(copy)
                }
                switch verdict {
                case .pass: noteKey(type, code)
                case .swallow: return true
                case .startSwitch: startSwitch(); return true
                }
            }
        }

        lock.lock()
        let switcherOn = settings.switcher != nil
        var result = SwitcherKeyMachine.Result.pass
        switch type {
        case .keyDown:
            tapHold.otherInput()
            if code == 53, event.flags.isSuperset(of: [.maskControl, .maskAlternate, .maskCommand]) {
                lock.unlock()
                DispatchQueue.main.async { self.onPanic?() }
                return true
            }
            if switcherOn {
                result = machine.keyDown(code, flags: flags,
                                         isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
            }
        case .keyUp:
            if switcherOn { result = machine.keyUp(code) }
        default:
            if let bit = Keys.deviceFlag(forModifier: code) {
                if flags & bit != 0 { tapHold.modifierDown(code, at: now) } else { tapKey = tapHold.modifierUp(code, at: now) }
            }
            if switcherOn { result = machine.flagsChanged(flags) }
        }
        lock.unlock()

        if let command = result.command { DispatchQueue.main.async { self.onSwitcher?(command) } }
        if let tapKey {
            // 조합키가 떼어진 뒤에 도착하도록 현재 이벤트를 먼저 흘려보낸다.
            DispatchQueue.main.async { Self.press(tapKey) }
        }
        return result.swallow
    }

    // MARK: 한/영 전환

    private func noteKey(_ type: CGEventType, _ code: Int64) {
        if type == .keyDown { lock.withLock { afterReturn = code == 36 || code == 76 } }
    }

    /// 디스코드는 한글을 조합하던 중 Enter로 보내면 마지막 글자를 속에 남겨 두었다가, 입력 소스가 바뀔 때 입력창에 다시 쓴다.
    /// macOS 단축키로 바꿔도 똑같다. 전환 전에 키가 하나라도 가면 비워지므로, 아무 일도 하지 않는 F20을 먼저 보낸다.
    /// 터미널처럼 F20을 글자로 받는 앱도 있어서 디스코드에만 보낸다.
    @MainActor private func clearSentText() {
        let sent = lock.withLock { defer { afterReturn = false }; return afterReturn }
        if sent, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.hnc.Discord" { Self.press(90) }
    }

    private func perform(_ next: KeyHold<CGEvent>.Next) {
        switch next {
        case .nothing: break
        case .startSwitch: startSwitch()
        case .replay(let events): events.forEach { Self.repost($0, mark: Self.replayMark) }
        }
    }

    private func startSwitch() {
        let (key, round) = lock.withLock { () -> (Int64?, Int) in holdRound += 1; return (settings.inputSwitchKey, holdRound) }
        guard let key else { return releaseHeldKeys(round) }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.clearSentText()
                InputSource.switchNext(key: key) { self.perform(self.lock.withLock { self.hold.switchFinished() }) }
            }
        }
        // 메인 스레드가 멈추거나 다시 보낸 키가 사라져도 입력이 막힌 채로 남지 않게 한다.
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.4) { self.releaseHeldKeys(round) }
    }

    private func releaseHeldKeys(_ round: Int? = nil) {
        let events = lock.withLock { () -> [CGEvent] in
            guard !hold.isIdle, round == nil || round == holdRound else { return [] }
            return hold.abort()
        }
        if !events.isEmpty { Log.error("한/영 전환이 끝나지 않아 붙잡은 키 \(events.count)개를 그대로 내보냄") }
        events.forEach { Self.repost($0, mark: Self.ownEventMark) }
    }

    private static func repost(_ event: CGEvent, mark: Int64) {
        event.setIntegerValueField(.eventSourceUserData, value: mark)
        event.post(tap: .cghidEventTap)
    }

    private func rule(for device: PointingDevice?) -> DeviceRule? {
        guard let device else { return nil }
        return lock.withLock { settings.mouse?.rule(name: device.name, vendorID: device.vendorID, productID: device.productID) }
    }

    private func transformScroll(_ event: CGEvent) {
        var device = PrivateAPI.senderID(of: event).flatMap(registry.device(sender:))
        if device != nil {
            lastScrollDevice = device
        } else if event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 {
            device = lastScrollDevice // 관성 스크롤은 직전 장치의 것
        }
        guard let rule = rule(for: device), rule.changesScroll else { return }

        func read(_ line: CGEventField, _ point: CGEventField, _ fixed: CGEventField) -> ScrollDelta {
            ScrollDelta(line: event.getIntegerValueField(line), point: event.getDoubleValueField(point),
                        fixed: event.getDoubleValueField(fixed))
        }
        // 줄 단위 값을 쓰면 나머지 필드가 재계산되므로 모두 읽은 뒤, 줄 → 픽셀 → 고정소수점 순으로 쓴다.
        func write(_ d: ScrollDelta, _ line: CGEventField, _ point: CGEventField, _ fixed: CGEventField) {
            event.setIntegerValueField(line, value: d.line)
            event.setDoubleValueField(point, value: d.point)
            event.setDoubleValueField(fixed, value: d.fixed)
        }
        let v = read(.scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1)
        let h = read(.scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2)
        write(v.transformed(reverse: rule.reverseVertical, speed: rule.scrollSpeed),
              .scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1)
        write(h.transformed(reverse: rule.reverseHorizontal, speed: rule.scrollSpeed),
              .scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2)
    }

    private func handleButton(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let button = event.getIntegerValueField(.mouseEventButtonNumber)
        if type != .otherMouseDown {
            return lock.withLock { type == .otherMouseUp ? pressedButtons.remove(button) != nil : pressedButtons.contains(button) }
        }
        let device = PrivateAPI.senderID(of: event).flatMap(registry.device(sender:))
        guard let action = rule(for: device)?.action(forButton: button), action != .standard else { return false }
        lock.withLock { _ = pressedButtons.insert(button) }
        DispatchQueue.main.async { Self.perform(action) }
        return true
    }

    // MARK: 이벤트 생성

    private static func perform(_ action: ButtonAction) {
        switch action {
        case .standard: break
        case .back: press(33, .maskCommand)      // ⌘[
        case .forward: press(30, .maskCommand)   // ⌘]
        case .missionControl:
            NSWorkspaceBridge.openMissionControl()
        }
    }

    static func press(_ code: Int64, _ flags: CGEventFlags = []) {
        var flags = flags
        // 실제 키보드의 F키 이벤트에는 fn 비트가 있고, 시스템 단축키는 그 비트까지 비교한다.
        if Keys.all.contains(where: { $0.keyCode == code && $0.name.hasPrefix("f") && Int($0.name.dropFirst()) != nil }) {
            flags.insert(.maskSecondaryFn)
        }
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down) else { continue }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: ownEventMark)
            e.post(tap: .cghidEventTap)
        }
    }
}
