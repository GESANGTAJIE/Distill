import AppKit
import DistillCore
import SwiftUI

/// The one main window. AppKit owns it, so the Dock icon, the menu and the overlay can all open it, and closing it
/// really releases the page: nothing is left running while it is shut. The hotkey, the microphone and the overlay
/// belong to `AppModel`, not to this window.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    static let autosaveName = "DistillMainWindow"
    nonisolated static let defaultSize = NSSize(width: 960, height: 640)
    nonisolated static let minimumSize = NSSize(width: 820, height: 560)

    let model: WindowModel
    private let autosaveName: String?
    /// A remembered frame handed in directly (the self-check uses it); otherwise the autosaved one is read.
    private let savedFrame: NSRect?
    private(set) var window: NSWindow?
    /// Called after the window has left full screen, so the owner can finish a change that waited for it.
    var onExitFullScreen: (() -> Void)?

    /// `autosaveName` is nil for the picture export, which must not touch the saved position of the real window.
    init(model: WindowModel, autosaveName: String? = MainWindowController.autosaveName, savedFrame: NSRect? = nil) {
        self.model = model
        self.autosaveName = autosaveName
        self.savedFrame = savedFrame
        super.init()
        model.appearanceChanged = { [weak self] in self?.applyAppearance() }
    }

    /// The window (and what opens from it) follows the setting; nil follows the system. The overlay and the menu bar
    /// menu are not windows of this controller and never change.
    private func applyAppearance() {
        window?.appearance = switch model.settings.settings.ui.appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    /// Whether the page is in the window (the window object itself stays after it is closed).
    var isShown: Bool { window?.contentView is PageContainer }

    /// Brings the window to the front, putting the page in when it was closed, and restoring it when it was minimised.
    func show() {
        if window == nil { makeWindow() }
        guard let window else { return }
        // A new NSWindow starts with an empty content view of its own, so "nil" is not the test.
        if !isShown { attachPage(to: window) }
        DockIcon.applyBehavior(to: window)
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // activate() may be refused while another app is in front; the window must be visible anyway.
        window.orderFrontRegardless()
    }

    func close() { window?.close() }

    /// The NSWindow lives as long as the controller, so its place and size stay; only the page is built and dropped.
    private func makeWindow() {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Distill"
        window.isReleasedWhenClosed = false
        window.minSize = Self.minimumSize
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        DockIcon.applyBehavior(to: window)
        window.backgroundColor = NSColor(named: "Base")
        window.delegate = self
        place(window)
        self.window = window
        applyAppearance()
    }

    /// The page sits in a plain container that is the window's content view. An NSHostingView used as the content
    /// view rewrites the window's minimum size at its first layout (B-006); inside a container it does not.
    private final class PageContainer: NSView {}

    private func attachPage(to window: NSWindow) {
        let container = PageContainer()
        let host = NSHostingView(rootView: MainView(model: model))
        // The window decides its size, not the page's ideal size.
        host.sizingOptions = []
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        window.contentView = container
        model.windowOpened()
    }

    /// The remembered frame, at least the minimum size, when its title bar can still be reached on a screen;
    /// otherwise the default size, in the middle. A frame that now hangs over an edge is left as it is.
    private func place(_ window: NSWindow) {
        var saved = savedFrame
        if saved == nil, let autosaveName {
            if window.setFrameUsingName(autosaveName) { saved = window.frame }
            window.setFrameAutosaveName(autosaveName)
        }
        if let saved {
            let fitted = WindowPlacement.enforcingMinimum(saved, minimum: Self.minimumSize)
            if WindowPlacement.isReachable(fitted, screens: NSScreen.screens.map(\.visibleFrame)) {
                window.setFrame(fitted, display: false)
                return
            }
        }
        window.setContentSize(Self.defaultSize)
        window.center()
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeMain(_ notification: Notification) {
        model.windowBecameCurrent()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        if let window { DockIcon.applyBehavior(to: window) }
        onExitFullScreen?()
    }

    func windowWillClose(_ notification: Notification) {
        model.windowClosed()
        // The page goes with the window; the window keeps its frame for the next time.
        window?.contentView = nil
    }
}
