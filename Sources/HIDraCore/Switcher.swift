import Foundation

public enum SwitcherCommand: Equatable, Sendable {
    case open(reverse: Bool, sameApp: Bool)
    case move(Int)
    /// 아이콘이 여러 줄일 때 위아래 이동
    case moveRow(Int)
    case commit, cancel
    case closeWindow, quitApp, minimizeWindow, hideApp
}

/// 창 전환기의 키 입력 상태 기계. 이벤트 탭 스레드에서 "이 키를 삼킬지"를 즉시 결정한다.
public struct SwitcherKeyMachine: Sendable {
    public struct Result: Equatable, Sendable {
        public var swallow: Bool
        public var command: SwitcherCommand?
        public static let pass = Result(swallow: false, command: nil)
        public init(swallow: Bool, command: SwitcherCommand?) { self.swallow = swallow; self.command = command }
    }

    enum Code { static let tab: Int64 = 48, grave: Int64 = 50, escape: Int64 = 53, enter: Int64 = 36
        static let left: Int64 = 123, right: Int64 = 124, down: Int64 = 125, up: Int64 = 126
        static let w: Int64 = 13, q: Int64 = 12, m: Int64 = 46, h: Int64 = 4 }

    static let shift: UInt64 = 0x2_0000
    static let relevant: UInt64 = 0x1E_0000 // shift | control | option | command

    public var modifier: SwitcherModifier
    public var sameAppShortcut: Bool
    public private(set) var isActive = false
    /// keyDown을 삼킨 키는 keyUp도 삼켜야 앱이 짝 없는 keyUp을 받지 않는다.
    private var swallowed = Set<Int64>()

    public init(modifier: SwitcherModifier = .option, sameAppShortcut: Bool = true) {
        self.modifier = modifier
        self.sameAppShortcut = sameAppShortcut
    }

    public mutating func keyDown(_ code: Int64, flags: UInt64, isRepeat: Bool = false) -> Result {
        let reverse = flags & Self.shift != 0
        if !isActive {
            let isTrigger = code == Code.tab || (sameAppShortcut && code == Code.grave)
            guard isTrigger, flags & Self.relevant & ~Self.shift == modifier.flag else {
                swallowed.remove(code)
                return .pass
            }
            isActive = true
            swallowed.insert(code)
            return Result(swallow: true, command: .open(reverse: reverse, sameApp: code == Code.grave))
        }

        swallowed.insert(code)
        let command: SwitcherCommand?
        switch code {
        case Code.tab, Code.grave: command = .move(reverse ? -1 : 1)
        case Code.right: command = .move(1)
        case Code.left: command = .move(-1)
        case Code.down: command = .moveRow(1)
        case Code.up: command = .moveRow(-1)
        case Code.escape: isActive = false; command = .cancel
        case Code.enter: isActive = false; command = .commit
        case Code.w: command = isRepeat ? nil : .closeWindow
        case Code.q: command = isRepeat ? nil : .quitApp
        case Code.m: command = isRepeat ? nil : .minimizeWindow
        case Code.h: command = isRepeat ? nil : .hideApp
        default: command = nil
        }
        return Result(swallow: true, command: command)
    }

    public mutating func keyUp(_ code: Int64) -> Result {
        Result(swallow: swallowed.remove(code) != nil, command: nil)
    }

    /// 조합키 이벤트 자체는 절대 삼키지 않는다. 삼키면 앱이 "⌥가 계속 눌린" 상태로 남는다.
    public mutating func flagsChanged(_ flags: UInt64) -> Result {
        guard isActive, flags & modifier.flag == 0 else { return .pass }
        isActive = false
        return Result(swallow: false, command: .commit)
    }

    public mutating func deactivate() { isActive = false }
}

/// 최근 사용 순서. 본 적 없는 창은 화면에 쌓인 순서(z-order)를 따라 뒤에 붙는다.
public struct RecentOrder: Sendable {
    public private(set) var ids: [UInt32] = []
    public init() {}

    public mutating func bump(_ id: UInt32) {
        ids.removeAll { $0 == id }
        ids.insert(id, at: 0)
    }

    public mutating func prune(keeping alive: Set<UInt32>) { ids.removeAll { !alive.contains($0) } }

    public func sorted(_ zOrdered: [UInt32]) -> [UInt32] {
        let present = Set(zOrdered), known = Set(ids)
        return ids.filter(present.contains) + zOrdered.filter { !known.contains($0) }
    }
}

/// 목록이 갱신돼도 선택이 엉뚱한 창으로 튀지 않게 한다.
public enum Selection {
    public static func initial(count: Int, firstIsCurrent: Bool, reverse: Bool) -> Int {
        guard count > 1 else { return 0 }
        if reverse { return count - 1 }
        return firstIsCurrent ? 1 : 0
    }
    public static func moved(_ index: Int, by step: Int, count: Int) -> Int {
        count == 0 ? 0 : ((index + step) % count + count) % count
    }
    /// 한 줄이면 좌우와 같고, 여러 줄이면 같은 열의 위아래로 간다. 아래 줄이 짧으면 마지막 창으로 간다.
    public static func movedRow(_ index: Int, by step: Int, count: Int, columns: Int) -> Int {
        guard columns > 0, count > columns else { return moved(index, by: step, count: count) }
        let row = index / columns, lastRow = (count - 1) / columns
        guard (0...lastRow).contains(row + step) else { return index }
        return min(index + step * columns, count - 1)
    }
    public static func preserved(old: [UInt32], index: Int, new: [UInt32]) -> Int {
        guard !new.isEmpty else { return 0 }
        if old.indices.contains(index), let same = new.firstIndex(of: old[index]) { return same }
        return min(index, new.count - 1)
    }
}
