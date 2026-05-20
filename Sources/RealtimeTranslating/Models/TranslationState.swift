import Foundation
import Combine

/// Drives the HUD. Updated by the pipeline; observed by SwiftUI views.
@MainActor
final class TranslationState: ObservableObject {
    /// Latest microphone RMS in [0, 1], smoothed externally for waveform.
    @Published var level: Float = 0
    /// Source-language transcript (Apple Speech partials).
    @Published var sourceText: String = ""
    /// Streaming translation tokens (Ollama).
    @Published var translatedText: String = ""
    /// Whether the HUD is in its "listening" state (Fn held).
    @Published var isListening: Bool = false
    /// Detected source-language code (e.g. "zh", "en"); empty until known.
    @Published var detectedSourceCode: String = ""

    func reset() {
        level = 0
        sourceText = ""
        translatedText = ""
        detectedSourceCode = ""
    }
}
