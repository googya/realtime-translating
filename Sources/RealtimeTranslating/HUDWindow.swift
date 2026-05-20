import AppKit
import SwiftUI

/// Borderless floating HUD panel hosting the transcript card.
@MainActor
final class HUDWindow {
    private let panel: NSPanel
    private let state: TranslationState
    private let hosting: NSHostingView<HUDView>
    private let blur: NSVisualEffectView
    private var isShown = false
    private var sizeObserver: NSObjectProtocol?

    private let cornerRadius: CGFloat = 18
    private let cardWidth: CGFloat = 520
    private let minHeight: CGFloat = 76
    private let maxHeight: CGFloat = 420

    init(state: TranslationState) {
        self.state = state

        let view = HUDView(state: state)
        self.hosting = NSHostingView(rootView: view)
        hosting.translatesAutoresizingMaskIntoConstraints = true

        let initialFrame = NSRect(x: 0, y: 0, width: cardWidth, height: minHeight)

        let panel = NSPanel(
            contentRect: initialFrame,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false

        let blur = NSVisualEffectView(frame: initialFrame)
        blur.autoresizingMask = [.width, .height]
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = cornerRadius
        blur.layer?.masksToBounds = true
        blur.layer?.borderWidth = 1
        blur.layer?.borderColor = NSColor.white.withAlphaComponent(0.06).cgColor

        hosting.frame = initialFrame
        hosting.autoresizingMask = [.width, .height]
        blur.addSubview(hosting)
        panel.contentView = blur

        self.panel = panel
        self.blur = blur

        // Resize the panel whenever SwiftUI content changes height.
        sizeObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: hosting,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.relayoutForContent(animated: true) }
        }
        hosting.postsFrameChangedNotifications = true
    }

    deinit {
        if let token = sizeObserver { NotificationCenter.default.removeObserver(token) }
    }

    func show() {
        relayoutForContent(animated: false)
        positionAtBottomCenter()

        guard !isShown else { return }
        isShown = true

        panel.alphaValue = 0
        if let layer = panel.contentView?.layer {
            layer.opacity = 0
            layer.transform = CATransform3DMakeScale(0.94, 0.94, 1)
        }
        panel.orderFront(nil)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.32
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.2, 1.0)
            panel.animator().alphaValue = 1
        }
        if let layer = panel.contentView?.layer {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.94
            scale.toValue = 1.0
            scale.duration = 0.32
            scale.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.2, 1.0)
            layer.add(scale, forKey: "show.scale")
            layer.transform = CATransform3DIdentity
            layer.opacity = 1
        }
    }

    func hide() {
        guard isShown else { return }
        isShown = false

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            self.panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            self?.panel.orderOut(nil)
        })
        if let layer = panel.contentView?.layer {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1.0
            scale.toValue = 0.96
            scale.duration = 0.22
            scale.timingFunction = CAMediaTimingFunction(name: .easeIn)
            layer.add(scale, forKey: "hide.scale")
        }
    }

    /// Recompute size from SwiftUI fitting size. Called whenever content changes.
    func relayoutForContent(animated: Bool) {
        let fit = hosting.fittingSize
        let h = max(minHeight, min(maxHeight, fit.height))
        guard let screen = panel.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let x = visible.midX - cardWidth / 2
        let y = visible.minY + 120
        let target = NSRect(x: x, y: y, width: cardWidth, height: h)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.allowsImplicitAnimation = true
                panel.setFrame(target, display: true, animate: true)
            }
        } else {
            panel.setFrame(target, display: true)
        }
    }

    private func positionAtBottomCenter() {
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let frame = panel.frame
        let x = visible.midX - cardWidth / 2
        let y = visible.minY + 120
        panel.setFrame(NSRect(x: x, y: y, width: cardWidth, height: frame.height), display: true)
    }
}
