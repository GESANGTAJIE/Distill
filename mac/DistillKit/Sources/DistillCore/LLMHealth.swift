import Foundation

/// Whether the model service can organize text right now.
public enum LLMHealth: Sendable, Equatable {
    /// Not checked yet; treated as "no problem".
    case unknown
    case available
    /// The configured service cannot be reached (or answers with something unusable).
    case unreachable
    /// The service is there but the model that organizing would use is not.
    case modelMissing(String)

    public var isProblem: Bool {
        switch self {
        case .unknown, .available: false
        case .unreachable, .modelMissing: true
        }
    }

    /// Timeout for a service on this machine; a remote one gets longer.
    public static let localTimeout: TimeInterval = 1.5
}

/// Checks the service in the background. Must not throw and should give up by itself after a few seconds.
/// `.unknown` means "no answer" (for example a timeout): the caller keeps the state it had.
public protocol LLMHealthChecker: Sendable {
    func check(settings: AppSettings) async -> LLMHealth
}
