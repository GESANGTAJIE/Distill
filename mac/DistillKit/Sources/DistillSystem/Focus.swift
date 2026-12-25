import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DistillCore
import Foundation

/// A look at the front app and the focused element. Roles and flags only, never any text.
public enum Focus {
    @MainActor public static func frontmostApp() -> AppInfo? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return AppInfo(
            name: app.localizedName ?? "", bundleID: app.bundleIdentifier ?? "", pid: app.processIdentifier)
    }

    /// How long one look may take in all. The keyboard of the whole system waits meanwhile, because the hotkey listener
    /// runs on the same thread.
    static let budget: TimeInterval = 0.4

    /// What is left for the next question; nil when the time is up (0 would mean the system's default of 6 s).
    static func timeLeft(until deadline: TimeInterval, now: TimeInterval) -> Float? {
        deadline > now ? Float(deadline - now) : nil
    }

    /// Can block for up to `budget` when the focused app does not answer. When Distill itself is in front the answer
    /// comes from its own window's first responder: asking the accessibility API about our own process would wait
    /// for the main thread, which is the one asking (N10).
    @MainActor public static func snapshot() -> FocusSnapshot {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return ownSnapshot(firstResponder: NSApp.keyWindow?.firstResponder)
        }
        var s = FocusSnapshot()
        s.secureInput = IsSecureEventInputEnabled()
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        /// Gives the next question the rest of the time; false when there is none.
        func hasTime(for element: AXUIElement) -> Bool {
            guard let left = timeLeft(until: deadline, now: ProcessInfo.processInfo.systemUptime) else { return false }
            AXUIElementSetMessagingTimeout(element, left)
            return true
        }
        let system = AXUIElementCreateSystemWide()
        _ = hasTime(for: system)
        var focused: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(system, "AXFocusedUIElement" as CFString, &focused)
        guard err == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            s.readError = err == .success ? -1 : err.rawValue
            return s
        }
        let element = focused as! AXUIElement  // the type id was checked above
        func string(_ attribute: String) -> (String?, AXError) {
            guard hasTime(for: element) else { return (nil, .cannotComplete) }
            var value: CFTypeRef?
            let e = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
            return (e == .success ? value as? String : nil, e)
        }
        func settable(_ attribute: String) -> Bool {
            guard hasTime(for: element) else { return false }
            var b: DarwinBoolean = false
            return AXUIElementIsAttributeSettable(element, attribute as CFString, &b) == .success && b.boolValue
        }
        let (role, roleError) = string("AXRole")
        s.role = role
        s.readError = roleError.rawValue
        s.subrole = string("AXSubrole").0
        s.selectedRangeSettable = settable("AXSelectedTextRange")
        s.valueSettable = settable("AXValue")
        return s
    }

    /// What a first responder of Distill's own window looks like, in the words of the accessibility roles. Only a
    /// text box that can be typed into is editable; a responder of any other kind cannot be told, which for our own
    /// window means copy. Roles and flags only, never the text.
    @MainActor public static func ownSnapshot(firstResponder: NSResponder?) -> FocusSnapshot {
        guard let text = firstResponder as? NSTextView else { return FocusSnapshot(readError: -1) }
        if text.delegate is NSSecureTextField { return FocusSnapshot(role: "AXTextField", subrole: "AXSecureTextField") }
        guard text.isEditable else { return FocusSnapshot(role: "AXStaticText") }
        return FocusSnapshot(role: text.isFieldEditor ? "AXTextField" : "AXTextArea", valueSettable: true)
    }
}
