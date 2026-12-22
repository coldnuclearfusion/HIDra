import Foundation

/// 숫자와 점으로 된 버전. "v0.4.1"과 "0.4.1"은 같고, 0.10은 0.9보다 높다.
public struct Version: Comparable, CustomStringConvertible, Sendable {
    public let description: String
    private let parts: [Int]

    public init?(_ text: String) {
        let text = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let fields = text.split(separator: ".", omittingEmptySubsequences: false)
        var parts = fields.compactMap { $0.allSatisfy { ("0"..."9").contains($0) } ? Int($0) : nil }
        guard !fields.isEmpty, parts.count == fields.count else { return nil }
        while parts.last == 0 { parts.removeLast() }
        self.parts = parts
        description = text
    }

    public static func == (a: Version, b: Version) -> Bool { a.parts == b.parts }
    public static func < (a: Version, b: Version) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
}

/// 깃허브 릴리스 하나에서 업데이트에 필요한 것만.
public struct Release: Equatable, Sendable {
    public let version: Version
    public let download: URL

    public init(version: Version, download: URL) { (self.version, self.download) = (version, download) }

    /// 깃허브 API 응답을 읽는다. 버전이 이상하거나 앱 파일이 없으면 nil.
    public init?(github data: Data) {
        struct Response: Decodable {
            struct Asset: Decodable { let name: String, browser_download_url: URL }
            let tag_name: String, assets: [Asset]
        }
        guard let r = try? JSONDecoder().decode(Response.self, from: data), let version = Version(r.tag_name),
              let asset = r.assets.first(where: { $0.name == "HIDra.zip" }) else { return nil }
        self.init(version: version, download: asset.browser_download_url)
    }
}
