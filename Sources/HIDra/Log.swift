import Foundation
import os

/// 파일과 통합 로그에 동시에 남긴다. 입력한 키나 창 제목은 절대 기록하지 않는다.
enum Log {
    static let fileURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/HIDra/hidra.log")
    private static let logger = Logger(subsystem: "io.github.coldnuclearfusion.hidra", category: "app")
    private static let queue = DispatchQueue(label: "hidra.log")
    private static let maxBytes = 1_000_000

    static func info(_ message: String) { logger.info("\(message, privacy: .public)"); write("INFO ", message) }
    static func error(_ message: String) { logger.error("\(message, privacy: .public)"); write("ERROR", message) }

    private static func write(_ level: String, _ message: String) {
        let line = "\(Date.now.formatted(.iso8601)) \(level) \(message)\n"
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxBytes {
                let old = fileURL.appendingPathExtension("old")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: fileURL, to: old)
            }
            if !fm.fileExists(atPath: fileURL.path) { fm.createFile(atPath: fileURL.path, contents: nil) }
            guard let h = try? FileHandle(forWritingTo: fileURL) else { return }
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(line.utf8))
        }
    }

    static func tail(_ count: Int = 200) -> String {
        queue.sync {
            ((try? String(contentsOf: fileURL, encoding: .utf8)) ?? "")
                .split(separator: "\n").suffix(count).joined(separator: "\n")
        }
    }
}
