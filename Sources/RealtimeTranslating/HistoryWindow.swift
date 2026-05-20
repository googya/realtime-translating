import AppKit
import SwiftUI

/// Standalone window listing past translations. Lazily created on first open.
@MainActor
final class HistoryWindowController {
    private var window: NSWindow?

    func show() {
        if let window = window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = HistoryView()
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = "Translation History"
        window.setContentSize(NSSize(width: 560, height: 480))
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }
}

private struct HistoryView: View {
    @ObservedObject private var store = HistoryStore.shared

    var body: some View {
        VStack(spacing: 0) {
            if store.entries.isEmpty {
                emptyState
            } else {
                list
            }
            Divider()
            HStack {
                Text("\(store.entries.count) entries")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Clear All", role: .destructive) {
                    store.clear()
                }
                .disabled(store.entries.isEmpty)
            }
            .padding(10)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "tray")
                .font(.system(size: 36))
                .foregroundColor(.secondary)
            Text("No translations yet")
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        List {
            ForEach(store.entries) { entry in
                HistoryRow(entry: entry)
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            }
        }
        .listStyle(.inset)
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry
    @State private var copiedFlash = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("\(entry.sourceLanguage.displayName) → \(entry.targetLanguage.displayName)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
                Text(entry.timestamp, format: .dateTime.month().day().hour().minute())
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Text(entry.sourceText)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .lineLimit(2)
                .textSelection(.enabled)
            HStack(alignment: .top) {
                Text(entry.translatedText)
                    .font(.system(size: 13, weight: .medium))
                    .textSelection(.enabled)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.translatedText, forType: .string)
                    copiedFlash = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { copiedFlash = false }
                } label: {
                    Image(systemName: copiedFlash ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy translation")
            }
        }
    }
}
