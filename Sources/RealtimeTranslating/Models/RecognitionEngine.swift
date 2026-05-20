import Foundation

/// Which speech recognizer the app uses.
enum RecognitionEngine: String, CaseIterable, Codable {
    /// Apple's SFSpeechRecognizer. Low latency, lower accuracy on technical
    /// vocabulary, can use Apple's server for better results.
    case apple
    /// OpenAI Whisper via WhisperKit (Core ML). Highest accuracy, fully
    /// local, near-realtime (~1.5 s update cadence).
    case whisper

    var displayName: String {
        switch self {
        case .apple:   return "Apple Speech (fast)"
        case .whisper: return "WhisperKit (accurate, local)"
        }
    }
}

/// Which Whisper model size to use. Larger = more accurate, more disk + memory.
enum WhisperModel: String, CaseIterable, Codable {
    case tiny       = "openai_whisper-tiny"
    case base       = "openai_whisper-base"
    case small      = "openai_whisper-small"
    case medium     = "openai_whisper-medium"
    case largeTurbo = "openai_whisper-large-v3-v20240930_turbo"
    case largeV3    = "openai_whisper-large-v3"

    var displayName: String {
        switch self {
        case .tiny:       return "tiny (~75 MB)"
        case .base:       return "base (~145 MB)"
        case .small:      return "small (~465 MB)"
        case .medium:     return "medium (~1.5 GB)"
        case .largeTurbo: return "large-v3-turbo (~810 MB, recommended)"
        case .largeV3:    return "large-v3 (~3 GB, best)"
        }
    }
}
