import Foundation
import Combine

/// User-tunable settings persisted in UserDefaults.
final class Settings: ObservableObject {
    static let shared = Settings()

    private enum Key {
        static let sourceLanguage    = "sourceLanguage"
        static let targetLanguage    = "targetLanguage"
        static let pasteOnRelease    = "pasteOnRelease"
        static let ollamaModel       = "ollamaModel"
        static let ollamaURL         = "ollamaURL"
        static let hotkey            = "hotkey"
        static let mode              = "mode"
        static let useServerSpeech   = "useServerSpeech"
        static let addsPunctuation   = "addsPunctuation"
        static let autoShowTranscript = "autoShowTranscript"
        static let contextualStrings  = "contextualStrings"
        static let recognitionEngine  = "recognitionEngine"
        static let whisperModel       = "whisperModel"
        static let vadSilenceLength   = "vadSilenceLength"
        static let autoWriteTranscriptLog = "autoWriteTranscriptLog"
        static let audioSource        = "audioSource"
    }

    /// Default vocabulary hints biased toward software / AI engineering speech.
    /// SFSpeechRecognizer matches against these preferentially when ambiguous.
    static let defaultContextualStrings: [String] = [
        // AI / LLM
        "LLM", "LLMs", "GPT", "ChatGPT", "Claude", "Anthropic", "OpenAI",
        "Gemini", "Mistral", "Llama", "Qwen", "DeepSeek",
        "agentic", "agent", "RAG", "retrieval augmented generation",
        "transformer", "embeddings", "fine-tuning", "prompt", "token",
        "vector database", "Pinecone", "Weaviate", "Milvus", "Chroma",
        // Tools / IDEs / editors
        "Cursor", "Copilot", "Codex", "VS Code", "JetBrains", "Xcode",
        // Frameworks / runtimes
        "PyTorch", "TensorFlow", "JAX", "MLX", "LangChain", "LlamaIndex",
        "Hugging Face", "FastAPI", "Next.js", "React", "Svelte",
        // Architecture
        "microservices", "monolith", "monorepo", "service-oriented",
        "SOA", "API gateway", "Kubernetes", "Kubernetes pod", "Docker",
        "container", "serverless", "Lambda", "edge function",
        "distributed system", "consensus", "Paxos", "Raft",
        "event-driven", "pub/sub", "Kafka", "RabbitMQ",
        // Cloud
        "AWS", "GCP", "Azure", "S3", "EC2", "DynamoDB", "Redshift",
        "BigQuery", "Cloudflare",
        // Programming
        "Swift", "Rust", "Golang", "Kotlin", "TypeScript", "Python",
        "async", "await", "concurrency", "coroutine", "actor",
        "refactor", "deprecate", "polyfill", "linter", "tsconfig",
        // Workflow
        "PR", "pull request", "rebase", "squash merge", "feature flag",
        "rollout", "rollback", "canary", "blue-green",
        // Misc
        "Anthropic", "Claude Code", "MCP", "model context protocol",
        "cassette", "snapshot test", "integration test"
    ]

    @Published var sourceLanguage: Language {
        didSet { UserDefaults.standard.set(sourceLanguage.rawValue, forKey: Key.sourceLanguage) }
    }
    @Published var targetLanguage: Language {
        didSet { UserDefaults.standard.set(targetLanguage.rawValue, forKey: Key.targetLanguage) }
    }
    @Published var pasteOnRelease: Bool {
        didSet { UserDefaults.standard.set(pasteOnRelease, forKey: Key.pasteOnRelease) }
    }
    @Published var ollamaModel: String {
        didSet { UserDefaults.standard.set(ollamaModel, forKey: Key.ollamaModel) }
    }
    @Published var ollamaURL: String {
        didSet { UserDefaults.standard.set(ollamaURL, forKey: Key.ollamaURL) }
    }
    @Published var hotkey: HotkeyKind {
        didSet { UserDefaults.standard.set(hotkey.rawValue, forKey: Key.hotkey) }
    }
    @Published var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Key.mode) }
    }
    /// When true, Apple's server-side speech recognition is allowed (more accurate, requires internet).
    /// When false, only on-device recognition is used (private, slightly less accurate).
    @Published var useServerSpeech: Bool {
        didSet { UserDefaults.standard.set(useServerSpeech, forKey: Key.useServerSpeech) }
    }
    @Published var addsPunctuation: Bool {
        didSet { UserDefaults.standard.set(addsPunctuation, forKey: Key.addsPunctuation) }
    }
    @Published var autoShowTranscript: Bool {
        didSet { UserDefaults.standard.set(autoShowTranscript, forKey: Key.autoShowTranscript) }
    }
    /// Comma- or newline-separated vocabulary hints. Up to ~100 entries are
    /// accepted by SFSpeechRecognizer.
    @Published var contextualStrings: String {
        didSet { UserDefaults.standard.set(contextualStrings, forKey: Key.contextualStrings) }
    }
    @Published var recognitionEngine: RecognitionEngine {
        didSet { UserDefaults.standard.set(recognitionEngine.rawValue, forKey: Key.recognitionEngine) }
    }
    @Published var whisperModel: WhisperModel {
        didSet { UserDefaults.standard.set(whisperModel.rawValue, forKey: Key.whisperModel) }
    }
    /// How patient the VAD is before treating an utterance as ended.
    @Published var vadSilenceLength: VADSilenceLength {
        didSet { UserDefaults.standard.set(vadSilenceLength.rawValue, forKey: Key.vadSilenceLength) }
    }
    /// When true, every committed entry is appended to a daily markdown file
    /// at ~/Documents/RealtimeTranslating/transcript-YYYY-MM-DD.md.
    @Published var autoWriteTranscriptLog: Bool {
        didSet { UserDefaults.standard.set(autoWriteTranscriptLog, forKey: Key.autoWriteTranscriptLog) }
    }
    /// Where to capture audio from. Affects whether ScreenCaptureKit is used
    /// in addition to (or instead of) the microphone.
    @Published var audioSource: AudioSource {
        didSet { UserDefaults.standard.set(audioSource.rawValue, forKey: Key.audioSource) }
    }

    /// Parsed list of contextual strings, deduplicated and trimmed.
    var contextualStringsList: [String] {
        let raw = contextualStrings
            .split(whereSeparator: { $0 == "," || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var seen = Set<String>()
        var out: [String] = []
        for s in raw where !seen.contains(s) {
            seen.insert(s)
            out.append(s)
            if out.count >= 100 { break }
        }
        return out
    }

    private init() {
        let d = UserDefaults.standard
        self.sourceLanguage = Language(rawValue: d.string(forKey: Key.sourceLanguage) ?? "") ?? .auto
        self.targetLanguage = Language(rawValue: d.string(forKey: Key.targetLanguage) ?? "") ?? .auto
        self.pasteOnRelease = d.object(forKey: Key.pasteOnRelease) as? Bool ?? true
        self.ollamaModel    = d.string(forKey: Key.ollamaModel) ?? "qwen2.5:7b"
        self.ollamaURL      = d.string(forKey: Key.ollamaURL) ?? "http://localhost:11434"
        self.hotkey         = HotkeyKind(rawValue: d.string(forKey: Key.hotkey) ?? "") ?? .fn
        self.mode           = Mode(rawValue: d.string(forKey: Key.mode) ?? "") ?? .transcribe
        self.useServerSpeech = d.object(forKey: Key.useServerSpeech) as? Bool ?? false
        self.addsPunctuation = d.object(forKey: Key.addsPunctuation) as? Bool ?? true
        self.autoShowTranscript = d.object(forKey: Key.autoShowTranscript) as? Bool ?? true
        let storedHints = d.string(forKey: Key.contextualStrings)
        self.contextualStrings = storedHints ?? Settings.defaultContextualStrings.joined(separator: ", ")
        self.recognitionEngine = RecognitionEngine(rawValue: d.string(forKey: Key.recognitionEngine) ?? "") ?? .apple
        self.whisperModel = WhisperModel(rawValue: d.string(forKey: Key.whisperModel) ?? "") ?? .largeTurbo
        self.vadSilenceLength = VADSilenceLength(rawValue: d.string(forKey: Key.vadSilenceLength) ?? "") ?? .relaxed
        self.autoWriteTranscriptLog = d.object(forKey: Key.autoWriteTranscriptLog) as? Bool ?? true
        self.audioSource = AudioSource(rawValue: d.string(forKey: Key.audioSource) ?? "") ?? .microphone
    }

    /// Resolve the effective target language given the current source.
    func effectiveTarget(forDetected detected: Language) -> Language {
        if targetLanguage == .auto {
            return detected.defaultCounterpart
        }
        return targetLanguage
    }
}
