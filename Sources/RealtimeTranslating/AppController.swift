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
        audio.onBuffer = { [weak self] buffer, _ in
            guard let self = self else { return }
            switch self.settings.recognitionEngine {
            case .apple:   self.speech.append(buffer)
            case .whisper: Task { @MainActor in self.whisper.append(buffer) }
            }
        }
        audio.onLevel = { [weak self] level in
            self?.state.level = level
        }
        audio.onSilentStartup = { [weak self] message in
            self?.showDiagnosticAlert(message)
        }
    }

    private func wireWhisper() {
        whisper.onPartial = { [weak self] partial in
            guard let self = self else { return }
            self.state.sourceText = partial.text
            if partial.isFinal {
                // Whisper doesn't tell us language; fall back to settings.
                self.detectedLocale = self.settings.sourceLanguage == .auto
                    ? "en"
                    : String(self.settings.sourceLanguage.localeIdentifier.prefix(2))
                self.state.detectedSourceCode = self.detectedLocale
            }
            self.scheduleTranslation(final: partial.isFinal)
        }
        whisper.onStatus = { [weak self] status in
            self?.state.engineStatus = status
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
        logAuthorizationStatuses()
        state.clearLive()
        state.isListening = true
        detectedLocale = ""
        lastTranslatedSource = ""

        // Order matters: start the AVAudioEngine first so it's already producing
        // buffers when the SFSpeechRecognizer task is created. Creating the task
        // before audio is flowing makes Apple's internal VAD fire 1110 ("no
        // speech detected") almost immediately, which then poisons every retry.
        do {
            try audio.start()
        } catch {
            DebugLog.write("beginListening: audio.start failed: \(error.localizedDescription)")
            state.isListening = false
            return
        }

        // Give the audio engine ~200 ms to start producing buffers, then create
        // the recognition tasks.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self = self, self.state.isListening else { return }
            switch self.settings.recognitionEngine {
            case .apple:
                do {
                    try self.speech.start(
                        preferred: self.settings.sourceLanguage,
                        useServer: self.settings.useServerSpeech,
                        addsPunctuation: self.settings.addsPunctuation,
                        contextualStrings: self.settings.contextualStringsList
                    )
                } catch {
                    DebugLog.write("beginListening: speech.start failed: \(error.localizedDescription)")
                    self.audio.stop()
                    self.state.isListening = false
                }
            case .whisper:
                Task { @MainActor in
                    do {
                        try await self.whisper.loadModel(self.settings.whisperModel)
                        guard self.state.isListening else { return }
                        let lang = self.settings.sourceLanguage == .auto
                            ? "auto"
                            : String(self.settings.sourceLanguage.localeIdentifier.prefix(2))
                        self.whisper.start(preferredLanguage: lang)
                    } catch {
                        DebugLog.write("beginListening: whisper.loadModel failed: \(error.localizedDescription)")
                        self.audio.stop()
                        self.state.isListening = false
                    }
                }
            }
        }

        menu.setStatus("● rec")
    }

    private func endListening() {
        guard state.isListening else { return }
        state.isListening = false

        audio.stop()
        switch settings.recognitionEngine {
        case .apple:
            speech.stop()
        case .whisper:
            Task { @MainActor in await whisper.stop() }
        }
        translationDebounce?.cancel()
        translationDebounce = nil

        let finalSource = state.sourceText

        switch settings.mode {
        case .transcribe:
            commitEntry(source: finalSource, translation: "")
        case .translate:
            if !finalSource.isEmpty, finalSource != lastTranslatedSource {
                lastTranslatedSource = finalSource
                runTranslation(text: finalSource) { [weak self] finalText in
                    self?.commitEntry(source: finalSource, translation: finalText)
                }
            } else {
                commitEntry(source: finalSource, translation: state.translatedText)
            }
        }

        menu.setStatus("")
    }

    /// Push a completed utterance into the persistent history store and clear the live row.
    /// In transcribe-only mode, `translation` may be empty.
    private func commitEntry(source: String, translation: String) {
        let trimmedSrc = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDst = translation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSrc.isEmpty else {
            state.clearLive()
            return
        }
        let src = resolveSourceLanguage()
        let dst = trimmedDst.isEmpty ? src : settings.effectiveTarget(forDetected: src)
        history.append(HistoryEntry(
            sourceLanguage: src,
            targetLanguage: dst,
            sourceText: trimmedSrc,
            translatedText: trimmedDst
        ))
        state.clearLive()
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
