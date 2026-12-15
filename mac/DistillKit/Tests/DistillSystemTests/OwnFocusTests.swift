import AppKit
import Testing

@testable import DistillSystem

/// N10: the focus of Distill's own window is read from the first responder, not through the accessibility API.
private final class SecureField: NSSecureTextField, NSTextViewDelegate {}

@MainActor @Suite struct OwnFocusTests {
    @Test func aTypableTextViewIsEditable() {
        let field = NSTextView()
        field.isEditable = true
        field.isFieldEditor = true
        #expect(Focus.ownSnapshot(firstResponder: field).role == "AXTextField")
        field.isFieldEditor = false
        #expect(Focus.ownSnapshot(firstResponder: field).role == "AXTextArea")
    }

    @Test func aSelectableOnlyTextIsNotEditable() {
        let text = NSTextView()
        text.isEditable = false
        #expect(Focus.ownSnapshot(firstResponder: text).role == "AXStaticText")
    }

    @Test func aPasswordFieldIsSecure() {
        let editor = NSTextView()
        editor.isEditable = true
        editor.isFieldEditor = true
        // While a password field is being edited, its field editor's delegate is the field itself.
        let secure = SecureField()
        editor.delegate = secure
        #expect(Focus.ownSnapshot(firstResponder: editor).subrole == "AXSecureTextField")
    }

    @Test func nothingOrAnythingElseCannotBeTold() {
        #expect(Focus.ownSnapshot(firstResponder: nil).readError != 0)
        #expect(Focus.ownSnapshot(firstResponder: NSView()).readError != 0)
        #expect(Focus.ownSnapshot(firstResponder: NSButton()).readError != 0)
    }
}
