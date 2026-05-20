import Foundation

/// Streams translations from a local Ollama server.
/// One service instance, one in-flight task at a time — a new call cancels the previous.
final class TranslatorService {
    struct Chunk {
        let token: String
        let isDone: Bool
    }

    private let session: URLSession
    private var currentTask: Task<Void, Never>?

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)
    }

    /// Cancel any in-flight translation.
    func cancel() {
        currentTask?.cancel()
        currentTask = nil
    }

    /// Translate `text` from `source` to `target` using Ollama.
    /// `onChunk` is invoked on the main actor for every streamed token,
    /// then once more with `isDone == true` when the response ends.
    func translate(
        text: String,
        from source: Language,
        to target: Language,
        baseURL: String,
        model: String,
        onChunk: @escaping @MainActor (Chunk) -> Void
    ) {
        cancel()

        let prompt = Self.buildPrompt(text: text, source: source, target: target)
        let url: URL
        if let u = URL(string: baseURL.trimmingCharacters(in: .whitespaces) + "/api/generate") {
            url = u
        } else {
            NSLog("TranslatorService: invalid baseURL \(baseURL)")
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": model,
            "prompt": prompt,
            "stream": true,
            "options": ["temperature": 0.2, "num_predict": 256]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        currentTask = Task { [session] in
            do {
                let (stream, response) = try await session.bytes(for: req)
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    NSLog("TranslatorService: HTTP \(http.statusCode)")
                    await MainActor.run { onChunk(Chunk(token: "", isDone: true)) }
                    return
                }
                for try await line in stream.lines {
                    if Task.isCancelled { return }
                    guard let data = line.data(using: .utf8) else { continue }
                    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                    let token = (obj["response"] as? String) ?? ""
                    let done = (obj["done"] as? Bool) ?? false
                    await MainActor.run {
                        onChunk(Chunk(token: token, isDone: done))
                    }
                    if done { return }
                }
                await MainActor.run { onChunk(Chunk(token: "", isDone: true)) }
            } catch is CancellationError {
                return
            } catch {
                if (error as NSError).code == NSURLErrorCancelled { return }
                NSLog("TranslatorService error: \(error.localizedDescription)")
                await MainActor.run { onChunk(Chunk(token: "", isDone: true)) }
            }
        }
    }

    private static func buildPrompt(text: String, source: Language, target: Language) -> String {
        let srcName = source.promptName
        let dstName = target.promptName
        return """
        You are a translator. Translate the user message from \(srcName) to \(dstName).
        Output only the translation. No quotes, no notes, no romanization.

        \(text)
        """
    }
}
