import Foundation

/// 스크롤 이벤트 하나가 가진 세 가지 단위의 이동량. 앱마다 읽는 필드가 달라 셋을 항상 함께 바꾼다.
public struct ScrollDelta: Equatable, Sendable {
    public var line: Int64
    public var point: Double
    public var fixed: Double
    public init(line: Int64, point: Double, fixed: Double) { self.line = line; self.point = point; self.fixed = fixed }

    public func transformed(reverse: Bool, speed: Double) -> ScrollDelta {
        let k = (reverse ? -1 : 1) * speed
        var scaled = (Double(line) * k).rounded()
        // 느리게 해도 한 칸 굴린 휠이 0줄이 되어 사라지면 안 된다.
        if scaled == 0, line != 0, k != 0 { scaled = Double(line.signum()) * (k < 0 ? -1 : 1) }
        return ScrollDelta(line: Int64(scaled), point: point * k, fixed: fixed * k)
    }
}
