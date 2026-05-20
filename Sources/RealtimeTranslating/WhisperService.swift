import Foundation
import AVFoundation
import WhisperKit

/// On-device OpenAI Whisper via WhisperKit (Core ML).
///
/// Pipeline:
///   1. AVAudioEngine pushes 48 kHz PCM buffers via `append(_:)`.
///   2. We resample to 16 kHz mono Float and accumulate in `audioBuffer`.
///   3. Every `transcribeInterval` (~1.5 s) we copy the buffer and run
///      `WhisperKit.transcribe`, emitting the result as a partial.
///   4. On `stop()` we do one final pass with the complete buffer and emit
///      it with `isFinal=true`.
///
/// For very long recordings (> 60 s) we keep a sliding window of audio so the
/// per-tick transcription stays cheap. Older transcribed text is held in
/// `committedText` and concatenated to each new live transcription.
@MainActor
final class WhisperService {
    struct Partial {
        let text: String
        let locale: String
        let isFinal: Bool
    }

    var onPartial: ((Partial) -> Void)?
    /// Called on the main actor with status updates (loading model, downloading, ready, error).
    var onStatus: ((String?) -> Void)?

    private var pipe: WhisperKit?
    private var loadedModel: WhisperModel?
    private var loadTask: Task<Void, Error>?

    private var audioBuffer: [Float] = []          // 16 kHz mono samples
    private var committedText: String = ""         // text from already-rotated windows
    private var sessionActive = false
    private var transcriptionTask: Task<Void, Never>?
    private var isTranscribing = false
    private var preferredLanguage: String = "auto"

    /// Sliding window: keep this many seconds of audio in `audioBuffer`
    /// before committing the head into `committedText`.
    private let windowSeconds: Double = 25
    /// How often we re-run transcription while recording.
    private let transcribeInterval: TimeInterval = 1.5
    /// Whisper's input sample rate.
    private let targetSampleRate: Double = 16_000

    // MARK: - Model lifecycle

    /// Load (or download then load) the given Whisper model. Cached: a second
    /// call with the same model returns immediately.
    func loadModel(_ model: WhisperModel) async throws {
        if let existing = pipe, loadedModel == model {
            onStatus?(nil)
            return
        }

        // Cancel any in-flight load.
        loadTask?.cancel()

        onStatus?("Loading \(model.displayName)…")
        DebugLog.write("Whisper: starting load of \(model.rawValue)")

        let task = Task<Void, Error> {
            let config = WhisperKitConfig(
                model: model.rawValue,
                verbose: false,
                logLevel: .error,
                prewarm: true,
                load: true,
                download: true
            )
            let kit = try await WhisperKit(config)
            try Task.checkCancellation()
            await MainActor.run {
                self.pipe = kit
                self.loadedModel = model
                self.onStatus?(nil)
                DebugLog.write("Whisper: loaded \(model.rawValue)")
            }
        }
        loadTask = task
        do {
            try await task.value
        } catch {
            await MainActor.run {
                self.onStatus?("Failed to load model: \(error.localizedDescription)")
                DebugLog.write("Whisper: load failed: \(error)")
            }
            throw error
        }
    }

    // MARK: - Recording session

    func start(preferredLanguage: String = "auto") {
        guard !sessionActive else { return }
        sessionActive = true
        self.preferredLanguage = preferredLanguage
        audioBuffer.removeAll(keepingCapacity: true)
        committedText = ""
        isTranscribing = false
        startTranscriptionLoop()
        DebugLog.write("Whisper: session start (lang=\(preferredLanguage))")
    }

    func stop() async {
        guard sessionActive else { return }
        sessionActive = false
        transcriptionTask?.cancel()
        transcriptionTask = nil
        // Final pass with whatever audio we have.
        await transcribeOnce(final: true)
        DebugLog.write("Whisper: session stop")
    }

    /// Append one PCM buffer from the audio engine.
    func append(_ pcm: AVAudioPCMBuffer) {
        guard sessionActive else { return }
        let samples = Self.toMono16k(pcm: pcm, targetRate: targetSampleRate)
        audioBuffer.append(contentsOf: samples)
        trimWindowIfNeeded()
    }

    // MARK: - Streaming loop

    private func startTranscriptionLoop() {
        transcriptionTask = Task { [weak self] in
            guard let self = self else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(self.transcribeInterval * 1_000_000_000))
                if Task.isCancelled { break }
                await self.transcribeOnce(final: false)
            }
        }
    }

    /// Run a single transcription pass over the current `audioBuffer`.
    /// Emits the combined `committedText + result` as a partial (or final).
    private func transcribeOnce(final: Bool) async {
        guard let pipe = pipe else {
            if final { onPartial?(Partial(text: committedText, locale: "auto", isFinal: true)) }
            return
        }
        if isTranscribing && !final { return } // skip if previous tick still running
        guard !audioBuffer.isEmpty else {
            if final { onPartial?(Partial(text: committedText, locale: "auto", isFinal: true)) }
            return
        }

        isTranscribing = true
        defer { isTranscribing = false }

        let snapshot = audioBuffer
        var options = DecodingOptions()
        if preferredLanguage != "auto" {
            options.language = preferredLanguage
        }
        options.skipSpecialTokens = true
        options.withoutTimestamps = true

        do {
            let results = try await pipe.transcribe(audioArray: snapshot, decodeOptions: options)
            let text = results.map { $0.text }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            let combined = joinTexts(committed: committedText, current: text)
            await MainActor.run {
                self.onPartial?(Partial(text: combined, locale: "auto", isFinal: final))
            }
        } catch {
            DebugLog.write("Whisper: transcribe error \(error.localizedDescription)")
        }
    }

    /// Keep `audioBuffer` ≤ `windowSeconds` of audio. When we trim, the
    /// trimmed prefix's transcription is folded into `committedText` so the
    /// user-visible text keeps growing instead of jumping back.
    private func trimWindowIfNeeded() {
        let maxSamples = Int(targetSampleRate * windowSeconds)
        guard audioBuffer.count > maxSamples else { return }

        // Snapshot the portion we're about to drop and transcribe it
        // immediately to merge into committedText. We do this synchronously
        // (no Task) to keep state consistent — for typical windows this is
        // a single short call.
        let dropCount = audioBuffer.count - maxSamples
        let dropped = Array(audioBuffer.prefix(dropCount))
        audioBuffer.removeFirst(dropCount)

        Task { [weak self] in
            guard let self = self, let pipe = self.pipe else { return }
            do {
                let results = try await pipe.transcribe(audioArray: dropped)
                let text = results.map { $0.text }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    await MainActor.run {
                        self.committedText = self.joinTexts(committed: self.committedText, current: text)
                        DebugLog.write("Whisper: window-rotated, committedText now \(self.committedText.count) chars")
                    }
                }
            } catch {
                DebugLog.write("Whisper: window-rotate transcribe failed \(error)")
            }
        }
    }

    private func joinTexts(committed: String, current: String) -> String {
        if committed.isEmpty { return current }
        if current.isEmpty { return committed }
        if committed.hasSuffix(current) { return committed }
        if let last = committed.last, last.isWhitespace { return committed + current }
        return committed + " " + current
    }

    // MARK: - Audio conversion: 48 kHz / N channels → 16 kHz mono Float

    private static func toMono16k(pcm: AVAudioPCMBuffer, targetRate: Double) -> [Float] {
        guard let outFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetRate,
            channels: 1,
            interleaved: false
        ) else { return [] }
        guard let converter = AVAudioConverter(from: pcm.format, to: outFormat) else { return [] }

        let ratio = targetRate / pcm.format.sampleRate
        let outCapacity = AVAudioFrameCount(Double(pcm.frameLength) * ratio + 16)
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outCapacity) else { return [] }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: outBuf, error: &error) { _, statusPtr in
            if consumed {
                statusPtr.pointee = .endOfStream
                return nil
            }
            consumed = true
            statusPtr.pointee = .haveData
            return pcm
        }
        if status == .error {
            DebugLog.write("Whisper: AVAudioConverter error: \(error?.localizedDescription ?? "?")")
            return []
        }

        let frames = Int(outBuf.frameLength)
        guard let ptr = outBuf.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: ptr, count: frames))
    }
}
