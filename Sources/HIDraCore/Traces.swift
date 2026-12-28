import Foundation

/// 설치된 앱 하나를 식별하는 정보.
public struct AppIdentity: Hashable, Sendable {
    public var name: String
    public var bundleID: String
    /// 앱 안에 든 도우미·확장의 식별자
    public var nestedIDs: Set<String>
    /// 서명에 적힌 앱 그룹 (같은 회사 앱끼리 공유할 수 있음)
    public var groups: Set<String>

    public init(name: String, bundleID: String, nestedIDs: Set<String> = [], groups: Set<String> = []) {
        self.name = name
        self.bundleID = bundleID
        self.nestedIDs = nestedIDs
        self.groups = groups
    }
}

public enum TraceMatch: Equatable, Sendable {
    /// 앱의 고유 식별자와 일치. 기본으로 선택한다.
    case certain
    /// 이름만 같거나 다른 앱도 쓸 수 있음. 보여 주되 선택하지 않는다.
    case uncertain(String)
}

/// 파일 이름만 보고 어떤 앱의 흔적인지 판정한다. 확신이 없으면 지우지 않는 쪽으로 기운다.
public struct TraceMatcher: Sendable {
    private let app: AppIdentity
    private let ids: [String]
    private let others: [AppIdentity]

    public init(app: AppIdentity, others: [AppIdentity]) {
        self.app = app
        self.others = others.filter { $0.bundleID.lowercased() != app.bundleID.lowercased() }
        let foreign = Set(self.others.flatMap { [$0.bundleID] + $0.nestedIDs }.map { $0.lowercased() })
        // 여러 앱이 함께 넣어 배포하는 도우미(업데이터 등)는 이 앱의 것이라고 할 수 없다.
        ids = ([app.bundleID] + app.nestedIDs).map { $0.lowercased() }
            .filter { Self.isSpecific($0) && !foreign.contains($0) }
    }

    private static func isSpecific(_ id: String) -> Bool { id.contains(".") && id.count >= 8 }

    public func match(_ fileName: String) -> TraceMatch? {
        let name = fileName.lowercased()
        guard !name.hasPrefix("com.apple.") || app.bundleID.lowercased().hasPrefix("com.apple.") else { return nil }

        if let group = app.groups.first(where: { $0.lowercased() == name }) {
            let shared = others.first { $0.groups.contains { $0.lowercased() == group.lowercased() } }
            return shared.map { .uncertain("\($0.name)에서도 사용") } ?? .certain
        }
        if let id = ids.filter({ Self.name(name, belongsTo: $0) }).max(by: { $0.count < $1.count }) {
            // com.vendor.app 을 지울 때 com.vendor.app.beta 라는 다른 앱의 것을 건드리지 않는다.
            let closer = others.contains { other in
                ([other.bundleID] + other.nestedIDs).contains { $0.count > id.count && Self.name(name, belongsTo: $0.lowercased()) }
            }
            return closer ? nil : .certain
        }
        // 이름만 같은 폴더 (예: Application Support/Notion)
        let stem = Self.stem(name), appName = app.name.lowercased()
        if appName.count >= 3, stem == appName || stem == appName.replacingOccurrences(of: " ", with: "") {
            if others.contains(where: { $0.name.lowercased() == appName }) { return nil }
            return .uncertain("이름이 같은 항목")
        }
        return nil
    }

    /// 식별자에 적힌 회사 이름. `com.google.Chrome`이면 google
    private static func vendor(_ app: AppIdentity) -> String? {
        let parts = app.bundleID.lowercased().split(separator: ".")
        guard parts.count >= 3, parts[1].count >= 3, parts[1] != "apple" else { return nil }
        // io.github.사용자.앱 처럼 회사가 아니라 코드를 올려 둔 곳의 이름인 경우
        if parts.count > 3, ["github", "gitlab"].contains(parts[1]) { return nil }
        return String(parts[1])
    }

    /// `Application Support/Google` 처럼 회사 이름으로 된 폴더인가. `Riot Games`와 riotgames처럼 띄어쓰기만 다른 것도 같게 본다.
    public func isVendorFolder(_ name: String) -> Bool {
        Self.vendor(app) == name.lowercased().replacingOccurrences(of: " ", with: "")
    }

    /// 같은 회사의 다른 앱이 설치되어 있지 않으면 회사 폴더를 통째로 보여 준다. 명령어 도구처럼 앱 목록에 없는 것이 쓸 수도 있어 확실하다고 보지 않는다.
    /// 다른 앱이 있으면 nil. 그때는 폴더 안을 `matchInVendorFolder`로 본다.
    public func matchVendorFolder() -> TraceMatch? {
        guard let vendor = Self.vendor(app), !others.contains(where: { Self.vendor($0) == vendor }) else { return nil }
        return .uncertain("제작사 이름으로 된 폴더")
    }

    /// 회사 폴더 안의 항목. 사용자 데이터일 수 있어 이름이 맞아도 확실하다고 보지 않는다.
    public func matchInVendorFolder(_ child: String) -> TraceMatch? {
        guard let vendor = Self.vendor(app) else { return nil }
        func names(_ a: AppIdentity) -> Set<String> {
            let full = a.name.lowercased()
            return full.hasPrefix(vendor + " ") ? [full, String(full.dropFirst(vendor.count + 1))] : [full]
        }
        let name = child.lowercased()
        guard name.count >= 3, names(app).contains(name), !others.contains(where: { names($0).contains(name) }) else { return nil }
        return .uncertain("제작사 폴더에서 찾은 항목")
    }

    /// 식별자 그대로거나, 식별자 뒤에 구분자가 이어지는 이름. 팀 ID나 group. 접두사도 허용한다.
    static func name(_ name: String, belongsTo id: String) -> Bool {
        var name = name
        if name.hasPrefix("group.") { name.removeFirst(6) }
        if let dot = name.firstIndex(of: "."), name.distance(from: name.startIndex, to: dot) == 10,
           !id.hasPrefix(name[...dot]) { name = String(name[name.index(after: dot)...]) }
        guard name.hasPrefix(id) else { return false }
        guard let next = name.dropFirst(id.count).first else { return true }
        // `com.vendor` 처럼 두 마디뿐인 식별자는 그 회사의 다른 앱(com.vendor.other)과도 앞부분이 같다. 정확히 같을 때만 인정한다.
        if id.split(separator: ".").count < 3 { return stem(name) == id }
        return next == "." || next == "_" || next == "-" || next == " "
    }

    private static func stem(_ name: String) -> String {
        for ext in [".plist", ".log", ".savedstate", ".binarycookies"] where name.hasSuffix(ext) { return String(name.dropLast(ext.count)) }
        return name
    }
}
