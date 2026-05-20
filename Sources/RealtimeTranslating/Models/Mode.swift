import Foundation

/// What the app does with a finished utterance.
enum Mode: String, CaseIterable, Codable {
    /// Transcribe only. Paste the original text on hotkey release; no Ollama call.
    case transcribe
    /// Transcribe and translate. Paste the translation on hotkey release.
    case translate

    var displayName: String {
        switch self {
        case .transcribe: return "Transcribe only"
        case .translate:  return "Transcribe + Translate"
        }
    }
}
