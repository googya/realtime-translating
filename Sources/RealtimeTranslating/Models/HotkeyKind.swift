import AppKit

/// Which modifier key triggers push-to-talk.
enum HotkeyKind: String, CaseIterable, Codable {
    case fn
    case rightOption
    case rightCommand
    case rightControl

    var displayName: String {
        switch self {
        case .fn:            return "Fn (globe)"
        case .rightOption:   return "Right ⌥ Option"
        case .rightCommand:  return "Right ⌘ Command"
        case .rightControl:  return "Right ⌃ Control"
        }
    }

    /// True if the given CGEventFlags indicate this hotkey is down right now.
    /// We disambiguate left vs right via the device-independent bit masks (kCGEventFlagMaskLeft*).
    func isDown(in flags: CGEventFlags) -> Bool {
        switch self {
        case .fn:
            return flags.contains(.maskSecondaryFn)
        case .rightOption:
            // 0x040 device-dependent bit; right-option = kCGEventFlagMaskAlternate | 0x40
            return flags.contains(.maskAlternate) && (flags.rawValue & 0x40) != 0
        case .rightCommand:
            // right-command = kCGEventFlagMaskCommand | 0x10
            return flags.contains(.maskCommand) && (flags.rawValue & 0x10) != 0
        case .rightControl:
            // right-control = kCGEventFlagMaskControl | 0x2000
            return flags.contains(.maskControl) && (flags.rawValue & 0x2000) != 0
        }
    }

    /// Whether the OS would otherwise act on this key (so we suppress it).
    /// Fn alone opens the emoji picker; the others are generally safe to pass through,
    /// but we still suppress so they don't act as their normal modifier when held alone.
    var shouldSuppressEvent: Bool { true }
}
