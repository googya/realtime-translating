import Foundation
import Combine

/// One completed utterance, shown as a row in the HUD transcript.
struct TranscriptEntry: Identifiable, Equatable {
    let id = UUID()
    let timestamp: Date
    let source: String
    let translation: String
    let sourceLanguage: Language
    let targetLanguage: Language
}

/// Drives the HUD. Updated by the pipeline; observed by SwiftUI views.
@MainActor
final class TranslationState: ObservableObject {
    /// Latest microphone RMS in [0, 1], smoothed externally for waveform.
    @Published var level: Float = 0
    /// Source-language transcript currently being spoken (Apple Speech partials).
    @Published var sourceText: String = ""
    /// Streaming translation tokens for the current utterance (Ollama).
    @Published var translatedText: String = ""
    /// Whether the HUD is in its "listening" state (hotkey held).
    @Published var isListening: Bool = false
    /// Detected source-language code (e.g. "zh", "en"); empty until known.
    @Published var detectedSourceCode: String = ""
    /// Most recent completed entries, oldest first. Capped to a small window.
    @Published var transcript: [TranscriptEntry] = []
    /// Non-nil while the engine is doing something the user should see
    /// (e.g. "Loading Whisper model…", "Downloading 800 MB…").
    @Published var engineStatus: String?

    /// How many recent entries the HUD scrollback shows.
    let maxTranscriptRows = 5

    /// Push a completed utterance into the transcript and clear the live row.
    /// Commits the current live row to the transcript. `target` may equal `source`
    /// in transcribe-only mode; `translatedText` may be empty.
    func commit(source: Language, target: Language) {
        let src = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let dst = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty else {
            clearLive()
            return
        }
        let entry = TranscriptEntry(
            timestamp: Date(),
            source: src,
            translation: dst,
            sourceLanguage: source,
            targetLanguage: target
        )
        var next = transcript
        next.append(entry)
        if next.count > maxTranscriptRows {
            next.removeFirst(next.count - maxTranscriptRows)
        }
        transcript = next
        clearLive()
    }

    /// Reset the live row but keep the transcript intact.
    func clearLive() {
        sourceText = ""
        translatedText = ""
        detectedSourceCode = ""
        level = 0
    }

    /// Hard reset (e.g. when user clears HUD).
    func reset() {
        clearLive()
        transcript = []
    }
}
