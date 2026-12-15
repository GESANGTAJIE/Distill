import Foundation
import Testing

@testable import DistillCore

private let words = [Float](repeating: 0.1, count: 16000)

/// The draft of a recording: when it starts, how it is fed, when it goes (docs/plans/0008).
@MainActor @Suite struct DictationJournalTests {
    private func make(_ configure: (Env) -> Void = { _ in }) -> (Env, FakeJournal) {
        let e = Env(journalInLog: true)
        configure(e)
        return (e, e.fakeJournal)
    }

    // MARK: Starting

    @Test func theDraftBeginsOnlyWhenTheMicrophoneIsReallyOpen() async throws {
        let (e, journal) = make { $0.recorder.holdStart = true }
        e.send(.triggerDown)
        await e.pump()
        #expect(e.dictation.phase == .starting && journal.drafts.isEmpty)
        e.recorder.releaseStart()
        await e.pump()
        #expect(e.dictation.phase == .recording && journal.drafts.count == 1)
        let info = try journal.drafts.element(0).info
        #expect(info.appName == "Chat" && info.record.targetBundleID == "com.example.chat")
        #expect(info.record.mode == "pyramid")
    }

    @Test func noDraftWhenTheMicrophoneFailsToOpen() async throws {
        let (e, journal) = make { $0.recorder.startError = MicrophoneError.unavailable }
        await e.startRecording()
        #expect(journal.drafts.isEmpty)
    }

    @Test func noDraftWithTheHistoryOff() async throws {
        let (e, journal) = make { $0.settings.history.enabled = false }
        await e.startRecording()
        await e.finishAndWait()
        #expect(journal.drafts.isEmpty)
        #expect(e.dictation.notice != nil)
    }

    // MARK: Feeding

    @Test func newSamplesGoToTheDraftAtMostOnceASecond() async throws {
        let (e, journal) = make()
        await e.startRecording()
        let draft = try journal.drafts.element(0)
        e.recorder.untaken = [Recording(samples: words, sampleRate: 16000)]
        e.clock.advance(0.5)
        e.dictation.tick()
        #expect(draft.appended.isEmpty)
        e.clock.advance(0.6)
        e.dictation.tick()
        #expect(draft.appended.count == 1)
        e.recorder.untaken = [Recording(samples: words, sampleRate: 16000)]
        e.clock.advance(0.9)
        e.dictation.tick()
        #expect(draft.appended.count == 1)
        e.clock.advance(0.2)
        e.dictation.tick()
        #expect(draft.appended.count == 2)
    }

    @Test func partsFromSeveralDevicesAllGoIn() async throws {
        let (e, journal) = make()
        await e.startRecording()
        e.recorder.untaken = [Recording(samples: words, sampleRate: 48000), Recording(samples: words, sampleRate: 16000)]
        e.clock.advance(1.1)
        e.dictation.tick()
        #expect(try journal.drafts.element(0).appended.map(\.sampleRate) == [48000, 16000])
    }

    @Test func theRestGoesInBeforeTheRecorderStops() async throws {
        let (e, journal) = make()
        await e.startRecording()
        e.recorder.untaken = [Recording(samples: words, sampleRate: 16000)]
        e.send(.triggerDown)  // finish
        #expect(try journal.drafts.element(0).appended.count == 1)
        await e.dictation.drain()
    }

    // MARK: When it goes

    @Test func goesOnceTheHistoryHoldsTheRecordingAndItsFile() async throws {
        let (e, journal) = make()
        await e.startRecording()
        await e.finishAndWait()
        let draft = try journal.drafts.element(0)
        #expect(draft.discards == 1)
        // After the record exists and its file is saved, before the words are even recognised.
        let events = e.log.all
        #expect(events.firstIndex(of: "saveAudio")! < events.firstIndex(of: "insert:processing")!)
        #expect(events.firstIndex(of: "insert:processing")! < events.firstIndex(of: "discard")!)
        #expect(events.firstIndex(of: "discard")! < events.firstIndex(of: "deliver")!)
    }

    @Test func withoutAnAudioFileItWaitsForTheWords() async throws {
        for variant in 0..<2 {
            let (e, journal) = make {
                if variant == 0 { $0.settings.history.keepAudio = false } else { $0.fakeHistory.failAudio() }
            }
            await e.startRecording()
            await e.finishAndWait()
            let events = e.log.all
            let discard = events.firstIndex(of: "discard")!
            #expect(try journal.drafts.element(0).discards == 1, "variant \(variant)")
            #expect(events.firstIndex(of: "insert:processing")! < discard, "variant \(variant)")
            // The words were written (an update of the same row) before the draft went.
            #expect(events[..<discard].contains("update:processing"), "variant \(variant)")
            #expect(e.fakeHistory.record?.rawText.isEmpty == false)
        }
    }

    @Test func staysWhenTheHistoryCannotStoreIt() async throws {
        let (e, journal) = make { $0.fakeHistory.failNextInserts(100) }
        await e.startRecording()
        await e.finishAndWait()
        #expect(try journal.drafts.element(0).discards == 0)
        #expect(e.dictation.phase == .idle)  // the words are still delivered
        #expect(!e.delivery.calls.isEmpty)
    }

    @Test func staysWhenOnlyTheFirstWriteFailsAndGoesWithTheWords() async throws {
        let (e, journal) = make { $0.fakeHistory.failNextInserts(1) }
        await e.startRecording()
        await e.finishAndWait()
        let events = e.log.all
        // The first insert failed; the second one (with the words) went through, and only then did the draft go.
        #expect(events.filter { $0 == "insert:processing" }.count == 2)
        #expect(try journal.drafts.element(0).discards == 1)
        #expect(events.lastIndex(of: "insert:processing")! < events.firstIndex(of: "discard")!)
    }

    @Test func recognitionFailureWithoutAFileKeepsTheDraft() async throws {
        let (e, journal) = make {
            $0.settings.history.keepAudio = false
            $0.transcriber.set { $0.error = MicrophoneError.unavailable }
        }
        await e.startRecording()
        await e.finishAndWait()
        #expect(try journal.drafts.element(0).discards == 0)
    }

    @Test func cancelDiscardsAtOnce() async throws {
        // Under and over ten seconds (the second keeps the recording in memory for "恢复", not on the disk).
        for elapsed in [3.0, 15.0] {
            let (e, journal) = make { $0.recorder.elapsed = elapsed }
            await e.startRecording()
            e.send(.escape)
            #expect(try journal.drafts.element(0).discards == 1, "elapsed \(elapsed)")
        }
    }

    @Test func recoveringACancelledRecordingMakesNoNewDraft() async throws {
        let (e, journal) = make { $0.recorder.elapsed = 15 }
        await e.startRecording()
        e.send(.escape)
        e.dictation.recover()
        await e.dictation.drain()
        #expect(try journal.drafts.count == 1 && journal.drafts.element(0).discards == 1)
        #expect(!e.delivery.calls.isEmpty)
    }

    @Test func tooShortNoSignalAndStoppedMicrophoneDiscardAtOnce() async throws {
        let (e1, j1) = make { $0.recorder.recording = Recording(samples: [Float](repeating: 0.1, count: 100), sampleRate: 16000) }
        await e1.startRecording()
        await e1.finishAndWait()
        #expect(try j1.drafts.element(0).discards == 1)

        let (e2, j2) = make { $0.recorder.peak = 0 }
        await e2.startRecording()
        await e2.finishAndWait()
        #expect(try j2.drafts.element(0).discards == 1)

        let (e3, j3) = make {
            $0.recorder.peak = 0
            $0.recorder.health = .stopped
        }
        await e3.startRecording()
        e3.dictation.tick()
        #expect(try j3.drafts.element(0).discards == 1)
        #expect(e3.delivery.calls.isEmpty)
    }

    @Test func aTriggerThatBecameAKeyCombinationDiscards() async throws {
        let (e, journal) = make { $0.useHoldMode() }
        await e.startRecording()
        e.send(.otherKey)
        #expect(try journal.drafts.element(0).discards == 1)
    }

    @Test func aCancelledJobAlwaysDiscards() async throws {
        let gate = Gate()
        let (e, journal) = make {
            $0.transcriber.set { $0.gate = gate }
            $0.fakeHistory.failNextInserts(100)  // even when nothing could be stored
        }
        await e.startRecording()
        e.send(.triggerDown)
        #expect(await gate.waitUntilEntered())
        e.send(.escape)
        await gate.release()
        await e.dictation.drain()
        #expect(try journal.drafts.element(0).discards == 1)
    }

    @Test func aNewerRecordingNeverTouchesAnOlderDraft() async throws {
        let gate = Gate()
        let (e, journal) = make { $0.transcriber.set { $0.gate = gate } }
        await e.startRecording()
        e.send(.triggerDown)  // finish: the first draft goes once its record exists
        #expect(await gate.waitUntilEntered())
        e.send(.escape)  // the job winds down in the background
        await e.startRecording()  // second recording while the first job still runs
        #expect(journal.drafts.count == 2)
        await gate.release()
        await e.dictation.drain()
        #expect(try journal.drafts.element(0).discards >= 1)
        #expect(try journal.drafts.element(1).discards == 0)
        e.send(.escape)
        #expect(try journal.drafts.element(1).discards == 1)
    }

    // MARK: Quitting

    @Test func quittingWhileRecordingWritesTheRestAndFlushesWithoutDelivering() async throws {
        let (e, journal) = make()
        await e.startRecording()
        e.recorder.untaken = [Recording(samples: words, sampleRate: 16000)]
        let sounds = e.feedback.sounds
        e.dictation.prepareToQuit()
        #expect(try journal.drafts.element(0).appended.count == 1 && journal.drafts.element(0).discards == 0)
        #expect(journal.flushes == 1)
        #expect(e.dictation.phase == .recording && e.feedback.sounds == sounds)
        #expect(e.delivery.calls.isEmpty && e.recorder.stopCalls == 0)
    }

    @Test func quittingWhileIdleOnlyFlushes() async throws {
        let (e, journal) = make()
        e.dictation.prepareToQuit()
        #expect(journal.flushes == 1 && journal.drafts.isEmpty)
    }

    // MARK: A draft that cannot be written

    @Test func aBrokenJournalDoesNotAffectTheRecordingOrTheDelivery() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let blocker = directory.appendingPathComponent("blocked")
        try Data("x".utf8).write(to: blocker)  // a file where the folder should be
        let e = Env(journal: FileRecordingJournal(directory: blocker.appendingPathComponent("recording")))
        await e.startRecording()
        e.recorder.untaken = [Recording(samples: words, sampleRate: 16000)]
        e.clock.advance(1.1)
        e.dictation.tick()
        await e.finishAndWait()
        #expect(e.delivery.calls.count == 1)
        #expect(e.fakeHistory.record?.status == "sent")
    }
}
