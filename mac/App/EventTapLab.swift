import ApplicationServices
import CoreGraphics
import Foundation
import Observation

private let distillEventMarker: Int64 = 0x4453_5431
private let keycodeRightOption = 61
private let keycodeEsc = 53
private let rightOptionMask: UInt64 = 0x40

/// C callback of the event tap. The tap is installed on the main run loop, so the callback runs on the
/// main thread; `assumeIsolated` asserts that. Only plain values cross into the main-actor handler.
private let eventTapCallback: CGEventTapCallBack = { _, type, event, refcon in
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let lab = Unmanaged<EventTapLab>.fromOpaque(refcon).takeUnretainedValue()
    let keycode = Int(event.getIntegerValueField(.keyboardEventKeycode))
    let userData = event.getIntegerValueField(.eventSourceUserData)
    let flags = event.flags.rawValue
    let swallow = MainActor.assumeIsolated {
        lab.handle(type: type, keycode: keycode, flags: flags, userData: userData)
    }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

/// S2: can Accessibility alone listen to right-Option and swallow Esc, or is Input Monitoring needed?
@MainActor @Observable
final class EventTapLab {
    var created = false
    var error = ""
    var rightOptionPresses = 0
    var escSwallowed = 0
    var reenabled = 0
    var simulateRecording = false
    var permsAtStart = ""
    var permsAtLastEvent = ""

    private var rightOptionDown = false
    private var escDownSwallowed = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    private static func perms() -> String {
        "辅助功能=\(AXIsProcessTrusted() ? "已授权" : "未授权")，输入监控=\(CGPreflightListenEventAccess() ? "已授权" : "未授权")"
    }

    func start() {
        guard tap == nil else { return }
        permsAtStart = Self.perms()
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        // Safe because the owner (DistillApp) lives as long as the process, so the tap never outlives `self`.
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: mask, callback: eventTapCallback, userInfo: me)
        else {
            created = false
            error = "创建事件监听失败（返回空）。通常是缺少权限；当时 \(permsAtStart)。"
            return
        }
        let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        source = src
        created = true
        error = ""
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        created = false
        rightOptionDown = false
        escDownSwallowed = false
    }

    var recording: Bool { simulateRecording || rightOptionDown }

    /// Returns true to swallow the event.
    func handle(type: CGEventType, keycode: Int, flags: UInt64, userData: Int64) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            reenabled += 1
            return false
        }
        if userData == distillEventMarker { return false }
        permsAtLastEvent = Self.perms()
        if type == .flagsChanged && keycode == keycodeRightOption {
            let down = flags & rightOptionMask != 0
            if down && !rightOptionDown { rightOptionPresses += 1 }
            rightOptionDown = down
            return false
        }
        guard keycode == keycodeEsc else { return false }
        if type == .keyDown {
            if recording {
                escDownSwallowed = true
                escSwallowed += 1
                return true
            }
            return false
        }
        if type == .keyUp, escDownSwallowed {
            escDownSwallowed = false
            return true
        }
        return false
    }
}
