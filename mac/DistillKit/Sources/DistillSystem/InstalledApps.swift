import AppKit
import DistillCore
import Foundation

/// Which apps are on this Mac and which are running. Only reads system information; no permission is needed.
public enum InstalledApps {
    /// The name Finder shows ("终端", not "Terminal"), without ".app".
    static func displayName(at url: URL) -> String {
        let shown = FileManager.default.displayName(atPath: url.path)
        return shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
    }

    /// An app in the Trash does not count as installed.
    static func isInTrash(_ url: URL) -> Bool { url.pathComponents.contains(".Trash") }

    @MainActor public static func name(for bundleID: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID), !isInTrash(url) else { return nil }
        return displayName(at: url)
    }

    /// The ordinary apps with a Dock icon, with their ids.
    @MainActor public static func running() -> [KnownApp] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier, let name = app.localizedName else { return nil }
            return KnownApp(bundleID: id, name: name)
        }
    }

    @MainActor public static func app(at url: URL) -> (bundleID: String?, name: String)? {
        guard let bundle = Bundle(url: url) else { return nil }
        return (bundle.bundleIdentifier, displayName(at: url))
    }

    @MainActor public static let lookup = AppLookup(name: { name(for: $0) }, running: { running() }, app: { app(at: $0) })
}
