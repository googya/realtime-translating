import AppKit
import Carbon.HIToolbox

/// Listens for a configurable modifier hotkey globally and reports press/release.
/// Uses a CGEvent tap so the keypress can be suppressed (e.g. blocks the
/// emoji picker when Fn is the hotkey).
final class HotkeyMonitor {
    enum Event { case pressed, released }

    var onEvent: ((Event) -> Void)?

    /// Which modifier to react to. Update at any time; takes effect immediately.
    var kind: HotkeyKind = .fn

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var isDown = false

    func start() {
        guard tap == nil else { return }

        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: HotkeyMonitor.callback,
            userInfo: refcon
        ) else {
            NSLog("HotkeyMonitor: failed to create event tap. Check Accessibility + Input Monitoring permissions.")
            return
        }

        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        if let tap = tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        tap = nil
        runLoopSource = nil
        isDown = false
    }

    private static let callback: CGEventTapCallBack = { _, type, cgEvent, refcon in
        guard let refcon = refcon else { return Unmanaged.passUnretained(cgEvent) }
        let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = monitor.tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(cgEvent)
        }

        guard type == .flagsChanged else {
            return Unmanaged.passUnretained(cgEvent)
        }

        let now = monitor.kind.isDown(in: cgEvent.flags)
        if now != monitor.isDown {
            monitor.isDown = now
            DispatchQueue.main.async {
                monitor.onEvent?(now ? .pressed : .released)
            }
            if monitor.kind.shouldSuppressEvent {
                return nil
            }
        }

        return Unmanaged.passUnretained(cgEvent)
    }
}
