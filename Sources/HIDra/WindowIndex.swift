@preconcurrency import ApplicationServices
import AppKit
import HIDraCore

struct WindowItem: Identifiable, Equatable {
    let id: CGWindowID
    let pid: pid_t
    let appName: String
    let title: String
    let isMinimized: Bool
    let isHidden: Bool
}

/// 창 목록의 출처는 둘이다. 존재 여부와 쌓인 순서는 CGWindowList(빠름), 제목·최소화·조작은 손쉬운 사용 API(느림).
/// AX 정보는 백그라운드에서 미리 모아 두므로 응답 없는 앱이 있어도 전환기는 바로 뜬다.
final class WindowIndex: @unchecked Sendable {
    private struct Entry { let element: AXUIElement; let pid: pid_t; var title: String; var minimized: Bool }
    private struct CGWindow { let id: CGWindowID; let pid: pid_t; let onScreen: Bool }

    private let queue = DispatchQueue(label: "hidra.ax", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private var entries: [CGWindowID: Entry] = [:]
    private var misses: [CGWindowID: Int] = [:]
    // 아래는 메인 스레드 전용
    private var observers: [pid_t: AXObserver] = [:]
    private var tokens: [NSObjectProtocol] = []
    private var recent = RecentOrder()
    private var running = false

    func start() {
        guard !running else { return }
        running = true
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
        let center = NSWorkspace.shared.notificationCenter
        func on(_ name: Notification.Name, _ body: @escaping (NSRunningApplication?) -> Void) {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) {
                body($0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            })
        }
        on(NSWorkspace.didLaunchApplicationNotification) { [weak self] app in app.map { self?.watch($0) } }
        on(NSWorkspace.didTerminateApplicationNotification) { [weak self] app in app.map { self?.unwatch($0.processIdentifier) } }
        on(NSWorkspace.didActivateApplicationNotification) { [weak self] app in
            guard let self, let app else { return }
            self.watch(app)
            self.focusChanged(pid: app.processIdentifier)
        }
        on(NSWorkspace.activeSpaceDidChangeNotification) { [weak self] _ in self?.refreshAll() }
        // 보조 도구가 설정의 버튼을 눌러 여기까지 왔다면 AX가 잠금을 쥔 채라 바로 관찰을 걸면 교착에 빠진다. 누르기가 끝난 뒤에 건다.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.running else { return }
            Self.apps.forEach(self.watch)
            self.refreshAll()
        }
    }

    func stop() {
        guard running else { return }
        running = false
        tokens.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        tokens.removeAll()
        observers.keys.forEach(unwatch)
        lock.withLock { entries.removeAll(); misses.removeAll() }
    }

    // MARK: 목록

    /// HIDra 자신의 창(설정). 자기 자신에게 AX로 묻지 않고 AppKit에서 바로 읽는다. 전환 목록 패널이나 시트는 창으로 치지 않는다.
    @MainActor private func ownWindow(_ id: CGWindowID) -> NSWindow? {
        guard NSApp.activationPolicy() == .regular, let w = NSApp.window(withWindowNumber: Int(id)), w.styleMask.contains(.titled),
              w.sheetParent == nil, w.isVisible || w.isMiniaturized || NSApp.isHidden else { return nil }
        return w
    }

    @MainActor func items(_ config: SwitcherConfig, onlyPID: pid_t? = nil) -> [WindowItem] {
        let windows = Self.cgWindows()
        let known = lock.withLock { entries }, me = getpid()
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           let top = windows.first(where: { $0.onScreen && $0.pid == front && (known[$0.id] != nil || ownWindow($0.id) != nil) }) {
            recent.bump(top.id)
        }
        recent.prune(keeping: Set(windows.map(\.id)))

        var result: [CGWindowID: WindowItem] = [:]
        var apps: [pid_t: NSRunningApplication] = [:]
        for w in windows {
            guard onlyPID == nil || w.pid == onlyPID else { continue }
            let title: String, minimized: Bool
            if w.pid == me {
                guard let own = ownWindow(w.id) else { continue }
                (title, minimized) = (own.title, own.isMiniaturized)
            } else {
                guard let entry = known[w.id] else { continue }
                (title, minimized) = (entry.title, entry.minimized)
            }
            guard let app = apps[w.pid] ?? NSRunningApplication(processIdentifier: w.pid) else { continue }
            apps[w.pid] = app
            if minimized, !config.showMinimized { continue }
            if app.isHidden, !config.showHidden { continue }
            if !w.onScreen, !minimized, !app.isHidden {
                if !config.otherSpaces { continue }
                if let spaces = PrivateAPI.spaces(of: w.id), spaces.isEmpty { continue } // 비활성 탭
            }
            let name = app.localizedName ?? "?"
            result[w.id] = WindowItem(id: w.id, pid: w.pid, appName: name, title: title.isEmpty ? name : title,
                                      isMinimized: minimized, isHidden: app.isHidden)
        }
        return recent.sorted(windows.map(\.id)).compactMap { result[$0] }
    }

    // MARK: 조작

    @MainActor func focus(_ item: WindowItem) {
        recent.bump(item.id)
        if let own = ownWindow(item.id) {
            if NSApp.isHidden { NSApp.unhideWithoutActivation() }
            if own.isMiniaturized { own.deminiaturize(nil) }
            if !PrivateAPI.bringToFront(pid: item.pid, window: item.id) { NSApp.activate() }
            own.makeKeyAndOrderFront(nil)
            return
        }
        let element = lock.withLock { entries[item.id]?.element }
        let app = NSRunningApplication(processIdentifier: item.pid)
        if item.isHidden { app?.unhide() }
        queue.async {
            if item.isMinimized, let element {
                AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            if !PrivateAPI.bringToFront(pid: item.pid, window: item.id) {
                Log.error("창 포커스 API 실패, 앱 활성화로 대체")
                DispatchQueue.main.async { app?.activate() }
            }
            if let element { AXUIElementPerformAction(element, kAXRaiseAction as CFString) }
        }
    }

    @MainActor func close(_ item: WindowItem) {
        if let own = ownWindow(item.id) { return own.performClose(nil) }
        guard let element = lock.withLock({ entries[item.id]?.element }) else { return }
        queue.async {
            guard let button: AXUIElement = Self.copy(element, kAXCloseButtonAttribute) else { return }
            AXUIElementPerformAction(button, kAXPressAction as CFString)
        }
    }

    @MainActor func toggleMinimized(_ item: WindowItem) {
        if let own = ownWindow(item.id) { return item.isMinimized ? own.deminiaturize(nil) : own.miniaturize(nil) }
        guard let element = lock.withLock({ entries[item.id]?.element }) else { return }
        queue.async {
            AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString,
                                         item.isMinimized ? kCFBooleanFalse : kCFBooleanTrue)
        }
    }

    // MARK: 수집

    /// 완료되면 메인 스레드에서 completion을 부른다.
    func refreshAll(completion: (() -> Void)? = nil) {
        let windows = Dictionary(grouping: Self.cgWindows(), by: \.pid)
        lock.withLock {
            let alive = Set(windows.values.joined().map(\.id))
            entries = entries.filter { alive.contains($0.key) }
            misses = misses.filter { alive.contains($0.key) }
        }
        let group = DispatchGroup()
        for app in Self.apps {
            let pid = app.processIdentifier
            guard let own = windows[pid] else { continue }
            queue.async(group: group) { self.collect(pid, own) }
        }
        if let completion { group.notify(queue: .main, execute: completion) }
    }

    private func refresh(_ pid: pid_t) {
        queue.async { self.collect(pid, Self.cgWindows().filter { $0.pid == pid }) }
    }

    private func collect(_ pid: pid_t, _ windows: [CGWindow]) {
        var found: [CGWindowID: Entry] = [:]
        let app = AXUIElementCreateApplication(pid)
        for element in (Self.copy(app, kAXWindowsAttribute) as [AXUIElement]?) ?? [] {
            if let id = PrivateAPI.windowID(of: element), let entry = Self.entry(element, pid) { found[id] = entry }
        }
        // 다른 Space에 있어 kAXWindows에 안 나오는 창: 이미 아는 요소를 다시 읽고, 모르는 것만 탐색한다.
        let cached = lock.withLock { entries }
        for w in windows where found[w.id] == nil {
            if let old = cached[w.id], let entry = Self.entry(old.element, pid) { found[w.id] = entry }
        }
        let missing = lock.withLock { windows.filter { found[$0.id] == nil && misses[$0.id, default: 0] < 3 } }
            .filter { PrivateAPI.spaces(of: $0.id)?.isEmpty != true }
        if !missing.isEmpty {
            let wanted = Set(missing.map(\.id))
            let hits = Self.search(pid, wanted)
            found.merge(hits) { old, _ in old }
            lock.withLock { for id in wanted where hits[id] == nil { misses[id, default: 0] += 1 } }
        }
        let ids = Set(windows.map(\.id))
        lock.withLock {
            entries = entries.filter { $0.value.pid != pid || !ids.contains($0.key) || found[$0.key] != nil }
            entries.merge(found) { _, new in new }
        }
    }

    private static func search(_ pid: pid_t, _ wanted: Set<CGWindowID>) -> [CGWindowID: Entry] {
        var hits: [CGWindowID: Entry] = [:]
        let deadline = ContinuousClock.now + .milliseconds(150)
        for n in 0..<UInt64(1000) {
            if hits.count == wanted.count || ContinuousClock.now > deadline { break }
            guard let element = PrivateAPI.element(pid: pid, elementID: n),
                  let id = PrivateAPI.windowID(of: element), wanted.contains(id), hits[id] == nil,
                  let entry = entry(element, pid) else { continue }
            hits[id] = entry
        }
        return hits
    }

    /// 사용자가 "창"으로 여기는 것만 통과시킨다. 툴팁·팔레트·버튼 같은 하위 요소는 nil.
    private static func entry(_ element: AXUIElement, _ pid: pid_t) -> Entry? {
        guard (copy(element, kAXRoleAttribute) as String?) == kAXWindowRole,
              let subrole = copy(element, kAXSubroleAttribute) as String?,
              subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole else { return nil }
        return Entry(element: element, pid: pid, title: copy(element, kAXTitleAttribute) ?? "",
                     minimized: copy(element, kAXMinimizedAttribute) ?? false)
    }

    private static func copy<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? T
    }

    /// 화면에 보이는 창이 앞에서부터 쌓인 순서대로 먼저, 나머지가 뒤에 온다.
    /// `.optionAll`의 순서는 쌓인 순서가 아니므로 `.optionOnScreenOnly`를 따로 받아야 한다.
    private static func cgWindows() -> [CGWindow] {
        func copy(_ options: CGWindowListOption) -> [[CFString: Any]] {
            CGWindowListCopyWindowInfo([options, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        }
        let front = copy(.optionOnScreenOnly)
        let shown = Set(front.compactMap { $0[kCGWindowNumber] as? CGWindowID })
        let list = front + copy(.optionAll).filter { !shown.contains($0[kCGWindowNumber] as? CGWindowID ?? 0) }
        return list.compactMap { w in
            guard w[kCGWindowLayer] as? Int == 0, let id = w[kCGWindowNumber] as? CGWindowID,
                  let pid = w[kCGWindowOwnerPID] as? pid_t,
                  let b = w[kCGWindowBounds] as? [String: Double], b["Width"] ?? 0 >= 80, b["Height"] ?? 0 >= 40,
                  w[kCGWindowAlpha] as? Double ?? 1 > 0 else { return nil }
            return CGWindow(id: id, pid: pid, onScreen: shown.contains(id))
        }
    }

    private static var apps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited && $0.processIdentifier != getpid() }
    }

    /// 진단용: 한 앱의 창이 왜 목록에 있거나 없는지. 창 제목은 담지 않는다.
    func describe(_ pid: pid_t) -> [String] {
        let known = lock.withLock { entries }, failed = lock.withLock { misses }
        let ax = ((Self.copy(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as [AXUIElement]?) ?? []).map {
            "AX \(PrivateAPI.windowID(of: $0) ?? 0) \((Self.copy($0, kAXRoleAttribute) as String?) ?? "-")/\((Self.copy($0, kAXSubroleAttribute) as String?) ?? "-")"
        }
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[CFString: Any]] ?? []
        return ax + list.filter { $0[kCGWindowOwnerPID] as? pid_t == pid }.map { w in
            let id = w[kCGWindowNumber] as? CGWindowID ?? 0
            let b = w[kCGWindowBounds] as? [String: Double] ?? [:]
            return "CG \(id) L\(w[kCGWindowLayer] as? Int ?? -1) \(Int(b["Width"] ?? 0))x\(Int(b["Height"] ?? 0)) 화면=\(w[kCGWindowIsOnscreen] as? Bool ?? false) α=\(w[kCGWindowAlpha] as? Double ?? -1) space=\(PrivateAPI.spaces(of: id) ?? []) 등록=\(known[id] != nil) 실패=\(failed[id] ?? 0)"
        }
    }

    static var candidateCount: Int { cgWindows().count }

    // MARK: 관찰

    private func watch(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard observers[pid] == nil, pid != getpid(), app.activationPolicy != .prohibited else { return }
        var observer: AXObserver?
        let created = AXObserverCreate(pid, { _, element, name, info in
            guard let info else { return }
            let index = Unmanaged<WindowIndex>.fromOpaque(info).takeUnretainedValue()
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            switch name as String {
            case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification: index.focusChanged(pid: pid)
            default: index.refresh(pid)
            }
        }, &observer)
        guard created == .success, let observer else { return }
        let element = AXUIElementCreateApplication(pid), me = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
                     kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification] {
            AXObserverAddNotification(observer, element, name as CFString, me)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observers[pid] = observer
    }

    private func unwatch(_ pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    private func focusChanged(pid: pid_t) {
        guard pid != getpid() else { return } // 자기 창의 순서는 items()가 챙긴다
        refresh(pid)
        queue.async {
            guard let window: AXUIElement = Self.copy(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute),
                  let id = PrivateAPI.windowID(of: window) else { return }
            DispatchQueue.main.async {
                // 백그라운드 앱도 포커스 변경을 알린다. 실제로 앞에 있는 앱만 "최근 사용"으로 친다.
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { self.recent.bump(id) }
            }
        }
    }
}
