import Foundation
import Testing

@testable import DistillCore

/// The watchdog's health, as Dictation shows it (docs/mac-app/design.md section 3).
@MainActor @Suite struct DictationMicrophoneTests {
    private func overlay(_ e: Env) throws -> OverlayContent {
        let input = OverlayInput(e.dictation, now: e.clock.time, elapsed: e.recorder.elapsed, deviceName: e.recorder.deviceName,
            maxSeconds: 300, triggerLabel: "右⌥", isHovering: false)
        return try #require(OverlayContent.make(input))
    }

    @Test func reopeningShowsTheFlatLineAndTheMicrophoneName() async throws {
        let e = Env()
        await e.startRecording()
        e.recorder.elapsed = 5
        e.recorder.health = .reopening
        e.dictation.tick()
        let c = try overlay(e)
        #expect(c.graphic == .flatLine && c.text == "麦克风没反应，正在重开 · 内置麦克风" && c.time == "0:05")
        #expect(c.action?.kind == .switchMicrophone && c.showsCancel && c.showsFinish)
        e.recorder.health = .receiving
        e.dictation.tick()
        #expect(try overlay(e).graphic == .waveform)
    }

    @Test func stoppedWithUsableAudioIsProcessedAndNotified() async {
        let e = Env()
        await e.startRecording()
        e.recorder.health = .stopped
        e.dictation.tick()
        await e.dictation.drain()
        #expect(e.recorder.stopCalls == 1)
        #expect(e.feedback.notifications.first?.title == "麦克风中途停止工作，只录到前 0:02")
        #expect(e.transcriber.received.count == 1)
        #expect(e.delivery.calls.count == 1)
        #expect(e.dictation.notice != .microphoneStopped)
    }

    @Test func stoppedWithoutUsableAudioHasItsOwnNotice() async {
        let e = Env()
        e.recorder.recording = Recording(samples: [], sampleRate: 16000)
        e.recorder.peak = 0
        await e.startRecording()
        e.recorder.health = .stopped
        e.dictation.tick()
        await e.dictation.drain()
        #expect(e.dictation.phase == .idle)
        #expect(e.dictation.notice == .microphoneStopped)
        #expect(e.feedback.sounds == [.start, .error])
        #expect(e.feedback.notifications.isEmpty && e.transcriber.received.isEmpty)
    }

    @Test func stoppedWithASilentSignalIsNotNoSignal() async {
        let e = Env()
        e.recorder.peak = 0.00005
        await e.startRecording()
        e.recorder.health = .stopped
        e.dictation.tick()
        #expect(e.dictation.notice == .microphoneStopped)
    }

    @Test func stoppedInHoldModeIgnoresTheKeyRelease() async {
        let e = Env()
        e.useHoldMode()
        e.send(.triggerDown)
        await e.pump()
        e.clock.advance(1)
        e.recorder.health = .stopped
        e.dictation.tick()
        await e.dictation.drain()
        e.send(.triggerUp)
        #expect(e.dictation.phase == .idle && e.recorder.stopCalls == 1)
        #expect(e.delivery.calls.count == 1)
    }
}
