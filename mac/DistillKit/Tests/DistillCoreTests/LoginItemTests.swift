import Foundation
import Testing

@testable import DistillCore

@MainActor private final class FakeLogin: LoginItemService {
    struct Boom: LocalizedError { var errorDescription: String? { "boom" } }
    var status: LoginItemStatus
    var fails = false
    /// What the system says after a successful register.
    var afterRegister = LoginItemStatus.enabled
    private(set) var opened = 0

    init(_ status: LoginItemStatus) { self.status = status }

    func register() throws { if fails { throw Boom() } else { status = afterRegister } }
    func unregister() throws { if fails { throw Boom() } else { status = .notRegistered } }
    func openSystemSettings() { opened += 1 }
}

@Suite struct LoginItemRowTests {
    @Test func enabled() {
        let row = LoginItemRow.make(status: .enabled)
        #expect(row == LoginItemRow(isOn: true, isEnabled: true, caption: nil, captionIsProblem: false, showsSettingsButton: false))
    }

    @Test func notRegistered() {
        let row = LoginItemRow.make(status: .notRegistered)
        #expect(!row.isOn && row.isEnabled && row.caption == nil && !row.showsSettingsButton)
    }

    @Test func requiresApprovalSaysSoAndOffersTheButton() {
        let row = LoginItemRow.make(status: .requiresApproval)
        #expect(!row.isOn && row.isEnabled)
        #expect(row.caption == "在系统设置里被关掉了" && row.showsSettingsButton && !row.captionIsProblem)
    }

    @Test func notFound() {
        let row = LoginItemRow.make(status: .notFound)
        // The switch stays usable: the system may report this for an app that was never registered.
        #expect(!row.isOn && row.isEnabled && !row.showsSettingsButton)
        #expect(row.caption == "系统找不到 Distill，没法设置")
    }

    @Test func theTestBuildHasNoSwitch() {
        let row = LoginItemRow.make(status: .unavailableInTestBuild)
        #expect(!row.isOn && !row.isEnabled && row.caption == "测试版不能登录时打开")
    }

    @Test func anErrorKeepsThePreviousSwitchAndIsRed() {
        let row = LoginItemRow.make(status: .notRegistered, error: "没能打开：boom", previousIsOn: false)
        #expect(!row.isOn && row.captionIsProblem && row.caption == "没能打开：boom")
        let on = LoginItemRow.make(status: .enabled, error: "没能关掉：boom", previousIsOn: true)
        #expect(on.isOn && on.captionIsProblem)
        // The previous value wins over what the system says now.
        #expect(LoginItemRow.make(status: .notRegistered, error: "x", previousIsOn: true).isOn)
    }
}

@MainActor @Suite struct LoginItemModelTests {
    @Test func turningItOnRegistersAndReadsTheSystemAgain() {
        let service = FakeLogin(.notRegistered)
        let model = LoginItemModel(service: service)
        model.set(true)
        #expect(service.status == .enabled && model.row.isOn && model.row.caption == nil)
    }

    @Test func aFailureKeepsTheSwitchAndShowsTheReason() {
        let service = FakeLogin(.notRegistered)
        service.fails = true
        let model = LoginItemModel(service: service)
        model.set(true)
        #expect(!model.row.isOn && model.row.captionIsProblem)
        #expect(model.row.caption == "没能打开：boom")
        // A refresh (page entered again) clears it: the system is the truth.
        model.refresh()
        #expect(model.row.caption == nil)
    }

    @Test func aFailedTurnOffKeepsItOn() {
        let service = FakeLogin(.enabled)
        service.fails = true
        let model = LoginItemModel(service: service)
        model.set(false)
        #expect(model.row.isOn && model.row.caption == "没能关掉：boom")
    }

    @Test func theUserSwitchingItOffInSystemSettingsShowsOnTheNextRead() {
        let service = FakeLogin(.enabled)
        let model = LoginItemModel(service: service)
        #expect(model.row.isOn)
        service.status = .requiresApproval
        model.refresh()
        #expect(!model.row.isOn && model.row.showsSettingsButton)
        // Reading never registers again by itself.
        #expect(service.status == .requiresApproval)
    }

    @Test func turningItOnWhenTheSystemWantsApprovalShowsTheApprovalNote() {
        let service = FakeLogin(.notRegistered)
        service.afterRegister = .requiresApproval
        let model = LoginItemModel(service: service)
        model.set(true)
        #expect(model.row.caption == "在系统设置里被关掉了")
    }

    @Test func theButtonOpensSystemSettings() {
        let service = FakeLogin(.requiresApproval)
        LoginItemModel(service: service).openSystemSettings()
        #expect(service.opened == 1)
    }
}
