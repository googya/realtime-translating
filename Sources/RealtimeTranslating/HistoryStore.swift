import Foundation
import Combine

/// In-memory + JSON-on-disk translation history.
/// Stored at ~/Library/Application Support/RealtimeTranslating/history.json.
/// Capped at `maxEntries`; newest first.
@MainActor
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()

    @Published private(set) var entries: [HistoryEntry] = []

    private let maxEntries = 500
    private let fileURL: URL
    private let queue = DispatchQueue(label: "history.persist", qos: .utility)

    private init() {
        let fm = FileManager.default
        let appSupport = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("RealtimeTranslating", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("history.json")
        load()
    }

    func append(_ entry: HistoryEntry) {
        var next = entries
        next.insert(entry, at: 0)
        if next.count > maxEntries { next.removeLast(next.count - maxEntries) }
        entries = next
        persist()
    }

    func clear() {
        entries = []
        persist()
    }

    func remove(ids: [UUID]) {
        let set = Set(ids)
        entries.removeAll { set.contains($0.id) }
        persist()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([HistoryEntry].self, from: data) {
            self.entries = decoded
        }
    }

    private func persist() {
        let snapshot = entries
        let url = fileURL
        queue.async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted]
            guard let data = try? encoder.encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}
