import ApplicationServices
import CoreGraphics
import DistillCore
import Foundation
import os

private let log = Logger(subsystem: "app.distill", category: "hotkey")

/// What the tap should do with one keyboard event: what to tell the state machine, and whether to swallow it.
public struct HotkeyOutput: Sendable, Equatable {
    public var events: [DictationEvent] = []
    public var swallow = false
}

/// The decisions of the hotkey, without the system: translation through `KeyTracker` and Esc swallowing.
public struct HotkeyRouter: Sendable {
    private var tracker: KeyTracker
    /// An Esc press was swallowed, so its auto-repeats and its release go the same way.
    private var swallowingEsc = false

    public init(trigger: HotkeyTrigger) { tracker = KeyTracker(trigger: trigger) }

    public var isTriggerDown: Bool { tracker.isDown }

    /// `trigger` is read from the settings for every event, so a change applies at once.
    public mutating func route(
        type: Int, keycode: Int, flags: UInt64, autorepeat: Bool, trigger: HotkeyTrigger, isBusy: Bool
    ) -> HotkeyOutput {
        var out = HotkeyOutput()
        if trigger != tracker.trigger {
            // The key was let go from our point of view; do not leave the state machine waiting for it.
            if tracker.isDown { out.events.append(.triggerUp) }
            tracker = KeyTracker(trigger: trigger)
        }
        if tracker.missedRelease(keycode: keycode, flags: flags) {
            tracker.reset()
            // Esc cancels by itself; ending the recording first would turn the cancelling into processing.
            if keycode != KeyCode.esc { out.events.append(.triggerUp) }
        }
        switch tracker.feed(type: type, keycode: keycode, flags: flags, autorepeat: autorepeat) {
        case .triggerDown: out.events.append(.triggerDown)
        case .triggerUp: out.events.append(.triggerUp)
        case .otherKey: out.events.append(.otherKey)
        case .escDown:
            if swallowingEsc {
                out.swallow = true
            } else if isBusy {
                swallowingEsc = true
                out.swallow = true
                out.events.append(.escape)
            }
        case .escUp:
            if swallowingEsc {
                swallowingEsc = false
                out.swallow = true
            }
        case nil: break
        }
        return out
    }

    /// The system switched the tap off. If the trigger was down its release may have been missed: report it.
    public mutating func reset() -> [DictationEvent] {
        let events: [DictationEvent] = tracker.isDown ? [.triggerUp] : []
        tracker.reset()
        swallowingEsc = false
        return events
    }
}

/// C callback of the event tap. The tap sits on the main run loop, so this runs on the main thread;
/// `assumeIsolated` asserts that. Only plain values cross into the handler.
private let eventTapCallback: CGEventTapCallBack = { _, type, event, refcon in
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let hotkey = Unmanaged<Hotkey>.fromOpaque(refcon).takeUnretainedValue()
    let keycode = Int(event.getIntegerValueField(.keyboardEventKeycode))
    let userData = event.getIntegerValueField(.eventSourceUserData)
    let autorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    let flags = event.flags.rawValue
    let swallow = MainActor.assumeIsolated {
        hotkey.handle(type: type, keycode: keycode, flags: flags, userData: userData, autorepeat: autorepeat)
    }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

/// Listens for the trigger key and Esc through a CGEventTap. Needs only the Accessibility permission.
///
/// The owner must live as long as the app (`AppModel`), never a window or a view: the tap holds an unretained
/// pointer to this object, so if the object goes away first, the next key press crashes (M0 finding).
@MainActor
public final class Hotkey {
    private var router: HotkeyRouter
    private let trigger: @MainActor () -> HotkeyTrigger
    private let isBusy: @MainActor () -> Bool
    private let onEvent: @MainActor (DictationEvent, TimeInterval) -> Void
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var retryTask: Task<Void, Never>?

    public init(
        trigger: @escaping @MainActor () -> HotkeyTrigger,
        isBusy: @escaping @MainActor () -> Bool,
        onEvent: @escaping @MainActor (DictationEvent, TimeInterval) -> Void
    ) {
        router = HotkeyRouter(trigger: trigger())
        self.trigger = trigger
        self.isBusy = isBusy
        self.onEvent = onEvent
    }

    public var isRunning: Bool { tap != nil }

    /// False when the system refuses the tap, which in practice means the Accessibility permission is missing.
    @discardableResult
    public func start() -> Bool {
        if tap != nil { return true }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: mask, callback: eventTapCallback, userInfo: me)
        else {
            log.notice("创建快捷键监听失败（通常是还没授权辅助功能）")
            return false
        }
        let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        source = src
        return true
    }

    /// Tries now and then every `interval` until it works, so granting the permission needs no restart.
    public func startWhenPermitted(every interval: Duration = .seconds(2)) {
        guard tap == nil, retryTask == nil else { return }
        retryTask = Task {
            while !Task.isCancelled, !start() {
                try? await Task.sleep(for: interval)
            }
            retryTask = nil
        }
    }

    /// After wake or unlock: switch the tap back on if the system left it off, or start it if it is gone. Keys let go
    /// in between were not seen, so nothing counts as held any more.
    public func ensureEnabled() {
        forgetHeldKeys()
        guard let tap else { return startWhenPermitted() }
        if !CGEvent.tapIsEnabled(tap: tap) {
            log.error("快捷键监听醒来后是关的，重新启用")
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    public func stop() {
        retryTask?.cancel()
        retryTask = nil
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        forgetHeldKeys()
    }

    /// The state machine hears about the release; in hold mode it would go on recording otherwise.
    private func forgetHeldKeys() {
        for event in router.reset() { onEvent(event, ProcessInfo.processInfo.systemUptime) }
    }

    /// Returns true to swallow the event.
    func handle(type: CGEventType, keycode: Int, flags: UInt64, userData: Int64, autorepeat: Bool) -> Bool {
        // CGEvent.timestamp is mach ticks (not nanoseconds) on Apple Silicon and is 0 for synthetic events, so it is not
        // used; the callback runs on the main thread right when the key arrives, so systemUptime is the same clock the
        // state machine uses.
        let now = ProcessInfo.processInfo.systemUptime
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            log.error("快捷键监听被系统停用，重新启用")
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            forgetHeldKeys()
            return false
        }
        if userData == distillEventMarker { return false }
        let out = router.route(
            type: Int(type.rawValue), keycode: keycode, flags: flags, autorepeat: autorepeat,
            trigger: trigger(), isBusy: isBusy())
        for event in out.events { onEvent(event, now) }
        return out.swallow
    }
}
