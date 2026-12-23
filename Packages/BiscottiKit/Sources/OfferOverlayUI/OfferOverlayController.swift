import AppKit
import Notifications
import SwiftUI

/// Shows prompts in a small floating panel at the top centre of the screen.
///
/// The panel never takes focus or activates Biscotti: it floats over the
/// meeting the user is in, and a click on one of its buttons goes straight
/// to the button. One prompt is on screen at a time; a newer prompt replaces
/// the current one, which then counts as timed out so an offer to record is
/// kept in Notification Center rather than lost.
@MainActor
public final class OfferOverlayController: OfferPromptPresenting {
    /// Gap between the menu bar and the panel content.
    private static let topInset: CGFloat = 4
    private static let tickInterval: Duration = .milliseconds(33)
    private static let fadeDuration: TimeInterval = 0.18

    private var panel: NSPanel?
    private var model: OfferOverlayModel?
    private var ticker: Task<Void, Never>?

    public init() {}

    // MARK: - OfferPromptPresenting

    public func show(
        _ prompt: OfferPrompt,
        onOutcome: @escaping @MainActor (OfferPromptOutcome) -> Void
    ) {
        if let current = model, !current.isFinished {
            if current.prompt.id == prompt.id {
                // Same offer presented again: just restart it, silently.
                current.cancel()
            } else {
                current.expire()
            }
        }
        tearDown(animated: false)

        let newModel = OfferOverlayModel(prompt: prompt) { [weak self] outcome in
            onOutcome(outcome)
            self?.promptDidFinish(promptID: prompt.id)
        }
        model = newModel

        let hosting = OverlayHostingView(
            rootView: OfferOverlayView(model: newModel, icon: icon(for: prompt))
        )
        hosting.onPointerInsideChange = { [weak newModel] inside in
            newModel?.isPointerInside = inside
        }

        let newPanel = makePanel(content: hosting)
        panel = newPanel
        position(newPanel)
        newPanel.alphaValue = 0
        newPanel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeDuration
            newPanel.animator().alphaValue = 1
        }

        startTicker(for: newModel)
    }

    public func dismiss(promptID: String) {
        guard let model, model.prompt.id == promptID else { return }
        model.cancel()
        tearDown(animated: true)
    }

    // MARK: - Lifecycle

    private func promptDidFinish(promptID: String) {
        guard model?.prompt.id == promptID else { return }
        tearDown(animated: true)
    }

    private func startTicker(for model: OfferOverlayModel) {
        ticker?.cancel()
        ticker = Task { [weak model] in
            let clock = ContinuousClock()
            var last = clock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.tickInterval)
                guard !Task.isCancelled, let model, !model.isFinished else { return }
                let now = clock.now
                let elapsed = now - last
                last = now
                model.advance(by: elapsed.seconds)
            }
        }
    }

    private func tearDown(animated: Bool) {
        ticker?.cancel()
        ticker = nil
        model = nil

        guard let closing = panel else { return }
        panel = nil
        guard animated else {
            closing.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeDuration
            closing.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in closing.orderOut(nil) }
        }
    }

    // MARK: - Panel

    private func makePanel(content: NSView) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: content.fittingSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = content
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The view draws its own shadow, shaped to the pill.
        panel.hasShadow = false
        // Keep the prompt out of screen sharing and recordings. Not every
        // capture path honours this, which is why private text is also
        // hidden until hover.
        panel.sharingType = .none
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        return panel
    }

    /// Top centre of the screen the pointer is on, just below the menu bar.
    private func position(_ panel: NSPanel) {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen else { return }

        let size = panel.contentView?.fittingSize ?? panel.frame.size
        let visible = screen.visibleFrame
        let origin = NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.maxY - size.height - Self.topInset
        )
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    /// Icon of the app the meeting was detected in, or Biscotti's own.
    private func icon(for prompt: OfferPrompt) -> NSImage? {
        if let bundleID = prompt.sourceBundleID,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSApp.applicationIconImage
    }
}

/// Hosting view for a panel that never becomes key: it takes the first
/// click as a click, and tracks the pointer itself, because hover tracking
/// tied to the key window would never fire here.
private final class OverlayHostingView: NSHostingView<OfferOverlayView> {
    var onPointerInsideChange: ((Bool) -> Void)?

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self {
            removeTrackingArea(area)
        }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onPointerInsideChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onPointerInsideChange?(false)
    }
}

private extension Duration {
    var seconds: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}
