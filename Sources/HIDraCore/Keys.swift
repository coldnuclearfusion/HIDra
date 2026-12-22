import Foundation

/// 키 하나. HID usage(드라이버 레벨 매핑용)와 가상 키코드(이벤트 탭용)를 함께 가진다.
public struct Key: Hashable, Sendable {
    public let name: String
    public let label: String
    /// (usage page << 32) | usage — `UserKeyMapping`이 쓰는 형식
    public let usage: UInt64
    public let keyCode: Int64?
    public let isModifier: Bool

    init(_ name: String, _ label: String, _ usage: UInt64, _ keyCode: Int64?, modifier: Bool = false) {
        self.name = name
        self.label = label
        self.usage = usage > 0xFFFF ? usage : 0x7_0000_0000 | usage
        self.keyCode = keyCode
        self.isModifier = modifier
    }
}

public enum Keys {
    public static let modifiers: [Key] = [
        Key("caps_lock", "Caps Lock", 0x39, 57),
        Key("left_control", "왼쪽 ⌃", 0xE0, 59, modifier: true),
        Key("left_shift", "왼쪽 ⇧", 0xE1, 56, modifier: true),
        Key("left_option", "왼쪽 ⌥", 0xE2, 58, modifier: true),
        Key("left_command", "왼쪽 ⌘", 0xE3, 55, modifier: true),
        Key("right_control", "오른쪽 ⌃", 0xE4, 62, modifier: true),
        Key("right_shift", "오른쪽 ⇧", 0xE5, 60, modifier: true),
        Key("right_option", "오른쪽 ⌥", 0xE6, 61, modifier: true),
        Key("right_command", "오른쪽 ⌘", 0xE7, 54, modifier: true),
        Key("fn", "fn / 🌐", 0xFF_0000_0003, 63, modifier: true),
    ]

    static let editing: [Key] = [
        Key("escape", "Esc", 0x29, 53),
        Key("return", "Return", 0x28, 36),
        Key("tab", "Tab", 0x2B, 48),
        Key("space", "Space", 0x2C, 49),
        Key("delete", "Delete ⌫", 0x2A, 51),
        Key("forward_delete", "Forward Delete ⌦", 0x4C, 117),
        Key("left_arrow", "←", 0x50, 123),
        Key("right_arrow", "→", 0x4F, 124),
        Key("down_arrow", "↓", 0x51, 125),
        Key("up_arrow", "↑", 0x52, 126),
        Key("home", "Home", 0x4A, 115),
        Key("end", "End", 0x4D, 119),
        Key("page_up", "Page Up", 0x4B, 116),
        Key("page_down", "Page Down", 0x4E, 121),
        Key("grave", "`", 0x35, 50),
        Key("minus", "-", 0x2D, 27),
        Key("equal", "=", 0x2E, 24),
        Key("left_bracket", "[", 0x2F, 33),
        Key("right_bracket", "]", 0x30, 30),
        Key("backslash", "\\", 0x31, 42),
        Key("semicolon", ";", 0x33, 41),
        Key("quote", "'", 0x34, 39),
        Key("comma", ",", 0x36, 43),
        Key("period", ".", 0x37, 47),
        Key("slash", "/", 0x38, 44),
        Key("non_us_backslash", "§", 0x64, 10),
    ]

    static let function: [Key] = {
        let codes: [Int64] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,
                              105, 107, 113, 106, 64, 79, 80, 90]
        return codes.enumerated().map { i, code in
            let usage = i < 12 ? 0x3A + UInt64(i) : 0x68 + UInt64(i - 12)
            return Key("f\(i + 1)", "F\(i + 1)", usage, code)
        }
    }()

    static let alphanumeric: [Key] = {
        let letters: [Int64] = [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6]
        let digits: [Int64] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
        return letters.enumerated().map { i, code in
            let c = String(UnicodeScalar(UInt8(97 + i)))
            return Key(c, c.uppercased(), 0x04 + UInt64(i), code)
        } + digits.enumerated().map { i, code in
            let c = String((i + 1) % 10)
            return Key(c, c, 0x1E + UInt64(i), code)
        }
    }()

    public static let all: [Key] = modifiers + function + editing + alphanumeric

    private static let byName = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
    private static let byUsage = Dictionary(uniqueKeysWithValues: all.map { ($0.usage, $0) })

    /// 이름, 또는 표에 없는 키를 위한 `0x7000000e7` 꼴의 usage 값으로 찾는다.
    public static func named(_ name: String) -> Key? {
        if let key = byName[name] { return key }
        guard name.hasPrefix("0x"), let usage = UInt64(name.dropFirst(2), radix: 16), usage > 0xFFFF else { return nil }
        return byUsage[usage] ?? Key(name, name, usage, nil)
    }

    public static func withUsage(_ usage: UInt64) -> Key {
        byUsage[usage] ?? Key("0x" + String(usage, radix: 16), "0x" + String(usage, radix: 16), usage, nil)
    }

    /// flagsChanged 이벤트가 눌림인지 뗌인지 구분하는 좌/우별 비트 (IOLLEvent.h의 NX_DEVICE*MASK)
    public static func deviceFlag(forModifier keyCode: Int64) -> UInt64? {
        switch keyCode {
        case 59: 0x1
        case 56: 0x2
        case 60: 0x4
        case 55: 0x8
        case 54: 0x10
        case 58: 0x20
        case 61: 0x40
        case 62: 0x2000
        case 63: 0x80_0000
        default: nil
        }
    }
}
