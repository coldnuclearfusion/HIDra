import Foundation

/// 조합키를 "다른 입력 없이 짧게" 눌렀다 뗐는지 판정한다. 이벤트를 막지 않고 관찰만 한다.
public struct TapHoldMachine: Sendable {
    public var table: [Int64: Int64]
    public var timeout: TimeInterval
    private var pending: (key: Int64, at: TimeInterval)?

    public init(table: [Int64: Int64] = [:], timeout: TimeInterval = 0.2) {
        self.table = table
        self.timeout = timeout
    }

    public mutating func modifierDown(_ key: Int64, at time: TimeInterval) {
        pending = pending == nil && table[key] != nil ? (key, time) : nil
    }

    /// 톡 친 것으로 판정되면 보낼 키코드를 돌려준다.
    public mutating func modifierUp(_ key: Int64, at time: TimeInterval) -> Int64? {
        defer { pending = nil }
        guard let p = pending, p.key == key, time - p.at <= timeout else { return nil }
        return table[key]
    }

    public mutating func otherInput() { pending = nil }
}
