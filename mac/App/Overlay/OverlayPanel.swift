import AppKit
import SwiftUI

/// The overlay's window: never key, never main, never activates the app, so the text field underneath keeps focus.
final class OverlayPanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 48), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Receives mouse enter and exit even though the panel is never key. SwiftUI's own hover does not fire there.
@MainActor
final class HoverTracker: NSObject {
    var onChange: ((Bool) -> Void)?

    func install(in view: NSView) {
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    @objc func mouseEntered(with event: NSEvent) { onChange?(true) }
    @objc func mouseExited(with event: NSEvent) { onChange?(false) }
}

/// The first click on a button works at once, without first making the panel key.
final class OverlayHostingView: NSHostingView<OverlayView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
