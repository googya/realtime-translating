import AppKit
import SwiftUI

/// Primary transcript window. Lists every utterance with search, copy,
/// re-paste, and delete actions. Persists; survives Fn presses.
@MainActor
final class HistoryWindowController {
    private var window: NSWindow?

    func show() {
        if let window = window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = TranscriptView()
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = "Transcript"
        window.setContentSize(NSSize(width: 620, height: 540))
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }
}

// MARK: - Transcript view

private struct TranscriptView: View {
    @ObservedObject private var store = HistoryStore.shared
    @State private var query: String = ""

    private var filtered: [HistoryEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.entries }
        return store.entries.filter {
            $0.sourceText.lowercased().contains(q) || $0.translatedText.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider()
            if filtered.isEmpty {
                emptyState
            } else {
                list
            }
            Divider()
            footer
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
            TextField("Search…", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform")
                .font(.system(size: 36))
                .foregroundColor(.secondary)
            Text(query.isEmpty ? "No transcripts yet" : "No matches")
                .foregroundColor(.secondary)
            if query.isEmpty {
                Text("Hold the hotkey and start talking.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(filtered) { entry in
                    TranscriptRow(entry: entry)
                        .listRowInsets(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
                        .id(entry.id)
                }
                .onDelete(perform: delete)
            }
            .listStyle(.inset)
            .onChange(of: store.entries.first?.id) { _, newest in
                if let newest = newest { withAnimation { proxy.scrollTo(newest, anchor: .top) } }
            }
        }
    }

    private var footer: some View {
        HStack {
            Text("\(store.entries.count) entries")
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
            Button {
                NSWorkspace.shared.open(TranscriptLogger.shared.directory)
            } label: {
                Label("Logs Folder", systemImage: "folder")
            }
            .help("Open ~/Documents/RealtimeTranslating in Finder")
            Button {
                exportTranscript()
            } label: {
                Label("Export…", systemImage: "square.and.arrow.up")
            }
            .disabled(store.entries.isEmpty)
            .help("Export current history as a markdown file")
            Button("Clear All", role: .destructive) {
                store.clear()
            }
            .disabled(store.entries.isEmpty)
        }
        .padding(10)
    }

    private func exportTranscript() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "transcript-\(Self.exportDayString()).md"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let body = Self.renderMarkdown(entries: store.entries)
        try? body.data(using: .utf8)?.write(to: url, options: .atomic)
    }

    private static func exportDayString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmm"
        return f.string(from: Date())
    }

    private static func renderMarkdown(entries: [HistoryEntry]) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var out = "# Transcript export\n\n"
        // Reverse so file reads top-down chronologically (HistoryStore has newest first).
        for e in entries.reversed() {
            let ts = f.string(from: e.timestamp)
            out += "## \(ts)\n"
            out += "\(e.sourceText)\n"
            if !e.translatedText.isEmpty && e.translatedText != e.sourceText {
                out += "\n> \(e.translatedText)\n"
            }
            out += "\n"
        }
        return out
    }

    private func delete(_ offsets: IndexSet) {
        let ids = offsets.map { filtered[$0].id }
        store.remove(ids: ids)
    }
}

// MARK: - Row

private struct TranscriptRow: View {
    let entry: HistoryEntry
    @State private var copiedKind: CopyKind? = nil

    private enum CopyKind { case original, translation }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                LangChip(label: shortCode(entry.sourceLanguage))
                if entry.sourceLanguage != entry.targetLanguage {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.secondary)
                    LangChip(label: shortCode(entry.targetLanguage), strong: true)
                }
                Spacer()
                Text(entry.timestamp, format: .dateTime.month().day().hour().minute().second())
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            Text(entry.sourceText)
                .font(.system(size: 13))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !entry.translatedText.isEmpty && entry.translatedText != entry.sourceText {
                Text(entry.translatedText)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 8) {
                Button {
                    copy(entry.sourceText, kind: .original)
                } label: {
                    Label(copiedKind == .original ? "Copied" : "Copy",
                          systemImage: copiedKind == .original ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy original")

                if !entry.translatedText.isEmpty && entry.translatedText != entry.sourceText {
                    Button {
                        copy(entry.translatedText, kind: .translation)
                    } label: {
                        Label(copiedKind == .translation ? "Copied" : "Copy translation",
                              systemImage: copiedKind == .translation ? "checkmark" : "doc.on.doc.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("Copy translation")
                }

                Button {
                    let payload = !entry.translatedText.isEmpty ? entry.translatedText : entry.sourceText
                    PasteInjector.paste(payload)
                } label: {
                    Label("Re-paste", systemImage: "arrow.up.doc")
                }
                .buttonStyle(.borderless)
                .help("Paste into focused app")

                Spacer()
            }
            .font(.caption)
            .padding(.top, 2)
        }
    }

    private func copy(_ text: String, kind: CopyKind) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedKind = kind
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { copiedKind = nil }
    }

    private func shortCode(_ l: Language) -> String {
        switch l {
        case .en:     return "EN"
        case .zhHans: return "中"
        case .zhHant: return "繁"
        case .ja:     return "日"
        case .ko:     return "한"
        case .auto:   return "?"
        }
    }
}

private struct LangChip: View {
    let label: String
    var strong: Bool = false
    var body: some View {
        Text(label)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(Color.secondary.opacity(strong ? 0.18 : 0.10))
            )
    }
}
