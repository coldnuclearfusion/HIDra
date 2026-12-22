import Foundation

/// 입력 소스가 바뀌는 동안 들어온 키를 붙잡았다가 원래 순서대로 다시 내보낸다.
///
/// 다시 내보낸 키가 전부 돌아와 지나갈 때까지는 새 키도 계속 붙잡는다.
/// 그러지 않으면 그 사이 도착한 새 키가 먼저 지나가 글자 순서가 뒤집힌다.
public struct KeyHold<Event> {
    public enum Verdict: Equatable { case pass, swallow, startSwitch }
    public enum Next { case nothing, startSwitch, replay([Event]) }
    private enum Phase { case idle, switching, replaying(Int) }
    private enum Item { case event(Event), switchKey }

    private var phase = Phase.idle
    private var queue: [Item] = []

    public init() {}

    public var isIdle: Bool { if case .idle = phase { true } else { false } }

    public mutating func switchKeyDown() -> Verdict {
        guard isIdle else { queue.append(.switchKey); return .swallow }
        phase = .switching
        return .startSwitch
    }

    public mutating func key(_ event: Event) -> Verdict {
        guard !isIdle else { return .pass }
        queue.append(.event(event))
        return .swallow
    }

    /// 다시 내보낸 키가 돌아왔다. 마지막 하나였다면 다음에 할 일을 돌려준다.
    public mutating func replayedKeyArrived() -> Next {
        guard case .replaying(let left) = phase else { return .nothing }
        if left > 1 { phase = .replaying(left - 1); return .nothing }
        return drain()
    }

    public mutating func switchFinished() -> Next {
        guard case .switching = phase else { return .nothing }
        return drain()
    }

    /// 뭔가 잘못됐을 때 붙잡은 키를 잃지 않고 전부 돌려준다.
    public mutating func abort() -> [Event] {
        defer { queue.removeAll(); phase = .idle }
        return queue.compactMap { if case .event(let e) = $0 { e } else { nil } }
    }

    private mutating func drain() -> Next {
        var events: [Event] = []
        while case .event(let e)? = queue.first { events.append(e); queue.removeFirst() }
        if !events.isEmpty { phase = .replaying(events.count); return .replay(events) }
        if queue.isEmpty { phase = .idle; return .nothing }
        queue.removeFirst()
        phase = .switching
        return .startSwitch
    }
}
