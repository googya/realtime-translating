import Carbon

/// Thin wrapper over Carbon TIS APIs to snapshot and restore the current
/// keyboard input source. Lets us temporarily switch to ABC before pasting
/// so a CJK IME doesn't swallow Cmd-V into a candidate window.
enum InputSource {
    /// Returns the currently active TIS input source.
    static func current() -> TISInputSource? {
        TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
    }

    /// Returns true if the given input source identifier looks like a CJK IME
    /// (e.g. Pinyin, Wubi, Zhuyin, Japanese, Korean, Vietnamese telex).
    static func isCJK(_ source: TISInputSource) -> Bool {
        guard let id = identifier(of: source) else { return false }
        let lower = id.lowercased()
        if lower.contains("com.apple.keylayout.") { return false } // plain layouts
        let needles = [
            "pinyin", "wubi", "shuangpin", "cangjie", "zhuyin",
            "tcim", "scim",                      // generic CJK markers
            "japanese", "kotoeri", "atok",
            "korean", "2set", "3set", "hangul",
            "vietnamese", "telex"
        ]
        return needles.contains { lower.contains($0) }
    }

    /// The reverse-DNS identifier of an input source, e.g. "com.apple.keylayout.ABC".
    static func identifier(of source: TISInputSource) -> String? {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        let cf = Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue()
        return cf as String
    }

    /// Look up an installed input source by identifier (e.g. "com.apple.keylayout.ABC").
    static func find(identifier: String) -> TISInputSource? {
        let filter = [kTISPropertyInputSourceID as String: identifier] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
              let first = list.first else { return nil }
        return first
    }

    /// Select an input source (returns true on success).
    @discardableResult
    static func select(_ source: TISInputSource) -> Bool {
        TISSelectInputSource(source) == noErr
    }
}
