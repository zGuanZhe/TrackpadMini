import Foundation

/// Lightweight thread-safe rolling file logger writing to `~/Library/Logs/TrackpadMini.log`.
final class MiniLog: @unchecked Sendable {
    static let shared = MiniLog()
    private let lock = NSLock()
    private let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/TrackpadMini.log")
    private let df: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = .current
        return f
    }()

    private init() {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int, size > 512_000 {
            try? Data().write(to: url)
        }
    }

    func log(_ message: String) {
        let line = "[\(df.string(from: Date()))] \(message)\n"
        lock.withLock {
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }
}
