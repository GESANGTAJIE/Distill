import Testing

@testable import DistillCore

private let modifiers: [(HotkeyTrigger, Int, UInt64, String)] = [
    (.rightOption, 61, 0x40, "右⌥"), (.rightCommand, 54, 0x10, "右⌘"), (.rightControl, 62, 0x2000, "右⌃"),
    (.rightShift, 60, 0x04, "右⇧"), (.fn, 63, 0x80_0000, "🌐 Fn"),
]
private let functionKeys: [(HotkeyTrigger, Int, String)] = [
    (.f13, 105, "F13"), (.f14, 107, "F14"), (.f15, 113, "F15"), (.f16, 106, "F16"),
    (.f17, 64, "F17"), (.f18, 79, "F18"), (.f19, 80, "F19"),
]
private let down = RawKeyEvent.keyDown
private let up = RawKeyEvent.keyUp
private let flagsChanged = RawKeyEvent.flagsChanged

@Suite struct KeyTrackerTests {
    @Test func constants() {
        #expect(KeyCode.esc == 53 && KeyCode.returnKey == 36 && KeyCode.v == 9)
        #expect(down == 10 && up == 11 && flagsChanged == 12)
        #expect(distillEventMarker == 0x44535431)
    }

    @Test func everyTriggerHasASpec() {
        #expect(modifiers.count + functionKeys.count == HotkeyTrigger.allCases.count)
    }

    @Test(arguments: modifiers) func modifierTriggers(_ t: (HotkeyTrigger, Int, UInt64, String)) {
        let (trigger, code, mask, label) = t
        #expect(trigger.spec.keycode == code && trigger.spec.mask == mask && trigger.spec.isModifier)
        #expect(trigger.label == label)
        var k = KeyTracker(trigger: trigger)
        #expect(k.feed(type: flagsChanged, keycode: code, flags: mask | 0x100) == .triggerDown)
        // Another modifier changes while ours is still down: no second report.
        #expect(k.feed(type: flagsChanged, keycode: code, flags: mask | 0x20102) == nil)
        #expect(k.feed(type: flagsChanged, keycode: code, flags: 0) == .triggerUp)
        #expect(k.feed(type: flagsChanged, keycode: code, flags: 0) == nil)
    }

    @Test(arguments: modifiers) func modifierIgnoresOtherKeycodes(_ t: (HotkeyTrigger, Int, UInt64, String)) {
        let (trigger, code, mask, _) = t
        var k = KeyTracker(trigger: trigger)
        let other = code != 58 ? 58 : 59
        #expect(k.feed(type: flagsChanged, keycode: other, flags: mask) == nil)
        #expect(k.feed(type: flagsChanged, keycode: other, flags: 0) == nil)
    }

    @Test func leftOptionDoesNotTriggerRightOption() {
        var k = KeyTracker(trigger: .rightOption)
        #expect(k.feed(type: flagsChanged, keycode: 58, flags: 0x80000 | 0x20) == nil)
        #expect(k.feed(type: flagsChanged, keycode: 58, flags: 0) == nil)
    }

    @Test func rightOptionPressedWhileLeftHeld() {
        var k = KeyTracker(trigger: .rightOption)
        #expect(k.feed(type: flagsChanged, keycode: 58, flags: 0x80000 | 0x20) == nil)
        #expect(k.feed(type: flagsChanged, keycode: 61, flags: 0x80000 | 0x20 | 0x40) == .triggerDown)
        #expect(k.feed(type: flagsChanged, keycode: 61, flags: 0x80000 | 0x20) == .triggerUp)
    }

    @Test(arguments: functionKeys) func functionKeyTriggers(_ t: (HotkeyTrigger, Int, String)) {
        let (trigger, code, label) = t
        #expect(trigger.spec.keycode == code && !trigger.spec.isModifier)
        #expect(trigger.label == label)
        var k = KeyTracker(trigger: trigger)
        #expect(k.feed(type: down, keycode: code, flags: 0) == .triggerDown)
        #expect(k.feed(type: down, keycode: code, flags: 0, autorepeat: true) == nil)
        #expect(k.feed(type: down, keycode: code, flags: 0) == nil)  // de-duplicated even when not flagged as a repeat
        #expect(k.feed(type: up, keycode: code, flags: 0) == .triggerUp)
        #expect(k.feed(type: up, keycode: code, flags: 0) == nil)
        #expect(k.feed(type: flagsChanged, keycode: code, flags: 0x40) == nil)  // function keys ignore flagsChanged
    }

    @Test func esc() {
        var k = KeyTracker(trigger: .rightOption)
        #expect(k.feed(type: down, keycode: 53, flags: 0) == .escDown)
        #expect(k.feed(type: up, keycode: 53, flags: 0) == .escUp)
        _ = k.feed(type: flagsChanged, keycode: 61, flags: 0x40)
        #expect(k.feed(type: down, keycode: 53, flags: 0x40) == .escDown)  // Esc stays Esc while the trigger is held
    }

    @Test func otherKeyOnlyWhileTriggerHeld() {
        var k = KeyTracker(trigger: .rightOption)
        #expect(k.feed(type: down, keycode: 0, flags: 0) == nil)
        #expect(k.feed(type: up, keycode: 0, flags: 0) == nil)
        _ = k.feed(type: flagsChanged, keycode: 61, flags: 0x40)
        #expect(k.feed(type: down, keycode: 0, flags: 0x40) == .otherKey)
        #expect(k.feed(type: down, keycode: 0, flags: 0x40, autorepeat: true) == .otherKey)
        #expect(k.feed(type: up, keycode: 0, flags: 0x40) == nil)
        _ = k.feed(type: flagsChanged, keycode: 61, flags: 0)
        #expect(k.feed(type: down, keycode: 0, flags: 0) == nil)
    }

    @Test func otherKeyWithFunctionKeyTrigger() {
        var k = KeyTracker(trigger: .f13)
        #expect(k.feed(type: down, keycode: 0, flags: 0) == nil)
        _ = k.feed(type: down, keycode: 105, flags: 0)
        #expect(k.feed(type: down, keycode: 0, flags: 0) == .otherKey)
    }

    @Test func unknownEventTypeAndReset() {
        var k = KeyTracker(trigger: .fn)
        #expect(k.feed(type: 99, keycode: 63, flags: 0x80_0000) == nil)
        _ = k.feed(type: flagsChanged, keycode: 63, flags: 0x80_0000)
        #expect(k.isDown)
        k.reset()
        #expect(!k.isDown)
        #expect(k.feed(type: flagsChanged, keycode: 63, flags: 0x80_0000) == .triggerDown)
    }
}
