import Foundation

/// Fetches the list of locally installed Ollama models via `/api/tags`.
/// Cached for a short window so menu rebuilds don't fire a request per click.
@MainActor
final class OllamaCatalog {
    static let shared = OllamaCatalog()

    private(set) var models: [String] = []
    private var lastFetch: Date = .distantPast
    private var inflight: Task<Void, Never>?

    /// Refresh if cache is older than `maxAge` seconds. `completion` always runs on the main actor.
    func refresh(baseURL: String, maxAge: TimeInterval = 10, completion: (() -> Void)? = nil) {
        if Date().timeIntervalSince(lastFetch) < maxAge {
            completion?()
            return
        }
        if inflight != nil {
            completion?()
            return
        }

        inflight = Task { [baseURL] in
            defer { Task { @MainActor in self.inflight = nil } }
            guard let url = URL(string: baseURL.trimmingCharacters(in: .whitespaces) + "/api/tags") else { return }
            var req = URLRequest(url: url)
            req.timeoutInterval = 2.0
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return }
                guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                let entries = (obj["models"] as? [[String: Any]]) ?? []
                let names = entries.compactMap { $0["name"] as? String }.sorted()
                await MainActor.run {
                    self.models = names
                    self.lastFetch = Date()
                    completion?()
                }
            } catch {
                // Silent: leave cache untouched.
            }
        }
    }
}
