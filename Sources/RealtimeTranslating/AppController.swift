import AppKit
import AVFoundation
import Speech
import Combine

/// Wires every module together. Owned by AppDelegate.
@MainActor
final class AppController {
    private let state = TranslationState()
    private let menu = MenuBarController()
    private let audio = AudioCapture()
    private lazy var systemAudio: SystemAudioCapture = SystemAudioCapture()
    private let speech = SpeechService()
    private let whisper = WhisperService()
    private let translator = TranslatorService()
    private let settings = Settings.shared
    private let history = HistoryStore.shared
    private lazy var mainWindow: MainWindowController = MainWindowController(
        state: state,
        onToggleListening: { [weak self] in self?.toggleListening() }
    )
    private lazy var historyWindow = HistoryWindowController()

    /// Debounce token for translation requests while partials stream in.
    private var translationDebounce: DispatchWorkItem?
    /// Last source text we sent to the translator, to avoid duplicate calls.
    private var lastTranslatedSource: String = ""
    /// Tracks the source text of the most recently committed utterance while
    /// it's still visible in the live row. Cleared when the user starts a new
    /// utterance (so we can wipe the stale translation underneath).
    private var lastCommittedDisplayedSource: String?
    /// Locale of the winning STT lane (empty until detected).
    private var detectedLocale: String = ""

    func start() {
        logAuthorizationStatuses()
        requestPermissions()
        wireSpeech()
        wireWhisper()
        wireAudio()
        wireMenu()
        menu.setStatus("")

        // Preload the Whisper model in the background if that's the chosen engine.
        if settings.recognitionEngine == .whisper {
            Task { try? await whisper.loadModel(settings.whisperModel) }
        }

        if settings.mode == .translate {
            OllamaCatalog.shared.refresh(baseURL: settings.ollamaURL)
        }

        mainWindow.show()
    }

    func stop() {
        if state.isListening {
            endListening()
        }
    }

    // MARK: - Permission handshakes

    private func requestPermissions() {
        // Speech can be requested at launch; the dialog comes through reliably.
        SpeechService.requestAuthorization { granted in
            DebugLog.write("Speech authorization callback: granted=\(granted)")
        }
        // Mic must be requested in response to a user click (Record button) on
        // macOS Sequoia, otherwise the dialog often never appears.
    }

    /// Requests microphone access if the status is .notDetermined.
    /// Calls `completion(true)` if the app is allowed to use the mic now,
    /// `completion(false)` otherwise.
    private func ensureMicAccess(completion: @escaping (Bool) -> Void) {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        DebugLog.write("ensureMicAccess: status=\(authString(status))")
        switch status {
        case .authorized:
            completion(true)
        case .denied, .restricted:
            showMicDeniedAlert()
            completion(false)
        case .notDetermined:
            // Activate the app first so the system dialog has a chance to surface.
            NSApp.activate(ignoringOtherApps: true)
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async {
                    DebugLog.write("AVCaptureDevice.requestAccess callback: granted=\(granted)")
                    completion(granted)
                    if !granted {
                        self.showMicDeniedAlert()
                    }
                }
            }
        @unknown default:
            completion(false)
        }
    }

    private func showMicDeniedAlert() {
        let alert = NSAlert()
        alert.messageText = "Microphone access required"
        alert.informativeText = "Realtime Translating needs microphone access to transcribe your speech. " +
            "Open System Settings → Privacy & Security → Microphone and enable Realtime Translating."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Dismiss")
        let response = alert.runModal()
        if response == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Wiring

    private func wireAudio() {
        let dispatch: (AVAudioPCMBuffer) -> Void = { [weak self] buffer in
            guard let self = self else { return }
            switch self.settings.recognitionEngine {
            case .apple:   self.speech.append(buffer)
            case .whisper: Task { @MainActor in self.whisper.append(buffer) }
            }
        }
        audio.onBuffer = { buffer, _ in dispatch(buffer) }
        audio.onLevel = { [weak self] level in self?.state.level = level }
        audio.onSilentStartup = { [weak self] message in
            self?.showDiagnosticAlert(message)
        }
        systemAudio.onBuffer = { buffer, _ in dispatch(buffer) }
        systemAudio.onLevel = { [weak self] level in
            // Show whichever source is louder so the waveform reflects both.
            guard let self = self else { return }
            if level > self.state.level { self.state.level = level }
        }
        systemAudio.onSilentStartup = { [weak self] message in
            self?.showDiagnosticAlert(message)
        }
    }

    private func wireWhisper() {
        whisper.onPartial = { [weak self] partial in
            guard let self = self else { return }
            // Whisper doesn't expose detected language; fall back to settings.
            self.detectedLocale = self.settings.sourceLanguage == .auto
                ? "en"
                : String(self.settings.sourceLanguage.localeIdentifier.prefix(2))
            self.state.detectedSourceCode = self.detectedLocale

            if partial.isFinal {
                // VAD detected end of utterance — commit + translate this segment now.
                self.commitWhisperUtterance(source: partial.text)
            } else {
                // A new utterance is starting. Whatever translation is shown
                // in the live row is from the *previous* committed utterance —
                // clear it so the user doesn't see stale text under the new
                // source. runTranslation will refill it once VAD finalizes.
                if self.lastCommittedDisplayedSource != nil && partial.text != self.lastCommittedDisplayedSource {
                    self.state.translatedText = ""
                    self.lastCommittedDisplayedSource = nil
                }
                self.state.sourceText = partial.text
                self.scheduleTranslation(final: false)
            }
        }
        whisper.onStatus = { [weak self] status in
            self?.state.engineStatus = status
        }
    }

    /// Per-utterance commit for Whisper (called when VAD finalizes a segment).
    /// Translates if needed, writes to history, then clears the live row so the
    /// next utterance starts fresh.
    private func commitWhisperUtterance(source: String) {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        state.sourceText = trimmed
        translationDebounce?.cancel()
        translationDebounce = nil

        switch settings.mode {
        case .transcribe:
            commitEntry(source: trimmed, translation: "")
            lastTranslatedSource = ""
            lastCommittedDisplayedSource = trimmed
        case .translate:
            lastTranslatedSource = trimmed
            runTranslation(text: trimmed) { [weak self] finalText in
                guard let self = self else { return }
                self.commitEntry(source: trimmed, translation: finalText)
                self.lastTranslatedSource = ""
                self.lastCommittedDisplayedSource = trimmed
            }
        }
    }

    private func logAuthorizationStatuses() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let speech = SFSpeechRecognizer.authorizationStatus()
        DebugLog.write("Permissions: microphone=\(authString(mic)) speech=\(speechAuthString(speech))")
    }

    private func authString(_ s: AVAuthorizationStatus) -> String {
        switch s {
        case .notDetermined: return "notDetermined"
        case .restricted:    return "restricted"
        case .denied:        return "denied"
        case .authorized:    return "authorized"
        @unknown default:    return "unknown"
        }
    }

    private func speechAuthString(_ s: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch s {
        case .notDetermined: return "notDetermined"
        case .restricted:    return "restricted"
        case .denied:        return "denied"
        case .authorized:    return "authorized"
        @unknown default:    return "unknown"
        }
    }

    private func showDiagnosticAlert(_ message: String) {
        DebugLog.write("Diagnostic: \(message)")
        let alert = NSAlert()
        alert.messageText = "Microphone trouble"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Open Microphone Settings")
        alert.addButton(withTitle: "Dismiss")
        let response = alert.runModal()
        if response == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    private func wireSpeech() {
        speech.onPartial = { [weak self] partial in
            guard let self = self else { return }
            self.state.sourceText = partial.text
            if self.detectedLocale.isEmpty && !partial.text.isEmpty {
                self.detectedLocale = partial.locale
                self.state.detectedSourceCode = String(partial.locale.prefix(2))
            }
            self.scheduleTranslation(final: partial.isFinal)
        }
    }

    private func wireMenu() {
        menu.onShowHistory = { [weak self] in
            self?.historyWindow.show()
        }
        menu.onShowMainWindow = { [weak self] in
            self?.mainWindow.show()
        }
    }

    // MARK: - Public toggle (called from the UI button / space bar)

    func toggleListening() {
        if state.isListening {
            endListening()
        } else {
            ensureMicAccess { [weak self] granted in
                guard let self = self, granted else { return }
                self.beginListening()
            }
        }
    }

    // MARK: - Session lifecycle

    private func beginListening() {
        guard !state.isListening else { return }
        let t0 = CFAbsoluteTimeGetCurrent()
        DebugLog.write(String(format: "beginListening: T=0.000 (audioSource=%@, engine=%@)",
            settings.audioSource.rawValue, settings.recognitionEngine.rawValue))
        defer {
            DebugLog.write(String(format: "beginListening: T=%.3f returned", CFAbsoluteTimeGetCurrent() - t0))
        }
        logAuthorizationStatuses()
        state.clearLive()
        state.isListening = true
        detectedLocale = ""
        lastTranslatedSource = ""

        // Order matters: start the AVAudioEngine first so it's already producing
        // buffers when the SFSpeechRecognizer task is created. Creating the task
        // before audio is flowing makes Apple's internal VAD fire 1110 ("no
        // speech detected") almost immediately, which then poisons every retry.
        let wantsMic = settings.audioSource != .system
        let wantsSystem = settings.audioSource != .microphone
        if wantsMic {
            do {
                let s = CFAbsoluteTimeGetCurrent()
                try audio.start()
                DebugLog.write(String(format: "beginListening: mic.start took %.3f s", CFAbsoluteTimeGetCurrent() - s))
            } catch {
                DebugLog.write("beginListening: audio.start failed: \(error.localizedDescription)")
                state.isListening = false
                return
            }
        }
        if wantsSystem {
            Task { @MainActor [weak self] in
                guard let self = self, self.state.isListening else { return }
                let s = CFAbsoluteTimeGetCurrent()
                do {
                    try await self.systemAudio.start()
                    DebugLog.write(String(format: "beginListening: systemAudio.start took %.3f s", CFAbsoluteTimeGetCurrent() - s))
                } catch {
                    DebugLog.write(String(format: "beginListening: systemAudio.start FAILED after %.3f s: %@", CFAbsoluteTimeGetCurrent() - s, error.localizedDescription))
                    self.showDiagnosticAlert("System audio capture failed: \(error.localizedDescription). " +
                        "Grant Screen Recording permission in System Settings → Privacy & Security → Screen Recording.")
                }
            }
        }

        // Kick off the recognition task. Apple Speech needs a brief warmup
        // delay (otherwise SFSpeechRecognizer's internal VAD fires 1110 before
        // the AVAudioEngine produces any buffers); Whisper has no such issue,
        // so start it immediately.
        let startRecognition: () -> Void = { [weak self] in
            guard let self = self, self.state.isListening else { return }
            switch self.settings.recognitionEngine {
            case .apple:
                do {
                    let s = CFAbsoluteTimeGetCurrent()
                    try self.speech.start(
                        preferred: self.settings.sourceLanguage,
                        useServer: self.settings.useServerSpeech,
                        addsPunctuation: self.settings.addsPunctuation,
                        contextualStrings: self.settings.contextualStringsList
                    )
                    DebugLog.write(String(format: "beginListening: speech.start took %.3f s", CFAbsoluteTimeGetCurrent() - s))
                } catch {
                    DebugLog.write("beginListening: speech.start failed: \(error.localizedDescription)")
                    self.audio.stop()
                    Task { @MainActor in await self.systemAudio.stop() }
                    self.state.isListening = false
                }
            case .whisper:
                Task { @MainActor in
                    do {
                        let s = CFAbsoluteTimeGetCurrent()
                        try await self.whisper.loadModel(self.settings.whisperModel)
                        DebugLog.write(String(format: "beginListening: whisper.loadModel took %.3f s", CFAbsoluteTimeGetCurrent() - s))
                        guard self.state.isListening else { return }
                        let lang = self.settings.sourceLanguage == .auto
                            ? "auto"
                            : String(self.settings.sourceLanguage.localeIdentifier.prefix(2))
                        self.whisper.start(
                            preferredLanguage: lang,
                            endSilenceSeconds: self.settings.vadSilenceLength.seconds,
                            contextualHints: self.settings.contextualStringsList
                        )
                    } catch {
                        DebugLog.write("beginListening: whisper.loadModel failed: \(error.localizedDescription)")
                        self.audio.stop()
                        self.state.isListening = false
                    }
                }
            }
        }

        switch settings.recognitionEngine {
        case .apple:
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: startRecognition)
        case .whisper:
            startRecognition()
        }

        menu.setStatus("● rec")
    }

    private func endListening() {
        guard state.isListening else { return }
        state.isListening = false

        audio.stop()
        Task { @MainActor [weak self] in await self?.systemAudio.stop() }
        translationDebounce?.cancel()
        translationDebounce = nil

        switch settings.recognitionEngine {
        case .apple:
            speech.stop()
            // Apple still uses session-level commit (single source for the
            // whole press-to-talk session).
            let finalSource = state.sourceText
            switch settings.mode {
            case .transcribe:
                commitEntry(source: finalSource, translation: "")
                state.clearLive()
            case .translate:
                if !finalSource.isEmpty, finalSource != lastTranslatedSource {
                    lastTranslatedSource = finalSource
                    runTranslation(text: finalSource) { [weak self] finalText in
                        self?.commitEntry(source: finalSource, translation: finalText)
                        // For Apple Speech the session is over — clear the
                        // live row so the user sees a clean state.
                        self?.state.clearLive()
                    }
                } else {
                    commitEntry(source: finalSource, translation: state.translatedText)
                    state.clearLive()
                }
            }
        case .whisper:
            // VAD-based: each utterance was already committed as it ended.
            // whisper.stop() flushes any pending utterance via onPartial(isFinal: true),
            // which writes to history. After that completes, clear the live
            // row so the user doesn't see the same text twice (history + live).
            Task { @MainActor [weak self] in
                await self?.whisper.stop()
                self?.state.clearLive()
                self?.lastCommittedDisplayedSource = nil
            }
        }

        menu.setStatus("")
    }

    /// Push a completed utterance into the persistent history store.
    /// Does NOT clear the live row — that's the caller's responsibility, so
    /// each engine can choose when to wipe vs. keep showing the just-committed
    /// text. (Whisper keeps it visible until the next utterance starts, so
    /// translated text doesn't "flash by" the user.)
    /// In transcribe-only mode, `translation` may be empty.
    @discardableResult
    private func commitEntry(source: String, translation: String) -> Bool {
        let trimmedSrc = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDst = translation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSrc.isEmpty else { return false }
        let src = resolveSourceLanguage()
        let dst = trimmedDst.isEmpty ? src : settings.effectiveTarget(forDetected: src)
        let entry = HistoryEntry(
            sourceLanguage: src,
            targetLanguage: dst,
            sourceText: trimmedSrc,
            translatedText: trimmedDst
        )
        history.append(entry)
        if settings.autoWriteTranscriptLog {
            TranscriptLogger.shared.append(entry)
        }
        return true
    }

    // MARK: - Translation orchestration

    private func scheduleTranslation(final: Bool) {
        guard settings.mode == .translate else { return }

        let text = state.sourceText
        guard !text.isEmpty else { return }
        if text == lastTranslatedSource && !final { return }

        translationDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.lastTranslatedSource = text
            self.runTranslation(text: text, completion: nil)
        }
        translationDebounce = work
        let delay: TimeInterval = final ? 0 : 0.2
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func runTranslation(text: String, completion: ((String) -> Void)?) {
        let source = resolveSourceLanguage()
        let target = settings.effectiveTarget(forDetected: source)
        state.translatedText = ""

        translator.translate(
            text: text,
            from: source,
            to: target,
            baseURL: settings.ollamaURL,
            model: settings.ollamaModel
        ) { [weak self] chunk in
            guard let self = self else { return }
            if !chunk.token.isEmpty {
                self.state.translatedText.append(chunk.token)
            }
            if chunk.isDone {
                completion?(self.state.translatedText)
            }
        }
    }

    private func resolveSourceLanguage() -> Language {
        if settings.sourceLanguage != .auto { return settings.sourceLanguage }
        switch detectedLocale.prefix(2) {
        case "zh": return .zhHans
        case "en": return .en
        case "ja": return .ja
        case "ko": return .ko
        default:   return .en
        }
    }
}
