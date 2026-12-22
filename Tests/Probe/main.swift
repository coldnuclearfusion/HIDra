// 통합 점검용 앱. 창을 띄우고, 자신이 실제로 받은 키 이벤트를 파일에 남긴다. scripts/integration-test.sh 가 빌드한다.
import AppKit
import WebKit

let logURL = URL(filePath: CommandLine.arguments[1])
FileManager.default.createFile(atPath: logURL.path, contents: nil)
let log = try! FileHandle(forWritingTo: logURL)

final class Delegate: NSObject, NSApplicationDelegate {
    var windows: [NSWindow] = []
    let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 260))
    var typing = false
    var web: WKWebView?

    func make(_ title: String) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 200 + 40 * windows.count, y: 300 - 30 * windows.count, width: 420, height: 260),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = title
        w.isReleasedWhenClosed = false
        w.collectionBehavior = .fullScreenPrimary
        let label = NSTextField(wrappingLabelWithString: "HIDra 점검 중\n키보드와 트랙패드를 잠시 쓰지 말아 주세요")
        label.font = .boldSystemFont(ofSize: 24)
        label.alignment = .center
        w.contentView = label
        w.tabbingMode = .disallowed
        windows.append(w)
        w.makeKeyAndOrderFront(nil)
        return w
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        for i in 1...3 { _ = make("Probe \(i)") }
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { e in
            let kind = e.type == .keyDown ? "down" : e.type == .keyUp ? "up" : "flags"
            try? log.write(contentsOf: Data("\(kind) \(e.keyCode)\n".utf8))
            return self.typing ? e : nil
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("hidra.probe"), object: nil, queue: .main) { [self] n in
            switch n.object as? String {
            case "fullscreen": make("Probe Full").toggleFullScreen(nil)
            case "tab":
                let a = windows[0], b = make("Probe Tab")
                a.tabbingMode = .preferred; b.tabbingMode = .preferred
                a.addTabbedWindow(b, ordered: .above)
                b.makeKeyAndOrderFront(nil)
            case "text": // 실제로 입력된 글자를 확인하기 위한 입력란
                let w = make("Probe Text")
                text.font = .systemFont(ofSize: 40)
                w.contentView = text
                w.makeFirstResponder(text)
                typing = true
            case "web": // Safari·Chrome·Electron 계열처럼 웹 엔진이 입력을 받는 경우
                let w = make("Probe Web"), v = WKWebView(frame: NSRect(x: 0, y: 0, width: 420, height: 260))
                v.loadHTMLString("<textarea id=t autofocus style='font-size:40px;width:90%'></textarea><script>t.focus()</script>", baseURL: nil)
                w.contentView = v
                w.makeFirstResponder(v)
                web = v
                typing = true
            case "clear" where web != nil: web?.evaluateJavaScript("t.blur();t.value='';t.focus()")
            case "dump" where web != nil:
                web?.evaluateJavaScript("t.value") { value, _ in
                    try? (value as? String ?? "?").write(to: logURL.appendingPathExtension("text"), atomically: true, encoding: .utf8)
                }
            case "clear":
                text.inputContext?.discardMarkedText()
                text.string = ""
            case "dump": try? text.string.write(to: logURL.appendingPathExtension("text"), atomically: true, encoding: .utf8)
            case "textoff": typing = false; web = nil; windows.last?.close()
            default: break
            }
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

let delegate = Delegate()
NSApplication.shared.delegate = delegate
NSApp.setActivationPolicy(.regular)
NSApp.run()
