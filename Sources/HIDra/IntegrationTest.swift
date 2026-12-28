import AppKit
import Carbon
import HIDraCore

/// `scripts/integration-test.sh` 전용. 권한이 HIDra에 묶여 있어 점검도 이 프로세스 안에서 돌아야 한다.
/// 입력은 HID 단계에 넣어 실제 키보드와 같은 경로(이벤트 탭 → 상태 기계 → 전환기)를 지나게 한다.
@MainActor
final class IntegrationTest {
    private let controller: AppController
    private let output: URL, keyLog: URL
    private var lines: [String] = []
    private var switcher: SwitcherController { controller.switcherController }
    private let option: CGEventFlags = [.maskAlternate, .init(rawValue: 0x20)]

    init(controller: AppController, output: URL, keyLog: URL) {
        self.controller = controller
        self.output = output
        self.keyLog = keyLog
    }

    /// 점검 중에 사람이 직접 한 입력. 실패가 그 탓인지 가리려고 센다. 점검이 만든 입력에는 보낸 프로세스 번호가 있다.
    private var human: [Date] = []
    private var monitor: Any?

    func run() async {
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .mouseMoved, .scrollWheel, .gesture, .swipe]) { [weak self] e in
            guard e.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return }
            MainActor.assumeIsolated { self?.human.append(.now) }
        }
        let original = NSWorkspace.shared.frontmostApplication
        await wait(2500)
        note("권한 \(controller.trusted), 창 전환 \(controller.switcher), 키보드 \(controller.keyboard), 마우스 \(controller.mouse)")
        if let i = CommandLine.arguments.firstIndex(of: "--update"), CommandLine.arguments.indices.contains(i + 1) {
            await update(URL(filePath: CommandLine.arguments[i + 1]))
            return finish(original)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--discord") {
            await discord(CommandLine.arguments.dropFirst(i + 1).first ?? "")
            return finish(original)
        }
        if CommandLine.arguments.contains("--only-alarm") {
            await alarm()
            return finish(original)
        }
        guard controller.switcher == .on, let probe = NSRunningApplication.runningApplications(withBundleIdentifier: "local.hidra.probe").first else {
            check("준비", false, "창 전환이 꺼져 있거나 시험용 앱이 없음")
            return finish(original)
        }
        await bringForward(probe)
        await wait(400)
        guard probeIsFront else { check("준비", false, "시험용 앱을 앞으로 가져오지 못함"); return finish(original) }

        if CommandLine.arguments.contains("--only-fullscreen") {
            await fullScreen(probe)
            return finish(original)
        }

        if CommandLine.arguments.contains("--stress-input") {
            for (field, count) in [("text", 60), ("web", 50)] {
                let delay = 0
                send(field); await wait(1000)
                var bad: [String] = []
                for i in 0..<count {
                    let toKorean = InputSource.current == Self.abc
                    let want = toKorean ? "가" : "rk"
                    let text = await typed(after: delay) { press(79, true, .maskSecondaryFn) }
                    press(79, false, .maskSecondaryFn)
                    if text != want {
                        let shown = InputSource.current == Self.korean ? "한" : "영"
                        await wait(300)
                        let again = await typed(after: 0) {}
                        bad.append("#\(i) 기대 \(want) 실제 \(text), 표시 \(shown), 0.3초 뒤 다시 치면 \(again)")
                    }
                }
                check("한/영 반복 \(field == "web" ? "웹 입력란" : "네이티브 입력란")", bad.isEmpty, "\(count)회 중 틀림 \(bad.count)")
                bad.forEach(note)
                save()
                send("textoff"); await wait(300)
            }
            return finish(original)
        }
        if CommandLine.arguments.contains("--only-switch") {
            await repeatSwitch(probe, rounds: 12)
            return finish(original)
        }
        if CommandLine.arguments.contains("--only-settings") {
            await settings(probe)
            return finish(original)
        }
        if CommandLine.arguments.contains("--only-uninstall") {
            await uninstall()
            return finish(original)
        }
        if CommandLine.arguments.contains("--only-input") {
            await instantSwitch()
            return finish(original)
        }
        if CommandLine.arguments.contains("--measure-input") {
            controller.testing = true
            controller.engine.update(.init(switcher: SwitcherConfig()))
            await measureInput()
            return finish(original)
        }

        // 목록
        let start = ContinuousClock.now
        let all = switcher.index.items(SwitcherConfig())
        let elapsed = ContinuousClock.now - start
        check("목록에 시험용 창 3개", all.filter { $0.pid == probe.processIdentifier }.count == 3, "전체 \(all.count)개, 조회 \(elapsed.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1))))")
        note("앱별: " + Dictionary(grouping: all, by: \.appName).map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", "))
        check("현재 창이 맨 앞", all.first?.id == frontWindow(), "")

        // 빠른 전환과 왕복
        let a = frontWindow()
        clearKeys()
        await quickSwitch()
        let b = frontWindow()
        check("⌥Tab 한 번에 직전 창으로", b == all.dropFirst().first?.id && b != a, "")
        await quickSwitch()
        check("다시 누르면 원래 창으로", frontWindow() == a, "")
        check("Tab이 앱으로 새지 않음", !keys().contains { $0.hasSuffix(" 48") }, "")
        check("⌥ 눌림/뗌이 짝이 맞음", keys().filter { $0 == "flags 58" }.count % 2 == 0, "\(keys().count)개 수신")

        await repeatSwitch(probe, rounds: 4)
        if let a { switcher.index.items(SwitcherConfig()).first { $0.id == a }.map(switcher.index.focus); await wait(300) }

        // 패널, 취소
        press(58, true, option); await wait(30); tap(48, option)
        await wait(350)
        check("누르고 있으면 목록 표시", switcher.isPanelVisible, "")
        tap(124, option); await wait(60)
        let moved = switcher.selected?.id
        check("방향키로 이동", moved == switcher.items.dropFirst(2).first?.id, "")
        tap(53, option); await wait(80)
        check("Esc로 닫힘", !switcher.isPanelVisible, "")
        press(58, false, []); await wait(300)
        check("취소하면 창이 그대로", frontWindow() == a, "")

        // 현재 앱의 창만
        press(58, true, option); await wait(30); tap(50, option); await wait(150)
        check("⌥` 는 현재 앱의 창만", switcher.items.count == 3 && switcher.items.allSatisfy { $0.pid == probe.processIdentifier }, "\(switcher.items.count)개")
        tap(53, option); press(58, false, []); await wait(200)

        // 목록에서 조작 (시험용 창에만)
        if let target = await act(46, on: probe) {
            await wait(900)
            check("M 최소화", item(target)?.isMinimized == true, "")
            await choose(target)
            await wait(900)
            check("최소화된 창을 고르면 복원", item(target)?.isMinimized == false && frontWindow() == target, "")
        }
        if let target = await act(13, on: probe) {
            await wait(700)
            check("W 창 닫기", item(target) == nil, "")
        }
        if let target = await act(4, on: probe) {
            await wait(500)
            check("H 가리기", probe.isHidden, "")
            await choose(target)
            await wait(500)
            check("가려진 앱의 창을 고르면 다시 보임", !probe.isHidden && frontWindow() == target, "")
        }

        // 탭으로 묶인 창
        send("tab"); await wait(900)
        let tabs = switcher.index.items(SwitcherConfig()).filter { $0.pid == probe.processIdentifier }.map(\.title)
        check("비활성 탭은 목록에 없음", tabs.contains("Probe Tab") && !tabs.contains("Probe 1"), tabs.joined(separator: ", "))

        await fullScreen(probe)

        await instantSwitch()
        await bringForward(probe)

        await uninstall()
        await bringForward(probe)
        await settings(probe)

        // 톡/길게
        controller.testing = true
        controller.engine.update(.init(tapTable: [62: 53], tapTimeout: 0.2))
        let control: CGEventFlags = [.maskControl, .init(rawValue: 0x2000)]
        await bringForward(probe); await wait(200); clearKeys()
        guard probeIsFront else { check("톡/길게", false, "시험용 앱이 앞에 없음"); return finish(original) }
        press(62, true, control); await wait(60); press(62, false, []); await wait(200)
        check("톡 치면 Esc", keys().contains("down 53") && keys().contains("up 53"), keys().joined(separator: ","))
        clearKeys()
        press(62, true, control); await wait(350); press(62, false, []); await wait(200)
        check("길게 누르면 Esc 없음", !keys().contains("down 53"), "")
        clearKeys()
        press(62, true, control); tap(0, control); press(62, false, []); await wait(200)
        check("조합으로 쓰면 Esc 없음", keys().contains("down 0") && !keys().contains("down 53"), "")
        controller.testing = false
        controller.refresh()

        // 탭이 꺼졌을 때 복구
        controller.engine.simulateDisabled()
        await wait(2600)
        check("이벤트 탭이 꺼지면 스스로 복구", controller.engine.isRunning, "")

        // 비상 정지
        clearKeys()
        press(53, true, [.maskControl, .maskAlternate, .maskCommand]); press(53, false, [.maskControl, .maskAlternate, .maskCommand])
        await wait(300)
        check("⌃⌥⌘Esc로 일시정지", controller.paused && !controller.engine.isRunning, "")
        await bringForward(probe)
        press(58, true, option); tap(48, option); press(58, false, []); await wait(300)
        check("일시정지 중에는 키를 건드리지 않음", keys().contains("down 48"), "")
        controller.paused = false
        await wait(300)
        check("재개", controller.engine.isRunning && controller.switcher == .on, "")

        if let _ = await act(12, on: probe) {
            await wait(900)
            check("Q 앱 종료", probe.isTerminated, "")
        }
        await alarm()
        finish(original)
    }

    private func fullScreen(_ probe: NSRunningApplication) async {
        // 전체 화면(다른 Space)
        let desktop = frontWindow()
        send("fullscreen"); await wait(2500)
        let full = frontWindow()
        note("앞 앱 \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-"), 고른 창 \(full ?? 0)")
        switcher.index.describe(probe.processIdentifier).forEach(note)
        check("전체 화면 창 인식", item(full)?.title == "Probe Full", "")
        if let desktop, let full {
            await choose(desktop); await wait(1500)
            check("전체 화면 → 데스크탑 창", frontWindow() == desktop, "")
            check("다른 Space의 창도 목록에 있음", item(full) != nil, "")
            await choose(full); await wait(1500)
            check("데스크탑 창 → 전체 화면", frontWindow() == full, "")
            await choose(desktop); await wait(1500)
        }
    }

    // MARK: 알람

    /// 사용자의 알람은 건드리지 않고 따로 만든 것으로, 시각을 넘겨주어 기다리지 않고 점검한다. 소리는 가장 작게 난다.
    private func alarm() async {
        let defaults = UserDefaults.standard, key = AlarmCenter.lastCheckKey, saved = defaults.object(forKey: key)
        defer { defaults.set(saved, forKey: key) }
        func make(_ minutes: Double, daily: Bool = false) -> (Alarm, Date) {
            let at = Date(timeIntervalSinceReferenceDate: ((Date.now.timeIntervalSinceReferenceDate / 60).rounded(.down) + minutes) * 60)
            let c = Calendar.current.dateComponents([.hour, .minute], from: at)
            var a = Alarm(hour: c.hour!, minute: c.minute!)
            if daily { a.weekdays = Array(1...7) }
            return (a, at)
        }
        func center(_ alarms: [Alarm], lastCheck: Date) -> AlarmCenter {
            defaults.set(lastCheck, forKey: key)
            var config = AlarmConfig()
            (config.alarms, config.volume) = (alarms, 0.05)
            let c = AlarmCenter()
            c.onFinish = { config.finish($0); c.update(config) }
            c.start(config)
            return c
        }

        var (a, at) = make(3)
        a.snoozeMinutes = 5
        var c = center([a], lastCheck: .now)
        c.check(now: at.addingTimeInterval(-1))
        check("알람: 시각 전에는 조용함", c.ringing == nil && !c.panel.isVisible, "")
        c.check(now: at)
        await wait(400)
        check("알람: 시각이 되면 울리고 창이 뜸", c.ringing?.alarms == [a] && c.isPlaying && c.panel.isVisible, "")
        if let b = SelfUI.find("AXButton", "다시 알림") { SelfUI.press(b) }
        await wait(400)
        check("알람: 다시 알림을 누르면 멈춤", c.ringing == nil && abs((c.snoozed?.until.timeIntervalSinceNow ?? 0) - 300) < 2 && !c.isPlaying && !c.panel.isVisible, "")
        c.check(now: .now.addingTimeInterval(5 * 60 + 1))
        await wait(400)
        check("알람: 정한 시간(5분) 뒤 다시 울림", c.ringing?.alarms == [a] && c.isPlaying && c.panel.isVisible && c.snoozed == nil, "")
        if let b = SelfUI.find("AXButton", "끄기") { SelfUI.press(b) }
        await wait(400)
        check("알람: 끄기", c.ringing == nil && c.snoozed == nil && !c.isPlaying && !c.panel.isVisible, "")

        let (daily, dailyAt) = make(3, daily: true)
        c = center([daily], lastCheck: .now)
        c.check(now: dailyAt)
        c.check(now: dailyAt.addingTimeInterval(16 * 60))
        await wait(300)
        check("알람: 아무도 끄지 않으면 15분 뒤 멈추고 알려 줌", c.ringing == nil && !c.isPlaying && c.missed.map(\.rang) == [true] && c.panel.isVisible, "")
        c.dismissMissed()

        c = center([make(-12, daily: true).0, make(-5, daily: true).0], lastCheck: .now.addingTimeInterval(-3600))
        await wait(300)
        check("알람: 잠자는 동안 지나간 알람", c.missed.map(\.rang) == [false] && c.ringing?.alarms.count == 1, "5분 지난 것은 울리고 12분 지난 것은 알리기만 함")
        c.stop()
        await wait(300)
        if let b = SelfUI.find("AXButton", "확인") { SelfUI.press(b) }
        await wait(300)
        check("알람: 놓친 알람 확인", c.missed.isEmpty && !c.panel.isVisible, "")

        let silent = AlarmSounds.system.flatMap(\.sounds).filter { AlarmSounds.player(for: $0.id)?.url != $0.url }
        check("알람: 기본 알람 앱의 소리", !AlarmSounds.system.isEmpty && silent.isEmpty, "\(AlarmSounds.system.map { "\($0.id) \($0.sounds.count)개" }.joined(separator: ", "))")
        check("알람: 없는 소리여도 울림", AlarmSounds.player(for: "file:../../없는 파일.mp3") != nil, "")

        // 음악 추가. 원본을 지워도 울려야 하고, 음악이 아닌 파일은 거절해야 한다.
        let fm = FileManager.default, temp = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try? fm.createDirectory(at: temp, withIntermediateDirectories: true)
        let music = temp.appending(path: "HIDra 점검 \(UUID().uuidString.prefix(8)).aiff"), text = temp.appending(path: "글.mp3")
        try? fm.copyItem(at: URL(filePath: "/System/Library/Sounds/Glass.aiff"), to: music)
        try? Data("음악이 아님".utf8).write(to: text)
        let added = try? AlarmSounds.add(music), again = try? AlarmSounds.add(music), refused = (try? AlarmSounds.add(text)) == nil
        try? fm.removeItem(at: temp)
        check("알람: 음악 추가", added != nil && added == again && refused && AlarmSounds.player(for: added!.id)?.url == AlarmSounds.find(added!.id)?.url, "")
        if let added { try? fm.removeItem(at: added.url) }

        // 메뉴. 저장되지 않는 설정으로 눌러 본다.
        let scratch = AppController(readOnly: true)
        scratch.config.alarm = AlarmConfig()
        let menu = AlarmMenu(controller: scratch) {}
        func click(_ items: [NSMenuItem], _ path: [String]) {
            guard let item = items.first(where: { $0.title.hasPrefix(path[0]) }) else { return }
            if path.count > 1 { click(item.submenu?.items ?? [], Array(path.dropFirst())) } else if let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
        }
        click(menu.items(), ["새 알람", "10분 뒤"])
        click(menu.items(), ["새 알람", "오후", "1시", Alarm.text(hour: 13, minute: 35)])
        check("알람: 메뉴에서 만들기", scratch.config.alarm.alarms.map(\.temporary) == [true, false] && scratch.config.alarm.alarms.last?.hour == 13 && scratch.config.alarm.alarms.last?.minute == 35, "")
        click(menu.items(), [Alarm.text(hour: 13, minute: 35)])
        check("알람: 메뉴에서 끄기", scratch.config.alarm.alarms.last?.enabled == false, "")
        click(menu.items(), ["맥 잠자기 방지"])
        check("알람: 메뉴에서 잠자기 방지", scratch.config.alarm.keepAwake, "")
        note("메뉴: " + menu.items().map(\.title).joined(separator: " | "))
    }

    // MARK: 설정 창

    /// 설정 창이 열려 있을 때만 Dock과 전환 목록에 HIDra가 나온다.
    private func settings(_ probe: NSRunningApplication) async {
        guard let delegate = NSApp.delegate as? AppDelegate else { return }
        let me = getpid()
        func mine() -> [WindowItem] { switcher.index.items(SwitcherConfig()).filter { $0.pid == me } }
        var isFront: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == me }
        if delegate.window?.isVisible == true { delegate.window?.performClose(nil); await wait(500); await bringForward(probe) }
        check("설정이 닫혀 있으면 Dock·목록에 없음", NSApp.activationPolicy() == .accessory && mine().isEmpty, "")

        delegate.openSettings(); await wait(700)
        check("설정을 열면 Dock에 나오고 맨 앞에 옴", NSApp.activationPolicy() == .regular && isFront, "")
        check("설정을 열면 목록에 하나만 나옴", mine().count == 1, "\(mine().count)개")
        await bringForward(probe); await wait(300)
        await quickSwitch(); await wait(200)
        check("⌥Tab으로 설정 창으로", isFront && delegate.window?.isKeyWindow == true, "")
        await quickSwitch(); await wait(200)
        check("⌥Tab으로 원래 앱으로", probeIsFront, "")

        if let w = mine().first { switcher.index.toggleMinimized(w); await wait(900) }
        check("설정 창 최소화도 목록에 남음", mine().first?.isMinimized == true, "")
        if let w = mine().first { switcher.index.focus(w); await wait(900) }
        check("최소화된 설정 창 복원", isFront && delegate.window?.isMiniaturized == false, "")

        delegate.window?.performClose(nil); await wait(800)
        check("설정을 닫으면 다시 숨음", NSApp.activationPolicy() == .accessory && mine().isEmpty, "")
        check("닫으면 쓰던 앱으로 돌아감", probeIsFront, NSWorkspace.shared.frontmostApplication?.localizedName ?? "-")
        delegate.openSettings(); await wait(700)
        check("다시 열어도 맨 앞에 옴", isFront && mine().count == 1, "앞 \(isFront), 목록 \(mine().count)개")
        await settingsControls()
        delegate.window?.performClose(nil); await wait(500)
        await bringForward(probe)
    }

    /// 설정 화면의 버튼과 메뉴를 실제로 누르고 설정이 따라 바뀌는지 본다. 끝나면 원래 설정으로 되돌린다.
    private func settingsControls() async {
        let saved = controller.config
        defer { controller.config = saved; controller.paused = false }
        func press(_ role: String, _ text: String) async -> Bool {
            guard let e = SelfUI.find(role, text) else {
                let seen = SelfUI.all().filter { $0.role != "AXStaticText" && !$0.texts.isEmpty }.map { "\($0.role) \($0.texts.joined(separator: "/"))" }
                note("찾지 못함: \(role) \(text). 있는 것 \(seen.count)개"); return false
            }
            SelfUI.press(e); await wait(350); return true
        }

        var missing: [String] = []
        for page in SettingsPage.allCases.reversed() {
            let ok = SelfUI.selectRow(page.title); await wait(400)
            let titles = SelfUI.all().filter { ($0.role == "AXHeading" || $0.role == "AXStaticText") && $0.texts.contains(page.title) }.count
            if !ok || titles < 2 { missing.append("\(page.title)(\(ok), \(titles))") } // 사이드바와 큰 제목, 두 곳
        }
        check("사이드바로 모든 화면 열기", missing.isEmpty, missing.joined(separator: ", "))

        // 키보드 (위 반복이 키보드에서 끝난다)
        _ = await press("AXCheckBox", "키보드 사용")
        let off = !controller.config.keyboard.enabled && controller.keyboard == .off
        _ = await press("AXCheckBox", "키보드 사용")
        check("제목 옆 스위치로 끄고 켜기", off && controller.config.keyboard.enabled, "")

        if let source = controller.config.keyboard.mappings.first(where: { $0.to == controller.inputSourceKey?.name })?.from {
            let target = source == "right_option" ? "right_command" : "right_option"
            var opened = false
            for role in ["AXMenuButton", "AXPopUpButton", "AXButton"] where !opened {
                if let e = SelfUI.find(role, "언어 전환 키") { SelfUI.press(e); opened = true }
            }
            await wait(600)
            let chosen = await press("AXMenuItem", Keys.named(target)!.label)
            check("키캡을 눌러 한/영 키 바꾸기", chosen && controller.config.keyboard.mappings.contains { $0.from == target && $0.to == controller.inputSourceKey?.name },
                  "\(source) → \(controller.config.keyboard.mappings.map(\.from).joined(separator: ", ")), 메뉴 버튼 \(opened)")
            controller.config = saved; await wait(300)
        }

        await inputKeySetup()
        controller.config = saved; await wait(300)

        let count = controller.config.keyboard.mappings.count
        _ = await press("AXButton", "추가")
        let added = controller.config.keyboard.mappings.count == count + 1
        let last = SelfUI.all().last { $0.role == "AXButton" && $0.texts.contains { $0.contains("삭제") } }
        if let last { SelfUI.press(last); await wait(350) }
        check("키 바꾸기 추가와 삭제", added && controller.config.keyboard.mappings == saved.keyboard.mappings, "추가 \(added)")

        _ = SelfUI.selectRow(SettingsPage.switcher.title); await wait(400)
        let other: SwitcherModifier = saved.switcher.modifier == .control ? .option : .control
        _ = await press("AXRadioButton", other.symbol)
        check("전환기 조합키 바꾸기", controller.config.switcher.modifier == other, "")
        controller.config = saved

        if !saved.mouse.devices.isEmpty {
            _ = SelfUI.selectRow(SettingsPage.mouse.title); await wait(400)
            let before = SelfUI.all().contains { $0.texts.contains("포인터 가속 끄기") }
            _ = await press("AXButton", saved.mouse.devices[0].name); await wait(300)
            let after = SelfUI.all().contains { $0.texts.contains("포인터 가속 끄기") }
            check("마우스 장치 펼치기", before != after, "")
        }

        _ = await press("AXButton", "모두 일시정지")
        let paused = controller.paused
        _ = await press("AXButton", "다시 시작")
        check("모두 일시정지와 다시 시작", paused && !controller.paused && controller.switcher == .on, "")
    }

    /// 단축키를 한 번도 바꾸지 않은 Mac처럼 만들어 놓고, 스위치 하나로 한/영 키가 실제로 듣는지, 끄면 되돌아가는지 본다.
    private func inputKeySetup() async {
        let shortcut = InputSourceShortcut.current, key = "inputShortcut.previous", remembered = UserDefaults.standard.data(forKey: key)
        defer { InputSourceShortcut.set(shortcut); UserDefaults.standard.set(remembered, forKey: key) }
        func toggle() async {
            guard let e = SelfUI.find("AXCheckBox", after: "선택한 키에 언어 전환 할당하기") else { return note("한/영 스위치를 찾지 못함") }
            SelfUI.press(e); await wait(500)
        }

        UserDefaults.standard.removeObject(forKey: key)
        await toggle()
        check("한/영 키: 직접 정한 단축키는 꺼도 그대로", InputSourceShortcut.current == shortcut && controller.config.keyboard.mappings.allSatisfy { $0.to != "f18" }, "")

        InputSourceShortcut.set(.controlSpace); await wait(2500) // 앱이 바뀐 것을 스스로 알아챌 때까지
        controller.config.keyboard.mappings = []
        await wait(200)
        await toggle()
        check("한/영 키: 켜면 매핑과 단축키를 모두 갖춤", InputSourceShortcut.current == .f18 && controller.config.keyboard.mappings == [.init(from: "right_command", to: "f18")],
              "\(InputSourceShortcut.current.keyCode), 매핑 \(controller.config.keyboard.mappings.count)개")
        for instant in [true, false] {
            controller.config.keyboard.instantInputSwitch = instant; await wait(300)
            var changed = 0
            for _ in 0..<4 {
                let before = InputSource.current
                press(79, true, .maskSecondaryFn); await wait(60); press(79, false, .maskSecondaryFn); await wait(350)
                if InputSource.current != before { changed += 1 }
            }
            check("한/영 키: 켠 직후 바로 동작 (\(instant ? "누르는 순간" : "macOS 방식"))", changed == 4, "4회 중 \(changed)회")
        }
        let wasOn = InputSourceShortcut.current == .f18
        await toggle()
        check("한/영 키: 끄면 원래 단축키로", wasOn && InputSourceShortcut.current == .controlSpace && controller.config.keyboard.mappings.isEmpty, "")
    }

    // MARK: 앱 삭제

    /// 가짜 앱과 흔적을 만들어 지우고 되돌린다. 식별자가 이 앱으로 시작하는 이웃 앱의 파일은 그대로여야 한다.
    private func uninstall() async {
        let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser
        let applications = home.appending(path: "Applications"), created = !fm.fileExists(atPath: applications.path)
        let id = "local.hidratrashmaker.trashprobe", neighbour = id + ".beta"
        func makeApp(_ name: String, _ id: String) -> URL {
            let url = applications.appending(path: "\(name).app")
            try? fm.createDirectory(at: url.appending(path: "Contents"), withIntermediateDirectories: true)
            let plist = ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundlePackageType": "APPL"] as NSDictionary
            try? plist.write(to: url.appending(path: "Contents/Info.plist"))
            return url
        }
        func makeTrace(_ path: String) -> URL {
            let url = home.appending(path: "Library/\(path)")
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let app = makeApp("HIDraTrashProbe", id), other = makeApp("HIDraTrashProbe Beta", neighbour)
        let mine = [makeTrace("Caches/\(id)"), makeTrace("Application Support/\(id)"), makeTrace("HTTPStorages/\(id)"), makeTrace("Saved Application State/\(id).savedState")]
        let named = makeTrace("Application Support/HIDraTrashProbe")
        let maker = makeTrace("Logs/HIDraTrashMaker")
        let theirs = [maker, makeTrace("Caches/\(neighbour)"), makeTrace("Application Support/\(neighbour)")]
        func exists(_ urls: [URL]) -> Bool { urls.allSatisfy { fm.fileExists(atPath: $0.path) } }
        func gone(_ urls: [URL]) -> Bool { urls.allSatisfy { !fm.fileExists(atPath: $0.path) } }

        let apps = Uninstaller.installedApps()
        guard let target = apps.first(where: { $0.identity.bundleID == id }) else { return check("앱 삭제: 목록", false, "가짜 앱이 목록에 없음") }
        let traces = Uninstaller.traces(of: target, among: apps)
        let certain = traces.filter { $0.caution == nil }
        let paths = { (urls: [URL]) in Set(urls.map(\.standardizedFileURL.path)) }
        check("앱 삭제: 확실한 흔적만 기본 선택", paths(certain.map(\.url)) == paths([app] + mine), "\(certain.count)개")
        check("앱 삭제: 이름만 같은 폴더는 확인 필요", paths(traces.filter { $0.caution != nil }.map(\.url)) == paths([named]), "")

        let alone = Uninstaller.traces(of: target, among: [target]).filter { $0.caution != nil }
        check("앱 삭제: 제작사 폴더는 같은 회사의 다른 앱이 없을 때만 보여 줌", paths(alone.map(\.url)) == paths([named, maker]), "")

        var outcome = await Uninstaller.remove(target, certain)
        check("앱 삭제: 휴지통으로 이동", outcome.failed.isEmpty && gone([app] + mine), outcome.failed.map(\.reason).joined(separator: ", "))
        check("앱 삭제: 이웃 앱과 미선택 항목은 그대로", exists([other, named] + theirs), "")
        let failed = await Uninstaller.restore(outcome)
        check("앱 삭제: 되돌리기", failed == 0 && exists([app] + mine), "")

        // 관리자 소유 앱. 암호 창 대신 쓰기를 막은 폴더를 풀어 주는 것으로 흉내 낸다.
        let mode = { (m: Int) in try? fm.setAttributes([.posixPermissions: m], ofItemAtPath: app.path) }
        _ = mode(0o555)
        let locked = Uninstaller.traces(of: target, among: apps).filter { $0.caution == nil }
        check("앱 삭제: 쓸 수 없는 앱은 관리자 암호 필요", locked.filter(\.needsAdmin).map(\.url.lastPathComponent) == [app.lastPathComponent], "")
        outcome = await Uninstaller.remove(target, locked) { _, _ in nil }
        check("앱 삭제: 암호 창에서 취소하면 그대로", outcome.cancelled && outcome.moved.isEmpty && exists([app] + mine), "")
        outcome = await Uninstaller.remove(target, locked) { _, _ in "fail 0 시험" }
        check("앱 삭제: 앱을 못 옮기면 나머지도 그대로", outcome.failed.count == 1 && outcome.moved.isEmpty && exists([app] + mine), "")
        let asUser: Uninstaller.AdminRunner = { script, _ in
            let p = Process(), out = Pipe()
            p.executableURL = URL(filePath: "/bin/sh")
            p.arguments = ["-c", "/bin/chmod u+w " + AdminScript.quote(app.path) + "\n" + script]
            p.standardOutput = out
            guard (try? p.run()) != nil else { return "" }
            return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }
        outcome = await Uninstaller.remove(target, locked, admin: asUser)
        check("앱 삭제: 관리자 권한으로 이동", outcome.failed.isEmpty && gone([app] + mine), outcome.failed.map(\.reason).joined(separator: ", "))
        let notRestored = await Uninstaller.restore(outcome, admin: asUser)
        check("앱 삭제: 관리자 소유 앱 되돌리기", notRestored == 0 && exists([app] + mine), "")

        // 뒷정리: 이 점검이 만든 것만 지운다.
        outcome = await Uninstaller.remove(target, certain)
        for url in outcome.moved.map(\.trash) + [other, named] + theirs where ["trashprobe", "HIDraTrashProbe", "HIDraTrashMaker"].contains(where: url.path.contains) { try? fm.removeItem(at: url) }
        if created, (try? fm.contentsOfDirectory(atPath: applications.path))?.filter({ $0 != ".DS_Store" && $0 != ".localized" }).isEmpty == true { try? fm.removeItem(at: applications) }
    }

    // MARK: 한/영 전환 실측

    private static let korean = "com.apple.inputmethod.Korean.2SetKorean", abc = "com.apple.keylayout.ABC"

    /// 전환 직후 delay만큼 기다렸다가 r, k를 치고 실제로 들어간 글자를 돌려준다.
    private func typed(after delay: Int, _ switchSource: () -> Void) async -> String {
        send("clear"); await wait(60)
        switchSource()
        if delay > 0 { await wait(delay) }
        guard probeIsFront else { return "(앞 앱 바뀜)" }
        tap(15, []); await wait(15); tap(40, []); await wait(140)
        send("dump"); await wait(60)
        return (try? String(contentsOf: keyLog.appendingPathExtension("text"), encoding: .utf8)) ?? "(없음)"
    }

    private func select(_ id: String) {
        let list = TISCreateInputSourceList([kTISPropertyInputSourceID: id] as CFDictionary, false).takeRetainedValue() as? [TISInputSource]
        if let source = list?.first { TISSelectInputSource(source) }
    }

    private func settle(_ id: String) async {
        for _ in 0..<4 where inputSource() != id { HookEngine.press(79); await wait(300) }
    }

    /// 실제 키보드처럼 키를 누른 채로 바로 글자를 친다. macOS 단축키로는 통과할 수 없는 조건이다.
    private func instantSwitch() async {
        guard let key = controller.inputSourceKey?.keyCode, controller.config.keyboard.instantInputSwitch else {
            return note("한/영 단축키가 단일 키가 아니라 건너뜀")
        }
        let original = InputSource.current
        send("text"); await wait(700)
        let fn = CGEventFlags.maskSecondaryFn
        for (name, extra) in [("", CGEventFlags()), (" (⇧ 누른 채)", CGEventFlags([.maskShift, .init(rawValue: 0x2)]))] {
            var ok = 0, wrong: [String] = []
            for _ in 0..<(extra.isEmpty ? 16 : 4) {
                let toKorean = InputSource.current == Self.abc
                let text = await typed(after: 0) { press(key, true, fn.union(extra)) }
                press(key, false, fn)
                if text == (toKorean ? "가" : "rk") { ok += 1 } else { wrong.append((toKorean ? "한:" : "영:") + text) }
            }
            check("누르는 순간 한/영 전환\(name)", wrong.isEmpty, "즉시 입력 \(ok)회 정확 \(wrong.joined(separator: " "))")
        }
        // 전환 키와 글자를 간격 없이 연달아: rk → 전환 → rk → 전환 → rk. 순서가 뒤집히거나 빠지면 안 된다.
        var broken: [String] = []
        for _ in 0..<8 {
            let startsKorean = InputSource.current == Self.korean
            send("clear"); await wait(60)
            guard probeIsFront else { break }
            for i in 0..<3 {
                tap(15, []); tap(40, [])
                if i < 2 { press(key, true, fn); press(key, false, fn) }
            }
            await wait(350)
            send("dump"); await wait(60)
            let text = (try? String(contentsOf: keyLog.appendingPathExtension("text"), encoding: .utf8)) ?? ""
            if text != (startsKorean ? "가rk가" : "rk가rk") { broken.append(text) }
            press(key, true, fn); press(key, false, fn); await wait(150) // 다음 번에는 반대 언어로 시작
        }
        check("간격 없이 섞어 쳐도 순서 유지", broken.isEmpty, broken.joined(separator: " "))
        // 길게 눌러 반복 입력이 와도 한 번만 바뀐다
        let before = InputSource.current
        press(key, true, fn)
        for _ in 0..<5 {
            let e = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: CGKeyCode(key), keyDown: true)
            e?.flags = fn; e?.setIntegerValueField(.keyboardEventAutorepeat, value: 1); e?.post(tap: .cghidEventTap)
            await wait(30)
        }
        press(key, false, fn); await wait(200)
        check("길게 눌러도 한 번만 전환", InputSource.current != before, "")
        for _ in 0..<4 where InputSource.current != original { HookEngine.press(key); await wait(300) }
        send("textoff"); await wait(200)
    }

    /// `scripts/update-test.sh` 전용. 폴더에는 가짜 릴리스 정보(<이름>.json)가 있다. 마지막은 실제로 교체되고 이 프로세스는 끝난다.
    private func update(_ folder: URL) async {
        let updater = controller.updater, app = Bundle.main.bundleURL
        func onDisk() -> String { NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String ?? "없음" }
        await updater.check()
        check("깃허브에서 확인", updater.state == .latest || updater.available != nil, "\(updater.state)")
        for (name, reason) in [("adhoc", "서명이 달라"), ("tampered", "서명이 달라"), ("old", "버전이 달라"), ("broken", "손상"), ("missing", "업데이트하지 못했습니다")] {
            updater.feed = folder.appending(path: "\(name).json")
            await updater.check()
            let offered = updater.available != nil
            await updater.install()
            var refused = false, detail = "\(updater.state)"
            if case .failed(let text) = updater.state { refused = text.contains(reason); detail = text }
            check("거부: \(name)", offered && refused && onDisk() == Updater.current.description, detail)
        }
        updater.feed = folder.appending(path: "same.json"); await updater.check()
        check("같은 버전은 권하지 않음", updater.state == .latest, "\(updater.state)")
        // 여기부터는 사용자처럼 설정 창에서 누른다.
        updater.feed = folder.appending(path: "good.json")
        (NSApp.delegate as? AppDelegate)?.openSettings()
        var button: SelfUI.Element?
        for _ in 0..<20 where button == nil {
            await wait(300)
            if SelfUI.selectRow(SettingsPage.status.title) { await wait(200); button = SelfUI.find("AXButton", "지금 확인") }
        }
        guard let button else { return check("설정에서 업데이트", false, "확인 버튼이 없음") }
        SelfUI.press(button); await wait(800)
        guard let install = SelfUI.all().first(where: { $0.role == "AXButton" && $0.texts.contains("업데이트") }) else { return check("설정에서 업데이트", false, "업데이트 버튼이 없음: \(updater.state)") }
        note("설치 버튼을 누름"); save()
        SelfUI.press(install); await wait(15000)
        check("설정에서 업데이트", false, "교체되지 않음: \(updater.state)")
    }

    /// 실제 디스코드에서 메시지를 9개 보낸다. 창 제목이 인자와 똑같을 때만 보내므로 혼자 쓰는 채널의 제목을 넘긴다.
    private func discord(_ channel: String) async {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.hnc.Discord").first else { return check("디스코드", false, "없음") }
        let pid = app.processIdentifier, root = AXUIElementCreateApplication(pid)
        func get(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
        }
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        defer { AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanFalse) }
        app.activate(); await wait(2500)
        func title() -> String { get(root, kAXFocusedWindowAttribute).flatMap { get($0 as! AXUIElement, kAXTitleAttribute) as? String } ?? "" }
        let saved = controller.config, original = InputSource.current, typedByHuman = human.count
        defer { controller.config = saved }
        /// 정해 준 채널이 앞에 열려 있고 사람이 입력하지 않을 때만 참. 키를 보낼 때마다 확인한다.
        func safe() -> Bool {
            !channel.isEmpty && title() == channel && human.count == typedByHuman
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }
        func box() -> String {
            guard let f = get(root, kAXFocusedUIElementAttribute), get(f as! AXUIElement, kAXRoleAttribute) as? String == "AXTextArea" else { return "(입력창 아님)" }
            return (get(f as! AXUIElement, kAXValueAttribute) as? String ?? "?").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func type(_ code: Int64, _ flags: CGEventFlags = []) async {
            guard safe() else { return }
            press(code, true, flags); await wait(12); press(code, false, flags); await wait(28)
        }
        let fn = CGEventFlags.maskSecondaryFn
        func switchKey() async { guard safe() else { return }; press(79, true, fn); await wait(40); press(79, false, fn) }
        controller.config.keyboard.instantInputSwitch = true
        var bad: [String] = [], count = 0
        // -1: Enter를 떼기도 전에 한/영을 누른다. 전환 직후 기다리지 않고 H를 친다.
        for gap in [-1, -1, 0, 0, 60, 60, 300, 300, 1000] {
            await settle(Self.korean); await wait(100)
            guard safe(), box().isEmpty else { bad.append("멈춤: 제목 [\(title())] 입력창 [\(box())]"); break }
            for code: Int64 in [15, 40, 2, 31, 12] { await type(code) } // 가앱
            await wait(60)
            guard safe(), box() == "가앱" else { bad.append("보내지 않고 멈춤: 입력창 [\(box())]"); await type(0, .maskCommand); await type(51); break }
            if gap < 0 { press(36, true, []); press(79, true, fn); await wait(20); press(36, false, []); press(79, false, fn) }
            else { await type(36); await wait(gap); await switchKey() }
            await type(4, [.maskShift, .init(rawValue: 0x2)]) // H
            await wait(250)
            count += 1
            if box() != "H" { bad.append("간격 \(gap)ms: [\(box())]") }
            await type(0, .maskCommand); await type(51); await wait(150)
        }
        check("디스코드에서 보낸 직후 한/영", bad.isEmpty && count > 0, "\(count)회 중 틀림 \(bad.count)회")
        bad.forEach(note)
        if let original { await settle(original) }
    }

    private func measureInput() async {
        send("text"); await wait(700)
        let fn = CGEventFlags.maskSecondaryFn
        // 1. 시스템 단축키는 누를 때와 뗄 때 중 언제 동작하는가
        for _ in 0..<3 {
            let before = inputSource()
            press(79, true, fn); await wait(400)
            let whileDown = inputSource() != before
            press(79, false, fn); await wait(300)
            note("F18 누른 채 0.4초: \(whileDown ? "바뀜" : "그대로"), 뗀 뒤: \(inputSource() != before ? "바뀜" : "그대로")")
        }
        // 2. 단축키를 대신 눌러 전환: 걸리는 시간과, 표시·실제 입력이 어긋나는지
        for (field, count) in [("text", 60), ("web", 16)] {
            if field == "web" { send("textoff"); await wait(200); send("web"); await wait(1000) }
            var times: [Double] = [], bad: [String] = []
            for i in 0..<count {
                let before = inputSource(), toKorean = before == Self.abc
                send("clear"); await wait(40)
                let start = ContinuousClock.now
                HookEngine.press(79)
                while inputSource() == before, ContinuousClock.now - start < .milliseconds(300) { try? await Task.sleep(for: .microseconds(500)) }
                times.append(Double((ContinuousClock.now - start).components.attoseconds) / 1e15)
                let text = await typed(after: 0) {}
                if text != (toKorean ? "가" : "rk") { bad.append("#\(i) \(toKorean ? "한" : "영"):\(text)") }
            }
            times.sort()
            note("\(field) 단축키 방식 \(count)회: 틀림 \(bad.count) \(bad.prefix(6)), 전환 시간 중앙 \(Int(times[count / 2]))ms 최대 \(Int(times.last!))ms")
            save()
        }
        // 3. 전환 없이 한글만 연속 입력했을 때의 웹 입력란 (비교 기준)
        await settle(Self.korean)
        var plain: [String] = []
        for _ in 0..<4 { plain.append(await typed(after: 0) {}) }
        note("web 전환 없이: \(plain)")
        await settle(Self.korean)
        send("textoff")
    }

    // MARK: 도구

    private func act(_ code: Int64, on app: NSRunningApplication) async -> CGWindowID? {
        await bringForward(app); await wait(200)
        guard probeIsFront else { check("키 \(code)", false, "시험용 앱이 앞에 없어 건너뜀"); return nil }
        press(58, true, option); await wait(30); tap(50, option); await wait(200)
        // 다른 앱의 창이 선택돼 있으면 절대 보내지 않는다.
        guard let target = switcher.selected, target.pid == app.processIdentifier else {
            tap(53, option); press(58, false, [])
            check("키 \(code) 대상 선택", false, "시험용 창이 선택되지 않아 건너뜀")
            return nil
        }
        tap(code, option); await wait(300); tap(53, option); press(58, false, [])
        return target.id
    }

    /// 목록에서 원하는 창까지 이동해 고른다.
    private func choose(_ id: CGWindowID) async {
        press(58, true, option); await wait(30); tap(48, option); await wait(250)
        for _ in 0..<switcher.items.count where switcher.selected?.id != id { tap(124, option); await wait(40) }
        press(58, false, [])
    }

    /// 창마다 돌아가며 앞에 두고, 매번 바로 전 창으로 가는지 본다.
    private func repeatSwitch(_ probe: NSRunningApplication, rounds: Int) async {
        var misses: [String] = [], count = 0
        func front() -> String { "\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?") \(frontWindow() ?? 0)" }
        for _ in 0..<rounds {
            for w in switcher.index.items(SwitcherConfig()).filter({ $0.pid == probe.processIdentifier }).sorted(by: { $0.id < $1.id }) {
                let before = frontWindow()
                switcher.index.focus(w); await wait(250)
                let first = switcher.index.items(SwitcherConfig()).first?.id
                if frontWindow() != w.id || first != w.id { misses.append("앞으로: 기대 \(w.id), 실제 \(front()), 목록 첫째 \(first ?? 0)") }
                guard before != w.id else { continue }
                await quickSwitch()
                count += 1
                if frontWindow() != before { misses.append("⌥Tab: 기대 \(before ?? 0), 실제 \(front())") }
            }
        }
        check("반복 전환 정확도", misses.isEmpty, "\(count)회 중 어긋남 \(misses.count)회")
        misses.forEach(note)
    }

    private func quickSwitch() async {
        press(58, true, option); await wait(15); tap(48, option); await wait(15); press(58, false, [])
        await wait(450)
    }

    private func press(_ code: Int64, _ down: Bool, _ flags: CGEventFlags) {
        guard let e = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: CGKeyCode(code), keyDown: down) else { return }
        e.flags = flags
        e.post(tap: .cghidEventTap)
    }
    /// 전환 목록이 떠 있거나 시험용 앱이 앞에 있을 때만 보낸다. 다른 앱에 Esc나 글자가 새면 안 된다.
    private func tap(_ code: Int64, _ flags: CGEventFlags) {
        let opensSwitcher = (code == 48 || code == 50) && flags == option && controller.switcher == .on
        guard opensSwitcher || switcher.selected != nil || probeIsFront else {
            note("키 \(code) 보내지 않음: 앞에 있는 앱이 시험용 앱이 아님")
            return
        }
        press(code, true, flags)
        press(code, false, flags)
    }
    private var probeIsFront: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "local.hidra.probe" }
    /// 백그라운드 앱의 activate()는 macOS가 무시할 수 있어, 창 전환기와 같은 방법으로 앞으로 가져온다.
    private func bringForward(_ app: NSRunningApplication) async {
        for _ in 0..<5 where !probeIsFront {
            if let w = switcher.index.items(SwitcherConfig()).first(where: { $0.pid == app.processIdentifier }) { switcher.index.focus(w) } else { app.activate() }
            await wait(300)
        }
    }
    private func wait(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    private func send(_ command: String) {
        DistributedNotificationCenter.default().postNotificationName(.init("hidra.probe"), object: command, deliverImmediately: true)
    }

    private func item(_ id: CGWindowID?) -> WindowItem? { switcher.index.items(SwitcherConfig()).first { $0.id == id } }
    private func frontWindow() -> CGWindowID? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        // 전체 화면에서는 투명한 도구 막대 창이 맨 위에 있으므로 건너뛴다.
        return list.first { $0[kCGWindowOwnerPID] as? pid_t == pid && $0[kCGWindowLayer] as? Int == 0 && $0[kCGWindowAlpha] as? Double ?? 1 > 0 }?[kCGWindowNumber] as? CGWindowID
    }
    private func inputSource() -> String {
        let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        return Unmanaged<CFString>.fromOpaque(TISGetInputSourceProperty(source, kTISPropertyInputSourceID)).takeUnretainedValue() as String
    }

    private var keyOffset = 0
    private func allKeys() -> [String] { ((try? String(contentsOf: keyLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    private func clearKeys() { keyOffset = allKeys().count }
    private func keys() -> [String] { Array(allKeys().dropFirst(keyOffset)) }

    private func check(_ name: String, _ ok: Bool, _ detail: String) {
        lines.append("\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        if !ok { note("직전 5초 동안 사람이 한 입력 \(human.filter { $0.timeIntervalSinceNow > -5 }.count)회") }
        save()
    }
    private func save() { try? lines.joined(separator: "\n").appending("\n").write(to: output, atomically: true, encoding: .utf8) }
    private func note(_ text: String) { lines.append("     \(text)") }
    private func finish(_ original: NSRunningApplication?) {
        press(58, false, [])
        controller.testing = false
        original?.activate()
        if let monitor { NSEvent.removeMonitor(monitor) }
        note("점검하는 동안 사람이 한 입력 \(human.count)회 (0이 아니면 결과를 믿기 어렵다)")
        lines.append("DONE")
        save()
    }
}
