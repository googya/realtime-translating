import AppKit
import AVFoundation
import Speech
import Combine

/// Wires every module together. Owned by AppDelegate.
@MainActor
final class AppController {
    private let state = TranslationState()
    private lazy var hud: HUDWindow = HUDWindow(state: state)
    private let menu = MenuBarController()
    private let hotkey = HotkeyMonitor()
    private let audio = AudioCapture()
    private let speech = SpeechService()
    private let translator = TranslatorService()
    private let settings = Settings.shared
    private let history = HistoryStore.shared
    private let historyWindow = HistoryWindowController()
    private var settingsObserver: AnyCancellable?

    /// Debounce token for translation requests while partials stream in.
    private var translationDebounce: DispatchWorkItem?
    /// Last source text we sent to the translator, to avoid duplicate calls.
    private var lastTranslatedSource: String = ""
    /// Locale of the winning STT lane (empty until detected).
    private var detectedLocale: String = ""

    func start() {
        requestPermissions()
        wireHotkey()
        wireSpeech()
        wireAudio()
        wireMenu()
        menu.setStatus("")
        // Warm the model catalog so the first menu open already has data.
        OllamaCatalog.shared.refresh(baseURL: settings.ollamaURL)
    }

    func stop() {
        endListening(injectPaste: false)
        hotkey.stop()
    }

    // MARK: - Permission handshakes

    private func requestPermissions() {
        // Microphone (AVCaptureDevice authorization).
        AVCaptureDevice.requestAccess(for: .audio) { _ in }

        // Speech recognition.
        SpeechService.requestAuthorization { granted in
            if !granted {
                NSLog("Speech recognition not authorized.")
            }
        }

        // Accessibility (CGEventTap + Cmd-V synthesis). Prompts via system if not yet granted.
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)

        // Start the hotkey tap after the prompt; will silently fail if access not granted yet.
        hotkey.start()
    }

    // MARK: - Wiring

    private func wireHotkey() {
        hotkey.kind = settings.hotkey
        hotkey.onEvent = { [weak self] event in
            guard let self = self else { return }
            switch event {
            case .pressed:  self.beginListening()
            case .released: self.endListening(injectPaste: self.settings.pasteOnRelease)
            }
        }
        // Track hotkey changes from the menu and update the monitor live.
        settingsObserver = settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                self.hotkey.kind = self.settings.hotkey
            }
    }

    private func wireMenu() {
        menu.onShowHistory = { [weak self] in
            self?.historyWindow.show()
        }
    }

    private func wireAudio() {
        audio.onBuffer = { [weak self] buffer, _ in
            self?.speech.append(buffer)
        }
        audio.onLevel = { [weak self] level in
            self?.state.level = level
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

    // MARK: - Session lifecycle

    private func beginListening() {
        guard !state.isListening else { return }
        state.reset()
        state.isListening = true
        detectedLocale = ""
        lastTranslatedSource = ""

        do {
            try speech.start(preferred: settings.sourceLanguage)
            try audio.start()
        } catch {
            NSLog("beginListening failed: \(error.localizedDescription)")
            state.isListening = false
            return
        }

        hud.show()
        menu.setStatus("● rec")
    }

    private func endListening(injectPaste: Bool) {
        guard state.isListening else { return }
        state.isListening = false

        audio.stop()
        speech.stop()
        translationDebounce?.cancel()
        translationDebounce = nil

        // One last translation pass on whatever we ended up with.
        let finalSource = state.sourceText
        if !finalSource.isEmpty, finalSource != lastTranslatedSource {
            lastTranslatedSource = finalSource
            runTranslation(text: finalSource, completion: { [weak self] finalText in
                guard let self = self else { return }
                if injectPaste, !finalText.isEmpty {
                    PasteInjector.paste(finalText)
                }
                self.recordHistory(source: finalSource, translation: finalText)
                self.finishHUDAfterDelay()
            })
        } else {
            let finalText = state.translatedText
            if injectPaste, !finalText.isEmpty {
                PasteInjector.paste(finalText)
            }
            recordHistory(source: finalSource, translation: finalText)
            finishHUDAfterDelay()
        }

        menu.setStatus("")
    }

    private func recordHistory(source: String, translation: String) {
        let trimmedSrc = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDst = translation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSrc.isEmpty, !trimmedDst.isEmpty else { return }
        let src = resolveSourceLanguage()
        let dst = settings.effectiveTarget(forDetected: src)
        history.append(HistoryEntry(
            sourceLanguage: src,
            targetLanguage: dst,
            sourceText: trimmedSrc,
            translatedText: trimmedDst
        ))
    }

    private func finishHUDAfterDelay() {
        // Linger briefly so the user sees the final translation.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.hud.hide()
        }
    }

    // MARK: - Translation orchestration

    private func scheduleTranslation(final: Bool) {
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

        // Reset the bottom line at the start of a fresh translation.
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
        if settings.sourceLanguage != .auto {
            return settings.sourceLanguage
        }
        // Derive from detected locale prefix.
        switch detectedLocale.prefix(2) {
        case "zh": return .zhHans
        case "en": return .en
        case "ja": return .ja
        case "ko": return .ko
        default:   return .en
        }
    }
}
