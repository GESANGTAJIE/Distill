import AppKit

/// Whether the app has a Dock icon. Turning the icon off makes the system deactivate the app and may hide its windows,
/// so the window is brought back to the front afterwards. The menu bar menu (and with it the hotkey) is not affected.
@MainActor
enum DockIcon {
    static func policy(showInDock: Bool) -> NSApplication.ActivationPolicy { showInDock ? .regular : .accessory }

    /// At launch: the Info.plist starts the app without an icon, so only an app that wants one is promoted.
    static func applyAtLaunch(showInDock: Bool) {
        if showInDock { NSApp.setActivationPolicy(.regular) }
    }

    /// While running. `bringBack` puts the window in front; it is called again a moment later because the system
    /// finishes its own switch of the active app after this returns.
    static func apply(showInDock: Bool, bringBack: @escaping @MainActor () -> Void) {
        let wanted = policy(showInDock: showInDock)
        guard NSApp.activationPolicy() != wanted else { return }
        NSApp.setActivationPolicy(wanted)
        bringBack()
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            bringBack()
        }
    }
}
