import Foundation
import Testing

@testable import DistillCore

private let rawText = "我觉得这个方案整体没有问题可以按计划推进"
private let polishedText = "方案没有问题，按计划推进。"
private let chat = AppInfo(name: "Chat", bundleID: "com.example.chat", pid: 42)

/// Delivery results, history contents, and what the user is told.
@MainActor @Suite struct DictationOutcomeTests {
    // MARK: Notices after delivery

    private func run(_ e: Env) async {
        await e.startRecording()
        await e.finishAndWait()
    }

    // py: test_hold_release_processes_and_sends, test_pasted_without_terminal_rule_has_no_suffix,
    // test_copied_and_failed_feedback (texts changed by N7)
    @Test func deliveredNoticesFollowTheTable() async throws {
        struct Case {
            var status: DeliveryStatus
            var app: AppInfo?
            var mode: PolishMode = .pyramid
            var notice: Notice
        }
        let cases: [Case] = [
            Case(status: .sent, app: chat, notice: .sent(to: "Chat", polished: true)),
            Case(status: .sent, app: nil, notice: .sent(to: nil, polished: true)),
            Case(status: .sent, app: chat, mode: .raw, notice: .sent(to: "Chat", polished: false)),
            Case(status: .pasted, app: chat, notice: .pasted(to: "Chat", polished: true)),
            Case(status: .pasted, app: nil, mode: .raw, notice: .pasted(to: nil, polished: false)),
            Case(status: .copied, app: chat, notice: .copied(polished: true)),
            Case(status: .copied, app: chat, mode: .raw, notice: .copied(polished: false)),
        ]
        for c in cases {
            let e = Env()
            e.delivery.app = c.app
            e.delivery.status = c.status
            e.settings.output.mode = c.mode
            await run(e)
            #expect(e.dictation.notice == c.notice, "\(c.status) \(c.mode)")
            #expect(e.feedback.sounds == [.start, .stop], "\(c.status) \(c.mode)")
            #expect(e.feedback.notifications.isEmpty)
            #expect(e.fakeHistory.record?.status == c.status.rawValue)
        }
    }

    @Test func rawModeSkipsTheModel() async throws {
        let e = Env()
        e.settings.output.mode = .raw
        await run(e)
        #expect(e.polisher.polishes == 0)
        #expect(try e.delivery.calls.element(0).text == rawText)
    }

    // py: test_terminal_effective_auto_send_false_respected
    @Test func theTerminalRuleAppearsOnlyWhenTheBuiltInRuleStoppedTheSend() async throws {
        let terminal = AppInfo(name: "Terminal", bundleID: "com.apple.Terminal", pid: 7)
        let e = Env()
        e.delivery.app = terminal
        e.delivery.status = .pasted
        await run(e)
        #expect(try e.delivery.calls.element(0).autoSend == false)
        #expect(e.dictation.notice == .pastedInTerminal(polished: true))

        // The user turned auto-send off everywhere: nothing special about the terminal.
        let off = Env()
        off.delivery.app = terminal
        off.delivery.status = .pasted
        off.settings.output.autoSend = false
        await run(off)
        #expect(off.dictation.notice == .pasted(to: "Terminal", polished: true))

        // Auto-send is off for this one app by override while it is on globally: same wording as Python.
        let override = Env()
        override.delivery.status = .pasted
        override.settings.apps["com.example.chat"] = AppOverride(autoSend: false)
        await run(override)
        #expect(override.dictation.notice == .pasted(to: "Chat", polished: true))

        // An override can turn auto-send back on in a terminal: then it was sent.
        let on = Env()
        on.delivery.app = terminal
        on.settings.apps["com.apple.Terminal"] = AppOverride(autoSend: true)
        await run(on)
        #expect(try on.delivery.calls.element(0).autoSend == true)
        #expect(on.dictation.notice == .sent(to: "Terminal", polished: true))
    }

    // py: test_terminal_effective_auto_send_false_respected (mode), test_send_key_passthrough
    @Test func perAppOverridesReachTheModelAndTheDelivery() async throws {
        let e = Env()
        e.settings.apps["com.example.chat"] = AppOverride(mode: .raw, autoSend: true, sendKey: .cmdEnter)
        await run(e)
        #expect(try e.delivery.calls.element(0).sendKey == .cmdEnter && e.delivery.calls.element(0).autoSend)
        #expect(e.polisher.polishes == 0)
        #expect(e.fakeHistory.record?.mode == "raw")
    }

    // py: test_fallback_disables_auto_send_and_notifies
    @Test func aFailedPolishPastesTheOriginalWithoutSendingAndNotifies() async throws {
        let e = Env()
        e.polisher.set { $0.failure = "大模型超时" }
        e.delivery.status = .pasted
        await run(e)
        #expect(try e.delivery.calls.element(0).autoSend == false && e.delivery.calls.element(0).text == rawText)
        #expect(e.dictation.notice == .fallbackPasted)
        #expect(e.feedback.sounds == [.start, .stop, .error])
        #expect(e.feedback.notifications.count == 1)
        #expect(try e.feedback.notifications.element(0).title == "整理失败，已粘贴原文，没有发送")
        #expect(try e.feedback.notifications.element(0).body == "大模型超时")
        #expect(e.fakeHistory.record?.status == "pasted")
        #expect(e.fakeHistory.record?.error == "整理失败：大模型超时")
        #expect(e.fakeHistory.record?.finalText == rawText)
    }

    @Test func aFailedPolishWhenOnlyCopiedSaysSo() async throws {
        let e = Env()
        e.polisher.set { $0.failure = "连不上" }
        e.delivery.status = .copied
        await run(e)
        #expect(e.dictation.notice == .fallbackCopied)
        #expect(e.feedback.notifications.first?.title == "整理失败，原文已复制，按 ⌘V 粘贴")
    }

    // py: test_copied_and_failed_feedback, test_exception_in_deliver
    @Test func aClipboardThatCannotBeWrittenKeepsTheTextInTheHistory() async throws {
        let e = Env()
        e.delivery.status = .failed
        await run(e)
        #expect(e.dictation.notice == .clipboardFailed(recordID: 1))
        #expect(e.dictation.notice?.action == .view(recordID: 1))
        #expect(e.feedback.sounds.last == .error)
        #expect(e.feedback.notifications.count == 1)
        #expect(e.fakeHistory.record?.status == "failed")
        #expect(e.fakeHistory.record?.finalText == polishedText)
        #expect(e.dictation.phase == .idle)
    }

    @Test func withoutHistoryThereIsNoViewButton() async throws {
        let e = Env()
        e.settings.history.enabled = false
        e.delivery.status = .failed
        await run(e)
        #expect(e.dictation.notice == .clipboardFailed(recordID: nil))
        #expect(e.fakeHistory.records.isEmpty && e.log.all == ["deliver"])
    }

    // MARK: Nothing to deliver

    // py: test_empty_result_does_not_deliver, test_empty_result_marks_existing_record
    @Test func noWordsIsEmptyNothingIsDelivered() async throws {
        let cases: [(text: String, error: String)] = [("", "没有识别到语音内容"), ("，。 ", "没有识别到有效内容")]
        for c in cases {
            let e = Env()
            e.transcriber.set { $0.text = c.text }
            await run(e)
            #expect(e.delivery.calls.isEmpty)
            #expect(e.dictation.notice == .noText && e.dictation.phase == .idle)
            #expect(e.feedback.sounds == [.start, .stop, .error])
            #expect(e.fakeHistory.record?.status == "empty" && e.fakeHistory.record?.error == c.error)
        }
    }

    @Test func textThatRuleCleanUpEmptiesIsEmptyToo() async throws {
        let e = Env()
        e.transcriber.set { $0.text = "呃 啊 嗯" }
        await run(e)
        #expect(e.delivery.calls.isEmpty)
        #expect(e.dictation.notice == .noText)
        #expect(e.fakeHistory.record?.status == "empty")
        #expect(e.fakeHistory.record?.rawText == "呃 啊 嗯")
    }

    @Test func tooFewWordsForALongRecordingIsBackgroundSound() async throws {
        let e = Env()
        e.recorder.recording = Recording(samples: [Float](repeating: 0.1, count: 16000 * 20), sampleRate: 16000)
        e.transcriber.set { $0.text = "嗯好的" }
        await run(e)
        #expect(e.delivery.calls.isEmpty)
        #expect(e.dictation.notice == .backgroundSound(recordID: 1))
        #expect(e.fakeHistory.record?.status == "empty")
        #expect(e.fakeHistory.record?.error == "识别到的内容太少，可能是背景声，未发送（原文已存入历史）")
        #expect(e.fakeHistory.record?.rawText == "嗯好的")
    }

    @Test func backgroundSoundWithoutHistoryHasNoViewButton() async throws {
        let e = Env()
        e.settings.history.enabled = false
        e.recorder.recording = Recording(samples: [Float](repeating: 0.1, count: 16000 * 20), sampleRate: 16000)
        e.transcriber.set { $0.text = "嗯好的" }
        await run(e)
        #expect(e.dictation.notice == .backgroundSound(recordID: nil))
    }

    // py: test_exception_in_pipeline_copies_raw_and_notifies (changed: recognition errors have no text yet),
    // test_exception_before_transcript_does_not_copy
    @Test func recognitionErrorsAreRecordedAndNotified() async throws {
        struct Broken: Error, LocalizedError { var errorDescription: String? { "引擎崩了" } }
        let e = Env()
        e.transcriber.set { $0.error = Broken() }
        await run(e)
        #expect(e.delivery.calls.isEmpty)
        #expect(e.dictation.notice == .recognitionFailed && e.dictation.phase == .idle)
        #expect(e.feedback.sounds == [.start, .stop, .error])
        #expect(e.feedback.notifications.count == 1)
        #expect(try e.feedback.notifications.element(0).title == "识别出错，没有发送")
        #expect(try e.feedback.notifications.element(0).body == "引擎崩了")
        #expect(e.fakeHistory.record?.status == "error" && e.fakeHistory.record?.error == "引擎崩了")
    }

    // MARK: History (N8)

    // py: test_history_written_before_deliver_then_updated
    @Test func theRecordExistsBeforeRecognitionAndIsCompletedAfterDelivery() async throws {
        let e = Env()
        await run(e)
        #expect(e.log.all == ["saveAudio", "insert:processing", "update:processing", "deliver", "update:sent"])
        let r = e.fakeHistory.record
        #expect(r?.rawText == rawText && r?.finalText == polishedText && r?.status == "sent")
        #expect(r?.appName == "Chat" && r?.appBundleID == "com.example.chat")
        #expect(r?.audioPath == "/tmp/fake-1.wav" && e.fakeHistory.audioSaved == [32000])
        #expect(r?.sttEngine == "fake-stt" && r?.llmModel == "fake-llm" && r?.mode == "pyramid")
        #expect(r?.audioSeconds == 2.0 && r?.sttMs != nil && r?.totalMs != nil && r?.error == nil)
        #expect(r?.createdAt.count == 25)
    }

    // py: test_audio_not_saved_when_keep_audio_false
    @Test func recordingsAreNotKeptWhenTurnedOff() async throws {
        let e = Env()
        e.settings.history.keepAudio = false
        await run(e)
        #expect(e.fakeHistory.audioSaved.isEmpty && e.fakeHistory.record?.audioPath == nil)
    }

    // py: test_history_disabled
    @Test func nothingIsWrittenWhenHistoryIsOff() async throws {
        let e = Env()
        e.settings.history.enabled = false
        await run(e)
        #expect(e.fakeHistory.records.isEmpty && e.delivery.calls.count == 1)
        #expect(e.log.all == ["deliver"])
    }

    // py: test_history_added_after_deliver_when_no_transcript_callback (N8: always before; a failed first write is retried)
    @Test func aFirstWriteThatFailedIsMadeUpLater() async throws {
        let e = Env()
        e.fakeHistory.failNextInserts(2)
        await run(e)
        #expect(e.delivery.calls.count == 1)
        #expect(e.log.all == ["saveAudio", "insert:processing", "insert:processing", "deliver", "insert:sent"])
        #expect(e.fakeHistory.record?.status == "sent" && e.fakeHistory.record?.rawText == rawText)
    }

    // py: test_history_failure_does_not_block_delivery
    @Test func historyFailuresNeverBlockDelivery() async throws {
        let e = Env()
        e.fakeHistory.failNextInserts(100)
        await run(e)
        #expect(e.delivery.calls.count == 1)
        #expect(e.dictation.notice == .sent(to: "Chat", polished: true))

        let u = Env()
        u.fakeHistory.failUpdates()
        await run(u)
        #expect(u.delivery.calls.count == 1)
        #expect(u.dictation.notice == .sent(to: "Chat", polished: true))
    }

    @Test func recognitionGetsSixteenKilohertzSamples() async throws {
        let e = Env()
        e.recorder.recording = Recording(samples: [Float](repeating: 0.1, count: 96000), sampleRate: 48000)
        await run(e)
        #expect(e.transcriber.received == [32000])
        #expect(e.fakeHistory.audioSaved == [32000])
    }

    // MARK: Cancelling

    // py: test_esc_in_processing_never_delivers, test_cancelled_exception_marks_history
    @Test func escapeDuringRecognitionNeverDeliversAndKeepsTheRecording() async throws {
        let e = Env()
        let gate = Gate()
        e.transcriber.set { $0.gate = gate }
        await e.startRecording()
        e.send(.triggerDown)
        #expect(await gate.waitUntilEntered())
        e.send(.escape)
        #expect(e.dictation.phase == .idle && e.dictation.notice == .cancelled(canRecover: false))
        await gate.release()
        await e.dictation.drain()
        #expect(e.delivery.calls.isEmpty)
        #expect(e.dictation.phase == .idle && e.dictation.notice == .cancelled(canRecover: false))
        let r = e.fakeHistory.record
        #expect(r?.status == "cancelled" && r?.rawText == rawText, "the words were recognised, so they are kept")
        #expect(r?.audioPath != nil)
        #expect(e.feedback.sounds == [.start, .stop])
    }

    @Test func aRecogniserThatStopsWhenCancelledAlsoEndsAsCancelled() async throws {
        let e = Env()
        let gate = Gate()
        e.transcriber.set {
            $0.gate = gate
            $0.throwWhenCancelled = true
        }
        await e.startRecording()
        e.send(.triggerDown)
        #expect(await gate.waitUntilEntered())
        e.send(.escape)
        await gate.release()
        await e.dictation.drain()
        #expect(e.fakeHistory.record?.status == "cancelled")
        #expect(e.fakeHistory.record?.rawText == "")
        #expect(e.delivery.calls.isEmpty && e.feedback.notifications.isEmpty)
    }

    @Test func escapeWhileOrganizingNeverDelivers() async throws {
        let e = Env()
        let gate = Gate()
        e.polisher.set { $0.gate = gate }
        await e.startRecording()
        e.send(.triggerDown)
        #expect(await gate.waitUntilEntered())
        #expect(e.dictation.phase == .organizing)
        e.send(.escape)
        await gate.release()
        await e.dictation.drain()
        #expect(e.delivery.calls.isEmpty)
        #expect(e.dictation.phase == .idle && e.dictation.lastText == nil)
        #expect(e.fakeHistory.record?.status == "cancelled" && e.fakeHistory.record?.rawText == rawText)
        #expect(e.feedback.notifications.isEmpty)
    }

    @Test func escapeJustBeforeDeliveryNeverDelivers() async throws {
        let e = Env()
        let dictation = e.dictation
        // The model answers and, at that very moment, the user presses Esc.
        e.polisher.set { $0.beforeReturning = { await MainActor.run { dictation.cancel() } } }
        await e.startRecording()
        await e.finishAndWait()
        #expect(e.delivery.calls.isEmpty)
        #expect(e.dictation.notice == .cancelled(canRecover: false) && e.dictation.phase == .idle)
        let r = e.fakeHistory.record
        #expect(r?.status == "cancelled" && r?.rawText == rawText && r?.finalText == polishedText)
    }

    @Test func escapeDuringDeliveryStillRecordsTheRealOutcomeAndSaysNothingMore() async throws {
        let e = Env()
        let gate = Gate()
        e.delivery.gate = gate
        e.delivery.status = .pasted
        await e.startRecording()
        e.send(.triggerDown)
        #expect(await gate.waitUntilEntered())
        e.send(.escape)
        #expect(e.dictation.notice == .cancelled(canRecover: false))
        await gate.release()
        await e.dictation.drain()
        #expect(e.delivery.calls.count == 1)
        let r = e.fakeHistory.record
        #expect(r?.status == "pasted" && r?.finalText == polishedText && r?.rawText == rawText)
        #expect(e.dictation.notice == .cancelled(canRecover: false), "a cancelled job may not change the screen")
        #expect(e.dictation.lastText == nil && e.dictation.phase == .idle)
        #expect(e.feedback.sounds == [.start, .stop])
    }

    @Test func aLateOldJobDoesNotDisturbTheNewRecording() async throws {
        let e = Env()
        let gate = Gate()
        e.transcriber.set { $0.gate = gate }
        await e.startRecording()
        e.send(.triggerDown)
        #expect(await gate.waitUntilEntered())
        e.send(.escape)
        await e.startRecording()
        #expect(e.dictation.phase == .recording)
        await gate.release()
        await e.dictation.drain()
        #expect(e.dictation.phase == .recording, "the old job came back late")
        #expect(e.dictation.notice == nil && e.dictation.lastText == nil)
        #expect(e.delivery.calls.isEmpty)
        #expect(e.fakeHistory.record?.status == "cancelled")
        // The new recording works normally.
        e.transcriber.set { $0.gate = nil }
        await e.finishAndWait()
        #expect(e.delivery.calls.count == 1)
        #expect(e.fakeHistory.records[2]?.status == "sent")
    }

    // MARK: Real database

    @Test func cancelledJobsWriteTheirRealStateIntoTheRealDatabase() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(directory: dir)

        // Cancelled during recognition.
        let a = Env(history: store)
        let gateA = Gate()
        a.transcriber.set { $0.gate = gateA }
        await a.startRecording()
        a.send(.triggerDown)
        #expect(await gateA.waitUntilEntered())
        a.send(.escape)
        await gateA.release()
        await a.dictation.drain()
        let first = try #require(try await store.record(id: 1))
        #expect(first.status == "cancelled" && first.rawText == rawText && first.appName == "Chat")
        #expect(FileManager.default.fileExists(atPath: try #require(first.audioPath)))

        // Cancelled during delivery: the real outcome wins.
        let b = Env(history: store)
        let gateB = Gate()
        b.delivery.gate = gateB
        b.delivery.status = .pasted
        await b.startRecording()
        b.send(.triggerDown)
        #expect(await gateB.waitUntilEntered())
        b.send(.escape)
        await gateB.release()
        await b.dictation.drain()
        let second = try #require(try await store.record(id: 2))
        #expect(second.status == "pasted" && second.rawText == rawText && second.finalText == polishedText)
        #expect(second.llmModel == "fake-llm" && second.error == nil)

        // A normal one for comparison.
        let c = Env(history: store)
        await c.startRecording()
        await c.finishAndWait()
        #expect(try await store.record(id: 3)?.status == "sent")
        #expect(try await store.recent(limit: 10).count == 3)
    }

    // MARK: No text after "没听到声音" (F-107)

    /// Lets the "没听到声音" hint show during the recording that is running.
    private func hearNoSound(_ e: Env) {
        // The fake clock keeps running across recordings; the detector counts from where this one started.
        let base = e.recorder.elapsed
        e.recorder.level = 0
        e.recorder.elapsed = base + 3.5
        e.dictation.tick()
        e.recorder.elapsed = base + 4
        e.dictation.tick()
        #expect(e.dictation.isSilent)
        e.recorder.level = 0.3
        e.dictation.tick()
        #expect(!e.dictation.isSilent, "the hint has gone again before the recording ends")
    }

    @Test func noTextAfterTheNoSoundHintHasTheMicrophoneButtonInBothPaths() async throws {
        for text in ["", "呃 啊 嗯"] {
            let e = Env()
            e.transcriber.set { $0.text = text }
            await e.startRecording()
            hearNoSound(e)
            await e.finishAndWait()
            #expect(e.dictation.notice == .noTextAfterSilence, "recognised: \(text)")
            #expect(e.dictation.notice?.action == .checkMicrophone && e.dictation.notice?.seconds == 6)
            #expect(e.dictation.notice?.text == Notice.noText.text)
        }
    }

    @Test func noTextWithoutTheHintStaysAsItWas() async throws {
        let e = Env()
        e.transcriber.set { $0.text = "" }
        await run(e)
        #expect(e.dictation.notice == .noText && e.dictation.notice?.action == nil && e.dictation.notice?.seconds == 3)
    }

    @Test func theHintFollowedBySpeechGivesTheNormalNotice() async throws {
        let e = Env()
        await e.startRecording()
        hearNoSound(e)
        await e.finishAndWait()
        #expect(e.delivery.calls.count == 1)
        #expect(e.dictation.notice != .noTextAfterSilence && e.dictation.notice != .noText)
    }

    @Test func eachRecordingKeepsItsOwnAnswer() async throws {
        let e = Env()
        e.transcriber.set { $0.text = "" }
        await e.startRecording()
        hearNoSound(e)
        await e.finishAndWait()
        #expect(e.dictation.notice == .noTextAfterSilence)
        await run(e)
        #expect(e.dictation.notice == .noText, "the next recording did not hear the hint")
        await e.startRecording()
        hearNoSound(e)
        await e.finishAndWait()
        #expect(e.dictation.notice == .noTextAfterSilence)
    }

    @Test func theHintBeforeAMicrophoneSwitchStillCounts() async throws {
        let e = Env()
        e.transcriber.set { $0.text = "" }
        await e.startRecording()
        e.recorder.level = 0
        e.recorder.elapsed = 4
        e.dictation.tick()
        await e.dictation.switchMicrophone(to: "usb")
        #expect(!e.dictation.isSilent)
        await e.finishAndWait()
        #expect(e.dictation.notice == .noTextAfterSilence)
    }
}
