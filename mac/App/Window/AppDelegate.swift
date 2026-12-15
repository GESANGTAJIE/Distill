import AppKit

/// The few things SwiftUI's `App` cannot do: say that closing the last window does not quit, and open the window
/// when the Dock icon is clicked.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set by `DistillApp` in the normal run and left nil in the two picture-export modes, which have no Dock icon,
    /// no menu bar and no window of their own to open.
    @MainActor static var openMainWindow: (() -> Void)?
    @MainActor static var menuHandlers = MainMenu.Handlers.none

    @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
        guard let open = Self.openMainWindow else { return }
        // The Dock icon appears now (the Info.plist starts the app without one). The menu bar of a freshly promoted
        // app may stay empty until the app is activated again, so the menu is also (re)installed on activation.
        NSApp.setActivationPolicy(.regular)
        MainMenu.install(Self.menuHandlers)
        open()
    }

    @MainActor func applicationDidBecomeActive(_ notification: Notification) {
        MainMenu.installIfNeeded()
    }

    /// A click on the Dock icon. Returning false: the window was opened here, AppKit has nothing more to do.
    @MainActor func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Self.openMainWindow?()
        return false
    }

    /// Closing the window must never end the app: the hotkey and the recording live on in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
