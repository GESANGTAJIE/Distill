import Foundation

/// Raw CGEventType values the tracker understands.
public enum RawKeyEvent {
    public static let keyDown = 10
    public static let keyUp = 11
    public static let flagsChanged = 12
}

public enum KeyCode {
    public static let esc = 53
    public static let returnKey = 36
    public static let v = 9
}

/// Written into kCGEventSourceUserData of the events we post ourselves ("DST1"); the hotkey tap lets them through.
public let distillEventMarker: Int64 = 0x4453_5431

public struct TriggerSpec: Sendable, Equatable {
    public var keycode: Int
    /// A modifier is detected through flagsChanged and a device-specific mask; a plain key through keyDown / keyUp.
    public var isModifier: Bool
    public var mask: UInt64
    public var label: String
}

extension HotkeyTrigger {
    public var spec: TriggerSpec {
        switch self {
        case .rightOption: TriggerSpec(keycode: 61, isModifier: true, mask: 0x40, label: "右⌥")
        case .rightCommand: TriggerSpec(keycode: 54, isModifier: true, mask: 0x10, label: "右⌘")
        case .rightControl: TriggerSpec(keycode: 62, isModifier: true, mask: 0x2000, label: "右⌃")
        case .rightShift: TriggerSpec(keycode: 60, isModifier: true, mask: 0x04, label: "右⇧")
        case .fn: TriggerSpec(keycode: 63, isModifier: true, mask: 0x80_0000, label: "🌐 Fn")
        case .f13: TriggerSpec(keycode: 105, isModifier: false, mask: 0, label: "F13")
        case .f14: TriggerSpec(keycode: 107, isModifier: false, mask: 0, label: "F14")
        case .f15: TriggerSpec(keycode: 113, isModifier: false, mask: 0, label: "F15")
        case .f16: TriggerSpec(keycode: 106, isModifier: false, mask: 0, label: "F16")
        case .f17: TriggerSpec(keycode: 64, isModifier: false, mask: 0, label: "F17")
        case .f18: TriggerSpec(keycode: 79, isModifier: false, mask: 0, label: "F18")
        case .f19: TriggerSpec(keycode: 80, isModifier: false, mask: 0, label: "F19")
        }
    }

    public var label: String { spec.label }
}

public enum KeyAction: Sendable, Equatable {
    case triggerDown, triggerUp, escDown, escUp
    /// Only reported while the trigger is held, so ordinary typing makes no noise.
    case otherKey
}

/// Translates raw keyboard events into semantic ones and de-duplicates the trigger. Port of `KeyTracker` in macos/keys.py.
public struct KeyTracker: Sendable {
    public let trigger: HotkeyTrigger
    public private(set) var isDown = false
    private let spec: TriggerSpec

    public init(trigger: HotkeyTrigger) {
        self.trigger = trigger
        spec = trigger.spec
    }

    public mutating func reset() { isDown = false }

    public mutating func feed(type: Int, keycode: Int, flags: UInt64, autorepeat: Bool = false) -> KeyAction? {
        switch type {
        case RawKeyEvent.flagsChanged:
            guard spec.isModifier, keycode == spec.keycode else { return nil }
            let pressed = flags & spec.mask != 0
            if pressed && !isDown {
                isDown = true
                return .triggerDown
            }
            if !pressed && isDown {
                isDown = false
                return .triggerUp
            }
            return nil
        case RawKeyEvent.keyDown:
            if keycode == KeyCode.esc { return .escDown }
            if !spec.isModifier && keycode == spec.keycode {
                if autorepeat || isDown { return nil }
                isDown = true
                return .triggerDown
            }
            return isDown ? .otherKey : nil
        case RawKeyEvent.keyUp:
            if keycode == KeyCode.esc { return .escUp }
            if !spec.isModifier && keycode == spec.keycode && isDown {
                isDown = false
                return .triggerUp
            }
            return nil
        default:
            return nil
        }
    }
}
