import Foundation

// 모든 필드는 생략 가능하다. 손으로 고친 설정 파일이나 구버전 파일이 조용히 초기화되지 않게 하기 위함.

public struct Config: Codable, Equatable, Sendable {
    public var keyboard = KeyboardConfig()
    public var mouse = MouseConfig()
    public var switcher = SwitcherConfig()
    public var alarm = AlarmConfig()

    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyboard = try c.decodeIfPresent(KeyboardConfig.self, forKey: .keyboard) ?? .init()
        mouse = try c.decodeIfPresent(MouseConfig.self, forKey: .mouse) ?? .init()
        switcher = try c.decodeIfPresent(SwitcherConfig.self, forKey: .switcher) ?? .init()
        alarm = try c.decodeIfPresent(AlarmConfig.self, forKey: .alarm) ?? .init()
    }

    public static func decode(_ data: Data) throws -> Config {
        try JSONDecoder().decode(Config.self, from: data)
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(self)
    }
}

public struct KeyMapping: Codable, Hashable, Sendable {
    public var from: String
    public var to: String
    public init(from: String, to: String) { self.from = from; self.to = to }
}

/// 누르고 있으면 `hold`(조합키), 톡 치면 `tap`.
public struct TapHoldRule: Codable, Hashable, Sendable {
    public var from: String
    public var hold: String
    public var tap: String
    public init(from: String, hold: String, tap: String) { self.from = from; self.hold = hold; self.tap = tap }
}

public struct KeyboardConfig: Codable, Equatable, Sendable {
    public var enabled = true
    public var mappings: [KeyMapping] = []
    public var tapHold: [TapHoldRule] = []
    public var tapTimeoutMs = 200
    /// 입력 소스 단축키를 뗄 때가 아니라 누르는 순간 전환한다.
    public var instantInputSwitch = true

    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        mappings = try c.decodeIfPresent([KeyMapping].self, forKey: .mappings) ?? []
        tapHold = try c.decodeIfPresent([TapHoldRule].self, forKey: .tapHold) ?? []
        tapTimeoutMs = try c.decodeIfPresent(Int.self, forKey: .tapTimeoutMs) ?? 200
        instantInputSwitch = try c.decodeIfPresent(Bool.self, forKey: .instantInputSwitch) ?? true
    }

    /// 실제로 HID 레벨에 적용할 매핑. 모르는 키, 자기 자신으로의 매핑, 중복된 출발 키는 버린다.
    public var hidMappings: [HIDMapping] {
        var seen = Set<UInt64>()
        let pairs = tapHold.map { ($0.from, $0.hold) } + mappings.map { ($0.from, $0.to) }
        return pairs.compactMap { from, to in
            guard let f = Keys.named(from), let t = Keys.named(to), f.usage != t.usage,
                  seen.insert(f.usage).inserted else { return nil }
            return HIDMapping(source: f.usage, destination: t.usage)
        }
    }

    /// 조합키 키코드 → 톡 쳤을 때 보낼 키코드
    public var tapTable: [Int64: Int64] {
        var table: [Int64: Int64] = [:]
        for rule in tapHold {
            guard let hold = Keys.named(rule.hold), hold.isModifier, let holdCode = hold.keyCode,
                  let tap = Keys.named(rule.tap)?.keyCode else { continue }
            table[holdCode] = tap
        }
        return table
    }
}

public struct HIDMapping: Hashable, Sendable {
    public var source: UInt64
    public var destination: UInt64
    public init(source: UInt64, destination: UInt64) { self.source = source; self.destination = destination }
}

public enum ButtonAction: String, Codable, CaseIterable, Sendable {
    case standard, back, forward, missionControl
}

public struct DeviceRule: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var vendorID: Int
    public var productID: Int
    public var reverseVertical = false
    public var reverseHorizontal = false
    public var scrollSpeed = 1.0
    public var disableAcceleration = false
    /// 버튼 번호(가운데 = 2, 옆 버튼 = 3, 4 …) → 동작
    public var buttons: [String: ButtonAction] = [:]

    public var id: String { "\(vendorID):\(productID):\(vendorID == 0 && productID == 0 ? name : "")" }

    public init(name: String, vendorID: Int, productID: Int) {
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        vendorID = try c.decode(Int.self, forKey: .vendorID)
        productID = try c.decode(Int.self, forKey: .productID)
        reverseVertical = try c.decodeIfPresent(Bool.self, forKey: .reverseVertical) ?? false
        reverseHorizontal = try c.decodeIfPresent(Bool.self, forKey: .reverseHorizontal) ?? false
        scrollSpeed = try c.decodeIfPresent(Double.self, forKey: .scrollSpeed) ?? 1
        disableAcceleration = try c.decodeIfPresent(Bool.self, forKey: .disableAcceleration) ?? false
        buttons = try c.decodeIfPresent([String: ButtonAction].self, forKey: .buttons) ?? [:]
    }

    /// 내장 장치는 vendor/product가 모두 0이라 이름까지 봐야 구분된다.
    public func matches(name: String, vendorID: Int, productID: Int) -> Bool {
        guard self.vendorID == vendorID, self.productID == productID else { return false }
        return (vendorID != 0 || productID != 0) || self.name == name
    }

    public var changesScroll: Bool { reverseVertical || reverseHorizontal || scrollSpeed != 1 }
    public func action(forButton number: Int64) -> ButtonAction { buttons[String(number)] ?? .standard }
    public var changesButtons: Bool { buttons.values.contains { $0 != .standard } }
}

public struct MouseConfig: Codable, Equatable, Sendable {
    public var enabled = true
    public var devices: [DeviceRule] = []

    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        devices = try c.decodeIfPresent([DeviceRule].self, forKey: .devices) ?? []
    }

    public func rule(name: String, vendorID: Int, productID: Int) -> DeviceRule? {
        devices.first { $0.matches(name: name, vendorID: vendorID, productID: productID) }
    }
}

public enum SwitcherModifier: String, Codable, CaseIterable, Sendable {
    case option, command, control

    public var flag: UInt64 {
        switch self {
        case .option: 0x8_0000
        case .command: 0x10_0000
        case .control: 0x4_0000
        }
    }
    public var symbol: String {
        switch self {
        case .option: "⌥"
        case .command: "⌘"
        case .control: "⌃"
        }
    }
}

public struct SwitcherConfig: Codable, Equatable, Sendable {
    public var enabled = true
    public var modifier = SwitcherModifier.option
    /// 켜면 modifier + ` 로 현재 앱의 창끼리만 전환
    public var sameAppShortcut = true
    public var showMinimized = true
    public var showHidden = true
    public var otherSpaces = true
    public var displayDelayMs = 80

    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        modifier = try c.decodeIfPresent(SwitcherModifier.self, forKey: .modifier) ?? .option
        sameAppShortcut = try c.decodeIfPresent(Bool.self, forKey: .sameAppShortcut) ?? true
        showMinimized = try c.decodeIfPresent(Bool.self, forKey: .showMinimized) ?? true
        showHidden = try c.decodeIfPresent(Bool.self, forKey: .showHidden) ?? true
        otherSpaces = try c.decodeIfPresent(Bool.self, forKey: .otherSpaces) ?? true
        displayDelayMs = try c.decodeIfPresent(Int.self, forKey: .displayDelayMs) ?? 80
    }
}
