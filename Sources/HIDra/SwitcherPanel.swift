import AppKit
import HIDraCore
import SwiftUI

@MainActor
final class SwitcherModel: ObservableObject {
    @Published var items: [WindowItem] = []
    @Published var index = 0
    @Published var columns = 1
    var icons: [pid_t: NSImage] = [:]
    var onPick: ((Int) -> Void)?
    var onHover: ((Int) -> Void)?
}

/// 키 입력은 이벤트 탭이 처리하고, 여기서는 목록 표시와 창 전환만 한다.
@MainActor
final class SwitcherController {
    let index: WindowIndex
    private let engine: HookEngine
    private let model = SwitcherModel()
    private var config = SwitcherConfig()
    private var panel: NSPanel?
    private var active = false
    private var onlyPID: pid_t?
    private var showTask: Task<Void, Never>?
    private var watchdog: Timer?
    private var mouseAtOpen = NSPoint.zero

    var isPanelVisible: Bool { panel?.isVisible ?? false }
    var items: [WindowItem] { model.items }
    var selected: WindowItem? { active && model.items.indices.contains(model.index) ? model.items[model.index] : nil }

    init(index: WindowIndex, engine: HookEngine) {
        self.index = index
        self.engine = engine
        model.onPick = { [weak self] i in self?.pick(i) }
        model.onHover = { [weak self] i in
            guard let self, NSEvent.mouseLocation != self.mouseAtOpen else { return }
            self.model.index = i
        }
    }

    func update(_ config: SwitcherConfig?) {
        if let config { self.config = config; index.start() } else { finish(); index.stop() }
    }

    func handle(_ command: SwitcherCommand) {
        if case let .open(reverse, sameApp) = command { return open(reverse, sameApp) }
        guard active else { return }
        let selected = model.items.indices.contains(model.index) ? model.items[model.index] : nil
        switch command {
        case .open: break
        case .move(let step): model.index = Selection.moved(model.index, by: step, count: model.items.count)
        case .moveRow(let step): model.index = Selection.movedRow(model.index, by: step, count: model.items.count, columns: model.columns)
        case .cancel: finish()
        case .commit:
            finish()
            if let selected { index.focus(selected) }
        case .closeWindow: if let selected { index.close(selected); reloadSoon() }
        case .quitApp: if let selected { NSRunningApplication(processIdentifier: selected.pid)?.terminate(); reloadSoon() }
        case .minimizeWindow: if let selected { index.toggleMinimized(selected); reloadSoon() }
        case .hideApp:
            if let selected, let app = NSRunningApplication(processIdentifier: selected.pid) {
                _ = app.isHidden ? app.unhide() : app.hide()
                reloadSoon()
            }
        }
    }

    private func open(_ reverse: Bool, _ sameApp: Bool) {
        active = true
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        onlyPID = sameApp ? front : nil
        setItems(index.items(config, onlyPID: onlyPID))
        model.index = Selection.initial(count: model.items.count, firstIsCurrent: model.items.first?.pid == front, reverse: reverse)
        mouseAtOpen = NSEvent.mouseLocation

        index.refreshAll { [weak self] in self?.reload() }
        showTask = Task { [config] in
            // 빠르게 톡 치고 떼면 패널을 띄우지 않고 바로 전환한다.
            try? await Task.sleep(for: .milliseconds(config.displayDelayMs))
            if !Task.isCancelled, active { show() }
        }
        // 조합키를 뗀 이벤트를 놓치더라도(보안 입력창 등) 패널이 떠 있는 채로 남지 않게 한다.
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.active,
                      CGEventSource.flagsState(.combinedSessionState).rawValue & self.config.modifier.flag == 0 else { return }
                self.engine.deactivateSwitcher()
                self.handle(.commit)
            }
        }
    }

    private func finish() {
        active = false
        showTask?.cancel()
        watchdog?.invalidate()
        watchdog = nil
        panel?.orderOut(nil)
    }

    private func pick(_ i: Int) {
        model.index = i
        engine.deactivateSwitcher()
        handle(.commit)
    }

    private func reload() {
        guard active else { return }
        let old = model.items.map(\.id), new = index.items(config, onlyPID: onlyPID)
        guard new != model.items else { return }
        let selected = Selection.preserved(old: old, index: model.index, new: new.map(\.id))
        setItems(new)
        model.index = selected
        if panel?.isVisible == true { layout() }
    }

    private func reloadSoon() {
        for delay in [0.15, 0.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.active else { return }
                self.index.refreshAll { [weak self] in self?.reload() }
            }
        }
    }

    private func setItems(_ items: [WindowItem]) {
        for pid in Set(items.map(\.pid)) where model.icons[pid] == nil {
            model.icons[pid] = NSRunningApplication(processIdentifier: pid)?.icon
        }
        model.icons = model.icons.filter { pid, _ in items.contains { $0.pid == pid } }
        model.items = items
    }

    private func show() {
        if panel == nil {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .popUpMenu
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.canHide = false // 목록에서 HIDra 자신을 가려도 목록은 남아야 한다
            p.acceptsMouseMovedEvents = true
            p.contentView = ClickThroughHostingView(rootView: SwitcherView(model: model))
            panel = p
        }
        layout()
        panel?.orderFrontRegardless()
    }

    private func layout() {
        let mouse = NSEvent.mouseLocation
        guard let panel, let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        model.columns = SwitcherView.columns(count: model.items.count, available: area.width * 0.9)
        var size = SwitcherView.size(count: model.items.count, columns: model.columns)
        size.height = min(size.height, area.height * 0.8)
        panel.setFrame(NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }
}

/// 패널은 키 윈도우가 되지 않으므로, 이게 없으면 첫 클릭이 무시된다.
private final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 창마다 앱 아이콘 하나를 가로로 늘어놓는다. 같은 앱의 창을 구분할 수 있게 고른 창의 제목만 아래에 보여 준다.
struct SwitcherView: View {
    @ObservedObject var model: SwitcherModel
    static let cell: CGFloat = 92, icon: CGFloat = 72, padding: CGFloat = 14, caption: CGFloat = 26

    static func columns(count: Int, available: CGFloat) -> Int {
        max(1, min(count, Int((available - padding * 2) / cell)))
    }
    static func size(count: Int, columns: Int) -> CGSize {
        let rows = max(1, (count + columns - 1) / columns)
        return CGSize(width: max(CGFloat(columns) * cell + padding * 2, 300), height: CGFloat(rows) * cell + caption + padding * 2)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cell), spacing: 0), count: model.columns), spacing: 0) {
                        ForEach(Array(model.items.enumerated()), id: \.element.id) { i, item in
                            SwitcherIcon(item: item, icon: model.icons[item.pid], selected: i == model.index)
                                .contentShape(Rectangle())
                                .onContinuousHover { if case .active = $0 { model.onHover?(i) } }
                                .onTapGesture { model.onPick?(i) }
                        }
                    }
                }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: model.index) {
                    if model.items.indices.contains(model.index) { proxy.scrollTo(model.items[model.index].id) }
                }
            }
            Text(model.items.indices.contains(model.index) ? model.items[model.index].title : "열린 창이 없습니다")
                .font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .center).frame(height: Self.caption, alignment: .bottom)
        }
        .padding(Self.padding)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.primary.opacity(0.12)))
    }
}

private struct SwitcherIcon: View {
    let item: WindowItem
    let icon: NSImage?
    let selected: Bool

    var body: some View {
        Image(nsImage: icon ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)!)
            .resizable().scaledToFit().frame(width: SwitcherView.icon, height: SwitcherView.icon)
            .opacity(item.isMinimized || item.isHidden ? 0.5 : 1)
            .overlay(alignment: .bottomTrailing) {
                if item.isMinimized || item.isHidden {
                    Image(systemName: item.isMinimized ? "minus.circle.fill" : "eye.slash.circle.fill")
                        .font(.system(size: 20)).symbolRenderingMode(.palette).foregroundStyle(.white, .gray)
                }
            }
            .frame(width: SwitcherView.cell, height: SwitcherView.cell)
            .background(selected ? Color.accentColor.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { if selected { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2.5) } }
            .accessibilityElement()
            .accessibilityLabel("\(item.appName), \(item.title)\(item.isMinimized ? ", 최소화됨" : "")\(item.isHidden ? ", 가려짐" : "")")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
