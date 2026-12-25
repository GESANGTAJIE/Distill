import DistillCore
import Foundation
import Testing
import os

@testable import DistillSystem

private let builtIn = AudioDeviceInfo(id: 1, name: "MacBook Pro麦克风")
private let usb = AudioDeviceInfo(id: 2, name: "Blue Yeti USB")

@MainActor @Suite struct MicrophoneTests {
    let factory = FakeFactory()
    let clock = TestClock()
    var setting = SettingBox()

    @MainActor final class SettingBox {
        var device = ""
        let allowed = OSAllocatedUnfairLock(initialState: true)
    }

    private func makeMic() -> Microphone {
        let box = setting
        let allowed = box.allowed
        return Microphone(
            factory: factory,
            devices: { [builtIn, usb] }, defaultInputID: { 1 },
            deviceSetting: { box.device },
            requestPermission: { allowed.withLock { $0 } },
            clock: { [clock] in clock.time }, switchTimeout: 10, watchdogInterval: 3600)
    }

    private func startRecording(_ mic: Microphone) async throws -> FakeInput {
        try await mic.start()
        return factory.inputs[0]
    }

    // MARK: Start and measurements

    @Test func followsTheSystemDefaultWhenTheSettingIsEmpty() async throws {
        let mic = makeMic()
        try await mic.start()
        #expect(factory.requested == [nil])
        #expect(mic.deviceName == "MacBook Pro麦克风")
    }

    @Test func settingIsReadAtEveryStart() async throws {
        let mic = makeMic()
        setting.device = "yeti"
        try await mic.start()
        #expect(factory.requested == [2] && mic.deviceName == "Blue Yeti USB")
        #expect(mic.stats.missingDevice == nil)
        _ = mic.stop()
        setting.device = "AirPods"  // not there: falls back to the default
        try await mic.start()
        #expect(factory.requested == [2, nil] && mic.deviceName == "MacBook Pro麦克风")
        #expect(mic.stats.missingDevice == "AirPods")
        _ = mic.stop()
        setting.device = ""
        try await mic.start()
        #expect(factory.requested == [2, nil, nil])
    }

    @Test func elapsedIsRealTimeSinceOpenEvenWithoutSamples() async throws {
        let mic = makeMic()
        #expect(mic.elapsed == 0)
        clock.advance(5)  // time spent before the microphone opens does not count
        try await mic.start()
        #expect(mic.elapsed == 0)
        clock.advance(3.5)
        #expect(mic.elapsed == 3.5)
        _ = mic.stop()
        #expect(mic.elapsed == 0)
    }

    @Test func levelIsSmoothedRmsTimesEightAndPeakIsTheLargestSample() async throws {
        let mic = makeMic()
        let input = try await startRecording(mic)
        #expect(mic.level == 0 && mic.peak == 0)
        input.emit(0.05, count: 400)  // rms 0.05 x 8 = 0.4, halved by smoothing
        #expect(abs(mic.level - 0.2) < 1e-5)
        input.emit(0.05, count: 400)
        #expect(abs(mic.level - 0.3) < 1e-5)
        input.emit([0.02, -0.5, 0.1])
        #expect(mic.peak == 0.5)
        input.emit(1, count: 100)  // clipped at 1 before smoothing
        #expect(mic.level <= 1)
    }

    @Test func permissionDeniedThrowsAndOpensNothing() async {
        let mic = makeMic()
        setting.allowed.withLock { $0 = false }
        await #expect(throws: MicrophoneError.permissionDenied) { try await mic.start() }
        #expect(factory.requested.isEmpty)
    }

    @Test func openFailureIsUnavailable() async {
        let mic = makeMic()
        factory.fail(device: nil)
        await #expect(throws: MicrophoneError.unavailable) { try await mic.start() }
        #expect(mic.elapsed == 0)
    }

    // MARK: Stop and cancel

    @Test func stopReturnsWhatWasRecordedAtTheDeviceRateAndClosesTheInput() async throws {
        let mic = makeMic()
        factory.setRate(44100, for: nil)
        let input = try await startRecording(mic)
        input.emit([0.1, 0.2])
        input.emit([0.3])
        let recording = mic.stop()
        #expect(recording == Recording(samples: [0.1, 0.2, 0.3], sampleRate: 44100))
        #expect(input.stopCount == 1)
        #expect(mic.stop().samples.isEmpty)
    }

    @Test func cancelEndsAPendingStartAtOnceAndTheLateInputClosesItself() async throws {
        let mic = makeMic()
        factory.hold()
        let start = Task { try await mic.start() }
        #expect(await eventually { factory.requested.count == 1 })
        mic.cancel()
        await #expect(throws: CancellationError.self) { try await start.value }  // returned although the open is still stuck
        await factory.holds[0].release()
        #expect(await eventually { factory.inputs.count == 1 && factory.inputs[0].isStopped })
        #expect(mic.elapsed == 0)
    }

    @Test func aLateOldStartDoesNotTouchTheNewRecording() async throws {
        let mic = makeMic()
        factory.hold()
        let first = Task { try await mic.start() }
        #expect(await eventually { factory.requested.count == 1 })
        mic.cancel()
        _ = try? await first.value
        try await mic.start()  // the second start opens normally
        let second = factory.inputs[0]
        second.emit(0.1, count: 10)
        await factory.holds[0].release()  // now the first open completes
        #expect(await eventually { factory.inputs.count == 2 && factory.inputs[1].isStopped })
        let late = factory.inputs[1]
        #expect(!second.isStopped)
        second.emit(0.2, count: 10)
        late.emit(0.9, count: 10)  // nobody listens to the dead one's samples
        #expect(mic.stop().samples.count == 20)
    }

    // MARK: Switching (N2)

    private func recordWithOldDevice(_ mic: Microphone) async throws -> FakeInput {
        factory.setRate(48000, for: nil)
        factory.setRate(16000, for: 2)
        let old = try await startRecording(mic)
        old.emit(0.1, count: 480)
        return old
    }

    @Test func oldDeviceKeepsRecordingUntilTheNewOneDeliversSound() async throws {
        let mic = makeMic()
        let old = try await recordWithOldDevice(mic)
        let switching = Task { try await mic.switchInput(to: "Yeti") }
        #expect(await eventually { factory.inputs.count == 2 })
        let new = factory.inputs[1]
        new.emit(0, count: 160)  // wireless devices start with zeros: not sound yet
        old.emit(0.2, count: 480)
        try await Task.sleep(for: .milliseconds(80))
        #expect(!old.isStopped)
        #expect(mic.deviceName == "MacBook Pro麦克风")

        new.emit(0.3, count: 160)  // first sound: the switch happens, cut at the old device's 960 samples
        try await switching.value
        #expect(old.isStopped && !new.isStopped)
        #expect(mic.deviceName == "Blue Yeti USB")
        old.emit(0.9, count: 100)  // after the cut, nothing from the old device counts
        new.emit(0.4, count: 160)
        let recording = mic.stop()
        #expect(recording.sampleRate == 16000)
        #expect(recording.samples.count == 320 + 160 + 160)  // 960 old samples at 48k -> 320, then the new ones
        #expect(abs(recording.samples[100] - 0.1) < 0.01)  // from the old device
        #expect(abs(recording.samples[330] - 0.3) < 1e-6)  // from the new one
        #expect(abs(recording.samples.last! - 0.4) < 1e-6)
        #expect(new.stopCount == 1)
    }

    // MARK: New samples for the journal

    @Test func takeNewSamplesHandsOutEachSampleOnce() async throws {
        let mic = makeMic()
        let input = try await startRecording(mic)
        #expect(mic.takeNewSamples().isEmpty)
        input.emit(0.1, count: 100)
        let first = mic.takeNewSamples()
        #expect(first.count == 1 && first[0].samples.count == 100 && first[0].sampleRate == 16000)
        #expect(mic.takeNewSamples().isEmpty)
        input.emit(0.2, count: 50)
        let second = mic.takeNewSamples()
        #expect(second.count == 1 && second[0].samples == [Float](repeating: 0.2, count: 50))
        // Whatever was taken, `stop()` still returns the whole recording.
        #expect(mic.stop().samples.count == 150)
    }

    @Test func startResetsWhatWasTaken() async throws {
        let mic = makeMic()
        var input = try await startRecording(mic)
        input.emit(0.1, count: 100)
        _ = mic.takeNewSamples()
        _ = mic.stop()
        try await mic.start()
        input = factory.inputs[1]
        input.emit(0.3, count: 40)
        #expect(mic.takeNewSamples().map(\.samples.count) == [40])
    }

    @Test func aSwitchLosesNothingBetweenTheLastTakeAndTheCut() async throws {
        let mic = makeMic()
        let old = try await recordWithOldDevice(mic)  // 480 samples at 48000
        #expect(mic.takeNewSamples().map(\.samples.count) == [480])
        old.emit(0.2, count: 480)  // not taken yet when the switch happens
        let switching = Task { try await mic.switchInput(to: "Yeti") }
        #expect(await eventually { factory.inputs.count == 2 })
        let new = factory.inputs[1]
        old.emit(0.3, count: 120)  // still before the cut
        new.emit(0.5, count: 160)  // first sound: the cut is at the old device's 1080 samples
        try await switching.value
        old.emit(0.9, count: 100)  // after the cut: dropped
        new.emit(0.6, count: 160)
        let parts = mic.takeNewSamples()
        #expect(parts.map(\.sampleRate) == [48000, 16000])
        #expect(parts[0].samples.count == 600)  // 480 + 120 from the old device, from where the last take stopped
        #expect(abs(parts[0].samples[0] - 0.2) < 1e-6 && abs(parts[0].samples[599] - 0.3) < 1e-6)
        #expect(parts[1].samples.count == 320 && abs(parts[1].samples[0] - 0.5) < 1e-6)
        #expect(mic.takeNewSamples().isEmpty)
        new.emit(0.7, count: 10)
        #expect(mic.takeNewSamples().map(\.samples.count) == [10])
    }

    @Test func nothingPastAPendingCutIsHandedOut() async throws {
        let mic = makeMic()
        let old = try await recordWithOldDevice(mic)
        let switching = Task { try await mic.switchInput(to: "Yeti") }
        #expect(await eventually { factory.inputs.count == 2 })
        let new = factory.inputs[1]
        new.emit(0.5, count: 160)  // the cut is fixed at 480 now; the switch itself completes a moment later
        old.emit(0.9, count: 100)  // overlaps the new device: the final recording drops it
        let parts = mic.takeNewSamples()
        try await switching.value
        let all = parts + mic.takeNewSamples()
        #expect(all.filter { $0.sampleRate == 48000 }.map(\.samples.count).reduce(0, +) == 480)
        #expect(all.filter { $0.sampleRate == 16000 }.map(\.samples.count).reduce(0, +) == 160)
        _ = old
    }

    @Test func peakAndTheRateOfTheLastDeviceSurviveASwitch() async throws {
        let mic = makeMic()
        let old = try await recordWithOldDevice(mic)
        old.emit([0.8])
        let switching = Task { try await mic.switchInput(to: "Yeti") }
        #expect(await eventually { factory.inputs.count == 2 })
        factory.inputs[1].emit(0.1, count: 160)
        try await switching.value
        #expect(mic.peak == 0.8)
    }

    @Test func aSilentNewDeviceIsGivenUpAfterTenSecondsAndTheOldOneCarriesOn() async throws {
        let mic = makeMic()
        let old = try await recordWithOldDevice(mic)
        let switching = Task { try await mic.switchInput(to: "Yeti") }
        #expect(await eventually { factory.inputs.count == 2 })
        factory.inputs[1].emit(0, count: 160)
        clock.advance(10.5)
        await #expect(throws: MicrophoneError.unavailable) { try await switching.value }
        #expect(factory.inputs[1].isStopped)
        #expect(!old.isStopped)
        #expect(mic.deviceName == "MacBook Pro麦克风")
        old.emit(0.2, count: 480)
        #expect(mic.stop().samples.count == 960)
    }

    @Test func aNewDeviceThatCannotOpenLeavesTheOldOne() async throws {
        let mic = makeMic()
        let old = try await recordWithOldDevice(mic)
        factory.fail(device: 2)
        await #expect(throws: MicrophoneError.unavailable) { try await mic.switchInput(to: "Yeti") }
        #expect(!old.isStopped)
    }

    @Test func switchingToAnUnknownDeviceOpensNothing() async throws {
        let mic = makeMic()
        _ = try await recordWithOldDevice(mic)
        await #expect(throws: MicrophoneError.unavailable) { try await mic.switchInput(to: "AirPods") }
        #expect(factory.requested == [nil])
    }

    @Test func stopDuringASwitchClosesBothDevices() async throws {
        let mic = makeMic()
        let old = try await recordWithOldDevice(mic)
        let switching = Task { try await mic.switchInput(to: "Yeti") }
        #expect(await eventually { factory.inputs.count == 2 })
        let recording = mic.stop()
        #expect(recording.samples.count == 480)
        #expect(old.isStopped)
        #expect(await eventually { factory.inputs[1].isStopped })  // the new input hands itself over a moment later
        await #expect(throws: CancellationError.self) { try await switching.value }
    }

    @Test func cancelDuringASwitchClosesBothDevices() async throws {
        let mic = makeMic()
        let old = try await recordWithOldDevice(mic)
        let switching = Task { try await mic.switchInput(to: "Yeti") }
        #expect(await eventually { factory.inputs.count == 2 })
        mic.cancel()
        #expect(old.isStopped)
        #expect(await eventually { factory.inputs[1].isStopped })  // the new input hands itself over a moment later
        await #expect(throws: CancellationError.self) { try await switching.value }
    }

    @Test func aNewDeviceThatOpensAfterTheStopClosesItself() async throws {
        let mic = makeMic()
        let old = try await recordWithOldDevice(mic)
        factory.hold()
        let switching = Task { try await mic.switchInput(to: "Yeti") }
        #expect(await eventually { factory.requested.count == 2 })
        _ = mic.stop()
        await #expect(throws: CancellationError.self) { try await switching.value }
        await factory.holds[0].release()
        #expect(await eventually { factory.inputs.count == 2 && factory.inputs[1].isStopped })
        #expect(old.stopCount == 1)
    }
}
