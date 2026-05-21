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

/// Where the app sources audio from. `microphone` is the default; `system`
/// captures Mac audio output via ScreenCaptureKit (Zoom/Meet/etc. — others'
/// voices); `mixed` blends both into one stream so a single Whisper pass sees
/// all participants in a meeting.
enum AudioSource: String, CaseIterable, Codable {
    case microphone = "microphone"
    case system     = "system"
    case mixed      = "mixed"

    var displayName: String {
        switch self {
        case .microphone: return "Microphone only"
        case .system:     return "System audio only (meetings)"
        case .mixed:      return "Mic + system audio (mixed)"
        }
    }
}

/// How long the VAD must see continuous silence before treating an utterance
/// as finished. Shorter = snappier commits but may split sentences mid-pause;
/// longer = sentences glue together but commits feel laggy.
enum VADSilenceLength: String, CaseIterable, Codable {
    case snappy   = "snappy"     // 0.5 s
    case normal   = "normal"     // 1.5 s
    case relaxed  = "relaxed"    // 3.0 s
    case patient  = "patient"    // 5.0 s

    /// Trailing-silence threshold in seconds. The actual finalize decision
    /// also considers utterance length and Whisper's sentence-final punctuation.
    var seconds: Double {
        switch self {
        case .snappy:  return 0.5
        case .normal:  return 1.5
        case .relaxed: return 3.0
        case .patient: return 5.0
        }
    }

    var displayName: String {
        switch self {
        case .snappy:  return "Snappy (0.5 s)"
        case .normal:  return "Normal (1.5 s)"
        case .relaxed: return "Relaxed (3.0 s)"
        case .patient: return "Patient (5.0 s)"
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
