import AppKit
import HIDraCore
import SwiftUI

extension Alarm {
    var timeText: String { Self.text(hour: hour, minute: minute) }
    /// 표시용. 서머타임과 겹치지 않는 날짜를 쓴다.
    static func text(hour: Int, minute: Int) -> String {
        (Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour, minute: minute)) ?? .now).formatted(date: .omitted, time: .shortened)
    }
}

/// 알람이 울리는 동안, 또는 놓친 알람이 있을 때 모든 데스크탑과 전체 화면 위에 뜨는 창.
/// 키 입력을 받지 않는다. 글을 쓰다가 자기도 모르게 알람을 끄는 일이 없어야 한다.
@MainActor
final class AlarmPanel {
    private unowned let center: AlarmCenter
    private var panel: NSPanel?
    var isVisible: Bool { panel?.isVisible ?? false }

    init(center: AlarmCenter) { self.center = center }

    func update() {
        guard center.ringing != nil || !center.missed.isEmpty else { panel?.orderOut(nil); return }
        if panel == nil {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .popUpMenu
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.canHide = false
            p.isMovableByWindowBackground = true
            p.title = "알람"
            p.contentView = ClickThroughHostingView(rootView: AlarmPanelView(center: center))
            panel = p
        }
        guard let panel, let view = panel.contentView else { return }
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        let mouse = NSEvent.mouseLocation
        if !panel.isVisible || panel.frame.size != size, let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
            let area = screen.visibleFrame
            panel.setFrame(NSRect(x: area.midX - size.width / 2, y: area.midY + area.height * 0.12 - size.height / 2, width: size.width, height: size.height), display: true)
        }
        panel.orderFrontRegardless()
        panel.invalidateShadow()
    }
}

struct AlarmPanelView: View {
    @ObservedObject var center: AlarmCenter

    var body: some View {
        VStack(spacing: 14) {
            if let r = center.ringing { ringing(r) } else { missed }
        }
        .padding(24).frame(width: 320)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.primary.opacity(0.12)))
        .fixedSize()
    }

    @ViewBuilder private func ringing(_ r: AlarmCenter.Ringing) -> some View {
        let labels = r.alarms.map(\.label).filter { !$0.isEmpty }
        Image(systemName: "alarm.waves.left.and.right.fill").font(.system(size: 30)).accessibilityHidden(true)
        Text(r.alarms.last?.timeText ?? "").font(.system(size: 40, weight: .semibold)).monospacedDigit()
        Text(labels.isEmpty ? "알람" : labels.joined(separator: ", ")).font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(3)
        VStack(spacing: 8) {
            Button("끄기") { center.stop() }.buttonStyle(PanelButton(prominent: true))
            if let minutes = r.alarms.snoozeMinutes {
                Button("\(minutes)분 뒤 다시 알림") { center.snooze() }.buttonStyle(PanelButton(prominent: false))
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder private var missed: some View {
        Image(systemName: "alarm").font(.system(size: 30)).foregroundStyle(.secondary).accessibilityHidden(true)
        Text("놓친 알람").font(.title2.weight(.semibold))
        VStack(spacing: 4) {
            ForEach(center.missed.suffix(5)) { m in
                Text(m.alarm.label.isEmpty ? m.alarm.timeText : "\(m.alarm.timeText)  \(m.alarm.label)").font(.title3).lineLimit(1)
            }
        }
        Text(center.missed.contains { !$0.rang } ? "맥이 잠자고 있거나 HIDra가 꺼져 있어 울리지 못했습니다." : "15분 동안 울린 뒤 꺼졌습니다.")
            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        Button("확인") { center.dismissMissed() }.buttonStyle(PanelButton(prominent: true))
    }
}

/// 키 윈도우가 아닌 창에서는 macOS가 기본 버튼을 모두 같은 회색으로 그려서 구분되지 않는다. 그래서 직접 칠한다.
private struct PanelButton: ButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 15, weight: .medium)).frame(maxWidth: .infinity, minHeight: 36)
            .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(prominent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary.opacity(0.1)), in: .rect(cornerRadius: 10, style: .continuous))
            .opacity(configuration.isPressed ? 0.7 : 1).contentShape(.rect)
    }
}
