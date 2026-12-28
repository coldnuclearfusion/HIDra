import AVFoundation
import HIDraCore

struct AlarmSound: Identifiable, Hashable {
    let id: String, name: String, url: URL
}

/// 알람에 쓸 수 있는 소리. macOS에 들어 있는 기본 알람 앱의 소리와 사용자가 추가한 음악.
enum AlarmSounds {
    struct Group: Identifiable {
        let id: String
        let sounds: [AlarmSound]
    }

    /// 원본을 옮기거나 지워도 알람이 울리도록 추가한 음악은 여기에 복사해 둔다.
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/HIDra/Sounds")

    /// 기본 알람 앱도 이 폴더의 파일을 쓴다. 누구나 읽을 수 있어 권한이 필요 없다. 없는 macOS에서는 목록만 비고, 추가한 음악은 그대로 쓸 수 있다.
    private static let library = Bundle(path: "/System/Library/PrivateFrameworks/ToneLibrary.framework")
    private static let modernSuffix = "-EncoreInfinitum"

    static let system: [Group] = {
        guard let folder = library?.resourceURL?.appending(path: "Ringtones") else { return [] }
        let all = files(in: folder).filter { $0.pathExtension == "m4r" }.map { url in
            let file = url.deletingPathExtension().lastPathComponent
            return AlarmSound(id: "system:\(file)", name: localizedName(file), url: url)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return [Group(id: "벨소리", sounds: all.filter { $0.id.hasSuffix(modernSuffix) }),
                Group(id: "클래식 벨소리", sounds: all.filter { !$0.id.hasSuffix(modernSuffix) })].filter { !$0.sounds.isEmpty }
    }()

    static var custom: [AlarmSound] {
        files(in: folder).map { AlarmSound(id: "file:\($0.lastPathComponent)", name: $0.deletingPathExtension().lastPathComponent, url: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func find(_ id: String) -> AlarmSound? { (custom + system.flatMap(\.sounds)).first { $0.id == id } }

    /// 고른 소리를 못 쓰게 됐어도 알람은 울려야 하므로 차례로 시도한다.
    static func player(for id: String) -> AVAudioPlayer? {
        let fallback = URL(filePath: "/System/Library/Sounds/Glass.aiff")
        for url in [find(id)?.url, find(Alarm.defaultSound)?.url, fallback].compactMap({ $0 }) {
            if let p = try? AVAudioPlayer(contentsOf: url), p.prepareToPlay() { return p }
            Log.error("알람 소리를 열지 못함")
        }
        return nil
    }

    /// 재생할 수 있는 파일인지 먼저 확인한다. Apple Music에서 받은 보호된 곡은 여기서 걸러진다.
    static func add(_ source: URL) throws -> AlarmSound {
        guard try AVAudioPlayer(contentsOf: source).prepareToPlay() else { throw CocoaError(.fileReadCorruptFile) }
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = source.deletingPathExtension().lastPathComponent, ext = source.pathExtension
        var target = folder.appending(path: source.lastPathComponent), n = 2
        while fm.fileExists(atPath: target.path) {
            if fm.contentsEqual(atPath: source.path, andPath: target.path) { break }
            target = folder.appending(path: "\(name) \(n).\(ext)")
            n += 1
        }
        if !fm.fileExists(atPath: target.path) { try fm.copyItem(at: source, to: target) }
        return AlarmSound(id: "file:\(target.lastPathComponent)", name: target.deletingPathExtension().lastPathComponent, url: target)
    }

    private static func files(in folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    }

    /// 기본 알람 앱에 나오는 이름. 맨 앞에 나오는 두 소리만 이름표가 다르게 붙어 있다.
    private static func localizedName(_ file: String) -> String {
        let modern = file.hasSuffix(modernSuffix), base = modern ? String(file.dropLast(modernSuffix.count)) : file
        let key = switch base {
        case "Reflection": "RINGTONE_PICKER_DEFAULT_MODERN_RINGTONE_NAME"
        case "Opening": "RINGTONE_PICKER_DEFAULT_RINGTONE_NAME"
        default: "system:\(base)"
        }
        let table = modern && base != "Reflection" ? "TL\(modernSuffix)" : "TL"
        return library?.localizedString(forKey: key, value: base, table: table) ?? base
    }
}
