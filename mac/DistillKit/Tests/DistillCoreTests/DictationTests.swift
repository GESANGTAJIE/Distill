import Foundation
import Observation
import Testing

@testable import DistillCore

private let rawText = "我觉得这个方案整体没有问题可以按计划推进"
private let polishedText = "方案没有问题，按计划推进。"
private let chat = AppInfo(name: "Chat", bundleID: "com.example.chat", pid: 42)

/// The `starting` rows of the state table: the microphone takes time to open.
@MainActor @Suite struct DictationStartingTests {
    @Test func downOpensTheMicrophoneAndRecordingBeginsWithTheStartSound() async throws {
        let e = Env()
        e.recorder.holdStart = true
        e.send(.triggerDown)
        await e.pump()
        #expect(e.dictation.phase == .starting)
        #expect(e.dictation.target == chat)
        #expect(e.feedback.sounds.isEmpty)
        e.recorder.releaseStart()
        await e.pump()
        #expect(e.dictation.phase == .recording)
        #expect(e.feedback.sounds == [.start])
        #expect(e.dictation.showsMicrophoneName)
    }

    @Test func theMicrophoneNameShowsForTwoSeconds() async throws {
        let e = Env()
        await e.startRecording()
        e.clock.advance(1.9)
        e.dictation.tick()
        #expect(e.dictation.showsMicrophoneName)
        e.clock.advance(0.2)
        e.dictation.tick()
        #expect(!e.dictation.showsMicrophoneName)
    }

    @Test func failureToOpenGoesBackToIdleWithANoticeAndTheErrorSound() async throws {
        let e = Env()
        e.recorder.startError = MicrophoneError.unavailable
        await e.startRecording()
        #expect(e.dictation.phase == .idle)
        #expect(e.dictation.notice == .microphoneFailed)
        #expect(e.feedback.sounds == [.error])
        #expect(!e.dictation.isLocked)
    }

    @Test func aRefusedPermissionHasItsOwnNotice() async throws {
        let e = Env()
        e.recorder.startError = MicrophoneError.permissionDenied
        await e.startRecording()
        #expect(e.dictation.notice == .microphoneDenied)
        #expect(e.dictation.notice?.action == .openMicrophoneSettings)
    }

    /// After the cancel the late `start()` must change nothing: still idle, recorder cancelled, no start sound.
    private func expectStayedIdle(_ e: Env, notice: Notice?, sounds: [FeedbackSound] = []) async {
        let before = e.recorder.cancelCalls
        #expect(before >= 1)
        e.recorder.releaseStart()
        await e.pump()
        #expect(e.dictation.phase == .idle)
        #expect(e.recorder.cancelCalls >= before)
        #expect(e.feedback.sounds == sounds)
        #expect(e.dictation.notice == notice)
        #expect(e.recorder.stopCalls == 0)
    }

    @Test func escapeBeforeTheMicrophoneIsOpen() async throws {
        let e = Env()
        e.recorder.holdStart = true
        e.send(.triggerDown)
        await e.pump()
        e.send(.escape)
        #expect(e.dictation.phase == .idle)
        #expect(e.dictation.notice == .cancelled(canRecover: false))
        await expectStayedIdle(e, notice: .cancelled(canRecover: false))
    }

    @Test func pressingAgainBeforeTheMicrophoneIsOpenInToggleMode() async throws {
        let e = Env()
        e.recorder.holdStart = true
        e.send(.triggerDown)
        await e.pump()
        e.send(.triggerDown)
        #expect(e.dictation.phase == .idle)
        #expect(e.dictation.notice == .tooShort)
        await expectStayedIdle(e, notice: .tooShort, sounds: [.error])
    }

    @Test func releasingAfterTheThresholdBeforeTheMicrophoneIsOpenInHoldMode() async throws {
        let e = Env()
        e.useHoldMode()
        e.recorder.holdStart = true
        e.send(.triggerDown)
        await e.pump()
        e.clock.advance(0.5)
        e.send(.triggerUp)
        #expect(e.dictation.phase == .idle)
        #expect(e.dictation.notice == .tooShort)
        await expectStayedIdle(e, notice: .tooShort, sounds: [.error])
    }

    @Test func aQuickTapInHoldModeLocksAndRecordingStartsOnceTheMicrophoneIsOpen() async throws {
        let e = Env()
        e.useHoldMode()
        e.recorder.holdStart = true
        e.send(.triggerDown)
        await e.pump()
        e.clock.advance(0.1)
        e.send(.triggerUp)
        #expect(e.dictation.phase == .starting && e.dictation.isLocked)
        e.recorder.releaseStart()
        await e.pump()
        #expect(e.dictation.phase == .recording && e.dictation.isLocked)
    }

    @Test func aSecondPressWhileLockedAndStartingCancelsAndIgnoresTheNextRelease() async throws {
        let e = Env()
        e.useHoldMode()
        e.recorder.holdStart = true
        e.send(.triggerDown)
        e.clock.advance(0.1)
        e.send(.triggerUp)
        e.send(.triggerDown)
        #expect(e.dictation.phase == .idle && e.dictation.notice == .tooShort)
        e.send(.triggerUp)  // the release that belongs to the second press
        e.recorder.releaseStart()
        await e.pump()
        #expect(e.dictation.phase == .idle)
    }

    @Test func anotherKeyInHoldModeCancelsQuietly() async throws {
        let e = Env()
        e.useHoldMode()
        e.recorder.holdStart = true
        e.send(.triggerDown)
        await e.pump()
        e.send(.otherKey)
        #expect(e.dictation.phase == .idle && e.dictation.notice == nil)
        e.send(.triggerUp)  // ignored: part of the combination
        await expectStayedIdle(e, notice: nil)
    }

    @Test func anotherKeyInToggleModeIsIgnored() async throws {
        let e = Env()
        e.recorder.holdStart = true
        e.send(.triggerDown)
        await e.pump()
        e.send(.otherKey)
        e.send(.triggerUp)
        #expect(e.dictation.phase == .starting)
        e.recorder.releaseStart()
        await e.pump()
        #expect(e.dictation.phase == .recording)
    }

    @Test func aStartThatFailsAfterTheCancelShowsNothing() async throws {
        let e = Env()
        e.recorder.holdStart = true
        e.send(.triggerDown)
        await e.pump()
        e.send(.escape)
        e.recorder.releaseStart(throwing: MicrophoneError.permissionDenied)
        await e.pump()
        #expect(e.dictation.phase == .idle)
        #expect(e.dictation.notice == .cancelled(canRecover: false))
        #expect(e.feedback.sounds.isEmpty)
    }

    @Test func aLateStartFromACancelledRecordingDoesNotTouchTheNewOne() async throws {
        let e = Env()
        e.recorder.holdStart = true
        e.send(.triggerDown)  // A
        await e.pump()
        e.send(.escape)
        e.send(.triggerDown)  // B
        await e.pump()
        #expect(e.recorder.pendingStarts == 2)
        let cancels = e.recorder.cancelCalls
        e.recorder.releaseStart()  // A returns
        await e.pump()
        #expect(e.dictation.phase == .starting)
        #expect(e.recorder.cancelCalls == cancels)
        #expect(e.feedback.sounds.isEmpty)
        e.recorder.releaseStart()  // B returns
        await e.pump()
        #expect(e.dictation.phase == .recording)
        #expect(e.feedback.sounds == [.start])
    }

    @Test func theLanguageModelIsWarmedUpOnlyWhenThisRecordingWillUseIt() async throws {
        let e = Env()
        await e.startRecording()
        #expect(e.polisher.warmups == 1)

        let raw = Env()
        raw.settings.output.mode = .raw
        await raw.startRecording()
        #expect(raw.polisher.warmups == 0)

        let off = Env()
        off.settings.llm.enabled = false
        await off.startRecording()
        #expect(off.polisher.warmups == 0)

        // A per-app override to raw counts too, and so does one to another mode.
        let app = Env()
        app.settings.output.mode = .raw
        app.settings.apps["com.example.chat"] = AppOverride(mode: .pyramid)
        await app.startRecording()
        #expect(app.polisher.warmups == 1)
    }
}

/// Recording, finishing, cancelling, hint, silence, the clock.
@MainActor @Suite struct DictationRecordingTests {
    // py: test_hold_release_processes_and_sends
    @Test func holdReleaseProcessesAndSends() async throws {
        let e = Env()
        e.useHoldMode()
        e.send(.triggerDown)
        await e.pump()
        #expect(e.dictation.phase == .recording)
        e.clock.advance(1)
        e.send(.triggerUp)
        #expect(e.dictation.phase == .transcribing)
        await e.dictation.drain()
        #expect(e.dictation.phase == .idle)
        #expect(e.delivery.calls == [.init(text: polishedText, target: chat, autoSend: true, sendKey: .enter)])
        #expect(e.feedback.sounds == [.start, .stop])
        #expect(e.dictation.notice == .sent(to: "Chat", polished: true))
        #expect(e.dictation.lastText == polishedText)
    }

    // py: test_tap_goes_hands_free_then_tap_stops
    @Test func aTapGoesHandsFreeAndTheNextPressStops() async throws {
        let e = Env()
        e.useHoldMode()
        e.send(.triggerDown)
        await e.pump()
        e.clock.advance(0.1)
        e.send(.triggerUp)
        #expect(e.dictation.phase == .recording && e.dictation.isLocked)
        e.clock.advance(5)
        e.send(.triggerDown)
        await e.dictation.drain()
        e.send(.triggerUp)  // belongs to the press that stopped it
        #expect(e.dictation.phase == .idle)
        #expect(e.delivery.calls.count == 1)
        #expect(e.recorder.stopCalls == 1)
    }

    // py: test_threshold_boundary, test_explicit_event_time_is_used
    @Test func theThresholdIsMeasuredFromEventTimes() async throws {
        let e = Env()
        e.useHoldMode()
        e.dictation.handle(.triggerDown, at: 0)
        await e.pump()
        e.clock.advance(50)  // a late callback must not matter
        e.dictation.handle(.triggerUp, at: 0.35)
        await e.dictation.drain()
        #expect(e.delivery.calls.count == 1, "exactly the threshold counts as a hold")

        let tap = Env()
        tap.useHoldMode()
        tap.dictation.handle(.triggerDown, at: 10)
        await tap.pump()
        tap.dictation.handle(.triggerUp, at: 10.34)
        #expect(tap.dictation.isLocked)
    }

    // py: test_other_key_while_held_cancels_silently, test_other_key_ignored_when_locked_or_idle
    @Test func anotherKeyCancelsOnlyAHeldRecording() async throws {
        let e = Env()
        e.useHoldMode()
        e.send(.otherKey)
        #expect(e.dictation.phase == .idle)
        await e.startRecording()
        e.send(.otherKey)
        #expect(e.dictation.phase == .idle && e.dictation.notice == nil)
        #expect(e.recorder.cancelCalls == 1)
        #expect(e.feedback.sounds == [.start])
        e.send(.triggerUp)
        #expect(e.dictation.phase == .idle)

        e.clock.advance(1)
        await e.startRecording()
        e.clock.advance(0.1)
        e.send(.triggerUp)  // hands-free
        e.send(.otherKey)
        #expect(e.dictation.phase == .recording)
    }

    // py: test_toggle_down_starts_and_second_down_finishes, test_toggle_trigger_up_never_ends_even_when_held_long,
    // test_toggle_other_key_ignored
    @Test func toggleModeStartsLockedAndOnlyThePressEnds() async throws {
        let e = Env()
        await e.startRecording()
        #expect(e.dictation.isLocked)
        e.clock.advance(10)
        e.send(.triggerUp)
        e.send(.otherKey)
        #expect(e.dictation.phase == .recording)
        #expect(e.recorder.cancelCalls == 0 && e.recorder.stopCalls == 0)
        await e.finishAndWait()
        #expect(e.delivery.calls.count == 1)
    }

    // py: test_toggle_mode_read_per_event, test_hold_mode_explicit_unchanged
    @Test func theModeIsReadForEveryEvent() async throws {
        let e = Env()
        await e.startRecording()
        e.settings.hotkey.mode = .hold  // changed mid-recording: a locked recording still ends on a press
        e.send(.triggerDown)
        await e.dictation.drain()
        #expect(e.delivery.calls.count == 1)
        e.send(.triggerUp)
        #expect(e.dictation.phase == .idle)
    }

    @Test func theOverlayCheckMarkEndsTheRecording() async throws {
        let e = Env()
        await e.startRecording()
        e.dictation.finish()
        await e.dictation.drain()
        #expect(e.delivery.calls.count == 1)
    }

    // py: test_esc_in_recording
    @Test func escapeBeforeTenSecondsDiscards() async throws {
        let e = Env()
        await e.startRecording()
        e.recorder.elapsed = 9.9
        e.send(.escape)
        #expect(e.dictation.phase == .idle)
        #expect(e.dictation.notice == .cancelled(canRecover: false))
        #expect(e.recorder.cancelCalls == 1 && e.recorder.stopCalls == 0)
        #expect(e.feedback.sounds == [.start])
        e.dictation.recover()
        #expect(e.dictation.phase == .idle)
        #expect(e.fakeHistory.records.isEmpty)
    }

    // N1
    @Test func escapeAfterTenSecondsKeepsTheRecordingForSixSeconds() async throws {
        let e = Env()
        await e.startRecording()
        e.recorder.elapsed = 10
        e.send(.escape)
        #expect(e.dictation.notice == .cancelled(canRecover: true))
        #expect(e.recorder.stopCalls == 1 && e.recorder.cancelCalls == 0)
        e.clock.advance(5.9)
        e.dictation.tick()
        #expect(e.dictation.notice != nil)
        e.dictation.recover()
        #expect(e.dictation.phase == .transcribing)
        #expect(e.dictation.notice == nil)
        await e.dictation.drain()
        #expect(e.delivery.calls.count == 1)
        #expect(try e.delivery.calls.element(0).target == chat)
        #expect(e.fakeHistory.record?.status == "sent")
    }

    @Test func recoveryUsesTheOriginalTargetAppEvenIfAnotherIsInFront() async throws {
        let e = Env()
        await e.startRecording()
        e.recorder.elapsed = 12
        e.send(.escape)
        e.delivery.app = AppInfo(name: "Other", bundleID: "o", pid: 1)
        e.dictation.recover()
        await e.dictation.drain()
        #expect(try e.delivery.calls.element(0).target == chat)
        #expect(e.dictation.notice == .sent(to: "Chat", polished: true))
    }

    @Test func theRecordingIsDroppedWhenTheSixSecondsRunOut() async throws {
        let e = Env()
        await e.startRecording()
        e.recorder.elapsed = 30
        e.send(.escape)
        e.clock.advance(6)
        e.dictation.tick()
        #expect(e.dictation.notice == nil)
        e.dictation.recover()
        #expect(e.dictation.phase == .idle)
    }

    @Test func aNewRecordingDropsTheKeptOne() async throws {
        let e = Env()
        await e.startRecording()
        e.recorder.elapsed = 30
        e.send(.escape)
        e.clock.advance(1)
        await e.startRecording()
        e.recorder.elapsed = 1
        e.dictation.cancel()  // short: discarded, and the old one must not come back
        e.dictation.recover()
        #expect(e.dictation.phase == .idle)
        #expect(e.delivery.calls.isEmpty)
    }

    @Test func escapeWithoutSignalAfterTenSecondsDiscards() async throws {
        let e = Env()
        await e.startRecording()
        e.recorder.elapsed = 30
        e.recorder.peak = 0.00005
        e.send(.escape)
        #expect(e.dictation.notice == .cancelled(canRecover: false))
        #expect(e.recorder.cancelCalls == 1)
    }

    // py: test_short_recording_discarded
    @Test func aShortRecordingIsDiscardedWithTheErrorSoundOnly() async throws {
        let e = Env()
        e.recorder.recording = Recording(samples: [Float](repeating: 0.1, count: 3200), sampleRate: 16000)
        await e.startRecording()
        await e.finishAndWait()
        #expect(e.dictation.phase == .idle && e.dictation.notice == .tooShort)
        #expect(e.feedback.sounds == [.start, .error])
        #expect(e.fakeHistory.records.isEmpty)
    }

    @Test func noSignalAtAllHasItsOwnNoticeAndNoStopSound() async throws {
        let e = Env()
        e.recorder.peak = 0.00005
        await e.startRecording()
        await e.finishAndWait()
        #expect(e.dictation.notice == .noSignal && e.dictation.notice?.action == .checkMicrophone)
        #expect(e.feedback.sounds == [.start, .error])
        #expect(e.transcriber.received.isEmpty)
    }

    // py: test_max_seconds_auto_finish_via_tick, test_max_seconds_in_hands_free
    @Test func theLongestRecordingEndsItselfAndTheReleaseAfterItIsIgnored() async throws {
        let e = Env()
        e.useHoldMode()
        e.send(.triggerDown)
        await e.pump()
        e.recorder.elapsed = 10
        e.dictation.tick()
        #expect(e.dictation.phase == .recording)
        e.recorder.elapsed = 300
        e.dictation.tick()
        await e.dictation.drain()
        #expect(e.delivery.calls.count == 1)
        e.send(.triggerUp)
        #expect(e.dictation.phase == .idle)

        let free = Env()
        await free.startRecording()
        free.recorder.elapsed = 301
        free.dictation.tick()
        await free.dictation.drain()
        #expect(free.delivery.calls.count == 1)
    }

    // py: test_tick_in_idle_is_noop, test_idle_events_ignored
    @Test func idleIgnoresEverythingExceptTheTrigger() throws {
        let e = Env()
        for event in [DictationEvent.triggerUp, .otherKey, .escape] { e.send(event) }
        e.dictation.tick()
        e.dictation.finish()
        e.dictation.cancel()
        e.dictation.recover()
        #expect(e.dictation.phase == .idle && e.dictation.notice == nil && e.dictation.hint == nil)
        #expect(e.feedback.sounds.isEmpty)
    }

    // py: test_trigger_during_processing_ignored_and_matching_up_ignored
    @Test func pressingDuringProcessingOnlyShowsAHintForThreeSeconds() async throws {
        let e = Env()
        e.useHoldMode()
        let gate = Gate()
        e.transcriber.set { $0.gate = gate }
        e.send(.triggerDown)
        await e.pump()
        e.clock.advance(1)
        e.send(.triggerUp)
        #expect(await gate.waitUntilEntered())
        e.send(.triggerDown)
        e.send(.triggerUp)
        #expect(e.dictation.phase == .transcribing)
        #expect(e.dictation.hint == "上一段还在整理")
        #expect(e.recorder.startCalls == 1)
        e.clock.advance(2.9)
        e.dictation.tick()
        #expect(e.dictation.hint != nil)
        e.clock.advance(0.2)
        e.dictation.tick()
        #expect(e.dictation.hint == nil)
        await gate.release()
        await e.dictation.drain()
        #expect(e.delivery.calls.count == 1)
        // The flag was consumed: the next full recording works.
        e.send(.triggerDown)
        await e.pump()
        e.clock.advance(1)
        e.send(.triggerUp)
        await e.dictation.drain()
        #expect(e.delivery.calls.count == 2)
    }

    // py: test_stale_ignore_flag_reset_on_new_recording
    @Test func aLostReleaseDoesNotBreakTheNextRecording() async throws {
        let e = Env()
        e.useHoldMode()
        await e.startRecording()
        e.clock.advance(0.1)
        e.send(.triggerUp)  // hands-free
        e.send(.triggerDown)  // stops, expects a release
        await e.dictation.drain()
        e.send(.triggerDown)  // the release was lost
        await e.pump()
        #expect(e.dictation.phase == .recording)
        e.clock.advance(1)
        e.send(.triggerUp)
        await e.dictation.drain()
        #expect(e.delivery.calls.count == 2)
    }

    // N2
    @Test func silenceIsShownAndGoesAwayWhenThereIsSound() async throws {
        let e = Env()
        await e.startRecording()
        e.recorder.level = 0
        e.recorder.elapsed = 3.5
        e.dictation.tick()
        #expect(!e.dictation.isSilent)
        e.recorder.elapsed = 3.7
        e.dictation.tick()
        #expect(e.dictation.isSilent)
        e.recorder.level = 0.3
        e.recorder.elapsed = 3.8
        e.dictation.tick()
        #expect(!e.dictation.isSilent)
    }

    @Test func silenceAfterSpeechTakesTenSeconds() async throws {
        let e = Env()
        await e.startRecording()
        e.recorder.level = 0.3
        e.recorder.elapsed = 2
        e.dictation.tick()
        e.recorder.level = 0
        e.recorder.elapsed = 3
        e.dictation.tick()
        e.recorder.elapsed = 12.9
        e.dictation.tick()
        #expect(!e.dictation.isSilent)
        e.recorder.elapsed = 13
        e.dictation.tick()
        #expect(e.dictation.isSilent)
    }

    @Test func switchingMicrophoneRestartsTheCountAndShowsTheNameAgain() async throws {
        let e = Env()
        await e.startRecording()
        e.recorder.level = 0
        e.recorder.elapsed = 5
        e.dictation.tick()
        #expect(e.dictation.isSilent)
        e.clock.advance(3)
        e.dictation.tick()
        #expect(!e.dictation.showsMicrophoneName)
        await e.dictation.switchMicrophone(to: "usb")
        #expect(e.recorder.switchedTo == ["usb"])
        #expect(!e.dictation.isSilent && e.dictation.showsMicrophoneName && e.dictation.hint == nil)
        e.recorder.elapsed = 8
        e.dictation.tick()
        #expect(!e.dictation.isSilent, "counting started again at the switch")
        e.recorder.elapsed = 8.7
        e.dictation.tick()
        #expect(e.dictation.isSilent)
        e.clock.advance(2.1)
        e.dictation.tick()
        #expect(!e.dictation.showsMicrophoneName)
    }

    @Test func aFailedSwitchKeepsRecordingAndSaysWhichMicrophoneIsStillInUse() async throws {
        let e = Env()
        await e.startRecording()
        e.recorder.switchFails = true
        await e.dictation.switchMicrophone(to: "usb")
        #expect(e.dictation.phase == .recording)
        #expect(e.dictation.hint == "没换成，还在用 内置麦克风")
        e.clock.advance(3)
        e.dictation.tick()
        #expect(e.dictation.hint == nil)
    }

    @Test func theBusyHintDoesNotOutliveTheJobButSurvivesTheStepFromRecognitionToOrganizing() async throws {
        let e = Env()
        let recognise = Gate()
        let organise = Gate()
        e.transcriber.set { $0.gate = recognise }
        e.polisher.set { $0.gate = organise }
        await e.startRecording()
        e.send(.triggerDown)
        #expect(await recognise.waitUntilEntered())
        e.send(.triggerDown)
        #expect(e.dictation.hint == "上一段还在整理")
        await recognise.release()
        #expect(await organise.waitUntilEntered())
        #expect(e.dictation.phase == .organizing)
        #expect(e.dictation.hint == "上一段还在整理")
        await organise.release()
        await e.dictation.drain()
        #expect(e.dictation.phase == .idle && e.dictation.hint == nil)
    }

    @Test func aFailedSwitchHintDoesNotOutliveTheRecording() async throws {
        let e = Env()
        await e.startRecording()
        e.recorder.switchFails = true
        await e.dictation.switchMicrophone(to: "usb")
        #expect(e.dictation.hint != nil)
        await e.finishAndWait()
        #expect(e.dictation.phase == .idle && e.dictation.hint == nil)

        let cancelled = Env()
        await cancelled.startRecording()
        cancelled.recorder.switchFails = true
        await cancelled.dictation.switchMicrophone(to: "usb")
        cancelled.dictation.cancel()
        #expect(cancelled.dictation.hint == nil)
    }

    @Test func switchingOutsideRecordingDoesNothing() async throws {
        let e = Env()
        await e.dictation.switchMicrophone(to: "usb")
        #expect(e.recorder.switchedTo.isEmpty)
    }

    @Test func soundsCanBeTurnedOff() async throws {
        let e = Env()
        e.settings.ui.sounds = false
        e.recorder.peak = 0.00005
        await e.startRecording()
        await e.finishAndWait()
        #expect(e.feedback.sounds.isEmpty)
        #expect(e.dictation.notice == .noSignal)
    }

    @Test func valuesAreAssignedOnlyWhenTheyChange() async throws {
        let e = Env()
        let counter = ChangeCounter()
        counter.watch { _ = e.dictation.isSilent; _ = e.dictation.hint; _ = e.dictation.showsMicrophoneName }
        await e.startRecording()
        let afterStart = counter.count
        for i in 0..<5 {
            e.recorder.elapsed = 0.1 * Double(i)
            e.dictation.tick()
        }
        #expect(counter.count == afterStart, "ticks that change nothing must not refresh the interface")
    }

    @Test func theClassTicksByItselfAndStopsWhenIdle() async throws {
        let e = Env(autoTick: true)
        await e.startRecording()
        e.recorder.elapsed = 1
        e.dictation.cancel()
        #expect(e.dictation.notice != nil)
        e.clock.advance(2)
        for _ in 0..<300 where e.dictation.notice != nil { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(e.dictation.notice == nil)
    }
}

/// Counts how often an observed set of properties was invalidated.
@MainActor private final class ChangeCounter {
    private(set) var count = 0

    func watch(_ read: @escaping @MainActor () -> Void) {
        withObservationTracking(read) { [weak self] in
            Task { @MainActor in
                self?.count += 1
                self?.watch(read)
            }
        }
    }
}
