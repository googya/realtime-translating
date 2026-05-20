import Foundation
import Speech
import AVFoundation

/// On-device speech recognition wrapper. Supports a pinned locale or
/// auto-detect between zh-CN and en-US (whichever yields confident text first wins).
final class SpeechService {
    struct Partial {
        let text: String
        let locale: String
        let isFinal: Bool
    }

    /// Called on the main thread with partial transcripts.
    var onPartial: ((Partial) -> Void)?

    private var activeRecognizers: [Lane] = []

    /// Begin a session. `preferred == .auto` runs zh + en in parallel; otherwise a single recognizer.
    func start(preferred: Language) throws {
        stop()

        let locales: [Language] = preferred == .auto
            ? [.zhHans, .en]
            : [preferred]

        for lang in locales {
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: lang.localeIdentifier)),
                  recognizer.isAvailable else {
                NSLog("SpeechService: recognizer unavailable for \(lang.localeIdentifier)")
                continue
            }
            recognizer.defaultTaskHint = .dictation

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }

            let lane = Lane(recognizer: recognizer, request: request, locale: lang.localeIdentifier)
            lane.task = recognizer.recognitionTask(with: request) { [weak self, weak lane] result, error in
                guard let self = self, let lane = lane else { return }
                if let error = error {
                    NSLog("SpeechService(\(lane.locale)): \(error.localizedDescription)")
                    return
                }
                guard let result = result else { return }
                let text = result.bestTranscription.formattedString
                let isFinal = result.isFinal
                DispatchQueue.main.async {
                    self.handlePartial(text: text, locale: lane.locale, isFinal: isFinal)
                }
            }

            activeRecognizers.append(lane)
        }

        if activeRecognizers.isEmpty {
            throw NSError(domain: "SpeechService", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "No speech recognizers available"])
        }
    }

    /// Feed an audio buffer into every active recognizer.
    func append(_ buffer: AVAudioPCMBuffer) {
        for lane in activeRecognizers {
            lane.request.append(buffer)
        }
    }

    /// Finalize and tear down recognizers.
    func stop() {
        for lane in activeRecognizers {
            lane.request.endAudio()
            lane.task?.cancel()
        }
        activeRecognizers.removeAll()
        winnerLocale = nil
        emittedFinalForWinner = false
    }

    // MARK: - Auto-detect arbitration

    private var winnerLocale: String?
    private var emittedFinalForWinner = false

    private func handlePartial(text: String, locale: String, isFinal: Bool) {
        // Single-lane case: just emit.
        if activeRecognizers.count == 1 {
            onPartial?(Partial(text: text, locale: locale, isFinal: isFinal))
            return
        }

        // Auto-detect: the first lane to produce non-empty text wins;
        // subsequent partials from other lanes are dropped.
        if winnerLocale == nil {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                winnerLocale = locale
            }
        }

        guard winnerLocale == locale else { return }
        if isFinal {
            if emittedFinalForWinner { return }
            emittedFinalForWinner = true
        }
        onPartial?(Partial(text: text, locale: locale, isFinal: isFinal))
    }

    /// Request user authorization. Calls back on the main thread.
    static func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                completion(status == .authorized)
            }
        }
    }

    private final class Lane {
        let recognizer: SFSpeechRecognizer
        let request: SFSpeechAudioBufferRecognitionRequest
        let locale: String
        var task: SFSpeechRecognitionTask?

        init(recognizer: SFSpeechRecognizer, request: SFSpeechAudioBufferRecognitionRequest, locale: String) {
            self.recognizer = recognizer
            self.request = request
            self.locale = locale
        }
    }
}
