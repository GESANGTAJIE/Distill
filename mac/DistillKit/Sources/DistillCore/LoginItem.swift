import Foundation
import Observation

/// What the system says about this app as a login item (`SMAppService.mainApp.status`), plus the test build, which
/// never offers the switch.
public enum LoginItemStatus: Sendable, Equatable {
    case enabled
    case notRegistered
    /// The user switched it off in System Settings; the app does not turn it back on by itself.
    case requiresApproval
    case notFound
    case unavailableInTestBuild
}

/// The login item of the running app. The app layer wraps `SMAppService`; tests use a fake.
@MainActor
public protocol LoginItemService: AnyObject {
    var status: LoginItemStatus { get }
    func register() throws
    func unregister() throws
    func openSystemSettings()
}

/// What the settings row "登录时打开" shows (N18).
public struct LoginItemRow: Sendable, Equatable {
    public var isOn: Bool
    public var isEnabled: Bool
    public var caption: String?
    public var captionIsProblem: Bool
    public var showsSettingsButton: Bool

    public static let approvalCaption = "在系统设置里被关掉了"
    public static let notFoundCaption = "系统找不到 Distill，没法设置"
    public static let testBuildCaption = "测试版不能登录时打开"

    /// `error` is the reason of a register or unregister that just failed: the switch then stays as it was
    /// (`previousIsOn`) and the caption is red.
    public static func make(status: LoginItemStatus, error: String? = nil, previousIsOn: Bool? = nil) -> LoginItemRow {
        let isOn = status == .enabled
        var row = LoginItemRow(
            isOn: isOn, isEnabled: status != .unavailableInTestBuild, caption: nil,
            captionIsProblem: false, showsSettingsButton: false)
        switch status {
        case .enabled, .notRegistered: break
        case .requiresApproval:
            row.caption = approvalCaption
            row.showsSettingsButton = true
        case .notFound:
            row.caption = notFoundCaption
        case .unavailableInTestBuild:
            row.caption = testBuildCaption
        }
        if let error {
            row.isOn = previousIsOn ?? isOn
            row.caption = error
            row.captionIsProblem = true
        }
        return row
    }
}

/// The row's state: read from the system every time (never stored), changed only by the user's switch.
@MainActor @Observable
public final class LoginItemModel {
    public private(set) var row: LoginItemRow
    @ObservationIgnored private let service: any LoginItemService

    public init(service: any LoginItemService) {
        self.service = service
        row = .make(status: service.status)
    }

    /// The settings page appeared or the window came back. Clears an earlier error: the system is the truth.
    public func refresh() { row = .make(status: service.status) }

    public func set(_ on: Bool) {
        do {
            if on { try service.register() } else { try service.unregister() }
            refresh()
        } catch {
            row = .make(status: service.status, error: "没能\(on ? "打开" : "关掉")：\(error.localizedDescription)", previousIsOn: row.isOn)
        }
    }

    public func openSystemSettings() { service.openSystemSettings() }
}
