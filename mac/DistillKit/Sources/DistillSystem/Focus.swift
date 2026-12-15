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

    /// Can block for up to 0.4 s when the focused app does not answer.
    @MainActor public static func snapshot() -> FocusSnapshot {
        var s = FocusSnapshot()
        s.secureInput = IsSecureEventInputEnabled()
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.4)
        var focused: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(system, "AXFocusedUIElement" as CFString, &focused)
        guard err == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            s.readError = err == .success ? -1 : err.rawValue
            return s
        }
        let element = focused as! AXUIElement  // the type id was checked above
        func string(_ attribute: String) -> (String?, AXError) {
            var value: CFTypeRef?
            let e = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
            return (e == .success ? value as? String : nil, e)
        }
        func settable(_ attribute: String) -> Bool {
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
}
