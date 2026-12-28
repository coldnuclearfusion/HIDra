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
    /// 관리자 소유라 옮길 때 관리자 암호가 필요함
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

    /// 파일 이름만 본다. 자동 실행을 등록하는 파일만 내용까지 본다. 크기 계산 때문에 백그라운드에서 부른다.
    static func traces(of app: InstalledApp, among apps: [InstalledApp]) -> [Trace] {
        let matcher = TraceMatcher(app: app.identity, others: apps.map(\.identity))
        let folders = userFolders.map { home.appending(path: $0) } + systemFolders.map { URL(filePath: $0) }
        var result = [trace(app.url, caution: nil)]
        for folder in folders {
            for item in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                if launchItem(item)?.runs(inside: app.url.path) == true { result.append(trace(item, caution: nil)); continue }
                switch matcher.match(item.lastPathComponent) {
                case .certain: result.append(trace(item, caution: nil))
                case .uncertain(let why): result.append(trace(item, caution: why))
                case nil:
                    guard matcher.isVendorFolder(item.lastPathComponent) else { break }
                    if case .uncertain(let why) = matcher.matchVendorFolder() { result.append(trace(item, caution: why)); break }
                    for child in (try? FileManager.default.contentsOfDirectory(at: item, includingPropertiesForKeys: nil)) ?? [] {
                        if case .uncertain(let why) = matcher.matchInVendorFolder(child.lastPathComponent) { result.append(trace(child, caution: why)) }
                    }
                }
            }
        }
        return result
    }

    private static func trace(_ url: URL, caution: String?) -> Trace {
        // 옮기려면 상위 폴더에 쓸 수 있어야 하고, 옮기는 것이 폴더(앱 포함)면 그 폴더에도 쓸 수 있어야 한다.
        let locked = lacksPermission(url.deletingLastPathComponent().path) || (isFolder(url) && lacksPermission(url.path))
        let protected = ["Containers", "Group Containers"].contains(url.deletingLastPathComponent().lastPathComponent)
        return Trace(url: url, size: protected ? nil : size(url), caution: caution, needsAdmin: locked)
    }

    /// 소유자나 접근 권한 때문에 쓸 수 없는가. macOS가 보호하는 폴더도 쓸 수 없지만(EPERM), 그것은 관리자 암호로 풀리지 않으므로 따로 본다.
    private static func lacksPermission(_ path: String) -> Bool { access(path, W_OK) != 0 && errno == EACCES }

    private static func isFolder(_ url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return v?.isDirectory == true && v?.isSymbolicLink != true
    }

    private static func launchItem(_ url: URL) -> LaunchItem? {
        guard url.pathExtension == "plist", ["LaunchAgents", "LaunchDaemons"].contains(url.deletingLastPathComponent().lastPathComponent),
              let plist = NSDictionary(contentsOf: url) as? [String: Any] else { return nil }
        return LaunchItem(plist: plist)
    }

    private static func size(_ url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey]
        func one(_ u: URL) -> Int64 { Int64((try? u.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0) }
        guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return one(url) }
        return files.reduce(one(url)) { $0 + (($1 as? URL).map(one) ?? 0) }
    }

    // MARK: 삭제

    struct Moved {
        let original: URL, trash: URL
        /// 관리자 소유였던 항목의 원래 소유자. 되돌릴 때 그대로 돌려놓는다.
        var owner: String?
    }
    struct Outcome {
        var moved: [Moved] = []
        var failed: [(url: URL, reason: String)] = []
        /// 앱이 종료를 거부해 아무것도 하지 않음
        var stillRunning = false
        /// 암호 창에서 취소해 아무것도 하지 않음
        var cancelled = false
    }

    /// 스크립트를 관리자 권한으로 실행하고 출력을 돌려준다. 취소하면 nil. 암호는 macOS가 직접 묻고 HIDra는 알 수 없다.
    typealias AdminRunner = @Sendable (_ script: String, _ prompt: String) async -> String?
    static let askPassword: AdminRunner = { script, prompt in
        await Task.detached {
            let p = Process(), out = Pipe(), err = Pipe()
            p.executableURL = URL(filePath: "/usr/bin/osascript")
            p.arguments = ["-e", "on run a", "-e", "do shell script (item 1 of a) with prompt (item 2 of a) with administrator privileges without altering line endings", "-e", "end run", script, prompt]
            p.standardOutput = out
            p.standardError = err
            guard (try? p.run()) != nil else { return "" }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            // -128은 암호 창에서 취소한 것이다. 다른 오류는 빈 답을 돌려주어 모두 실패로 처리한다.
            return p.terminationStatus != 0 && message.contains("(-128)") ? nil : String(decoding: data, as: UTF8.self)
        }.value
    }

    @MainActor
    static func remove(_ app: InstalledApp, _ traces: [Trace], admin: AdminRunner = askPassword) async -> Outcome {
        var outcome = Outcome()
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.bundleURL?.path.hasPrefix(app.url.path + "/") == true || $0.bundleURL?.path == app.url.path || $0.bundleIdentifier == app.identity.bundleID
        }
        running.forEach { $0.terminate() }
        for _ in 0..<50 where running.contains(where: { !$0.isTerminated }) { try? await Task.sleep(for: .milliseconds(100)) }
        // 저장하지 않은 문서가 있을 수 있으므로 강제 종료하지 않는다.
        guard running.allSatisfy(\.isTerminated) else { outcome.stillRunning = true; return outcome }

        let removesApp = traces.contains { $0.url == app.url }
        // 파일만 옮기면 이미 등록된 자동 실행은 로그아웃할 때까지 남는다. 옮긴 뒤에는 읽을 수 없으므로 이름을 먼저 알아 둔다.
        let agents = traces.filter { $0.url.deletingLastPathComponent().lastPathComponent == "LaunchAgents" }.compactMap { t in launchItem(t.url).map { (t.url, $0.label) } }
        // 앱 본체를 먼저 옮긴다. 실패하면 설정만 사라진 앱이 남지 않도록 나머지도 그만둔다.
        if let body = traces.first(where: { $0.url == app.url }), !body.needsAdmin {
            trash(body, &outcome)
            guard outcome.failed.isEmpty else { return finish(outcome) }
        }
        let locked = traces.filter { $0.needsAdmin && $0.url == app.url } + traces.filter { $0.needsAdmin && $0.url != app.url }
        if !locked.isEmpty {
            let time = Date.now.formatted(.verbatim("\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .current))
            let folder = home.appending(path: ".Trash")
            let moves = locked.enumerated().map { i, t in
                // 휴지통에 같은 이름이 있는지 볼 권한이 없어서 이름에 시각을 붙인다.
                let ext = t.url.pathExtension, name = t.url.deletingPathExtension().lastPathComponent + " \(time)" + (i == 0 ? "" : " \(i + 1)")
                return AdminScript.Move(from: t.url.path, to: folder.appending(path: ext.isEmpty ? name : "\(name).\(ext)").path, owner: "\(getuid()):\(getgid())")
            }
            let owners = locked.map { owner(of: $0.url) }
            let services = locked.filter { $0.url.path.hasPrefix("/Library/LaunchDaemons/") }.compactMap { t in launchItem(t.url).map { (path: t.url.path, label: $0.label) } }
            let script = AdminScript.script(moves, stopping: services, app: removesApp ? app.url.path : nil)
            guard let output = await admin(script, "HIDra가 ‘\(app.name)’을(를) 휴지통으로 옮기려면 관리자 암호가 필요합니다.") else {
                // 본체를 이미 옮겼다면 취소한 항목만 남은 것으로 알린다.
                if outcome.moved.isEmpty { outcome.cancelled = true; return finish(outcome) }
                outcome.failed += locked.map { ($0.url, "관리자 암호를 입력하지 않았습니다.") }
                return finish(outcome)
            }
            for (i, failure) in AdminScript.failures(output, count: moves.count).enumerated() {
                if let failure { outcome.failed.append((locked[i].url, failure)) } else {
                    outcome.moved.append(Moved(original: locked[i].url, trash: URL(filePath: moves[i].to), owner: owners[i]))
                }
            }
            if let body = outcome.failed.first(where: { $0.url == app.url }) {
                outcome.failed = [body]
                return finish(outcome)
            }
        }
        for t in traces where !t.needsAdmin && t.url != app.url {
            trash(t, &outcome)
        }
        for (url, label) in agents where outcome.moved.contains(where: { $0.original == url }) { run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"]) }
        if removesApp { run("/usr/bin/tccutil", ["reset", "All", app.identity.bundleID]) }
        return finish(outcome)
    }

    private static func trash(_ t: Trace, _ outcome: inout Outcome) {
        do {
            var trash: NSURL?
            try FileManager.default.trashItem(at: t.url, resultingItemURL: &trash)
            outcome.moved.append(Moved(original: t.url, trash: (trash as URL?) ?? t.url))
        } catch {
            let e = error as NSError
            Log.error("앱 삭제: 옮기지 못함 (\(e.domain) \(e.code))")
            outcome.failed.append((t.url, error.localizedDescription))
        }
    }

    private static func finish(_ outcome: Outcome) -> Outcome {
        Log.info(outcome.cancelled ? "앱 삭제: 암호 창에서 취소" : "앱 삭제: 휴지통으로 \(outcome.moved.count)개, 실패 \(outcome.failed.count)개")
        return outcome
    }

    private static func owner(of url: URL) -> String {
        let a = try? FileManager.default.attributesOfItem(atPath: url.path)
        return "\((a?[.ownerAccountID] as? NSNumber)?.intValue ?? 0):\((a?[.groupOwnerAccountID] as? NSNumber)?.intValue ?? 0)"
    }

    /// 되돌리지 못한 항목의 수. 암호 창에서 취소하면 nil이고 아무것도 바뀌지 않는다.
    @MainActor
    static func restore(_ outcome: Outcome, admin: AdminRunner = askPassword) async -> Int? {
        let locked = outcome.moved.filter { $0.owner != nil }
        var failed = 0
        if !locked.isEmpty {
            let script = AdminScript.script(locked.map { .init(from: $0.trash.path, to: $0.original.path, owner: $0.owner!) })
            guard let output = await admin(script, "HIDra가 삭제한 앱을 되돌리려면 관리자 암호가 필요합니다.") else { return nil }
            failed = AdminScript.failures(output, count: locked.count).compactMap { $0 }.count
        }
        return failed + outcome.moved.filter { $0.owner == nil }.reversed().filter { item in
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
