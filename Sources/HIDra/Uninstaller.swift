import AppKit
import HIDraCore

struct InstalledApp: Identifiable, Hashable {
    let url: URL
    let identity: AppIdentity
    var id: URL { url }
    var name: String { identity.name }
}

struct Trace: Identifiable, Hashable {
    let url: URL
    /// 다른 앱의 보호된 데이터는 크기를 재려고 열어 보기만 해도 macOS가 경고를 띄우므로 재지 않는다(nil).
    let size: Int64?
    /// nil이면 확실히 이 앱의 것
    let caution: String?
    /// 관리자 소유라 HIDra가 직접 옮길 수 없음
    let needsAdmin: Bool
    var id: URL { url }
}

/// 앱과 흔적을 찾아 휴지통으로 옮긴다. 영구 삭제는 하지 않는다.
enum Uninstaller {
    private static let home = FileManager.default.homeDirectoryForCurrentUser

    // MARK: 앱 목록

    static func installedApps() -> [InstalledApp] {
        let fm = FileManager.default
        var found: [URL] = []
        for root in [URL(filePath: "/Applications"), home.appending(path: "Applications")] {
            for item in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
                if item.pathExtension == "app" { found.append(item) } else if item.hasDirectoryPath {
                    // 회사 폴더 안에 든 앱까지 한 단계만 더 본다.
                    found += ((try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "app" }
                }
            }
        }
        return found.compactMap(identify)
            .filter { $0.identity.bundleID != Bundle.main.bundleIdentifier && !isProtected($0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// macOS에 포함된 앱은 지울 수 없다.
    private static func isProtected(_ app: InstalledApp) -> Bool {
        let path = app.url.resolvingSymlinksInPath().path
        return path.hasPrefix("/System/") || app.identity.bundleID == "com.apple.Safari"
    }

    private static func identify(_ url: URL) -> InstalledApp? {
        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return nil }
        var nested = Set<String>()
        for folder in ["Contents/PlugIns", "Contents/XPCServices", "Contents/Library/LoginItems", "Contents/Helpers",
                       "Contents/Library/SystemExtensions", "Contents/Extensions"] {
            let items = (try? FileManager.default.contentsOfDirectory(at: url.appending(path: folder), includingPropertiesForKeys: nil)) ?? []
            nested.formUnion(items.compactMap { Bundle(url: $0)?.bundleIdentifier })
        }
        nested.remove(id)
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        return InstalledApp(url: url, identity: AppIdentity(name: name, bundleID: id, nestedIDs: nested, groups: groups(url)))
    }

    private static func groups(_ url: URL) -> Set<String> {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let entitlements = (info as? [CFString: Any])?[kSecCodeInfoEntitlementsDict] as? [String: Any] else { return [] }
        return Set(entitlements["com.apple.security.application-groups"] as? [String] ?? [])
    }

    // MARK: 흔적

    private static let userFolders = [
        "Library/Application Support", "Library/Application Support/CrashReporter", "Library/Caches", "Library/Preferences",
        "Library/Preferences/ByHost", "Library/HTTPStorages", "Library/WebKit", "Library/Cookies", "Library/Containers",
        "Library/Group Containers", "Library/Application Scripts", "Library/LaunchAgents", "Library/Logs",
        "Library/Logs/DiagnosticReports", "Library/Saved Application State", "Library/Internet Plug-Ins", "Library/Services",
        ".config", ".local/share", ".cache",
    ]
    private static let systemFolders = [
        "/Library/Application Support", "/Library/Caches", "/Library/Preferences", "/Library/LaunchAgents", "/Library/LaunchDaemons",
        "/Library/PrivilegedHelperTools", "/Library/Logs", "/Library/Logs/DiagnosticReports", "/Library/Internet Plug-Ins",
    ]

    /// 파일 이름만 본다. 내용은 열지 않는다. 크기 계산 때문에 백그라운드에서 부른다.
    static func traces(of app: InstalledApp, among apps: [InstalledApp]) -> [Trace] {
        let matcher = TraceMatcher(app: app.identity, others: apps.map(\.identity))
        let folders = userFolders.map { home.appending(path: $0) } + systemFolders.map { URL(filePath: $0) }
        var result = [trace(app.url, caution: nil)]
        for folder in folders {
            for item in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                switch matcher.match(item.lastPathComponent) {
                case .certain: result.append(trace(item, caution: nil))
                case .uncertain(let why): result.append(trace(item, caution: why))
                case nil:
                    guard matcher.isVendorFolder(item.lastPathComponent) else { break }
                    for child in (try? FileManager.default.contentsOfDirectory(at: item, includingPropertiesForKeys: nil)) ?? [] {
                        if case .uncertain(let why) = matcher.matchInVendorFolder(child.lastPathComponent) { result.append(trace(child, caution: why)) }
                    }
                }
            }
        }
        return result
    }

    private static func trace(_ url: URL, caution: String?) -> Trace {
        // 옮길 수 있는지는 파일이 아니라 상위 폴더의 쓰기 권한이 정한다.
        let parent = url.deletingLastPathComponent().path
        let protected = ["Containers", "Group Containers"].contains(url.deletingLastPathComponent().lastPathComponent)
        return Trace(url: url, size: protected ? nil : size(url), caution: caution, needsAdmin: access(parent, W_OK) != 0)
    }

    private static func size(_ url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey]
        func one(_ u: URL) -> Int64 { Int64((try? u.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0) }
        guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return one(url) }
        return files.reduce(one(url)) { $0 + (($1 as? URL).map(one) ?? 0) }
    }

    // MARK: 삭제

    struct Outcome {
        var moved: [(original: URL, trash: URL)] = []
        var failed: [(url: URL, reason: String)] = []
        /// 앱이 종료를 거부해 아무것도 하지 않음
        var stillRunning = false
    }

    @MainActor
    static func remove(_ app: InstalledApp, _ traces: [Trace]) async -> Outcome {
        var outcome = Outcome()
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.bundleURL?.path.hasPrefix(app.url.path) == true || $0.bundleIdentifier == app.identity.bundleID
        }
        running.forEach { $0.terminate() }
        for _ in 0..<50 where running.contains(where: { !$0.isTerminated }) { try? await Task.sleep(for: .milliseconds(100)) }
        // 저장하지 않은 문서가 있을 수 있으므로 강제 종료하지 않는다.
        guard running.allSatisfy(\.isTerminated) else { outcome.stillRunning = true; return outcome }

        let removesApp = traces.contains { $0.url == app.url }
        for t in traces where t.url.path.hasPrefix(home.appending(path: "Library/LaunchAgents").path) {
            // 파일만 옮기면 이미 등록된 자동 실행은 로그아웃할 때까지 남는다.
            run("/bin/launchctl", ["bootout", "gui/\(getuid())", t.url.path])
        }
        if removesApp { run("/usr/bin/tccutil", ["reset", "All", app.identity.bundleID]) }

        // 앱 본체를 먼저 옮긴다. 실패하면 설정만 사라진 앱이 남지 않도록 나머지도 그만둔다.
        for t in traces.filter({ $0.url == app.url }) + traces.filter({ $0.url != app.url }) {
            do {
                var trash: NSURL?
                try FileManager.default.trashItem(at: t.url, resultingItemURL: &trash)
                outcome.moved.append((t.url, (trash as URL?) ?? t.url))
            } catch {
                outcome.failed.append((t.url, error.localizedDescription))
                if t.url == app.url { break }
            }
        }
        Log.info("앱 삭제: 휴지통으로 \(outcome.moved.count)개, 실패 \(outcome.failed.count)개")
        return outcome
    }

    static func restore(_ outcome: Outcome) -> Int {
        outcome.moved.reversed().filter { item in
            (try? FileManager.default.moveItem(at: item.trash, to: item.original)) == nil
        }.count
    }

    private static func run(_ path: String, _ arguments: [String]) {
        let p = Process()
        p.executableURL = URL(filePath: path)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        if (try? p.run()) != nil { p.waitUntilExit() }
    }
}
