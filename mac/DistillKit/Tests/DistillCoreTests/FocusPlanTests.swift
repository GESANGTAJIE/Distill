import Testing

@testable import DistillCore

@Suite struct DeliveryPlanTests {
    private let chat = AppInfo(name: "聊天", bundleID: "c", pid: 10)
    private let other = AppInfo(name: "别的", bundleID: "o", pid: 11)

    private let own = AppInfo(name: "Distill", bundleID: "app.distill", pid: 77)

    private func plan(target: AppInfo? = nil, frontmost: AppInfo? = nil, _ focus: FocusSnapshot) -> DeliveryPlan {
        planDelivery(target: target, frontmost: frontmost, focus: focus)
    }

    private func ownPlan(target: AppInfo? = nil, frontmost: AppInfo?, _ focus: FocusSnapshot) -> DeliveryPlan {
        planDelivery(target: target, frontmost: frontmost, focus: focus, ownPID: 77)
    }

    /// N10, after N4 item 2: our own window pastes only into a text box, never sends, and copies when it cannot tell.
    @Test func n10OwnWindow() {
        #expect(ownPlan(target: own, frontmost: own, FocusSnapshot(role: "AXTextField")) == .pasteOnly)
        #expect(ownPlan(target: own, frontmost: own, FocusSnapshot(role: "AXTextArea")) == .pasteOnly)
        #expect(ownPlan(target: own, frontmost: own, FocusSnapshot(role: "AXButton")) == .copyOnly)
        #expect(ownPlan(target: own, frontmost: own, FocusSnapshot(readError: -1)) == .copyOnly)
        #expect(ownPlan(target: own, frontmost: own, FocusSnapshot(role: "AXWebArea")) == .copyOnly)
        // A password field and secure input still win.
        #expect(ownPlan(target: own, frontmost: own, FocusSnapshot(role: "AXTextField", subrole: "AXSecureTextField")) == .copyOnly)
        #expect(ownPlan(target: own, frontmost: own, FocusSnapshot(role: "AXTextField", secureInput: true)) == .copyOnly)
        // The app changed meanwhile (item 1): copy.
        #expect(ownPlan(target: chat, frontmost: own, FocusSnapshot(role: "AXTextField")) == .copyOnly)
        // Other apps are unaffected by the own pid.
        #expect(ownPlan(target: chat, frontmost: chat, FocusSnapshot(readError: -1)) == .paste)
    }

    /// N4 items 1-5, in order.
    @Test func n4Order() {
        let field = FocusSnapshot(role: "AXTextField")
        let button = FocusSnapshot(role: "AXButton")
        // 1. The app changed: copy only, whatever the focus looks like.
        #expect(plan(target: chat, frontmost: other, field) == .copyOnly)
        // 2. Password box or secure input.
        #expect(plan(target: chat, frontmost: chat, FocusSnapshot(role: "AXTextField", subrole: "AXSecureTextField")) == .copyOnly)
        #expect(plan(target: chat, frontmost: chat, FocusSnapshot(role: "AXTextField", secureInput: true)) == .copyOnly)
        #expect(plan(target: chat, frontmost: chat, FocusSnapshot(secureInput: true, readError: -25212)) == .copyOnly)
        // 3. Editable.
        #expect(plan(target: chat, frontmost: chat, field) == .paste)
        #expect(plan(target: chat, frontmost: chat, FocusSnapshot(role: "AXGroup", selectedRangeSettable: true)) == .paste)
        // 4. Cannot read the focus, or the role is unknown: paste as before.
        #expect(plan(target: chat, frontmost: chat, FocusSnapshot(readError: -25212)) == .paste)
        #expect(plan(target: chat, frontmost: chat, FocusSnapshot(role: "AXWebArea")) == .paste)
        // 5. Clearly not editable.
        #expect(plan(target: chat, frontmost: chat, button) == .copyOnly)
    }

    @Test func anUnknownAppOnEitherSideIsNotASwitch() {
        let field = FocusSnapshot(role: "AXTextField")
        #expect(plan(target: nil, frontmost: other, field) == .paste)
        #expect(plan(target: chat, frontmost: nil, field) == .paste)
        #expect(plan(target: nil, frontmost: nil, field) == .paste)
        #expect(plan(target: nil, frontmost: nil, FocusSnapshot(role: "AXButton")) == .copyOnly)
    }
}

@Suite struct SilenceDetectorTests {
    @Test func leadingSilenceAfterThreeSecondsNotCountingTheHead() {
        var d = SilenceDetector()
        // Quiet counting starts at 0.6 s, so the warning comes at 3.6 s.
        let r1 = d.update(level: 0, at: 0.3)
        #expect(!r1)
        let r2 = d.update(level: 0, at: 3.59)
        #expect(!r2)
        let r3 = d.update(level: 0, at: 3.6)
        #expect(r3)
    }

    @Test func soundInTheHeadIsIgnored() {
        var d = SilenceDetector()
        let r4 = d.update(level: 0.5, at: 0.2)
        #expect(!r4)  // the start sound leaking in
        let r5 = d.update(level: 0, at: 3.5)
        #expect(!r5)
        let r6 = d.update(level: 0, at: 3.6)
        #expect(r6)  // it did not count as speech: the short limit still applies
    }

    @Test func afterSpeechTheLimitIsTenSeconds() {
        var d = SilenceDetector()
        let r7 = d.update(level: 0.1, at: 1)
        #expect(!r7)
        let r8 = d.update(level: 0, at: 1.5)
        #expect(!r8)
        let r9 = d.update(level: 0, at: 11.4)
        #expect(!r9)
        let r10 = d.update(level: 0, at: 11.5)
        #expect(r10)
    }

    @Test func soundRestoresAtOnceAndTheCountStartsOver() {
        var d = SilenceDetector()
        let r11 = d.update(level: 0, at: 4)
        #expect(r11)
        let r12 = d.update(level: 0.02, at: 4.1)
        #expect(!r12)  // the threshold itself counts as sound
        let r13 = d.update(level: 0.019, at: 14)
        #expect(!r13)
        let r14 = d.update(level: 0.019, at: 24)
        #expect(r14)
    }

    @Test func aSwitchStartsCountingAgain() {
        var d = SilenceDetector()
        let r15 = d.update(level: 0, at: 4)
        #expect(r15)
        d.restart(at: 5)
        #expect(!d.isSilent)
        let r16 = d.update(level: 0, at: 5.3)
        #expect(!r16)  // new head
        let r17 = d.update(level: 0, at: 8.5)
        #expect(!r17)
        let r18 = d.update(level: 0, at: 8.6)
        #expect(r18)
    }
}
