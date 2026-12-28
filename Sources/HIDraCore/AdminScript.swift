import Foundation

/// 관리자 소유의 앱과 파일을 휴지통으로 옮기거나 되돌리는 셸 스크립트. root로 실행되므로 경로는 반드시 `quote`를 거친다.
public enum AdminScript {
    public struct Move: Equatable, Sendable {
        public let from: String, to: String
        /// 옮긴 뒤의 소유자. "501:20" 꼴
        public let owner: String
        public init(from: String, to: String, owner: String) { (self.from, self.to, self.owner) = (from, to, owner) }
    }

    /// 작은따옴표 안에서는 아무 글자도 특별하지 않다. 작은따옴표만 따로 처리하면 된다.
    public static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }

    /// services: 파일(path)을 옮긴 뒤 멈출 시스템 서비스. app: 삭제하는 앱. 옮기지 못하면 나머지를 그만두고, 옮겼으면 그 안에서 아직 돌고 있는 프로그램을 끝낸다.
    public static func script(_ moves: [Move], stopping services: [(path: String, label: String)] = [], app: String? = nil) -> String {
        var lines: [String] = []
        for (i, m) in moves.enumerated() {
            let from = quote(m.from), to = quote(m.to)
            // 같은 이름이 있으면 덮어쓰거나 그 안으로 들어가지 않게 먼저 확인한다.
            lines.append("if [ -e \(to) ]; then echo 'fail \(i) 같은 이름의 항목이 있습니다'; "
                + "elif e=$(/bin/mv -n \(from) \(to) 2>&1) && [ ! -e \(from) ]; then /usr/sbin/chown -R -h \(quote(m.owner)) \(to) >/dev/null 2>&1; echo 'ok \(i)'; "
                + "else echo \"fail \(i) $e\"; fi")
            if m.from == app { lines.append("[ ! -e \(from) ] || exit 0") }
        }
        lines += services.map { "[ -e \(quote($0.path)) ] || /bin/launchctl bootout \(quote("system/" + $0.label)) >/dev/null 2>&1" }
        if let app {
            lines.append("[ -e \(quote(app)) ] || /bin/ps -axo pid=,comm= | while read -r p c; do case \"$c\" in \(quote(app + "/"))*) /bin/kill -TERM \"$p\";; esac; done")
        }
        return (lines + ["exit 0"]).joined(separator: "\n")
    }

    /// 항목마다 nil이면 성공, 아니면 실패한 이유. 답이 없는 항목은 실패로 본다.
    public static func failures(_ output: String, count: Int) -> [String?] {
        var result = [String?](repeating: "옮기지 못했습니다.", count: count)
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 2)
            guard parts.count >= 2, let i = Int(parts[1]), result.indices.contains(i) else { continue }
            if parts[0] == "ok" { result[i] = nil } else if parts[0] == "fail", parts.count == 3 { result[i] = String(parts[2]) }
        }
        return result
    }
}

/// 로그인하거나 켤 때 자동으로 실행되도록 등록하는 파일(LaunchAgents, LaunchDaemons)의 내용.
public struct LaunchItem: Equatable, Sendable {
    public let label: String, program: String

    public init?(plist: [String: Any]) {
        guard let label = plist["Label"] as? String, let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first else { return nil }
        (self.label, self.program) = (label, program)
    }
    /// 이름이 앱과 달라도 앱 안의 프로그램을 실행하면 그 앱의 것이다.
    public func runs(inside app: String) -> Bool { program.hasPrefix(app + "/") }
}
