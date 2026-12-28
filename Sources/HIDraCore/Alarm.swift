import Foundation

public struct Alarm: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID().uuidString
    public var enabled = true
    public var hour = 7
    public var minute = 0
    /// 반복할 요일. 일요일 = 1 … 토요일 = 7. 비어 있으면 한 번만 울리고 꺼진다.
    public var weekdays: [Int] = []
    public var label = ""
    public var sound = Alarm.defaultSound
    public var snooze = true
    /// 다시 알림을 누르면 몇 분 뒤에 울릴지
    public var snoozeMinutes = 9
    /// "10분 뒤"처럼 한 번 쓰고 버리는 알람. 울리거나 끄면 목록에서 사라진다.
    public var temporary = false

    /// 기본 알람 앱의 소리는 `system:파일 이름`, 직접 추가한 소리는 `file:파일 이름`.
    public static let defaultSound = "system:Radar"

    public init(hour: Int, minute: Int, temporary: Bool = false) {
        (self.hour, self.minute, self.temporary) = (hour, minute, temporary)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        hour = min(max(try c.decode(Int.self, forKey: .hour), 0), 23)
        minute = min(max(try c.decodeIfPresent(Int.self, forKey: .minute) ?? 0, 0), 59)
        weekdays = Set(try c.decodeIfPresent([Int].self, forKey: .weekdays) ?? []).filter { 1...7 ~= $0 }.sorted()
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        sound = try c.decodeIfPresent(String.self, forKey: .sound) ?? Self.defaultSound
        snooze = try c.decodeIfPresent(Bool.self, forKey: .snooze) ?? true
        snoozeMinutes = min(max(try c.decodeIfPresent(Int.self, forKey: .snoozeMinutes) ?? 9, 1), 60)
        temporary = try c.decodeIfPresent(Bool.self, forKey: .temporary) ?? false
    }

    /// `date`보다 뒤에 처음으로 울릴 시각. 켜져 있는지는 보지 않는다.
    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        let days: [Int?] = weekdays.isEmpty ? [nil] : weekdays
        return days.compactMap { day in
            // 서머타임으로 없어진 시각이면 바로 다음에 있는 시각에 울린다.
            calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, second: 0, weekday: day),
                              matchingPolicy: .nextTime, repeatedTimePolicy: .first)
        }.min()
    }

    public mutating func toggle(weekday: Int) {
        weekdays = Set(weekdays).symmetricDifference([weekday]).sorted()
    }

    public var repeatLabel: String {
        switch weekdays {
        case []: return "한 번"
        case [1, 2, 3, 4, 5, 6, 7]: return "매일"
        case [2, 3, 4, 5, 6]: return "평일"
        case [1, 7]: return "주말"
        default:
            // 한국에서 쓰는 순서대로 월요일부터 읽는다.
            let names = ["월", "화", "수", "목", "금", "토", "일"]
            return weekdays.map { ($0 + 5) % 7 }.sorted().map { names[$0] }.joined(separator: ", ")
        }
    }
}

extension Sequence where Element == Alarm {
    /// 함께 울린 알람을 다시 알릴 간격. 서로 다르면 짧은 쪽을 따른다. 다시 알림을 쓰는 알람이 없으면 nil.
    public var snoozeMinutes: Int? { filter(\.snooze).map(\.snoozeMinutes).min() }
}

public struct AlarmConfig: Codable, Equatable, Sendable {
    public var alarms: [Alarm] = []
    public var volume = 1.0
    /// 켜 두는 동안 맥이 저절로 잠들지 않는다. 알람을 켰는지와는 관계없다.
    public var keepAwake = false

    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        alarms = try c.decodeIfPresent([Alarm].self, forKey: .alarms) ?? []
        volume = min(max(try c.decodeIfPresent(Double.self, forKey: .volume) ?? 1, 0.05), 1)
        keepAwake = try c.decodeIfPresent(Bool.self, forKey: .keepAwake) ?? false
    }

    /// 시간순. 화면과 메뉴에서 같은 순서로 보여 준다.
    public var sorted: [Alarm] { alarms.sorted { ($0.hour, $0.minute, $0.id) < ($1.hour, $1.minute, $1.id) } }

    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        alarms.filter(\.enabled).compactMap { $0.next(after: date, calendar: calendar) }.min()
    }

    /// `last`부터 `now`까지 울렸어야 할 알람과 그 시각. 잠자기에서 깨어난 뒤에는 여러 개일 수 있다.
    /// 며칠 만에 깨어나도 알람마다 가장 최근 시각을 돌려주도록 하루 전까지만 본다.
    public func due(after last: Date, through now: Date, calendar: Calendar = .current) -> [(alarm: Alarm, at: Date)] {
        guard last < now else { return [] }
        let last = max(last, now.addingTimeInterval(-86400))
        return alarms.filter(\.enabled).compactMap { a in
            a.next(after: last, calendar: calendar).flatMap { $0 <= now ? (a, $0) : nil }
        }.sorted { $0.1 < $1.1 }
    }

    public mutating func setEnabled(_ on: Bool, id: String) {
        guard let i = alarms.firstIndex(where: { $0.id == id }) else { return }
        if !on, alarms[i].temporary { alarms.remove(at: i) } else { alarms[i].enabled = on }
    }

    /// 울린 뒤 정리한다. 반복하지 않는 알람은 끄고, 일회용은 없앤다.
    public mutating func finish(_ ids: Set<String>) {
        for id in ids where alarms.contains(where: { $0.id == id && $0.weekdays.isEmpty }) { setEnabled(false, id: id) }
    }

    /// 이 시각에 한 번 울리게 한다. 같은 시각의 알람이 꺼져 있으면 새로 만들지 않고 그것을 켠다.
    public mutating func add(hour: Int, minute: Int) {
        if let i = alarms.firstIndex(where: { $0.hour == hour && $0.minute == minute && $0.weekdays.isEmpty && !$0.temporary }) {
            alarms[i].enabled = true
        } else {
            alarms.append(Alarm(hour: hour, minute: minute))
        }
    }

    /// 알람은 분 단위라서 올림한다. 말한 시간보다 일찍 울리는 일은 없다.
    public static func time(minutesFromNow minutes: Int, now: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: ((now.timeIntervalSinceReferenceDate + Double(minutes * 60)) / 60).rounded(.up) * 60)
    }

    public mutating func add(minutesFromNow minutes: Int, now: Date, calendar: Calendar = .current) {
        let t = calendar.dateComponents([.hour, .minute], from: Self.time(minutesFromNow: minutes, now: now))
        alarms.append(Alarm(hour: t.hour ?? 0, minute: t.minute ?? 0, temporary: true))
    }
}
