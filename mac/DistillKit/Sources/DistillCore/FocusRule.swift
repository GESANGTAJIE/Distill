import Foundation

/// What the focused element looked like through the accessibility API. Never carries text content.
public struct FocusSnapshot: Sendable, Equatable {
    public var role: String?
    public var subrole: String?
    public var selectedRangeSettable: Bool
    public var valueSettable: Bool
    /// System-wide secure keyboard input is on (IsSecureEventInputEnabled): some app has a password field focused.
    public var secureInput: Bool
    /// AXError of reading the focused element or its role; 0 means success.
    public var readError: Int32

    public init(
        role: String? = nil, subrole: String? = nil,
        selectedRangeSettable: Bool = false, valueSettable: Bool = false, secureInput: Bool = false,
        readError: Int32 = 0
    ) {
        self.role = role
        self.subrole = subrole
        self.selectedRangeSettable = selectedRangeSettable
        self.valueSettable = valueSettable
        self.secureInput = secureInput
        self.readError = readError
    }
}

public enum FocusVerdict: String, Sendable, Equatable {
    case editable = "可编辑"
    case notEditable = "不可编辑"
    case undetermined = "无法判断"
    case secure = "密码框"
}

private let editableRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]

private let nonEditableRoles: Set<String> = [
    "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXSlider",
    "AXList", "AXTable", "AXOutline", "AXRow", "AXCell", "AXColumn",
    "AXImage", "AXStaticText", "AXMenu", "AXMenuItem", "AXMenuBar", "AXMenuBarItem",
    "AXToolbar", "AXTabGroup", "AXTab", "AXSegmentedControl", "AXScrollBar", "AXLink",
]

/// design.md section 17 N4, items 2-5 (item 1, the app switch, is decided elsewhere).
public func classifyFocus(_ f: FocusSnapshot) -> FocusVerdict {
    if f.secureInput { return .secure }
    if f.readError != 0 { return .undetermined }
    if f.subrole == "AXSecureTextField" { return .secure }
    if let role = f.role, editableRoles.contains(role) { return .editable }
    if f.selectedRangeSettable { return .editable }
    if let role = f.role, nonEditableRoles.contains(role) { return .notEditable }
    return .undetermined
}

public enum DeliveryPlan: String, Sendable, Equatable {
    /// Paste, and press the send key if the settings ask for it.
    case paste
    /// Paste and never send: the words go into a text box of Distill's own window (N10).
    case pasteOnly
    case copyOnly
}

/// design.md section 17 N4, items 1-5 in order; the first hit wins; N10 comes after item 2.
/// An unknown pid on either side is not a switch (same as paste.py).
/// `ownPID` is this process: when it is in front, the focus snapshot describes Distill's own window, and only a
/// clearly editable field gets the words (without the send key). Everything else, including "cannot tell", copies.
public func planDelivery(target: AppInfo?, frontmost: AppInfo?, focus: FocusSnapshot, ownPID: Int32? = nil) -> DeliveryPlan {
    if let target, let frontmost, target.pid != frontmost.pid { return .copyOnly }
    let verdict = classifyFocus(focus)
    if verdict == .secure { return .copyOnly }
    if let ownPID, frontmost?.pid == ownPID { return verdict == .editable ? .pasteOnly : .copyOnly }
    switch verdict {
    case .secure, .notEditable: return .copyOnly
    case .editable, .undetermined: return .paste
    }
}
