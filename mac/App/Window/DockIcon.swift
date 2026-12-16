import AppKit

/// Whether the app has a Dock icon. Turning the icon off makes the system deactivate the app and may hide its windows,
/// so the window is brought back to the front afterwards. The menu bar menu (and with it the hotkey) is not affected.
@MainActor
enum DockIcon {
    static func policy(showInDock: Bool) -> NSApplication.ActivationPolicy { showInDock ? .regular : .accessory }

    /// The system puts the window of an app with no Dock icon into the full-screen Space in front, and it stays there
    /// (B-007). Only a window that cannot go full screen is sent to the desktop, so the behaviour follows the policy.
    static func collectionBehavior(for policy: NSApplication.ActivationPolicy) -> NSWindow.CollectionBehavior {
        policy == .regular ? [.fullScreenPrimary] : [.fullScreenNone]
    }

    /// Not while the window is itself full screen; `windowDidExitFullScreen` applies it afterwards.
    static func applyBehavior(to window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        window.collectionBehavior = collectionBehavior(for: NSApp.activationPolicy())
    }

    /// At launch: the Info.plist starts the app without an icon, so only an app that wants one is promoted.
    static func applyAtLaunch(showInDock: Bool) {
        if showInDock { NSApp.setActivationPolicy(.regular) }
    }

    /// While running. `bringBack` puts the window in front; it is called again a moment later because the system
    /// finishes its own switch of the active app after this returns.
    /// A full-screen window is pulled out half-way when the icon goes, so it is asked to leave full screen first; the
    /// caller runs this again from `windowDidExitFullScreen` and the setting is read then.
    static func apply(showInDock: Bool, window: NSWindow? = nil, bringBack: @escaping @MainActor () -> Void) {
        let wanted = policy(showInDock: showInDock)
        guard NSApp.activationPolicy() != wanted else { return }
        if wanted == .accessory, let window, window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            return
        }
        NSApp.setActivationPolicy(wanted)
        bringBack()
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            bringBack()
        }
    }
}
