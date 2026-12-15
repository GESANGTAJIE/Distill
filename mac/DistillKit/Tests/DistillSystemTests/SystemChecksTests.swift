import Testing

@testable import DistillSystem

@Suite struct SystemChecksTests {
    @Test func pgrepOutputIgnoresOurOwnProcess() {
        #expect(!pgrepFoundOthers("", ownPID: 100))
        #expect(!pgrepFoundOthers("100\n", ownPID: 100))
        #expect(pgrepFoundOthers("100\n4321\n", ownPID: 100))
        #expect(!pgrepFoundOthers("garbage\n", ownPID: 100))
    }

    @Test func settingsPagesAreTheDocumentedOnes() {
        #expect(SettingsPane.accessibility.url.hasSuffix("Privacy_Accessibility"))
        #expect(SettingsPane.microphone.url.hasSuffix("Privacy_Microphone"))
        #expect(SettingsPane.keyboard.url == "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
    }
}
