import Foundation
import Testing

@testable import DistillCore

/// N19: the user left (sleep, lock, user switch) while a dictation was under way.
@MainActor @Suite struct DictationAwayTests {
    @Test(arguments: [
        (AwayReason.sleep, DiagnosticEndedBy.sleep), (.lock, .lock), (.sessionSwitch, .sessionSwitch),
    ])
    func leavingWhileRecordingEndsItAndProcessesIt(reason: AwayReason, endedBy: DiagnosticEndedBy) async throws {
        let e = Env()
        await e.startRecording()
        e.dictation.userLeft(reason)
        await e.dictation.drain()
        #expect(e.recorder.stopCalls == 1)
        let record = try #require(e.diagnostics.records.first)
        #expect(record.endedBy == endedBy)
        #expect(record.outcome == .copied)
        #expect(e.delivery.calls.isEmpty)
        #expect(e.delivery.copies.count == 1)
    }

    @Test func leavingWhileIdleDoesNothing() async throws {
        let e = Env()
        e.dictation.userLeft(.sleep)
        await e.pump()
        #expect(e.dictation.phase == .idle && e.dictation.notice == nil)
        #expect(e.feedback.notifications.isEmpty && e.diagnostics.records.isEmpty)
        // And it does not mark the next dictation.
        await e.startRecording()
        await e.finishAndWait()
        #expect(e.delivery.calls.count == 1 && e.delivery.copies.isEmpty)
    }

    @Test func leavingWhileTheMicrophoneIsOpeningIsTreatedAsTooShort() async throws {
        let e = Env()
        e.recorder.holdStart = true
        e.send(.triggerDown)
        await e.pump()
        #expect(e.dictation.phase == .starting)
        e.dictation.userLeft(.lock)
        #expect(e.dictation.phase == .idle)
        #expect(e.dictation.notice == .tooShort)
        e.recorder.releaseStart()
        await e.pump()
        #expect(e.dictation.phase == .idle)
        #expect(e.diagnostics.records.map(\.outcome) == [.tooShort])
        #expect(e.diagnostics.records.first?.endedBy == .lock)
        #expect(e.feedback.notifications.isEmpty)
    }

    @Test func aTooShortRecordingIsStillDiscardedWhenTheUserLeaves() async throws {
        let e = Env()
        e.recorder.recording = Recording(samples: [Float](repeating: 0.1, count: 3200), sampleRate: 16000)
        await e.startRecording()
        e.dictation.userLeft(.sleep)
        await e.dictation.drain()
        #expect(e.diagnostics.records.map(\.outcome) == [.tooShort])
        #expect(e.diagnostics.records.first?.endedBy == .sleep)
        #expect(e.delivery.copies.isEmpty && e.feedback.notifications.isEmpty)
    }

    @Test func leavingWhileTranscribingOnlyCopies() async throws {
        let e = Env()
        let gate = Gate()
        e.transcriber.set { $0.gate = gate }
        await e.startRecording()
        e.send(.triggerDown)
        #expect(await gate.waitUntilEntered())
        #expect(e.dictation.phase == .transcribing)
        e.dictation.userLeft(.sleep)
        await gate.release()
        await e.dictation.drain()
        #expect(e.delivery.calls.isEmpty)
        #expect(e.delivery.copies.count == 1)
        #expect(e.diagnostics.records.first?.endedBy == .user)
        #expect(e.diagnostics.records.first?.outcome == .copied)
        #expect(e.diagnostics.records.first?.away == "sleep")
        #expect(e.dictation.notice == .copied(polished: true))
        let note = try #require(e.feedback.notifications.first)
        #expect(note.title == "睡眠前说的话已复制")
        #expect(note.body == "按 ⌘V 粘贴，文字也在历史里")
    }

    @Test func leavingWhileOrganizingOnlyCopiesEvenInDistillsOwnWindow() async throws {
        let e = Env()
        e.delivery.app = AppInfo(name: "Distill", bundleID: "app.distill.Distill", pid: 1)
        let gate = Gate()
        e.polisher.set { $0.gate = gate }
        await e.startRecording()
        e.send(.triggerDown)
        #expect(await gate.waitUntilEntered())
        #expect(e.dictation.phase == .organizing)
        e.dictation.userLeft(.sessionSwitch)
        await gate.release()
        await e.dictation.drain()
        #expect(e.delivery.calls.isEmpty && e.delivery.copies.count == 1)
        #expect(e.feedback.notifications.first?.title == "切换用户前说的话已复制")
    }

    @Test func awayWithAFallbackSendsOnlyTheAwayNotification() async throws {
        let e = Env()
        e.polisher.set {
            $0.failure = "boom"
            $0.failureKind = .http
            $0.failureSummary = "boom"
        }
        let gate = Gate()
        e.transcriber.set { $0.gate = gate }
        await e.startRecording()
        e.send(.triggerDown)
        #expect(await gate.waitUntilEntered())
        e.dictation.userLeft(.sleep)
        await gate.release()
        await e.dictation.drain()
        #expect(e.feedback.notifications.count == 1)
        #expect(e.feedback.notifications.first?.title == "睡眠前说的话已复制")
        #expect(e.feedback.notifications.first?.body == "整理失败，复制的是原文。按 ⌘V 粘贴，文字也在历史里")
        #expect(e.dictation.notice == .fallbackCopied)
    }

    @Test func withTheHistoryOffTheNotificationDoesNotClaimTheHistory() async throws {
        let e = Env()
        e.settings.history.enabled = false
        let gate = Gate()
        e.transcriber.set { $0.gate = gate }
        await e.startRecording()
        e.send(.triggerDown)
        #expect(await gate.waitUntilEntered())
        e.dictation.userLeft(.lock)
        await gate.release()
        await e.dictation.drain()
        let note = try #require(e.feedback.notifications.first)
        #expect(note.title == "锁屏前说的话已复制")
        #expect(note.body == "按 ⌘V 粘贴")
    }

    @Test func theNextDictationIsNotMarkedAsAway() async throws {
        let e = Env()
        await e.startRecording()
        e.dictation.userLeft(.sleep)
        await e.dictation.drain()
        await e.startRecording()
        await e.finishAndWait()
        #expect(e.delivery.calls.count == 1)
    }

    @Test func prepareMsAndEndedByAreRecorded() async throws {
        let e = Env()
        await e.startRecording()
        await e.finishAndWait()
        let record = try #require(e.diagnostics.records.first)
        #expect(record.endedBy == .user)
        #expect(record.prepareMs != nil)
    }

    @Test func aRecordingThatHitsTheLimitSaysSo() async throws {
        let e = Env()
        e.settings.audio.maxSeconds = 5
        await e.startRecording()
        e.recorder.elapsed = 6
        e.dictation.tick()
        await e.dictation.drain()
        #expect(e.diagnostics.records.first?.endedBy == .maxDuration)
    }

    @Test func anOldDiagnosticsLineStillDecodes() throws {
        let old = """
            {"averageDbfs":-20,"delivery":"sent","llmHealth":"available","mode":"pyramid","outcome":"sent",\
            "recordedSeconds":2,"time":"2026-12-10T10:00:00+08:00","usedFallback":false}
            """
        let record = try JSONDecoder().decode(DiagnosticRecord.self, from: Data(old.utf8))
        #expect(record.endedBy == nil && record.prepareMs == nil && record.away == nil)
        let line = try DiagnosticRecord(
            time: "t", targetBundleID: nil, mode: "raw", outcome: .sent, endedBy: .sleep, prepareMs: 12
        ).jsonLine()
        let back = try JSONDecoder().decode(DiagnosticRecord.self, from: Data(line.utf8))
        #expect(back.endedBy == .sleep && back.prepareMs == 12)
    }
}

@Suite struct OverlayPlacementTests {
    private let frames = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 0, width: 1200, height: 800)]

    @Test func theMouseOnTheSecondScreen() {
        #expect(OverlayPlacement.screenIndex(containing: CGPoint(x: 1500, y: 400), frames: frames) == 1)
    }

    @Test func theSeamBelongsToTheScreenOnItsRight() {
        #expect(OverlayPlacement.screenIndex(containing: CGPoint(x: 1000, y: 400), frames: frames) == 1)
        #expect(OverlayPlacement.screenIndex(containing: CGPoint(x: 999.9, y: 400), frames: frames) == 0)
    }

    @Test func outsideEveryScreen() {
        #expect(OverlayPlacement.screenIndex(containing: CGPoint(x: -5, y: 400), frames: frames) == nil)
        #expect(OverlayPlacement.screenIndex(containing: CGPoint(x: 500, y: 900), frames: frames) == nil)
    }

    @Test func noScreens() {
        #expect(OverlayPlacement.screenIndex(containing: .zero, frames: []) == nil)
    }
}
