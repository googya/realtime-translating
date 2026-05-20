import Foundation
import Speech
import AVFoundation

/// On-device speech recognition wrapper.
///
/// Lifecycle for each lane:
///
/// - `start()` creates the lane and immediately begins a recognition task.
/// - Buffers from the audio engine are appended directly to the active request.
/// - When a task ends:
///     - `isFinal=true` with content → committedText grows; restart immediately
///       to support long (> 60 s) speech.
///     - `isFinal=true` with empty content OR error 1110 → restart after a 1 s
///       cooldown. This lets short pauses recover automatically without hot
///       looping when the user is silent.
///     - other errors → restart after a 2 s cooldown.
///     - cancellation / shutdown → don't restart.
///
/// `preferred == .auto` runs zh + en in parallel. Whichever lane produces
/// non-empty text first wins; partials from the other lane are dropped.
final class SpeechService {
    struct Partial {
        let text: String
        let locale: String
        let isFinal: Bool
    }

    /// Called on the main thread with partial transcripts.
    var onPartial: ((Partial) -> Void)?

    private var activeRecognizers: [Lane] = []
    private var sessionActive = false
    private var useServer = false
    private var addsPunctuation = true
    private var contextualStrings: [String] = []

    func start(preferred: Language, useServer: Bool, addsPunctuation: Bool, contextualStrings: [String] = []) throws {
        stop()
        sessionActive = true
        self.useServer = useServer
        self.addsPunctuation = addsPunctuation
        self.contextualStrings = contextualStrings

        let locales: [Language] = preferred == .auto
            ? [.zhHans, .en]
            : [preferred]

        for lang in locales {
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: lang.localeIdentifier)),
                  recognizer.isAvailable else {
                DebugLog.write("SpeechService: recognizer unavailable for \(lang.localeIdentifier)")
                continue
            }
            recognizer.defaultTaskHint = .dictation
            let lane = Lane(recognizer: recognizer, locale: lang.localeIdentifier, owner: self)
            lane.beginSegment()
            activeRecognizers.append(lane)
        }

        if activeRecognizers.isEmpty {
            sessionActive = false
            throw NSError(domain: "SpeechService", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "No speech recognizers available"])
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        for lane in activeRecognizers {
            lane.append(buffer)
        }
    }

    func stop() {
        sessionActive = false
        for lane in activeRecognizers {
            lane.shutdown()
        }
        activeRecognizers.removeAll()
        winnerLocale = nil
        emittedFinalForWinner = false
    }

    static func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async { completion(status == .authorized) }
        }
    }

    // MARK: - Auto-detect arbitration

    private var winnerLocale: String?
    private var emittedFinalForWinner = false

    fileprivate func emit(text: String, locale: String, isFinal: Bool) {
        let preview = text.count > 60 ? String(text.prefix(60)) + "…" : text
        DebugLog.write("Speech(\(locale)) partial isFinal=\(isFinal) text=\"\(preview)\"")

        if activeRecognizers.count == 1 {
            DispatchQueue.main.async { [weak self] in
                self?.onPartial?(Partial(text: text, locale: locale, isFinal: isFinal))
            }
            return
        }
        if winnerLocale == nil {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                winnerLocale = locale
                DebugLog.write("Speech: winner lane = \(locale)")
            }
        }
        guard winnerLocale == locale else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onPartial?(Partial(text: text, locale: locale, isFinal: isFinal))
        }
    }

    fileprivate var isSessionActive: Bool { sessionActive }
    fileprivate var sessionUseServer: Bool { useServer }
    fileprivate var sessionAddsPunctuation: Bool { addsPunctuation }
    fileprivate var sessionContextualStrings: [String] { contextualStrings }

    // MARK: - Lane

    fileprivate final class Lane {
        let recognizer: SFSpeechRecognizer
        let locale: String
        weak var owner: SpeechService?

        private var request: SFSpeechAudioBufferRecognitionRequest?
        private var task: SFSpeechRecognitionTask?
        /// Concatenated text from all finalized previous segments.
        private var committedText: String = ""
        /// Longest segment text seen in the current task. Used to detect
        /// when SFSpeechRecognizer internally resets its utterance (which
        /// happens silently during long speech and would otherwise lose text).
        private var longestSegmentSeen: String = ""
        /// True while we're tearing down on purpose (stop()), so we don't restart.
        private var shuttingDown = false

        init(recognizer: SFSpeechRecognizer, locale: String, owner: SpeechService) {
            self.recognizer = recognizer
            self.locale = locale
            self.owner = owner
        }

        func append(_ buffer: AVAudioPCMBuffer) {
            // Buffers only matter when a task is running. If we're between
            // segments (cooldown after an error), they're harmlessly dropped.
            request?.append(buffer)
        }

        func beginSegment() {
            guard let owner = owner, owner.isSessionActive, !shuttingDown else { return }
            guard request == nil else { return } // already running
            DebugLog.write("Speech(\(locale)) beginSegment (committedText.count=\(committedText.count))")

            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition {
                req.requiresOnDeviceRecognition = !owner.sessionUseServer
            }
            if #available(macOS 13.0, *) {
                req.addsPunctuation = owner.sessionAddsPunctuation
            }
            if !owner.sessionContextualStrings.isEmpty {
                req.contextualStrings = owner.sessionContextualStrings
            }
            self.request = req
            self.task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                self?.handle(result: result, error: error)
            }
        }

        private func handle(result: SFSpeechRecognitionResult?, error: Error?) {
            if let result = result {
                let segment = result.bestTranscription.formattedString
                let trimmedSegment = segment.trimmingCharacters(in: .whitespacesAndNewlines)

                // Detect silent recognizer reset.
                //
                // SFSpeechRecognizer's bestTranscription is the recognizer's
                // current "best guess" for the active utterance. On long
                // recordings it silently rolls to a new utterance without
                // firing isFinal=true; the text just replaces wholesale.
                //
                // Heuristic: if the new segment doesn't share a meaningful
                // prefix with the longest one we've seen, and it isn't simply
                // an extension/refinement of it, it's a reset and we must
                // promote the longest version before it's overwritten.
                if !longestSegmentSeen.isEmpty,
                   !trimmedSegment.isEmpty,
                   isResetFrom(longest: longestSegmentSeen, candidate: trimmedSegment) {
                    // Before appending, make sure longestSegmentSeen isn't
                    // already substantially present at the end of committedText.
                    // Apple's recognizer keeps re-interpreting the same audio
                    // with slightly longer versions of the same text, and naive
                    // appends would multiply the duplication.
                    if isAlreadyAtTail(of: committedText, candidate: longestSegmentSeen) {
                        DebugLog.write("Speech(\(locale)) reset: skip promote (\(longestSegmentSeen.count) chars already at tail)")
                    } else {
                        DebugLog.write("Speech(\(locale)) recognizer reset: promoting \(longestSegmentSeen.count) chars (\"\(longestSegmentSeen.prefix(40))…\")")
                        committedText = combine(committedText: committedText, segment: longestSegmentSeen)
                    }
                    longestSegmentSeen = trimmedSegment
                } else if trimmedSegment.count > longestSegmentSeen.count {
                    longestSegmentSeen = trimmedSegment
                }

                let combined = combine(committedText: committedText, segment: segment)
                owner?.emit(text: combined, locale: locale, isFinal: result.isFinal)

                if result.isFinal {
                    DebugLog.write("Speech(\(locale)) FINAL segment=\"\(trimmedSegment.prefix(60))\" len=\(trimmedSegment.count)")
                    request?.endAudio()
                    request = nil
                    task = nil

                    if !trimmedSegment.isEmpty {
                        committedText = combined
                        longestSegmentSeen = ""
                        scheduleRestart(after: 0.1)
                    } else if !longestSegmentSeen.isEmpty {
                        // Final fired with empty content but we had captured
                        // text earlier — preserve it.
                        committedText = combine(committedText: committedText, segment: longestSegmentSeen)
                        longestSegmentSeen = ""
                        DebugLog.write("Speech(\(locale)) empty final but kept \(committedText.count) committed chars")
                    } else {
                        DebugLog.write("Speech(\(locale)) empty final — staying idle")
                    }
                    return
                }
            }

            if let error = error {
                let nsError = error as NSError
                request?.endAudio()
                request = nil
                task = nil

                if shuttingDown || nsError.code == NSURLErrorCancelled {
                    return
                }

                if nsError.code == 1110 {
                    // No speech in the window. Don't auto-restart — that just
                    // makes 1110 fire again forever. User can press Record
                    // again to retry.
                    DebugLog.write("Speech(\(locale)) idle (no speech)")
                    return
                }

                DebugLog.write("Speech(\(locale)) task error: code=\(nsError.code) \(nsError.localizedDescription)")
            }
        }

        private func scheduleRestart(after delay: TimeInterval) {
            guard let owner = owner, owner.isSessionActive, !shuttingDown else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self = self, !self.shuttingDown else { return }
                guard let owner = self.owner, owner.isSessionActive else { return }
                self.beginSegment()
            }
        }

        func shutdown() {
            shuttingDown = true
            // Before tearing down, make sure the longest text we've seen in
            // this task is preserved as committedText. Without this, anything
            // captured before a silent recognizer reset would be lost on Stop.
            if !longestSegmentSeen.isEmpty {
                let merged = combine(committedText: committedText, segment: longestSegmentSeen)
                committedText = merged
                owner?.emit(text: merged, locale: locale, isFinal: true)
                longestSegmentSeen = ""
            }
            request?.endAudio()
            task?.cancel()
            request = nil
            task = nil
        }

        // MARK: Helpers

        /// True when `candidate` looks like a brand-new utterance rather than
        /// a prefix-revision of `longest`. Two conditions:
        ///   - candidate must be shorter than longest (otherwise it's an
        ///     extension/revision of the same utterance, even if it diverges)
        ///   - they must share less than half of the shorter side as common
        ///     prefix (5-char floor to ignore very short noise)
        private func isResetFrom(longest: String, candidate: String) -> Bool {
            guard candidate.count < longest.count else { return false }
            let commonLen = commonPrefixLength(longest, candidate)
            let minLen = min(longest.count, candidate.count)
            let needed = max(5, minLen / 2)
            return commonLen < needed
        }

        /// Returns true if `candidate` is largely contained in the tail of
        /// `text` (using normalized comparison). Used to skip redundant
        /// promotions of slightly-longer re-interpretations of the same audio.
        private func isAlreadyAtTail(of text: String, candidate: String) -> Bool {
            let lookback = min(text.count, max(120, candidate.count * 2))
            let tail = String(text.suffix(lookback))
            let normTail = normalize(tail)
            let normCandidate = normalize(candidate)
            guard normCandidate.count >= 4 else { return false }
            // Whole-string substring match → it's already in the tail.
            if normTail.contains(normCandidate) { return true }
            // Partial: if at least 90 % of candidate is already at the very
            // end of tail (i.e. candidate is a long prefix of new content
            // we already covered), treat as already there.
            let threshold = Int(Double(normCandidate.count) * 0.9)
            for cut in stride(from: normCandidate.count, through: threshold, by: -1) {
                if normTail.hasSuffix(String(normCandidate.prefix(cut))) {
                    return true
                }
            }
            return false
        }

        private func commonPrefixLength(_ a: String, _ b: String) -> Int {
            var count = 0
            for (x, y) in zip(a, b) {
                if x == y { count += 1 } else { break }
            }
            return count
        }

        private func combine(committedText: String, segment: String) -> String {
            if committedText.isEmpty { return segment }
            let trimmedSegment = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedSegment.isEmpty { return committedText }

            // Apple's recognizer often re-interprets a chunk of audio across
            // utterance boundaries. The newly promoted segment frequently
            // starts with words that already appear at the tail of committedText.
            // Find the largest overlap (up to 80 chars) and only append the
            // non-overlapping suffix.
            let deduped = stripLeadingOverlap(committedText: committedText, segment: trimmedSegment)
            if deduped.isEmpty { return committedText }

            if let c = committedText.last, c.isWhitespace { return committedText + deduped }
            if isCJK(deduped.first) || isCJK(committedText.last) {
                return committedText + deduped
            }
            return committedText + " " + deduped
        }

        /// Look at the last 80 chars of committedText and the first 80 chars of segment.
        /// Find the largest prefix of `segment` that already appears as a suffix of
        /// committedText (case-insensitive, punctuation-insensitive). Return the
        /// portion of `segment` that lies *after* the overlap. If no overlap >= 4
        /// chars is found, return the full segment.
        private func stripLeadingOverlap(committedText: String, segment: String) -> String {
            let tail = String(committedText.suffix(120))
            let head = String(segment.prefix(120))

            let normTail = normalize(tail)
            let normHead = normalize(head)

            // Try the longest prefix of head that matches a suffix of tail.
            // Walk down from min(head.count, tail.count) → 4.
            let maxOverlap = min(normHead.count, normTail.count)
            if maxOverlap < 4 { return segment }

            var bestOverlapNormChars = 0
            var i = maxOverlap
            while i >= 4 {
                let prefix = normHead.prefix(i)
                if normTail.hasSuffix(prefix) {
                    bestOverlapNormChars = i
                    break
                }
                i -= 1
            }
            if bestOverlapNormChars < 4 { return segment }

            // Map the normalized overlap length back to characters in the
            // original `segment`. Simplest approach: walk segment chars while
            // skipping over normalized-equivalent chars until we've consumed
            // `bestOverlapNormChars` normalized chars.
            var skipped = 0
            var idx = segment.startIndex
            while skipped < bestOverlapNormChars && idx < segment.endIndex {
                let ch = segment[idx]
                if shouldKeepInNormalization(ch) {
                    skipped += 1
                }
                idx = segment.index(after: idx)
            }
            return String(segment[idx...])
        }

        private func normalize(_ s: String) -> String {
            String(s.lowercased().unicodeScalars.filter { scalar in
                CharacterSet.alphanumerics.contains(scalar) || (0x4E00...0x9FFF).contains(scalar.value)
            })
        }

        private func shouldKeepInNormalization(_ ch: Character) -> Bool {
            ch.unicodeScalars.contains { scalar in
                CharacterSet.alphanumerics.contains(scalar) || (0x4E00...0x9FFF).contains(scalar.value)
            }
        }

        private func isCJK(_ ch: Character?) -> Bool {
            guard let ch = ch else { return false }
            return ch.unicodeScalars.contains { scalar in
                (0x4E00...0x9FFF).contains(scalar.value) ||
                (0x3040...0x30FF).contains(scalar.value) ||
                (0xAC00...0xD7AF).contains(scalar.value) ||
                (0x3400...0x4DBF).contains(scalar.value)
            }
        }
    }
}
