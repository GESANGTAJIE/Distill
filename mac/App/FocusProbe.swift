import AppKit
import Carbon.HIToolbox
import ApplicationServices
import DistillCore
import Foundation

/// A look at the focused UI element. Holds roles and flags only, never text content.
struct FocusProbe {
    var appName = ""
    var bundleID = ""
    var pid: pid_t = 0
    var snapshot = FocusSnapshot()
    var element: AXUIElement?

    var verdict: FocusVerdict { classifyFocus(snapshot) }

    @MainActor
    static func capture() -> FocusProbe {
        var p = FocusProbe()
        p.snapshot.secureInput = IsSecureEventInputEnabled()
        if let app = NSWorkspace.shared.frontmostApplication {
            p.appName = app.localizedName ?? ""
            p.bundleID = app.bundleIdentifier ?? ""
            p.pid = app.processIdentifier
        }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.4)
        var focused: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(system, "AXFocusedUIElement" as CFString, &focused)
        guard err == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            p.snapshot.readError = err == .success ? -1 : err.rawValue
            return p
        }
        let el = focused as! AXUIElement  // type id checked above
        p.element = el
        func string(_ attr: String) -> (String?, AXError) {
            var v: CFTypeRef?
            let e = AXUIElementCopyAttributeValue(el, attr as CFString, &v)
            return (e == .success ? v as? String : nil, e)
        }
        func settable(_ attr: String) -> Bool {
            var b: DarwinBoolean = false
            return AXUIElementIsAttributeSettable(el, attr as CFString, &b) == .success && b.boolValue
        }
        let (role, roleErr) = string("AXRole")
        p.snapshot.role = role
        p.snapshot.readError = roleErr.rawValue
        p.snapshot.subrole = string("AXSubrole").0
        p.snapshot.selectedRangeSettable = settable("AXSelectedTextRange")
        p.snapshot.valueSettable = settable("AXValue")
        return p
    }

    var description: String {
        let s = snapshot
        return "角色=\(s.role ?? "无") 子角色=\(s.subrole ?? "无") 选区可写=\(s.selectedRangeSettable) 值可写=\(s.valueSettable) 安全输入=\(s.secureInput ? "开" : "关") 错误码=\(s.readError)"
    }
}
