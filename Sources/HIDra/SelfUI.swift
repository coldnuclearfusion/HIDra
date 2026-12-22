import AppKit

/// 점검에서 HIDra가 자기 설정 창을 손쉬운 사용으로 직접 눌러 본다. 다른 앱에 권한을 더 줄 필요가 없다.
/// 자기 프로세스에 대한 호출은 부른 스레드에서 곧바로 실행되므로, 메인 스레드가 아니면 SwiftUI와 교착에 빠진다.
@MainActor
enum SelfUI {
    struct Element {
        let ax: AXUIElement
        let role: String, texts: [String]
    }

    private static func get<T>(_ e: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value as? T : nil
    }

    private static func collect(_ e: AXUIElement, _ depth: Int = 0) -> [Element] {
        let texts = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute].compactMap { get(e, $0) as String? }.filter { !$0.isEmpty }
        let children = depth < 30 ? (get(e, kAXChildrenAttribute) as [AXUIElement]?) ?? [] : []
        return [Element(ax: e, role: get(e, kAXRoleAttribute) ?? "?", texts: texts)] + children.flatMap { collect($0, depth + 1) }
    }

    /// 설정 창 안의 모든 요소.
    static func all() -> [Element] {
        ((get(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute) as [AXUIElement]?) ?? []).flatMap { collect($0) }
    }

    static func find(_ role: String, _ text: String? = nil) -> Element? {
        all().first { $0.role == role && (text == nil || $0.texts.contains { $0.contains(text!) }) }
    }

    /// 설명이 달린 스위치는 이름이 따로 없고 바로 앞의 글자가 이름 노릇을 한다.
    static func find(_ role: String, after text: String) -> Element? {
        all().drop { !$0.texts.contains(text) }.first { $0.role == role }
    }

    /// 누른다. 메뉴를 여는 버튼은 메뉴가 닫힐 때까지 돌아오지 않으므로, 점검이 이어지도록 타이머에서 누른다.
    static func press(_ e: Element) {
        let timer = Timer(timeInterval: 0, repeats: false) { _ in AXUIElementPerformAction(e.ax, kAXPressAction as CFString) }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// 사이드바에서 이 글자가 든 줄을 고른다.
    static func selectRow(_ text: String) -> Bool {
        guard let row = all().first(where: { $0.role == "AXRow" && collect($0.ax).contains { $0.texts.contains(text) } }) else { return false }
        return AXUIElementSetAttributeValue(row.ax, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success
    }
}
