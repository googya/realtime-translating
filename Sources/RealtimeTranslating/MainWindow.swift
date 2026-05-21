import AppKit
import SwiftUI
import AVFoundation
import Speech

/// Primary application window. Created once; subsequent calls to `show()`
/// just bring it forward.
@MainActor
final class MainWindowController {
    private var window: NSWindow?
    private let state: TranslationState
    private let onToggleListening: () -> Void

    init(state: TranslationState, onToggleListening: @escaping () -> Void) {
        self.state = state
        self.onToggleListening = onToggleListening
    }

    func show() {
        if let window = window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let root = MainView(
            state: state,
            onToggle: onToggleListening
        )
        let hosting = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: hosting)
        window.title = "Realtime Translating"
        window.setContentSize(NSSize(width: 720, height: 560))
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = false
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }
}

// MARK: - Top-level layout

struct MainView: View {
    @ObservedObject var state: TranslationState
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var history = HistoryStore.shared
    var onToggle: () -> Void

    @State private var showSettings = false
    @State private var micStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var speechStatus: SFSpeechRecognizerAuthorizationStatus = SFSpeechRecognizer.authorizationStatus()

    var body: some View {
        VStack(spacing: 0) {
            if permissionBannerVisible {
                permissionBanner
                Divider()
            }
            if let status = state.engineStatus {
                engineStatusBanner(status)
                Divider()
            }
            transcriptScroll
            Divider()
            controlBar
        }
        .frame(minWidth: 560, minHeight: 420)
        .background(Color(NSColor.windowBackgroundColor))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showSettings.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .popover(isPresented: $showSettings, arrowEdge: .bottom) {
                    SettingsPopover()
                }
                .help("Settings")
            }
        }
        .onAppear { refreshPermissions() }
    }

    // MARK: Transcript

    private var transcriptScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if history.entries.isEmpty && !state.isListening && state.sourceText.isEmpty {
                        emptyHint
                    }
                    // Oldest → newest, newest at the bottom (chat-style).
                    ForEach(history.entries.reversed()) { entry in
                        EntryRow(entry: entry)
                            .id(entry.id)
                    }
                    if state.isListening || !state.sourceText.isEmpty {
                        LiveRowCard(state: state)
                            .id("__live__")
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: state.sourceText) { _, _ in
                withAnimation(.linear(duration: 0.10)) {
                    proxy.scrollTo("__live__", anchor: .bottom)
                }
            }
            .onChange(of: history.entries.first?.id) { _, id in
                guard let id = id else { return }
                withAnimation { proxy.scrollTo(id, anchor: .bottom) }
            }
            .onChange(of: state.isListening) { _, listening in
                if listening {
                    withAnimation { proxy.scrollTo("__live__", anchor: .bottom) }
                }
            }
        }
    }

    private var emptyHint: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform")
                .font(.system(size: 44))
                .foregroundColor(.secondary)
            Text("Click Record and start talking")
                .font(.title3)
                .foregroundColor(.secondary)
            Text("Press Space to start/stop. Your transcripts appear here.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: 280, alignment: .center)
        .padding(.top, 60)
    }

    // MARK: Control bar

    private var controlBar: some View {
        HStack(spacing: 16) {
            HStack(spacing: 10) {
                Circle()
                    .fill(state.isListening ? Color.red : Color.secondary.opacity(0.45))
                    .frame(width: 9, height: 9)
                    .overlay(
                        Circle()
                            .stroke(Color.red.opacity(0.4), lineWidth: 2)
                            .scaleEffect(state.isListening ? 1.6 : 1.0)
                            .opacity(state.isListening ? 0 : 0.0)
                            .animation(state.isListening
                                       ? .easeOut(duration: 1.0).repeatForever(autoreverses: false)
                                       : .default,
                                       value: state.isListening)
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.isListening ? "Listening" : "Ready")
                        .font(.system(size: 13, weight: .semibold))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            Button {
                exportTranscriptFromMain()
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 15))
            }
            .buttonStyle(.borderless)
            .disabled(history.entries.isEmpty)
            .help("Export transcript as markdown")

            Button {
                confirmClearHistory()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15))
            }
            .buttonStyle(.borderless)
            .disabled(history.entries.isEmpty)
            .help("Clear all transcript history")

            WaveformView(level: state.level)
                .frame(width: 60, height: 28)
                .opacity(state.isListening ? 1.0 : 0.35)

            Button(action: onToggle) {
                ZStack {
                    Circle()
                        .fill(buttonColor)
                        .frame(width: 56, height: 56)
                        .shadow(color: buttonColor.opacity(0.4), radius: 6, y: 2)
                    Image(systemName: state.isListening ? "stop.fill" : "mic.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.white)
                }
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [])
            .help(state.isListening ? "Stop (Space)" : "Record (Space)")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var buttonColor: Color {
        state.isListening ? .red : .accentColor
    }

    private var subtitle: String {
        if state.isListening {
            let lang = state.detectedSourceCode.isEmpty ? "auto" : state.detectedSourceCode.uppercased()
            return "Recognizing (\(lang)) — press Space or click to stop"
        }
        switch settings.mode {
        case .transcribe: return "Click to start transcribing"
        case .translate:  return "Click to transcribe + translate to \(settings.targetLanguage.displayName)"
        }
    }

    // MARK: Transcript actions

    private func confirmClearHistory() {
        let alert = NSAlert()
        alert.messageText = "Clear all \(history.entries.count) transcript entries?"
        alert.informativeText = "Entries removed here are also gone from the in-app history. Daily markdown files in ~/Documents/RealtimeTranslating are untouched."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            history.clear()
        }
    }

    private func exportTranscriptFromMain() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmm"
        panel.nameFieldStringValue = "transcript-\(f.string(from: Date())).md"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let body = renderMarkdownForExport()
        try? body.data(using: .utf8)?.write(to: url, options: .atomic)
    }

    private func renderMarkdownForExport() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var out = "# Transcript export\n\n"
        for e in history.entries.reversed() {
            out += "## \(f.string(from: e.timestamp))\n\(e.sourceText)\n"
            if !e.translatedText.isEmpty && e.translatedText != e.sourceText {
                out += "\n> \(e.translatedText)\n"
            }
            out += "\n"
        }
        return out
    }

    // MARK: Permission banner

    private var permissionBannerVisible: Bool {
        micStatus == .denied || micStatus == .restricted ||
        speechStatus == .denied || speechStatus == .restricted
    }

    private var permissionBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(bannerTitle)
                    .font(.system(size: 13, weight: .semibold))
                Text("This app cannot transcribe without these permissions.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button("Open Settings") {
                openPrivacySettings()
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.12))
    }

    private var bannerTitle: String {
        if micStatus != .authorized && speechStatus != .authorized {
            return "Microphone and Speech Recognition access required"
        } else if micStatus != .authorized {
            return "Microphone access required"
        } else {
            return "Speech Recognition access required"
        }
    }

    private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    private func engineStatusBanner(_ status: String) -> some View {
        HStack(spacing: 12) {
            ProgressView()
                .scaleEffect(0.7)
            Text(status)
                .font(.system(size: 13, weight: .medium))
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color.accentColor.opacity(0.10))
    }

    private func refreshPermissions() {
        micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        speechStatus = SFSpeechRecognizer.authorizationStatus()
    }
}

// MARK: - Entry rows

private struct EntryRow: View {
    let entry: HistoryEntry
    @State private var copied = false

    private var hasTranslation: Bool {
        !entry.translatedText.isEmpty && entry.translatedText != entry.sourceText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                LangLabel(language: entry.sourceLanguage)
                if hasTranslation {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.secondary)
                    LangLabel(language: entry.targetLanguage, strong: true)
                }
                Spacer()
                Text(entry.timestamp, format: .dateTime.hour().minute().second())
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                Button {
                    let payload = hasTranslation ? entry.translatedText : entry.sourceText
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(payload, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { copied = false }
                } label: {
                    Image(systemName: copied ? "checkmark.circle.fill" : "doc.on.doc")
                        .foregroundColor(copied ? .green : .secondary)
                }
                .buttonStyle(.borderless)
                .help("Copy")
            }
            Text(entry.sourceText)
                .font(.system(size: 14))
                .foregroundColor(hasTranslation ? .secondary : .primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if hasTranslation {
                Text(entry.translatedText)
                    .font(.system(size: 14, weight: .medium))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

private struct LiveRowCard: View {
    @ObservedObject var state: TranslationState
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 7, height: 7)
                Text(state.isListening ? "Listening…" : "Stopped")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.accentColor)
                if !state.detectedSourceCode.isEmpty {
                    Text("·  \(state.detectedSourceCode.uppercased())")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            Text(state.sourceText.isEmpty ? "Speak into your microphone…" : state.sourceText)
                .font(.system(size: 15))
                .foregroundColor(state.sourceText.isEmpty ? .secondary : .primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if settings.mode == .translate && !state.translatedText.isEmpty {
                Text(state.translatedText)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(Color.accentColor.opacity(0.10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.accentColor.opacity(0.30), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

private struct LangLabel: View {
    let language: Language
    var strong: Bool = false

    private var code: String {
        switch language {
        case .en:     return "EN"
        case .zhHans: return "中"
        case .zhHant: return "繁"
        case .ja:     return "日"
        case .ko:     return "한"
        case .auto:   return "?"
        }
    }

    var body: some View {
        Text(code)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.secondary.opacity(strong ? 0.18 : 0.10)))
    }
}

// MARK: - Settings popover

private struct SettingsPopover: View {
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Settings")
                .font(.headline)

            Picker("Audio source", selection: $settings.audioSource) {
                ForEach(AudioSource.allCases, id: \.self) { src in
                    Text(src.displayName).tag(src)
                }
            }

            Picker("Engine", selection: $settings.recognitionEngine) {
                ForEach(RecognitionEngine.allCases, id: \.self) { engine in
                    Text(engine.displayName).tag(engine)
                }
            }
            if settings.recognitionEngine == .whisper {
                Picker("Whisper model", selection: $settings.whisperModel) {
                    ForEach(WhisperModel.allCases, id: \.self) { model in
                        Text(model.displayName).tag(model)
                    }
                }
                Picker("Sentence pause", selection: $settings.vadSilenceLength) {
                    ForEach(VADSilenceLength.allCases, id: \.self) { v in
                        Text(v.displayName).tag(v)
                    }
                }
            }

            Picker("Mode", selection: $settings.mode) {
                ForEach(Mode.allCases, id: \.self) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            Picker("Source language", selection: $settings.sourceLanguage) {
                ForEach([Language.auto, .en, .zhHans, .zhHant, .ja, .ko], id: \.self) { lang in
                    Text(lang.displayName).tag(lang)
                }
            }

            if settings.mode == .translate {
                Picker("Target language", selection: $settings.targetLanguage) {
                    ForEach([Language.auto, .en, .zhHans, .zhHant, .ja, .ko], id: \.self) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                TextField("Ollama model", text: $settings.ollamaModel)
            }

            Toggle("Auto-write transcript to ~/Documents/RealtimeTranslating", isOn: $settings.autoWriteTranscriptLog)
                .help("Every committed entry is appended to a daily markdown file. Independent of the in-app history.")

            Divider()

            if settings.recognitionEngine == .apple {
                Toggle("Use server recognition (more accurate)", isOn: $settings.useServerSpeech)
                    .help("When on, audio is sent to Apple's servers. When off, recognition stays on-device.")
                Toggle("Auto-punctuation", isOn: $settings.addsPunctuation)

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text("Vocabulary hints")
                    .font(.system(size: 12, weight: .semibold))
                Text("Comma- or newline-separated. Biases the recognizer toward these words (e.g. LLM, Anthropic, Kubernetes). Max ~100.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                TextEditor(text: $settings.contextualStrings)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(height: 100)
                    .border(Color.secondary.opacity(0.25))
                HStack {
                    Button("Reset to defaults") {
                        settings.contextualStrings = Settings.defaultContextualStrings.joined(separator: ", ")
                    }
                    .font(.caption)
                    Spacer()
                    Text("\(settings.contextualStringsList.count) terms active")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                }
            }
        }
        .padding(16)
        .frame(width: 360)
    }
}
