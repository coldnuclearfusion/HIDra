import AppKit
import HIDraCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let controller = AppController()
    private var statusItem: NSStatusItem!
    private(set) var window: NSWindow?
    private var test: IntegrationTest?
    private var signals: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.info("시작 (macOS \(ProcessInfo.processInfo.operatingSystemVersionString))")
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = MenuBarIcon.image()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        // kill이나 로그아웃으로 끝나도 키 매핑을 원래대로 돌려놓는다.
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signals.append(source)
        }
        NSApp.mainMenu = mainMenu()
        controller.start()
        if !CommandLine.arguments.contains("--integration-test") { controller.updater.start() }
        if !controller.trusted || CommandLine.arguments.contains("--settings") { openSettings() }
        let arguments = CommandLine.arguments
        if let i = arguments.firstIndex(of: "--integration-test"), arguments.indices.contains(i + 2) {
            test = IntegrationTest(controller: controller, output: URL(filePath: arguments[i + 1]), keyLog: URL(filePath: arguments[i + 2]))
            Task { await test?.run() }
        }
        if CommandLine.arguments.contains("--request-permission") { Permissions.requestAccessibility() }
    }

    func applicationWillTerminate(_ notification: Notification) { controller.shutdown() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return true
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for (name, state) in [("키보드", controller.keyboard), ("마우스", controller.mouse), ("창 전환", controller.switcher)] {
            menu.addItem(withTitle: "\(name): \(state.label)", action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.addItem(.separator())
        AlarmMenu(controller: controller) { [weak self] in
            self?.showSettings(.alarm)
        }.items().forEach(menu.addItem)
        menu.addItem(.separator())
        let pause = menu.addItem(withTitle: "모두 일시정지", action: #selector(togglePause), keyEquivalent: "")
        pause.target = self
        pause.state = controller.paused ? .on : .off
        if let release = controller.updater.available {
            menu.addItem(withTitle: "HIDra \(release.version) 업데이트", action: #selector(update), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "설정…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "HIDra 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func togglePause() { controller.paused.toggle() }

    @objc private func update() {
        Task {
            await controller.updater.install()
            guard case .failed(let reason) = controller.updater.state else { return }
            let alert = NSAlert()
            alert.messageText = reason
            NSApp.activate()
            alert.runModal()
        }
    }

    /// 설정 창이 열려 있는 동안만 보통 앱처럼 Dock과 ⌘Tab, HIDra의 전환 목록에 나온다.
    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async {
            NSApp.setActivationPolicy(.accessory)
            NSApp.hide(nil) // 쓰던 앱으로 포커스를 돌려준다
        }
    }

    /// Dock에 나오는 동안 화면 위에 보이는 메뉴. 편집 메뉴가 있어야 입력란에서 ⌘C·⌘V가 듣는다.
    private func mainMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String)]) {
            let sub = NSMenu(title: title)
            for (name, action, key) in items { sub.addItem(withTitle: name, action: action, keyEquivalent: key) }
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = sub
        }
        add("HIDra", [("HIDra 가리기", #selector(NSApplication.hide(_:)), "h"), ("HIDra 종료", #selector(NSApplication.terminate(_:)), "q")])
        add("편집", [("실행 취소", Selector(("undo:")), "z"), ("다시 실행", Selector(("redo:")), "Z"), ("오려두기", #selector(NSText.cut(_:)), "x"),
                    ("복사", #selector(NSText.copy(_:)), "c"), ("붙여넣기", #selector(NSText.paste(_:)), "v"), ("모두 선택", #selector(NSText.selectAll(_:)), "a")])
        add("윈도우", [("닫기", #selector(NSWindow.performClose(_:)), "w"), ("최소화", #selector(NSWindow.performMiniaturize(_:)), "m")])
        return menu
    }

    @objc func openSettings() { showSettings(nil) }

    private func showSettings(_ page: SettingsPage?) {
        if window != nil, let page { controller.showPage.send(page) }
        if window == nil {
            let w = SettingsView.window(controller, page: page)
            w.isReleasedWhenClosed = false
            w.center()
            w.delegate = self
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        // 닫을 때 숨긴 앱의 activate()는 macOS가 무시할 수 있어, 창 전환기와 같은 방법을 먼저 쓴다.
        if let window, PrivateAPI.bringToFront(pid: getpid(), window: CGWindowID(window.windowNumber)) { return }
        NSApp.activate()
    }
}

if CommandLine.arguments.contains("--diagnose") {
    CommandLineTools.diagnose()
} else if let i = CommandLine.arguments.firstIndex(of: "--scan-app") {
    CommandLineTools.scan(CommandLine.arguments.dropFirst(i + 1).first ?? "")
} else if CommandLine.arguments.contains("--hid-selftest") {
    exit(CommandLineTools.hidSelfTest() ? 0 : 1)
} else if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.indices.contains(i + 1) {
    MainActor.assumeIsolated { CommandLineTools.snapshot(to: URL(filePath: CommandLine.arguments[i + 1])) }
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        // 두 개가 동시에 떠 있으면 이벤트를 두 번 처리한다.
        if let id = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0.processIdentifier != getpid() }) {
            other.activate()
            exit(0)
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
