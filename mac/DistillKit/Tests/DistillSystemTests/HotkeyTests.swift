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

    // MARK: A missed release (N24)

    @Test func theNextKeyShowsThatTheTriggerWasLetGo() {
        var r = HotkeyRouter(trigger: .rightOption)
        _ = route(&r, optionDown)
        // The release went to the lock screen; then the user types a letter with nothing held.
        #expect(route(&r, (RawKeyEvent.keyDown, 0, 0x100)) == HotkeyOutput(events: [.triggerUp], swallow: false))
        #expect(!r.isTriggerDown)
        #expect(route(&r, optionDown).events == [.triggerDown])  // the next press works at once
    }

    @Test func anotherModifierShowsItToo() {
        var r = HotkeyRouter(trigger: .rightOption)
        _ = route(&r, optionDown)
        #expect(route(&r, (RawKeyEvent.flagsChanged, 56, 0x2_0002)).events == [.triggerUp])
    }

    @Test func aHeldTriggerIsNeverTakenForLetGo() {
        for (trigger, code, side, kind) in [
            (HotkeyTrigger.rightOption, 61, UInt64(0x40), UInt64(0x8_0000)), (.rightCommand, 54, 0x10, 0x10_0000),
            (.rightControl, 62, 0x2000, 0x4_0000), (.rightShift, 60, 0x04, 0x2_0000), (.fn, 63, 0x80_0000, 0x80_0000),
        ] {
            // Whether the other key carries both bits or only one of them, the trigger counts as held.
            for flags in [side | kind, side, kind] {
                var r = HotkeyRouter(trigger: trigger)
                _ = route(&r, (RawKeyEvent.flagsChanged, code, side | kind), trigger: trigger)
                #expect(route(&r, (RawKeyEvent.keyDown, 0, flags), trigger: trigger).events == [.otherKey], "\(trigger) \(flags)")
                #expect(r.isTriggerDown)
            }
        }
        // A function key leaves no trace in other events.
        var r = HotkeyRouter(trigger: .f13)
        _ = route(&r, (RawKeyEvent.keyDown, 105, 0), trigger: .f13)
        #expect(route(&r, (RawKeyEvent.keyDown, 0, 0), trigger: .f13).events == [.otherKey])
    }

    @Test func escAfterAMissedReleaseOnlyCancels() {
        var r = HotkeyRouter(trigger: .rightOption)
        _ = route(&r, optionDown)
        #expect(route(&r, esc, busy: true) == HotkeyOutput(events: [.escape], swallow: true))
        #expect(!r.isTriggerDown)
        #expect(route(&r, optionDown).events == [.triggerDown])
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
