import Foundation
import AVFoundation
import WhisperKit

/// On-device OpenAI Whisper via WhisperKit (Core ML), VAD-segmented.
///
/// Pipeline:
///   1. AVAudioEngine pushes PCM buffers via `append(_:)`.
///   2. We resample to 16 kHz mono and split into 30 ms frames.
///   3. An RMS-energy VAD with hysteresis groups frames into utterances.
///      A short pre-roll ring buffer is prepended so word onsets aren't clipped.
///   4. When VAD sees ~750 ms of trailing silence (or the utterance hits the
///      hard cap), we transcribe that utterance once and emit `isFinal=true`.
///   5. During long utterances we also emit `isFinal=false` partials about
///      every second so the UI shows progress.
@MainActor
final class WhisperService {
    struct Partial {
        let text: String
        let locale: String
        let isFinal: Bool
    }

    var onPartial: ((Partial) -> Void)?
    var onStatus: ((String?) -> Void)?

    private var pipe: WhisperKit?
    private var loadedModel: WhisperModel?
    private var loadTask: Task<Void, Error>?

    // Session
    private var sessionActive = false
    private var preferredLanguage: String = "auto"

    // Audio
    private let targetSampleRate: Double = 16_000
    private let frameSamples = 480              // 30 ms @ 16 kHz
    private var leftover: [Float] = []

    // Pre-roll: keep last ~300 ms of pre-utterance audio so onsets aren't clipped
    private let prerollSamples = 4_800
    private var prerollRing: [Float] = []

    // Utterance state
    private var inUtterance = false
    private var utteranceBuffer: [Float] = []
    private var silentRunFrames = 0

    // Adaptive noise floor (EMA while not in utterance)
    private var noiseFloor: Float = 0.003
    private let speechMargin: Float = 2.5
    private let minThreshold: Float = 0.006

    // Hysteresis (frames of 30 ms)
    /// Leaky voicedness score: each voiced frame adds +1, each silent frame
    /// subtracts 1 (clamped at [0, scoreMax]). Trigger when ≥ startScore.
    /// This is more robust than "K consecutive voiced" against patchy speech
    /// (consonants, brief pauses inside words) while still rejecting isolated
    /// noise spikes.
    private let startScore = 4
    private let scoreMax = 8
    private var voicedScore = 0
    /// End-of-utterance silence threshold, in frames. Set by `start()`.
    private var endSilentFrames = 40            // default ~1.2 s, overridden per session
    private let maxUtteranceSeconds: Double = 60
    private let minUtteranceSeconds: Double = 0.25

    /// Don't finalize on normal silence until the utterance has accumulated
    /// at least this much *speech* (excluding the trailing silence).  Prevents
    /// every short pause from spawning a fragment commit; the utterance just
    /// keeps accumulating until enough has been said.
    private let minSpeechSeconds: Double = 2.0
    /// Hard cap on trailing silence relative to the user-configured threshold.
    /// Past this we finalize even short utterances (otherwise a brief "uh" at
    /// the start of a recording would never commit).
    private let silenceHardMultiplier: Double = 2.5
    /// Sentence-final punctuation snap: if the most recent partial transcription
    /// ends with .?!  AND we've seen at least this much trailing silence,
    /// enter pause-hold immediately (sentence is clearly done).
    private let punctuationSilenceSeconds: Double = 0.5
    private let punctuationMinSpeechSeconds: Double = 1.0
    private var lastPartialEndsSentence = false

    /// Extra silence (on top of the user-configured pause) before we actually
    /// commit. During this window, the utterance is "soft-paused": if voice
    /// resumes, the new audio appends to the existing buffer and the eventual
    /// final transcription is run over the merged audio. This both glues
    /// adjacent fragments together AND gives Whisper longer context, so it
    /// can correct earlier guesses.
    private let commitExtraHoldSeconds: Double = 2.0
    private var holdActive = false

    /// Cached prompt tokens built from `Settings.contextualStrings`. Whisper
    /// biases toward these terms (proper nouns, jargon) when decoding.
    private var cachedPromptTokens: [Int]?

    // Live partials during long utterances
    private let partialIntervalSamples = 16_000     // ~1 s of accumulated audio
    private var samplesSinceLastPartial = 0
    private var partialTask: Task<Void, Never>?
    private var partialInFlight = false

    // Outstanding final-transcribe tasks (so stop() can drain them)
    private var pendingFinals: [Task<Void, Never>] = []

    // Diagnostic: periodically log VAD stats while idle, so we can tell whether
    // we're failing to enter utterance vs. failing to finalize.
    private var diagFrameCounter = 0
    private var diagMaxRMS: Float = 0
    private var diagVoicedCount = 0

    // MARK: - Model lifecycle

    func loadModel(_ model: WhisperModel) async throws {
        if pipe != nil, loadedModel == model {
            onStatus?(nil)
            return
        }
        loadTask?.cancel()
        onStatus?("Loading \(model.displayName)…")
        DebugLog.write("Whisper: starting load of \(model.rawValue)")

        // If the model is already on disk, point WhisperKit at it directly so
        // it skips the (network-bound) HF metadata refresh. Otherwise let it
        // download.
        let localFolder = Self.locateLocalModelFolder(model)
        let tokenizerBase = Self.tokenizerBaseFolder()
        let config = WhisperKitConfig(
            model: model.rawValue,
            modelFolder: localFolder?.path,
            tokenizerFolder: tokenizerBase,
            verbose: false,
            logLevel: .error,
            prewarm: true,
            load: true,
            download: localFolder == nil
        )
        DebugLog.write("Whisper: loading \(model.rawValue) (local=\(localFolder?.path ?? "<network>"), tokenizer=\(tokenizerBase?.path ?? "<network>"))")

        let task = Task<Void, Error> {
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

    func start(
        preferredLanguage: String = "auto",
        endSilenceSeconds: Double = 1.2,
        contextualHints: [String] = []
    ) {
        guard !sessionActive else { return }
        sessionActive = true
        self.preferredLanguage = preferredLanguage
        // 30 ms per frame.
        self.endSilentFrames = max(4, Int((endSilenceSeconds * 1000.0 / 30.0).rounded()))
        self.cachedPromptTokens = encodePrompt(contextualHints)
        leftover.removeAll(keepingCapacity: true)
        prerollRing.removeAll(keepingCapacity: true)
        utteranceBuffer.removeAll(keepingCapacity: true)
        silentRunFrames = 0
        inUtterance = false
        voicedScore = 0
        samplesSinceLastPartial = 0
        partialInFlight = false
        lastPartialEndsSentence = false
        holdActive = false
        noiseFloor = 0.003
        pendingFinals.removeAll()
        DebugLog.write("Whisper: session start VAD (lang=\(preferredLanguage))")
    }

    func stop() async {
        guard sessionActive else { return }
        sessionActive = false
        partialTask?.cancel()
        partialTask = nil

        // Flush any open utterance synchronously so the UI gets a final.
        if !utteranceBuffer.isEmpty {
            let snapshot = utteranceBuffer
            utteranceBuffer.removeAll(keepingCapacity: true)
            inUtterance = false
            await transcribeAndEmitFinal(snapshot: snapshot)
        }

        // Drain any other in-flight finalize tasks.
        let outstanding = pendingFinals
        pendingFinals.removeAll()
        for t in outstanding { _ = await t.value }

        DebugLog.write("Whisper: session stop VAD")
    }

    func append(_ pcm: AVAudioPCMBuffer) {
        guard sessionActive else { return }
        var samples = Self.toMono16k(pcm: pcm, targetRate: targetSampleRate)
        if !leftover.isEmpty {
            samples.insert(contentsOf: leftover, at: 0)
            leftover.removeAll(keepingCapacity: true)
        }
        var i = 0
        while i + frameSamples <= samples.count {
            processFrame(Array(samples[i..<i+frameSamples]))
            i += frameSamples
        }
        if i < samples.count {
            leftover = Array(samples[i...])
        }
    }

    // MARK: - VAD

    private func processFrame(_ frame: [Float]) {
        let rms = Self.rms(frame)
        if !inUtterance {
            // Slow EMA — adapt to background noise during silence.
            noiseFloor = max(0.0008, noiseFloor * 0.95 + rms * 0.05)
        }
        let threshold = max(minThreshold, noiseFloor * speechMargin)
        let voiced = rms > threshold

        // Diagnostic: roughly every 2 s while idle, log VAD state.
        diagMaxRMS = max(diagMaxRMS, rms)
        if voiced { diagVoicedCount += 1 }
        diagFrameCounter += 1
        if diagFrameCounter >= 66 {  // ~2 s of frames
            if !inUtterance {
                DebugLog.write(String(format: "VAD idle: maxRMS=%.4f noiseFloor=%.4f threshold=%.4f voicedFrames=%d/%d score=%d",
                    diagMaxRMS, noiseFloor, threshold, diagVoicedCount, diagFrameCounter, voicedScore))
            }
            diagFrameCounter = 0
            diagMaxRMS = 0
            diagVoicedCount = 0
        }

        if !inUtterance {
            // Maintain pre-roll ring buffer of recent (silent) audio.
            prerollRing.append(contentsOf: frame)
            if prerollRing.count > prerollSamples {
                prerollRing.removeFirst(prerollRing.count - prerollSamples)
            }
            voicedScore = max(0, min(scoreMax, voicedScore + (voiced ? 1 : -1)))
            if voicedScore >= startScore {
                inUtterance = true
                silentRunFrames = 0
                samplesSinceLastPartial = 0
                utteranceBuffer.append(contentsOf: prerollRing)
                prerollRing.removeAll(keepingCapacity: true)
                DebugLog.write(String(format: "VAD: utterance START (noiseFloor=%.4f, threshold=%.4f, rms=%.4f, score=%d)", noiseFloor, threshold, rms, voicedScore))
                voicedScore = 0
            }
        } else {
            utteranceBuffer.append(contentsOf: frame)
            samplesSinceLastPartial += frameSamples
            if voiced {
                silentRunFrames = 0
                lastPartialEndsSentence = false
                holdActive = false   // speech resumed — un-pause and keep going
            } else {
                silentRunFrames += 1
            }

            let totalSec = Double(utteranceBuffer.count) / targetSampleRate
            let silenceSec = Double(silentRunFrames) * 0.030
            let speechSec = totalSec - silenceSec

            let pauseThreshold = Double(endSilentFrames) * 0.030
            let commitThreshold = pauseThreshold + commitExtraHoldSeconds
            let endedByLength = totalSec >= maxUtteranceSeconds

            if !holdActive {
                // Should we enter pause-hold? (Same conditions that used to
                // finalize directly — now they only soft-pause.)
                let pauseBySilence = silenceSec >= pauseThreshold
                    && speechSec >= minSpeechSeconds
                let pauseByPunctuation = lastPartialEndsSentence
                    && silenceSec >= punctuationSilenceSeconds
                    && speechSec >= punctuationMinSpeechSeconds
                let pauseByLongSilence = silenceSec >= pauseThreshold * silenceHardMultiplier
                if pauseBySilence || pauseByPunctuation || pauseByLongSilence {
                    holdActive = true
                }
            }

            // Finalize when we've held silently for long enough, OR if the
            // utterance hit the absolute length cap.
            if endedByLength || (holdActive && silenceSec >= commitThreshold) {
                DebugLog.write(String(format: "VAD: utterance END (totalSec=%.2f speechSec=%.2f silenceSec=%.2f reason=%@)",
                    totalSec, speechSec, silenceSec, endedByLength ? "maxLen" : "hold+silence"))
                finalizeCurrentUtterance()
            } else if !holdActive && samplesSinceLastPartial >= partialIntervalSamples && !partialInFlight {
                // Only run live partials while actively speaking — not while
                // soft-paused (the buffer hasn't changed meaningfully).
                emitLivePartial()
            }
        }
    }

    private func finalizeCurrentUtterance() {
        let snapshot = utteranceBuffer
        utteranceBuffer.removeAll(keepingCapacity: true)
        inUtterance = false
        silentRunFrames = 0
        voicedScore = 0
        samplesSinceLastPartial = 0
        partialTask?.cancel()
        partialTask = nil
        partialInFlight = false
        holdActive = false
        lastPartialEndsSentence = false

        let task: Task<Void, Never> = Task { [weak self] in
            guard let self = self else { return }
            await self.transcribeAndEmitFinal(snapshot: snapshot)
        }
        pendingFinals.append(task)
    }

    private func emitLivePartial() {
        samplesSinceLastPartial = 0
        partialInFlight = true
        let snapshot = utteranceBuffer
        partialTask?.cancel()
        partialTask = Task { [weak self] in
            await self?.transcribeAndEmitPartial(snapshot: snapshot)
            await MainActor.run { self?.partialInFlight = false }
        }
    }

    private func transcribeAndEmitFinal(snapshot: [Float]) async {
        guard let pipe = pipe, !snapshot.isEmpty else { return }
        if Double(snapshot.count) / targetSampleRate < minUtteranceSeconds { return }

        var options = DecodingOptions()
        if preferredLanguage != "auto" { options.language = preferredLanguage }
        options.skipSpecialTokens = true
        options.withoutTimestamps = true
        // Avoid Whisper's overly-aggressive "no speech" suppression — we
        // already gate on VAD so we'd rather get a possibly-wrong transcript
        // than silently drop valid audio.
        options.noSpeechThreshold = 0.95
        // Disable prompt-token biasing for now while we debug empty outputs;
        // the technical vocab hints may be confusing the decoder on
        // conversational speech.
        // if let prompt = cachedPromptTokens, !prompt.isEmpty {
        //     options.promptTokens = prompt
        // }

        do {
            let results = try await pipe.transcribe(audioArray: snapshot, decodeOptions: options)
            let text = results.map { $0.text }
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let stats = Self.bufferStats(snapshot)
            DebugLog.write(String(format: "Whisper: transcribe(final) -> \"%@\" (samples=%d, durSec=%.2f, peak=%.3f, rms=%.4f)",
                text, snapshot.count, Double(snapshot.count)/targetSampleRate, stats.peak, stats.rms))
            if text.isEmpty || Self.isLikelyHallucination(text) {
                DebugLog.write("Whisper: final dropped (empty or hallucination)")
                return
            }
            onPartial?(Partial(text: text, locale: "auto", isFinal: true))
        } catch {
            DebugLog.write("Whisper: transcribe(final) error \(error)")
        }
    }

    private func transcribeAndEmitPartial(snapshot: [Float]) async {
        guard let pipe = pipe, !snapshot.isEmpty else { return }
        var options = DecodingOptions()
        if preferredLanguage != "auto" { options.language = preferredLanguage }
        options.skipSpecialTokens = true
        options.withoutTimestamps = true
        // Avoid Whisper's overly-aggressive "no speech" suppression — we
        // already gate on VAD so we'd rather get a possibly-wrong transcript
        // than silently drop valid audio.
        options.noSpeechThreshold = 0.95
        // Disable prompt-token biasing for now while we debug empty outputs;
        // the technical vocab hints may be confusing the decoder on
        // conversational speech.
        // if let prompt = cachedPromptTokens, !prompt.isEmpty {
        //     options.promptTokens = prompt
        // }

        do {
            let results = try await pipe.transcribe(audioArray: snapshot, decodeOptions: options)
            if Task.isCancelled { return }
            let text = results.map { $0.text }
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return }
            lastPartialEndsSentence = Self.endsWithSentenceTerminator(text)
            onPartial?(Partial(text: text, locale: "auto", isFinal: false))
        } catch {
            DebugLog.write("Whisper: transcribe(partial) error \(error)")
        }
    }

    /// Root for HubApi's `models/<repo>` layout. Pointing tokenizerFolder
    /// here lets WhisperKit find `openai/whisper-large-v3/tokenizer.json` and
    /// skip the network round-trip.
    private static func tokenizerBaseFolder() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let base = home.appendingPathComponent("Documents/huggingface")
        let tokenizer = base.appendingPathComponent("models/openai/whisper-large-v3/tokenizer.json")
        return FileManager.default.fileExists(atPath: tokenizer.path) ? base : nil
    }

    /// Check the standard WhisperKit cache for a fully-present model directory.
    /// Returns nil if any required subdir is missing (let WhisperKit download).
    private static func locateLocalModelFolder(_ model: WhisperModel) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let folder = home
            .appendingPathComponent("Documents/huggingface/models/argmaxinc/whisperkit-coreml")
            .appendingPathComponent(model.rawValue)
        let required = ["AudioEncoder.mlmodelc", "TextDecoder.mlmodelc", "MelSpectrogram.mlmodelc"]
        let fm = FileManager.default
        for sub in required {
            let p = folder.appendingPathComponent(sub).path
            if !fm.fileExists(atPath: p) { return nil }
        }
        return folder
    }

    /// Encode contextual hints into Whisper prompt tokens so the decoder
    /// biases toward this vocabulary. Returns nil if hints are empty or the
    /// tokenizer isn't available yet.
    private func encodePrompt(_ hints: [String]) -> [Int]? {
        guard !hints.isEmpty, let tokenizer = pipe?.tokenizer else { return nil }
        // Comma-separated phrase list, capped so Whisper's prompt budget
        // (~half the context window) isn't blown.
        let joined = hints.joined(separator: ", ")
        let raw = " " + joined.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = tokenizer.encode(text: raw)
            .filter { $0 < tokenizer.specialTokens.specialTokenBegin }
        // Whisper's prompt context is ~224 tokens; trim from the front so we
        // keep the most recent additions if the list is huge.
        let cap = 200
        return Array(tokens.suffix(cap))
    }

    private static func endsWithSentenceTerminator(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return false }
        // English + CJK sentence-final punctuation.
        return ".?!。？！".contains(last)
    }

    // MARK: - Utilities

    private static func bufferStats(_ buf: [Float]) -> (peak: Float, rms: Float) {
        var peak: Float = 0
        var sumSq: Float = 0
        for s in buf {
            let a = abs(s)
            if a > peak { peak = a }
            sumSq += s * s
        }
        let rms = buf.isEmpty ? 0 : (sumSq / Float(buf.count)).squareRoot()
        return (peak, rms)
    }

    private static func rms(_ frame: [Float]) -> Float {
        var sum: Float = 0
        for s in frame { sum += s * s }
        return (sum / Float(frame.count)).squareRoot()
    }

    /// Whisper hallucinates these short phrases on near-silence or noise.
    /// Drop them so they don't pollute the history.
    private static func isLikelyHallucination(_ text: String) -> Bool {
        var t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.trimmingCharacters(in: CharacterSet.punctuationCharacters)
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return true }
        let blacklist: Set<String> = [
            "you", "bye", "okay", "ok", "uh", "um", "hmm", "mm",
            "thank you", "thanks", "thanks for watching",
            "thanks for watching!", "thank you for watching",
            "subtitles by the amara.org community",
            "謝謝", "感謝您", "感謝觀看", "感谢观看",
            "ご視聴ありがとうございました", "ご視聴ありがとうございます",
        ]
        return blacklist.contains(t)
    }

    // MARK: - Audio conversion: input → 16 kHz mono Float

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
