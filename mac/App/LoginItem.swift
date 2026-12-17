import DistillCore
import Foundation
import ServiceManagement
import os

private let log = Logger(subsystem: "app.distill", category: "app")

/// `SMAppService.mainApp`. The test build (bundle ID `app.distill.Distill.debug`) never offers it: it and the
/// installed app are two apps to the system, and both listening to the hotkey would paste every sentence twice.
@MainActor
final class SystemLoginItem: LoginItemService {
    static let testBuildID = "app.distill.Distill.debug"
    private var service: SMAppService { .mainApp }

    private var lastLogged: LoginItemStatus?

    var status: LoginItemStatus {
        let current = read()
        if current != lastLogged {
            lastLogged = current
            log.info("login item status: \(String(describing: current), privacy: .public)")
        }
        return current
    }

    private func read() -> LoginItemStatus {
        if Bundle.main.bundleIdentifier == Self.testBuildID { return .unavailableInTestBuild }
        switch service.status {
        case .enabled: return .enabled
        case .notRegistered: return .notRegistered
        case .requiresApproval: return .requiresApproval
        case .notFound: return .notFound
        @unknown default: return .notFound
        }
    }

    func register() throws { try run("register") { try service.register() } }
    func unregister() throws { try run("unregister") { try service.unregister() } }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }

    private func run(_ what: String, _ body: () throws -> Void) throws {
        do {
            try body()
        } catch {
            let ns = error as NSError
            log.error("login item \(what, privacy: .public) failed: \(ns.domain, privacy: .public) \(ns.code)")
            throw error
        }
    }

    /// The app's own path with the home folder replaced by `~`, for the log.
    static var bundlePathForLog: String {
        (Bundle.main.bundlePath as NSString).abbreviatingWithTildeInPath
    }
}
