import Foundation

/// File-based diagnostic log at /tmp/rt-debug.log.
///
/// We use this because macOS suppresses NSLog output from ad-hoc-signed
/// third-party apps in the unified log system. Writing to a known file
/// path gives us reliable visibility while debugging.
enum DebugLog {
    private static let url = URL(fileURLWithPath: "/tmp/rt-debug.log")
    private static let queue = DispatchQueue(label: "rt.debug.log")
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    /// Reset the log file (called at app launch).
    static func reset() {
        queue.async {
            try? "=== RealtimeTranslating session started \(Date()) ===\n".write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Append a line.
    static func write(_ message: String) {
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        NSLog("%@", line)
        queue.async {
            if let data = line.data(using: .utf8) {
                if let handle = try? FileHandle(forWritingTo: url) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                } else {
                    try? data.write(to: url, options: .atomic)
                }
            }
        }
    }
}
