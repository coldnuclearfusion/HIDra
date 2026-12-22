import AppKit
import HIDraCore
import Security

/// 깃허브 릴리스에서 새 버전을 찾아 지금 앱과 바꾼다. HIDra에서 네트워크를 쓰는 유일한 곳.
///
/// 내려받은 앱은 지금 앱과 같은 인증서로 서명됐고, 서명 안에 적힌 버전이 더 높을 때만 받아들인다.
/// 그래서 깃허브 계정을 빼앗겨도 서명 키가 없으면 다른 앱을 넣거나 옛 버전으로 되돌릴 수 없다.
@MainActor
final class Updater: ObservableObject {
    enum State: Equatable {
        case idle, checking, latest, available(Release), installing(Release), failed(String)
    }
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static let page = URL(string: "https://github.com/coldnuclearfusion/HIDra/releases/latest")!
    static let github = URL(string: "https://api.github.com/repos/coldnuclearfusion/HIDra/releases/latest")!
    nonisolated static let current = Version(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") ?? Version("0")!
    private static let automaticKey = "update.automatic", checkedKey = "update.checked"

    @Published var state = State.idle
    @Published var automatic = UserDefaults.standard.object(forKey: automaticKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(automatic, forKey: Self.automaticKey); if automatic { checkIfDue() } }
    }
    /// 점검에서 가짜 릴리스로 바꾼다.
    var feed = Updater.github
    private var timer: Timer?

    var available: Release? { if case .available(let r) = state { r } else { nil } }

    /// 하루에 한 번. 실패하면 한 시간 뒤에 다시 묻는다.
    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        checkIfDue()
    }

    private func checkIfDue() {
        let last = UserDefaults.standard.object(forKey: Self.checkedKey) as? Date ?? .distantPast
        // 시계를 되돌린 적이 있으면 마지막 확인이 미래일 수 있다.
        guard automatic, abs(last.timeIntervalSinceNow) > 86400 else { return }
        Task { await check(quietly: true) }
    }

    /// quietly: 사용자가 누른 것이 아니므로 실패해도 화면에 알리지 않는다.
    func check(quietly: Bool = false) async {
        switch state {
        case .checking, .installing: return
        default: break
        }
        let before = state
        state = .checking
        do {
            var request = URLRequest(url: feed)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("HIDra", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await Self.session.data(for: request)
            try Self.requireOK(response)
            guard let release = Release(github: data) else { throw Failure("릴리스 정보를 읽지 못했습니다.") }
            if feed == Self.github { UserDefaults.standard.set(Date.now, forKey: Self.checkedKey) }
            state = release.version > Self.current ? .available(release) : .latest
            Log.info("업데이트 확인: 지금 \(Self.current), 최신 \(release.version)")
        } catch {
            Log.error("업데이트 확인 실패: \(error.localizedDescription)")
            state = quietly ? before : .failed("확인하지 못했습니다. \(error.localizedDescription)")
        }
    }

    /// 성공하면 새 버전으로 다시 실행되므로 돌아오지 않는다.
    func install() async {
        guard case .available(let release) = state else { return }
        state = .installing(release)
        Log.info("업데이트 시작: \(Self.current) → \(release.version)")
        let app = Bundle.main.bundleURL
        do {
            try await Task.detached { try await Self.replace(app, with: release) }.value
            Log.info("업데이트 완료, 다시 실행")
            try relaunch(app)
        } catch {
            Log.error("업데이트 실패: \(error.localizedDescription)")
            state = .failed("업데이트하지 못했습니다. \(error.localizedDescription)")
        }
    }

    // MARK: 내려받기와 교체

    /// 쿠키나 캐시를 남기지 않는다.
    private nonisolated static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()

    private nonisolated static func requireOK(_ response: URLResponse) throws {
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw Failure("서버 응답 \(http.statusCode)") }
    }

    private nonisolated static func replace(_ app: URL, with release: Release) async throws {
        let fm = FileManager.default
        // 옮기지 않고 받은 자리에서 열면 macOS가 앱을 읽기 전용 위치에서 실행한다.
        guard !app.path.contains("/AppTranslocation/"), fm.isWritableFile(atPath: app.deletingLastPathComponent().path), fm.isWritableFile(atPath: app.path) else {
            throw Failure("HIDra를 응용 프로그램 폴더로 옮긴 뒤 다시 시도해 주세요.")
        }
        // 앱과 같은 볼륨이어야 한 번에 바꿔 넣을 수 있다.
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? fm.removeItem(at: work) }
        let (file, response) = try await session.download(from: release.download)
        let zip = work.appending(path: "HIDra.zip"), folder = work.appending(path: "new")
        try fm.moveItem(at: file, to: zip)
        try requireOK(response)
        let unzip = Process()
        unzip.executableURL = URL(filePath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zip.path, folder.path]
        unzip.standardError = FileHandle.nullDevice
        try unzip.run()
        unzip.waitUntilExit()
        guard unzip.terminationStatus == 0 else { throw Failure("받은 파일이 손상됐습니다.") }
        let new = folder.appending(path: "HIDra.app")
        try verify(new, is: release)
        _ = try fm.replaceItemAt(app, withItemAt: new)
    }

    private nonisolated static func verify(_ new: URL, is release: Release) throws {
        guard try new.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]).isSymbolicLink != true else { throw Failure("받은 파일이 손상됐습니다.") }
        var me: SecCode?, mine: SecStaticCode?, requirement: SecRequirement?, code: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine,
              SecCodeCopyDesignatedRequirement(mine, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(new as CFURL, [], &code) == errSecSuccess, let code else { throw Failure("서명을 읽지 못했습니다.") }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw Failure("지금 앱과 서명이 달라 설치하지 않았습니다.")
        }
        // 서명으로 보호되는 값이라 릴리스 이름만 바꿔 옛 버전을 넣을 수 없다.
        let info = NSDictionary(contentsOf: new.appending(path: "Contents/Info.plist"))
        guard let version = Version(info?["CFBundleShortVersionString"] as? String ?? ""), version == release.version, version > current else {
            throw Failure("릴리스와 앱의 버전이 달라 설치하지 않았습니다.")
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        if let need = info?["LSMinimumSystemVersion"] as? String, let needed = Version(need),
           let have = Version("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"), have < needed {
            throw Failure("새 버전에는 macOS \(need) 이상이 필요합니다.")
        }
    }

    /// 이 프로세스가 완전히 끝난 뒤에 열어야 한다. 두 개가 함께 뜨면 새것이 물러난다.
    private func relaunch(_ app: URL) throws {
        let p = Process()
        p.executableURL = URL(filePath: "/bin/sh")
        p.arguments = ["-c", #"i=0; while kill -0 "$1" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done; exec /usr/bin/open "$0" ${2:+--args "$2"}"#,
                       app.path, String(getpid())] + (NSApp.activationPolicy() == .regular ? ["--settings"] : [])
        try p.run()
        NSApp.terminate(nil)
    }
}
