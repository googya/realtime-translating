import Foundation

/// Appends every committed transcript entry to a daily markdown file at
/// `~/Documents/RealtimeTranslating/transcript-YYYY-MM-DD.md`. Newest entries
/// land at the bottom of the day's file so the chronology reads top-down.
///
/// This is independent of the in-app `HistoryStore` so users can analyze long
/// meetings even after history is cleared in the UI.
@MainActor
final class TranscriptLogger {
    static let shared = TranscriptLogger()

    private let dir: URL
    private let queue = DispatchQueue(label: "transcript.log", qos: .utility)
    private let dayFormatter: DateFormatter
    private let timeFormatter: DateFormatter

    private init() {
        let docs = (try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents")
        self.dir = docs.appendingPathComponent("RealtimeTranslating", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        self.dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"
        self.timeFormatter = DateFormatter()
        timeFormatter.dateFormat = "HH:mm:ss"
    }

    func append(_ entry: HistoryEntry) {
        let day = dayFormatter.string(from: entry.timestamp)
        let time = timeFormatter.string(from: entry.timestamp)
        let srcLang = shortCode(entry.sourceLanguage)
        let dstLang = shortCode(entry.targetLanguage)
        let url = dir.appendingPathComponent("transcript-\(day).md")
        let header = "## \(time)  \(srcLang)\(entry.translatedText.isEmpty ? "" : " → \(dstLang)")\n"
        var body = "\(entry.sourceText)\n"
        if !entry.translatedText.isEmpty && entry.translatedText != entry.sourceText {
            body += "\n> \(entry.translatedText)\n"
        }
        let chunk = header + body + "\n"

        queue.async {
            if !FileManager.default.fileExists(atPath: url.path) {
                let preamble = "# Realtime Translating — \(day)\n\n"
                try? preamble.data(using: .utf8)?.write(to: url, options: .atomic)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                if let data = chunk.data(using: .utf8) {
                    try? handle.write(contentsOf: data)
                }
            }
        }
    }

    /// Folder containing the daily transcript files. Used by Settings and
    /// the "Reveal in Finder" action.
    var directory: URL { dir }

    private func shortCode(_ l: Language) -> String {
        switch l {
        case .en:     return "EN"
        case .zhHans: return "中"
        case .zhHant: return "繁"
        case .ja:     return "日"
        case .ko:     return "한"
        case .auto:   return "?"
        }
    }
}
