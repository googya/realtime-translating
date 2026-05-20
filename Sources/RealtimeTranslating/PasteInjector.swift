import AppKit
import Carbon.HIToolbox

/// Pastes a string into the currently focused field.
/// Steps:
///   1. Snapshot the pasteboard and current input source.
///   2. If the input source is a CJK IME, switch to com.apple.keylayout.ABC.
///   3. Write the text to the pasteboard and synthesize Cmd-V.
///   4. After short delays, restore the input source and pasteboard.
@MainActor
enum PasteInjector {
    static func paste(_ text: String) {
        guard !text.isEmpty else { return }

        let pasteboard = NSPasteboard.general
        // Snapshot pasteboard items (so we can restore arbitrary types, not just strings).
        let savedItems: [NSPasteboardItem] = (pasteboard.pasteboardItems ?? []).map { source in
            let copy = NSPasteboardItem()
            for type in source.types {
                if let data = source.data(forType: type) {
                    copy.setData(data, forType: type)
                }
            }
            return copy
        }

        // Snapshot input source and switch to ABC if currently CJK.
        let original = InputSource.current()
        var switchedSource = false
        if let original = original, InputSource.isCJK(original),
           let ascii = InputSource.find(identifier: "com.apple.keylayout.ABC") {
            switchedSource = InputSource.select(ascii)
        }

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        // Small delay so the focused app sees the new pasteboard contents and IME switch.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            sendCmdV()

            // Restore input source ~80ms after paste.
            if switchedSource, let original = original {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    InputSource.select(original)
                }
            }
            // Restore pasteboard ~200ms after paste so the target app has time to read it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) {
                pasteboard.clearContents()
                if !savedItems.isEmpty {
                    pasteboard.writeObjects(savedItems)
                }
            }
        }
    }

    private static func sendCmdV() {
        let src = CGEventSource(stateID: .combinedSessionState)
        let vKey: CGKeyCode = CGKeyCode(kVK_ANSI_V)
        let down = CGEvent(keyboardEventSource: src, virtualKey: vKey, keyDown: true)
        let up   = CGEvent(keyboardEventSource: src, virtualKey: vKey, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cgAnnotatedSessionEventTap)
        up?.post(tap: .cgAnnotatedSessionEventTap)
    }
}
