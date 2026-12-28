import AppKit
import HIDraCore

/// 누르면 정해 둔 일을 하는 메뉴 항목.
final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, state: Bool = false, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(chosen), keyEquivalent: "")
        target = self
        self.state = state ? .on : .off
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func chosen() { run() }
}

/// 메뉴 막대의 알람 부분. 설정 창을 열지 않고 알람을 켜고 끄거나 새로 만든다.
@MainActor
struct AlarmMenu {
    let controller: AppController
    let openSettings: () -> Void

    func items() -> [NSMenuItem] {
        let center = controller.alarms, config = controller.config.alarm
        var items: [NSMenuItem] = []
        if center.ringing != nil {
            items.append(ActionItem("울리는 알람 끄기") { center.stop() })
        }
        items.append(.sectionHeader(title: "알람"))
        for a in config.sorted {
            let detail = [a.temporary ? nil : a.repeatLabel, a.label.isEmpty ? nil : a.label].compactMap { $0 }
            let item = ActionItem(([a.timeText] + detail).joined(separator: " · "), state: a.enabled) { controller.config.alarm.setEnabled(!a.enabled, id: a.id) }
            items.append(item)
        }
        if let s = center.snoozed {
            items.append(ActionItem("\(s.until.formatted(date: .omitted, time: .shortened))에 다시 알림 취소") { center.cancelSnooze() })
        }
        let new = NSMenuItem(title: "새 알람", action: nil, keyEquivalent: "")
        new.submenu = newAlarm()
        items.append(new)
        items.append(ActionItem("맥 잠자기 방지", state: config.keepAwake) { controller.config.alarm.keepAwake.toggle() })
        return items
    }

    private func newAlarm() -> NSMenu {
        let menu = NSMenu()
        for minutes in [5, 10, 15, 30, 60, 120] {
            let time = AlarmConfig.time(minutesFromNow: minutes, now: .now).formatted(date: .omitted, time: .shortened)
            menu.addItem(ActionItem("\(minutes < 60 ? "\(minutes)분" : "\(minutes / 60)시간") 뒤 (\(time))") {
                controller.config.alarm.add(minutesFromNow: minutes, now: .now)
            })
        }
        menu.addItem(.separator())
        // 시를 가리키면 분이 펼쳐진다. 한 번의 동작으로 5분 단위까지 고를 수 있다.
        for (title, hours) in [("오전", 0..<12), ("오후", 12..<24)] {
            let half = NSMenuItem(title: title, action: nil, keyEquivalent: ""), hourMenu = NSMenu()
            for hour in hours {
                let item = NSMenuItem(title: "\(hour % 12 == 0 ? 12 : hour % 12)시", action: nil, keyEquivalent: ""), minuteMenu = NSMenu()
                for minute in stride(from: 0, to: 60, by: 5) {
                    minuteMenu.addItem(ActionItem(Alarm.text(hour: hour, minute: minute)) { controller.config.alarm.add(hour: hour, minute: minute) })
                }
                item.submenu = minuteMenu
                hourMenu.addItem(item)
            }
            half.submenu = hourMenu
            menu.addItem(half)
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem("알람 설정…", openSettings))
        return menu
    }
}
