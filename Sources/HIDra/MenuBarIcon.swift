import AppKit

/// 메뉴 막대 아이콘: 앱 아이콘(`Resources/AppIcon.svg`)의 글자를 메뉴 막대 크기로 다시 그린 것.
/// 작으면 갈라지는 부분이 K처럼 보여서, 앱 아이콘보다 갈래를 오른쪽에 두고 짧게 꺾는다.
enum MenuBarIcon {
    /// 직선 획의 가장자리가 정수 좌표에 놓여 어느 화면에서나 또렷하다. 색은 macOS가 메뉴 막대에 맞춰 칠한다.
    static func image() -> NSImage {
        let image = NSImage(size: NSSize(width: 19, height: 18), flipped: false) { _ in
            let bar: CGFloat = 2, leg: CGFloat = 13, tip: CGFloat = 17, mid: CGFloat = 9
            let reach: CGFloat = 6.5, bend: CGFloat = 3.75
            let lines = NSBezierPath()
            lines.lineWidth = 2
            lines.lineCapStyle = .round
            lines.move(to: NSPoint(x: bar, y: mid - reach))
            lines.line(to: NSPoint(x: bar, y: mid + reach))
            lines.move(to: NSPoint(x: bar, y: mid))
            lines.line(to: NSPoint(x: tip, y: mid))
            for side: CGFloat in [-1, 1] {
                lines.move(to: NSPoint(x: leg - bend, y: mid))
                lines.curve(to: NSPoint(x: leg, y: mid + side * bend),
                            controlPoint1: NSPoint(x: leg - bend * 0.45, y: mid), controlPoint2: NSPoint(x: leg, y: mid + side * bend * 0.45))
                lines.line(to: NSPoint(x: leg, y: mid + side * reach))
            }
            NSColor.black.set()
            lines.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "HIDra"
        return image
    }
}
