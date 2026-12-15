import DistillCore
import Foundation
import Testing

@testable import DistillSystem

@Suite struct HotkeyRouterTests {
    private let optionDown = (type: RawKeyEvent.flagsChanged, keycode: 61, flags: UInt64(0x40))
    private let optionUp = (type: RawKeyEvent.flagsChanged, keycode: 61, flags: UInt64(0))

    private func route(
        _ r: inout HotkeyRouter, _ e: (type: Int, keycode: Int, flags: UInt64), autorepeat: Bool = false,
        trigger: HotkeyTrigger = .rightOption, busy: Bool = false
    ) -> HotkeyOutput {
        r.route(type: e.type, keycode: e.keycode, flags: e.flags, autorepeat: autorepeat, trigger: trigger, isBusy: busy)
    }

    private let esc = (type: RawKeyEvent.keyDown, keycode: 53, flags: UInt64(0))
    private let escUp = (type: RawKeyEvent.keyUp, keycode: 53, flags: UInt64(0))

    @Test func triggerAndOtherKeyAreTranslatedAndNeverSwallowed() {
        var r = HotkeyRouter(trigger: .rightOption)
        #expect(route(&r, optionDown) == HotkeyOutput(events: [.triggerDown], swallow: false))
        #expect(route(&r, (RawKeyEvent.keyDown, 0, 0x40)) == HotkeyOutput(events: [.otherKey], swallow: false))
        #expect(route(&r, optionUp) == HotkeyOutput(events: [.triggerUp], swallow: false))
        #expect(route(&r, (RawKeyEvent.keyDown, 0, 0)) == HotkeyOutput())
    }

    @Test func escIsSwallowedOnlyWhileBusyTogetherWithItsRepeatsAndRelease() {
        var r = HotkeyRouter(trigger: .rightOption)
        #expect(route(&r, esc, busy: false) == HotkeyOutput())  // idle: Esc belongs to the other app
        #expect(route(&r, escUp, busy: false) == HotkeyOutput())
        #expect(route(&r, esc, busy: true) == HotkeyOutput(events: [.escape], swallow: true))
        // The state machine went idle after the first press; the repeats and the release still go the same way.
        #expect(route(&r, esc, autorepeat: true, busy: false) == HotkeyOutput(events: [], swallow: true))
        #expect(route(&r, escUp, busy: false) == HotkeyOutput(events: [], swallow: true))
        #expect(route(&r, esc, busy: false) == HotkeyOutput())  // a later press is normal again
    }

    @Test func escWhileTheTriggerIsHeldStillCancels() {
        var r = HotkeyRouter(trigger: .rightOption)
        _ = route(&r, optionDown)
        #expect(route(&r, esc, busy: true) == HotkeyOutput(events: [.escape], swallow: true))
    }

    @Test func aChangedTriggerAppliesAtOnceAndReleasesTheOldOne() {
        var r = HotkeyRouter(trigger: .rightOption)
        _ = route(&r, optionDown)
        #expect(r.isTriggerDown)
        // The setting changes to F13 while right Option is down: the state machine is told it was released.
        let out = route(&r, (RawKeyEvent.keyDown, 105, 0), trigger: .f13)
        #expect(out.events == [.triggerUp, .triggerDown])
        // The old key no longer does anything.
        #expect(route(&r, optionUp, trigger: .f13) == HotkeyOutput())
    }

    @Test func resetReportsAReleaseOnlyWhenTheTriggerWasDown() {
        var r = HotkeyRouter(trigger: .rightOption)
        #expect(r.reset().isEmpty)
        _ = route(&r, optionDown)
        #expect(r.reset() == [.triggerUp])
        #expect(!r.isTriggerDown)
        #expect(route(&r, optionDown).events == [.triggerDown])
    }

    @Test func resetForgetsASwallowedEsc() {
        var r = HotkeyRouter(trigger: .rightOption)
        _ = route(&r, esc, busy: true)
        _ = r.reset()
        #expect(route(&r, escUp) == HotkeyOutput())
    }
}
