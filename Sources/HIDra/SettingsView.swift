import HIDraCore
import SwiftUI

extension FeatureState {
    var label: String {
        switch self {
        case .on: "켜짐"
        case .off: "꺼짐"
        case .paused: "일시정지"
        case .needsPermission: "권한 필요"
        case .failed: "오류"
        }
    }
}

private extension View {
    func footnote() -> some View {
        font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case keyboard, mouse, switcher, alarm, uninstall, status
    var id: Self { self }
    var title: String {
        switch self {
        case .keyboard: "키보드"
        case .mouse: "마우스"
        case .switcher: "창 전환"
        case .alarm: "알람"
        case .uninstall: "앱 삭제"
        case .status: "일반"
        }
    }
    var icon: String {
        switch self {
        case .keyboard: "keyboard"
        case .mouse: "computermouse"
        case .switcher: "macwindow.on.rectangle"
        case .alarm: "alarm"
        case .uninstall: "trash"
        case .status: "gearshape"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var controller: AppController
    @ObservedObject private var updater: Updater
    @State private var page: SettingsPage
    /// 다른 화면에 다녀와도 삭제 결과와 되돌리기가 남아 있도록 여기서 들고 있는다.
    @StateObject private var uninstaller = UninstallerModel()

    /// 권한이 없으면 할 일이 그것뿐이므로 권한 화면을 먼저 보여 준다.
    init(controller: AppController, page: SettingsPage? = nil) {
        self.controller = controller
        updater = controller.updater
        _page = State(initialValue: page ?? (Permissions.accessibility ? .keyboard : .status))
    }

    var body: some View {
        // 사이드바를 끌어서 접으면 다시 펼 버튼이 없으므로 항상 펼쳐 둔다.
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: $page) {
                Section { ForEach([SettingsPage.keyboard, .mouse, .switcher], content: row) }
                Section { ForEach([SettingsPage.alarm, .uninstall], content: row) }
                Section { row(.status) }
            }
            .navigationSplitViewColumnWidth(212)
            .toolbar(removing: .sidebarToggle)
            .safeAreaInset(edge: .bottom) { PauseBar(controller: controller) }
        } detail: {
            detail.formStyle(.grouped).scrollContentBackground(.hidden)
        }
        .frame(minWidth: 820, minHeight: 540)
        .onReceive(controller.showPage) { page = $0 }
    }

    static func window(_ controller: AppController, page: SettingsPage? = nil) -> NSWindow {
        let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(controller: controller, page: page)))
        w.title = "HIDra"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.toolbarStyle = .unified
        w.setContentSize(NSSize(width: 860, height: 620))
        return w
    }

    private func row(_ page: SettingsPage) -> some View {
        // Label을 쓰면 사이드바가 아이콘을 강조색으로 칠한다. 앱 아이콘처럼 흑백으로 두려고 직접 놓는다.
        HStack(spacing: 8) {
            Image(systemName: page.icon).frame(width: 22).accessibilityHidden(true)
            Text(page.title)
        }
        .badge(badge(page)).tag(page)
    }

    /// 잘 돌아가고 있으면 아무것도 붙이지 않는다. 눈에 띄는 것은 손볼 일이 있을 때뿐이다.
    private func badge(_ page: SettingsPage) -> Text? {
        if page == .status, controller.trusted, updater.available != nil { return Text("1") }
        let state: FeatureState? = switch page {
        case .keyboard: controller.keyboard
        case .mouse: controller.mouse
        case .switcher: controller.switcher
        case .alarm, .uninstall: nil
        case .status: controller.trusted ? nil : .needsPermission
        }
        return switch state {
        case nil, .on: nil
        case .off: Text("꺼짐")
        case .paused: Text("멈춤")
        default: Text("확인")
        }
    }

    private var enabled: Binding<Bool>? {
        switch page {
        case .keyboard: $controller.config.keyboard.enabled
        case .mouse: $controller.config.mouse.enabled
        case .switcher: $controller.config.switcher.enabled
        case .alarm, .uninstall, .status: nil
        }
    }

    private var detail: some View {
        VStack(spacing: 0) {
            PageHeader(page: page, enabled: enabled).padding(.horizontal, 26).padding(.top, 6).padding(.bottom, page == .uninstall ? 16 : 2)
            switch page {
            case .keyboard: KeyboardTab(controller: controller)
            case .mouse: MouseTab(controller: controller)
            case .switcher: SwitcherTab(controller: controller)
            case .alarm: AlarmTab(controller: controller)
            case .uninstall:
                Divider()
                UninstallerTab(model: uninstaller)
            case .status: StatusTab(controller: controller)
            }
        }
    }
}

private struct PauseBar: View {
    @ObservedObject var controller: AppController
    var body: some View {
        Button { controller.paused.toggle() } label: {
            Label(controller.paused ? "다시 시작" : "모두 일시정지", systemImage: controller.paused ? "play.fill" : "pause.fill")
                .frame(maxWidth: .infinity)
        }
        .controlSize(.large).padding(12)
        .help("키보드, 마우스, 창 전환 기능을 한꺼번에 끄거나 켭니다")
    }
}

/// 화면 제목. 기능을 켜고 끄는 스위치는 그 기능의 제목 옆에 둔다.
private struct PageHeader: View {
    let page: SettingsPage
    let enabled: Binding<Bool>?

    var body: some View {
        HStack {
            Text(page.title).font(.system(size: 26, weight: .bold)).accessibilityAddTraits(.isHeader)
            Spacer()
            if let enabled { Toggle("\(page.title) 사용", isOn: enabled).toggleStyle(.switch).labelsHidden().controlSize(.large) }
        }
    }
}

/// 켜 두었는데도 동작하지 않을 때만 이유와 해결 방법을 보여 준다.
private struct Notice: View {
    let state: FeatureState

    var body: some View {
        switch state {
        case .on, .off: EmptyView()
        case .paused: banner("모든 기능이 일시정지되어 있습니다.", "pause.circle.fill", .secondary)
        case .needsPermission: banner("권한이 없어 작동하지 않습니다.", "exclamationmark.triangle.fill", .orange) { Button("권한 요청") { Permissions.requestAccessibility() } }
        case .failed: banner("기능을 실행하지 못했습니다. ‘일반’에서 로그를 확인해 주세요.", "xmark.octagon.fill", .red)
        }
    }

    private func banner(_ text: String, _ icon: String, _ color: Color, @ViewBuilder action: () -> some View = { EmptyView() }) -> some View {
        Section { HStack { Label { Text(text) } icon: { Image(systemName: icon).foregroundStyle(color) }; Spacer(); action() } }
    }
}

private struct StatusTab: View {
    @ObservedObject var controller: AppController
    @State private var launchAtLogin = Permissions.launchAtLogin
    @State private var copied = false

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    if controller.trusted {
                        Label("허용됨", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("권한 요청") { Permissions.requestAccessibility() }.buttonStyle(.borderedProminent)
                    }
                } label: {
                    Text(Permissions.name)
                    Text("마우스와 창 전환, 일부 키보드 기능에 필요합니다. 키 바꾸기는 권한 없이도 쓸 수 있습니다.")
                }
                if !controller.trusted, Permissions.usesOverridePane {
                    VStack(alignment: .leading, spacing: 4) {
                        if controller.partiallyTrusted {
                            Label("일부 앱만 허용되어 있습니다. HIDra를 쓰려면 전체 허용이 필요합니다.", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                        Text("1. ‘권한 요청’을 누르면 시스템 설정이 열립니다.")
                        Text("2. 추가(+) 버튼을 누르고 ‘최근 요청’에서 HIDra를 선택합니다.")
                        Text("3. ‘시스템 보호 기능 오버라이드’를 선택하고 암호를 입력합니다. ‘앱 선택’을 고르면 작동하지 않습니다.")
                    }
                    .font(.callout)
                }
                LabeledContent("권한 관리") {
                    Button("시스템 설정 열기") { Permissions.openSettings() }
                    Button("HIDra 권한 초기화") { Permissions.reset() }
                        .help("권한을 허용했는데도 작동하지 않을 때 사용하세요")
                }
            } header: { Text("권한") } footer: {
                Text("화면 기록이나 입력 모니터링 권한은 필요하지 않습니다.").footnote()
            }
            UpdateSection(updater: controller.updater)
            Section("기타") {
                Toggle("로그인할 때 자동 실행", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) {
                        Permissions.launchAtLogin = launchAtLogin
                        launchAtLogin = Permissions.launchAtLogin
                    }
                if let error = controller.configError {
                    Label("설정 파일에 오류가 있어 이전 설정을 사용하고 있습니다.\n\(error)", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red).textSelection(.enabled)
                }
                LabeledContent("문제 해결") {
                    Button("설정 파일 보기") { NSWorkspace.shared.activateFileViewerSelecting([AppController.configURL]) }
                    Button("로그 보기") { NSWorkspace.shared.activateFileViewerSelecting([Log.fileURL]) }
                    Button(copied ? "복사됨" : "진단 정보 복사") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(controller.diagnostics, forType: .string)
                        copied = true
                    }
                }
            }
        }
    }
}

private struct UpdateSection: View {
    @ObservedObject var updater: Updater

    var body: some View {
        Section {
            LabeledContent {
                switch updater.state {
                case .checking, .installing: ProgressView().controlSize(.small)
                case .available:
                    Button("변경 내용") { NSWorkspace.shared.open(Updater.page) }
                    Button("업데이트") { Task { await updater.install() } }.buttonStyle(.borderedProminent)
                case .failed:
                    Button("직접 내려받기") { NSWorkspace.shared.open(Updater.page) }
                    Button("다시 확인") { Task { await updater.check() } }
                case .idle, .latest: Button("지금 확인") { Task { await updater.check() } }
                }
            } label: {
                Text("HIDra \(Updater.current.description)")
                switch updater.state {
                case .idle: EmptyView()
                case .checking: Text("확인 중…")
                case .latest: Text("최신 버전입니다.")
                case .available(let r): Text("새 버전(\(r.version.description))이 있습니다. 설치하면 HIDra가 다시 시작됩니다.")
                case .installing(let r): Text("\(r.version.description) 설치 중…")
                case .failed(let reason): Text(reason)
                }
            }
            Toggle("새 버전 자동 확인", isOn: $updater.automatic)
        } header: { Text("업데이트") } footer: {
            Text("하루에 한 번 새 버전이 있는지 확인하며, 업데이트 외에는 네트워크에 접속하지 않습니다.").footnote()
        }
    }
}

private struct KeyboardTab: View {
    @ObservedObject var controller: AppController
    private var keyboard: Binding<KeyboardConfig> { $controller.config.keyboard }
    private var mappings: [KeyMapping] { controller.config.keyboard.mappings }
    /// macOS의 입력 소스 단축키로 이어지는 매핑. 사용자에게는 F18이 아니라 "언어 전환"이다.
    private var inputKeys: [Int] { mappings.indices.filter { mappings[$0].to == controller.inputSourceKey?.name } }

    /// 행을 지운 직후 SwiftUI가 옛 인덱스로 한 번 더 읽어도 크래시하지 않는 바인딩.
    private func safe<T>(_ list: Binding<[T]>, _ i: Int, _ field: WritableKeyPath<T, String>) -> Binding<String> {
        Binding(get: { list.wrappedValue.indices.contains(i) ? list.wrappedValue[i][keyPath: field] : "" },
                set: { if list.wrappedValue.indices.contains(i) { list.wrappedValue[i][keyPath: field] = $0 } })
    }

    var body: some View {
        Form {
            Notice(state: controller.keyboard)
            Section("언어 전환") {
                Toggle(isOn: Binding(get: { !inputKeys.isEmpty }, set: { controller.setInputKey($0) })) {
                    Text("선택한 키에 언어 전환 할당하기")
                    Text("필요한 macOS 단축키 설정도 함께 바뀌며, 끄면 원래대로 돌아갑니다.")
                }
                if !inputKeys.isEmpty {
                    ForEach(inputKeys, id: \.self) { i in
                        // 하나뿐이면 위의 스위치가 삭제를 대신한다.
                        rule(remove: inputKeys.count > 1 ? { controller.config.keyboard.mappings.remove(at: i) } : nil) {
                            KeycapPicker(title: "언어 전환 키", selection: safe(keyboard.mappings, i, \.from))
                        } to: { Text("언어 전환") }
                    }
                    if !InputSource.canSwitch {
                        LabeledContent {
                            Button("키보드 설정 열기") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!) }
                        } label: {
                            Label { Text("전환할 언어가 없습니다") } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                            Text("키보드 설정의 ‘입력 소스’에 한국어와 영어를 모두 추가해 주세요.")
                        }
                    }
                    Toggle(isOn: keyboard.instantInputSwitch) {
                        Text("누르는 순간 전환")
                        Text("켜면 키를 누를 때, 끄면 키를 뗄 때 언어가 바뀝니다. 꺼 두면 빠르게 입력할 때 첫 글자가 이전 언어로 입력될 수 있습니다.")
                    }
                }
            }
            Section {
                ForEach(mappings.indices.filter { !inputKeys.contains($0) }, id: \.self) { i in
                    rule(remove: { controller.config.keyboard.mappings.remove(at: i) }) {
                        KeycapPicker(title: "누르는 키", selection: safe(keyboard.mappings, i, \.from))
                    } to: { KeycapPicker(title: "바꿀 키", selection: safe(keyboard.mappings, i, \.to)) }
                }
                Button("추가", systemImage: "plus") { controller.config.keyboard.mappings.append(.init(from: "caps_lock", to: "escape")) }.buttonStyle(.borderless)
            } header: { Text("키 바꾸기") }
            Section {
                ForEach(keyboard.tapHold.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 6) { HStack(spacing: 12) {
                        KeycapPicker(title: "키", selection: safe(keyboard.tapHold, i, \.from))
                        Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                        Text("짧게").foregroundStyle(.secondary)
                        KeycapPicker(title: "짧게 눌렀을 때", selection: safe(keyboard.tapHold, i, \.tap))
                        Text("누르고 있으면").foregroundStyle(.secondary).padding(.leading, 8)
                        KeycapPicker(title: "누르고 있을 때", selection: safe(keyboard.tapHold, i, \.hold), keys: Keys.modifiers.filter(\.isModifier))
                        Spacer()
                        deleteButton { controller.config.keyboard.tapHold.remove(at: i) }
                    }
                    if let note = sharedKeyNote(i) { Text(note).font(.callout).foregroundStyle(.secondary) } }
                    .padding(.vertical, 4)
                }
                Button("추가", systemImage: "plus") {
                    controller.config.keyboard.tapHold.append(.init(from: "caps_lock", hold: "right_control", tap: "escape"))
                }.buttonStyle(.borderless)
            } header: { Text("한 키를 두 가지로 쓰기") } footer: {
                Text("예를 들어 Caps Lock을 짧게 누르면 Esc, 누르고 있으면 ⌃로 쓸 수 있습니다.").footnote()
            }
        }
    }

    /// 누르고 있을 때의 키는 원래 자리에서도 같은 규칙을 따른다. 맥북에 없는 오른쪽 ⌃가 아니면 미리 알려 준다.
    private func sharedKeyNote(_ i: Int) -> String? {
        let rules = controller.config.keyboard.tapHold
        guard rules.indices.contains(i), rules[i].hold != "right_control", rules[i].hold != rules[i].from,
              let hold = Keys.named(rules[i].hold), let tap = Keys.named(rules[i].tap) else { return nil }
        return "키보드의 \(hold.label) 키도 짧게 누르면 \(tap.label) 키로 작동합니다."
    }

    private func rule(remove: (() -> Void)?, @ViewBuilder _ from: () -> some View, @ViewBuilder to: () -> some View) -> some View {
        HStack(spacing: 12) {
            from()
            Image(systemName: "arrow.right").foregroundStyle(.tertiary)
            to()
            Spacer()
            if let remove { deleteButton(remove) }
        }
        .padding(.vertical, 4)
    }

    private func deleteButton(_ action: @escaping () -> Void) -> some View {
        Button(role: .destructive, action: action) { Image(systemName: "minus.circle") }.buttonStyle(.borderless).foregroundStyle(.secondary).help("삭제")
    }
}

private struct MouseTab: View {
    @ObservedObject var controller: AppController

    private func connected(_ rule: DeviceRule) -> Bool {
        controller.devices.contains { rule.matches(name: $0.name, vendorID: $0.vendorID, productID: $0.productID) }
    }
    private var newDevices: [PointingDevice] {
        controller.devices.filter { d in
            controller.config.mouse.rule(name: d.name, vendorID: d.vendorID, productID: d.productID) == nil
        }
    }

    var body: some View {
        Form {
            Notice(state: controller.mouse)
            ForEach($controller.config.mouse.devices) { $rule in
                Section {
                    DeviceRow(rule: $rule, connected: connected(rule)) { controller.config.mouse.devices.removeAll { $0.id == rule.id } }
                }
            }
            if !newDevices.isEmpty {
                Section("연결된 다른 장치") {
                    ForEach(newDevices) { d in
                        LabeledContent(d.name) {
                            Button("설정 추가") {
                                controller.config.mouse.devices.append(.init(name: d.name, vendorID: d.vendorID, productID: d.productID))
                            }
                        }
                    }
                }
            }
        }
    }
}

/// 연결된 장치는 펼치고, 연결되지 않은 장치는 무엇이 바뀌는지만 한 줄로 보여 준다.
private struct DeviceRow: View {
    @Binding var rule: DeviceRule
    let connected: Bool
    let remove: () -> Void
    @State private var expanded: Bool

    init(rule: Binding<DeviceRule>, connected: Bool, remove: @escaping () -> Void) {
        (_rule, self.connected, self.remove) = (rule, connected, remove)
        _expanded = State(initialValue: connected)
    }

    private var summary: String {
        var parts: [String] = []
        if rule.reverseVertical { parts.append("세로 스크롤 반전") }
        if rule.reverseHorizontal { parts.append("가로 스크롤 반전") }
        if rule.scrollSpeed != 1 { parts.append("스크롤 \(rule.scrollSpeed.formatted())배") }
        if rule.disableAcceleration { parts.append("가속 끔") }
        if !rule.buttons.isEmpty { parts.append("버튼 \(rule.buttons.count)개 변경") }
        return parts.isEmpty ? "바꾼 설정 없음" : parts.joined(separator: ", ")
    }

    var body: some View {
        // 기본 DisclosureGroup은 작은 화살표만 눌린다. 줄 전체를 눌러 펼치게 한다.
        Button { withAnimation(.snappy(duration: 0.2)) { expanded.toggle() } } label: {
            HStack(spacing: 12) {
                Image(systemName: "computermouse").font(.title2).foregroundStyle(connected ? .primary : .tertiary).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(rule.name.isEmpty ? "이름 없는 장치" : rule.name).fontWeight(.medium)
                    Text(connected ? "연결됨" : summary).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.callout.weight(.semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expanded ? 90 : 0)).accessibilityHidden(true)
            }
            .padding(.vertical, 4).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityValue(expanded ? "펼침" : "접힘")
        .onChange(of: connected) { if connected { expanded = true } }
        if expanded {
            Toggle("세로 스크롤 반전", isOn: $rule.reverseVertical)
            Toggle("가로 스크롤 반전", isOn: $rule.reverseHorizontal)
            LabeledContent("스크롤 속도") {
                // step을 주면 눈금이 빽빽하게 그려져서, 값만 0.25 단위로 맞춘다.
                Slider(value: Binding(get: { rule.scrollSpeed }, set: { rule.scrollSpeed = ($0 * 4).rounded() / 4 }), in: 0.25...4).frame(width: 180)
                Text("\(rule.scrollSpeed.formatted())배").monospacedDigit().frame(width: 48, alignment: .trailing)
            }
            Toggle("포인터 가속 끄기", isOn: $rule.disableAcceleration)
            ForEach([2, 3, 4], id: \.self) { n in
                Picker(n == 2 ? "가운데 버튼" : "옆 버튼 \(n - 2)", selection: Binding(
                    get: { rule.buttons[String(n)] ?? .standard },
                    set: { rule.buttons[String(n)] = $0 == .standard ? nil : $0 })) {
                        Text("기본 동작").tag(ButtonAction.standard)
                        Text("뒤로 (⌘[)").tag(ButtonAction.back)
                        Text("앞으로 (⌘])").tag(ButtonAction.forward)
                        Text("Mission Control").tag(ButtonAction.missionControl)
                    }
            }
            Button("이 장치 설정 삭제", role: .destructive, action: remove).buttonStyle(.borderless).foregroundStyle(.red)
        }
    }
}

private struct SwitcherTab: View {
    @ObservedObject var controller: AppController
    private var switcher: Binding<SwitcherConfig> { $controller.config.switcher }

    var body: some View {
        let symbol = controller.config.switcher.modifier.symbol
        Form {
            Notice(state: controller.switcher)
            Section("단축키") {
                HStack(spacing: 8) {
                    Keycap(symbol); Keycap("Tab")
                    Text("모든 창 보기").padding(.leading, 6)
                    Spacer()
                    Picker("조합키", selection: switcher.modifier) {
                        ForEach(SwitcherModifier.allCases, id: \.self) { Text($0.symbol).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                .padding(.vertical, 4)
                Toggle(isOn: switcher.sameAppShortcut) {
                    HStack(spacing: 8) { Keycap(symbol); Keycap("`"); Text("현재 앱의 창만 보기").padding(.leading, 6) }.padding(.vertical, 4)
                }
            }
            Section("목록에 표시할 창") {
                Toggle("최소화한 창", isOn: switcher.showMinimized)
                Toggle("가린 앱의 창", isOn: switcher.showHidden)
                Toggle("다른 데스크탑과 전체 화면에 있는 창", isOn: switcher.otherSpaces)
            }
            Section("창 목록에서 쓰는 키") {
                LabeledContent("이동") { keys(["Tab", "←", "→", "↑", "↓"]) }
                HStack {
                    hint("W", "창 닫기"); Spacer(); hint("M", "최소화"); Spacer(); hint("H", "앱 가리기"); Spacer(); hint("Q", "앱 종료"); Spacer(); hint("Esc", "취소")
                }
            }
        }
    }

    private func keys(_ labels: [String]) -> some View {
        HStack(spacing: 4) { ForEach(labels, id: \.self) { Keycap($0, small: true) } }
    }
    private func hint(_ key: String, _ name: String) -> some View {
        HStack(spacing: 6) { Keycap(key, small: true); Text(name) }
    }
}
