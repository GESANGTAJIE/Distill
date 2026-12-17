import Foundation
import Testing

@testable import DistillCore

/// N17: with no usable speech model the key press records nothing (plan 0011).
@MainActor @Suite struct DictationSpeechModelTests {
    private func env(_ status: SpeechModelStatus, hold: Bool) -> (Env, Box) {
        let e = Env()
        if hold { e.useHoldMode() } else { e.settings.hotkey.mode = .toggle }
        let box = Box(status)
        e.dictation.speechModel = { box.status }
        return (e, box)
    }

    @MainActor final class Box {
        var status: SpeechModelStatus
        init(_ status: SpeechModelStatus) { self.status = status }
    }

    private func expectRefused(_ e: Env, _ notice: Notice) {
        #expect(e.dictation.phase == .idle)
        #expect(e.recorder.startCalls == 0 && e.recorder.cancelCalls == 0)
        #expect(e.dictation.notice == notice && notice.action == .openSpeechModel)
        #expect(e.feedback.sounds == [.error])
        #expect(e.diagnostics.records.map(\.outcome) == [.speechModelMissing])
        #expect(e.delivery.calls.isEmpty && e.fakeHistory.records.isEmpty)
    }

    @Test(arguments: [true, false])
    func aMissingModelRefusesTheKeyAndLeavesTheMicrophoneClosed(hold: Bool) async {
        let (e, _) = env(.missing, hold: hold)
        await e.startRecording()
        expectRefused(e, .speechModelMissing)
        #expect(e.dictation.notice?.text == "语音模型还没装好，没有录音" && e.dictation.notice?.seconds == 6)
        // The key comes up (hold mode) or is pressed again (toggle): nothing odd happens, no second notice or sound.
        if hold { e.send(.triggerUp) }
        await e.pump()
        #expect(e.dictation.phase == .idle && e.feedback.sounds == [.error] && e.recorder.startCalls == 0)
        #expect(e.diagnostics.records.count == 1)
    }

    @Test(arguments: [true, false])
    func aModelThatCannotBeLoadedHasItsOwnNotice(hold: Bool) async {
        let (e, _) = env(.unloadable("原因只进日志"), hold: hold)
        await e.startRecording()
        expectRefused(e, .speechModelUnusable)
        #expect(e.dictation.notice?.text == "语音模型不能用，没有录音")
        #expect(!(e.dictation.notice?.text.contains("原因") ?? true))
    }

    @Test(arguments: [true, false])
    func recordingWorksOnceTheModelBecomesUsable(hold: Bool) async {
        let (e, box) = env(.missing, hold: hold)
        await e.startRecording()
        if hold { e.send(.triggerUp) }
        #expect(e.recorder.startCalls == 0)
        box.status = .ready
        await e.startRecording()
        #expect(e.dictation.phase == .recording && e.recorder.startCalls == 1)
        #expect(e.dictation.notice == nil)
        #expect(e.feedback.sounds == [.error, .start])
        if hold {
            e.clock.advance(1)
            e.send(.triggerUp)
            await e.dictation.drain()
        } else {
            await e.finishAndWait()
        }
        #expect(e.delivery.calls.count == 1)
    }

    @Test(arguments: [SpeechModelStatus.checking, .mismatch, .ready], [true, false])
    func checkingAndMismatchStillRecord(status: SpeechModelStatus, hold: Bool) async {
        let (e, _) = env(status, hold: hold)
        await e.startRecording()
        #expect(e.dictation.phase == .recording && e.recorder.startCalls == 1 && e.dictation.notice == nil)
        #expect(e.diagnostics.records.isEmpty)
    }

    @Test func theDefaultReaderIsUsableSoNothingElseChanges() async {
        let e = Env()
        await e.startRecording()
        #expect(e.dictation.phase == .recording)
    }

    @Test func theRefusalCarriesNothingTheUserSaid() throws {
        let line = try DiagnosticRecord(
            time: "2026-12-17T10:00:00+08:00", targetBundleID: "com.x", mode: "pyramid", outcome: .speechModelMissing
        ).jsonLine()
        #expect(line.contains("\"speechModelMissing\""))
    }
}
