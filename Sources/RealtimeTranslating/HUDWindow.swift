import AppKit
import SwiftUI

/// Borderless floating HUD panel hosting the capsule view.
/// Uses NSVisualEffectView (.hudWindow material) behind the SwiftUI content
/// to get the system blur/vibrancy without writing it ourselves.
@MainActor
final class HUDWindow {
    private let panel: NSPanel
    private let state: TranslationState
    private let hosting: NSHostingView<HUDView>
    private var isShown = false

    init(state: TranslationState) {
        self.state = state

        let view = HUDView(state: state)
        self.hosting = NSHostingView(rootView: view)
        hosting.translatesAutoresizingMaskIntoConstraints = true

        let initialFrame = NSRect(x: 0, y: 0, width: 280, height: 56)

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
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false

        let blur = NSVisualEffectView(frame: initialFrame)
        blur.autoresizingMask = [.width, .height]
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 28
        blur.layer?.masksToBounds = true

        hosting.frame = initialFrame
        hosting.autoresizingMask = [.width, .height]
        blur.addSubview(hosting)

        panel.contentView = blur

        self.panel = panel
    }

    func show() {
        guard !isShown else { return }
        isShown = true

        positionAtBottomCenter()

        // Spring-in: scale 0.85→1.0, opacity 0→1.
        panel.alphaValue = 0
        if let layer = panel.contentView?.layer {
            layer.opacity = 0
            layer.transform = CATransform3DMakeScale(0.85, 0.85, 1)
        }
        panel.orderFront(nil)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.35
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.2, 1.0)
            panel.animator().alphaValue = 1
        }
        if let layer = panel.contentView?.layer {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.85
            scale.toValue = 1.0
            scale.duration = 0.35
            scale.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.2, 1.0)
            layer.add(scale, forKey: "show.scale")
            layer.transform = CATransform3DIdentity
            layer.opacity = 1
        }
    }

    func hide() {
        guard isShown else { return }
        isShown = false

        // Scale 1.0→0.92, opacity 1→0 over 0.22s.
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
            scale.toValue = 0.92
            scale.duration = 0.22
            scale.timingFunction = CAMediaTimingFunction(name: .easeIn)
            layer.add(scale, forKey: "hide.scale")
        }
    }

    /// Resize/reposition based on the SwiftUI content's natural size.
    func relayoutForContent() {
        let fit = hosting.fittingSize
        let newWidth = max(220, min(640, fit.width))
        var frame = panel.frame
        let oldCenterX = frame.midX
        frame.size.width = newWidth
        frame.size.height = 56
        frame.origin.x = oldCenterX - newWidth / 2
        panel.setFrame(frame, display: true, animate: true)
    }

    private func positionAtBottomCenter() {
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let width = max(220, hosting.fittingSize.width)
        let height: CGFloat = 56
        let x = visible.midX - width / 2
        let y = visible.minY + 80
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }
}
