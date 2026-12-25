import DistillCore
import Foundation
import Testing
import os

@testable import DistillSystem

private let builtIn = AudioDeviceInfo(id: 1, name: "MacBook Pro麦克风")
private let usb = AudioDeviceInfo(id: 2, name: "Blue Yeti USB")

/// The watchdog's checks are driven by hand: the test moves the clock and calls `checkHealth()`.
@MainActor @Suite struct MicrophoneWatchdogTests {
    let factory = FakeFactory()
    let clock = TestClock()
    let setting = MicrophoneTests.SettingBox()

    let defaultID = OSAllocatedUnfairLock<UInt32?>(initialState: 1)
    let present = OSAllocatedUnfairLock<[AudioDeviceInfo]>(initialState: [builtIn, usb])

    private func makeMic(transport: String? = nil) -> Microphone {
        let box = setting
        let (defaultID, present) = (defaultID, present)
        return Microphone(
            factory: factory,
            devices: { present.withLock { $0 } }, defaultInputID: { defaultID.withLock { $0 } },
            transportOf: { transport ?? ($0 == 2 ? "usb" : "builtIn") },
            deviceSetting: { box.device },
            requestPermission: { true },
            clock: { [clock] in clock.time }, switchTimeout: 10, watchdogInterval: 3600)
    }

    // MARK: Which device is passed

    @Test func theSystemDefaultIsNotNamedToTheEngine() async throws {
        let mic = makeMic()
        try await mic.start()
        _ = mic.stop()
        setting.device = "macbook"  // names the device that is the default now
        try await mic.start()
        _ = mic.stop()
        setting.device = "yeti"
        try await mic.start()
        #expect(factory.requested == [nil, nil, 2])
    }

    @Test func anExplicitSwitchStillPassesTheId() async throws {
        let mic = makeMic()
        let old = try await { try await mic.start(); return factory.inputs[0] }()
        old.emit(0.1, count: 100)
        let switching = Task { try await mic.switchInput(to: "MacBook") }
        #expect(await eventually { factory.inputs.count == 2 })
        factory.inputs[1].emit(0.1, count: 100)
        try await switching.value
        #expect(factory.requested == [nil, 1])
    }

    // MARK: Reopening

    @Test func noFirstBufferWithinTwoSecondsReopensTheSameDevice() async throws {
        let mic = makeMic()
        try await mic.start()
        clock.advance(1.9)
        mic.checkHealth()
        #expect(mic.health == .receiving)
        clock.advance(0.2)
        mic.checkHealth()
        #expect(mic.health == .reopening)
        #expect(await eventually { factory.inputs.count == 2 })
        #expect(factory.requested == [nil, nil])
        #expect(mic.stats.reopenCount == 1)
    }

    @Test func aStalledInputIsReopenedAndWhatWasRecordedIsKept() async throws {
        let mic = makeMic()
        try await mic.start()
        let first = factory.inputs[0]
        first.emit(0.1, count: 100)
        clock.advance(0.5)
        mic.checkHealth()
        clock.advance(0.9)
        mic.checkHealth()
        #expect(mic.health == .receiving)  // 0.9 s since the last data
        clock.advance(0.2)
        mic.checkHealth()
        #expect(mic.health == .reopening)
        #expect(await eventually { factory.inputs.count == 2 })
        factory.inputs[1].emit(0.2, count: 50)
        #expect(await eventually { mic.health == .receiving })
        #expect(first.isStopped)
        let recording = mic.stop()
        #expect(recording.samples == [Float](repeating: 0.1, count: 100) + [Float](repeating: 0.2, count: 50))
    }

    @Test func aConfigurationChangeReopensAtOnce() async throws {
        let mic = makeMic()
        try await mic.start()
        let first = factory.inputs[0]
        first.emit(0.1, count: 100)
        first.reportStopped()
        #expect(await eventually { factory.inputs.count == 2 })
        #expect(mic.health == .reopening)
        factory.inputs[1].emit(0.1, count: 10)
        #expect(await eventually { mic.health == .receiving })
    }

    @Test func twoReopensWithoutDataGiveUp() async throws {
        let mic = makeMic()
        try await mic.start()
        clock.advance(2.1)
        mic.checkHealth()
        #expect(await eventually { factory.inputs.count == 2 })
        clock.advance(2.1)  // the first reopen gets no sound either
        #expect(await eventually { factory.inputs.count == 3 })
        #expect(mic.health == .reopening)
        clock.advance(2.1)
        #expect(await eventually { mic.health == .stopped })
        #expect(mic.stats.reopenCount == 2)
        clock.advance(10)
        mic.checkHealth()
        #expect(factory.inputs.count == 3)  // it does not try again
        #expect(mic.stop().samples.isEmpty)
    }

    // MARK: The chosen device goes away (N22)

    @Test func aChosenMicrophoneThatIsGoneIsReplacedByTheSystemDefault() async throws {
        let mic = makeMic()
        setting.device = "yeti"
        try await mic.start()
        #expect(mic.deviceName == usb.name)
        let first = factory.inputs[0]
        first.emit(0.1, count: 100)
        present.withLock { $0 = [builtIn] }  // unplugged
        factory.fail(device: 2)
        first.reportStopped()
        #expect(await eventually { factory.inputs.count == 2 })
        factory.inputs[1].emit(0.2, count: 50)
        #expect(await eventually { mic.health == .receiving })
        #expect(factory.requested == [2, nil])
        #expect(mic.deviceName == builtIn.name && mic.stats.isSystemDefault)
        #expect(mic.stop().samples == [Float](repeating: 0.1, count: 100) + [Float](repeating: 0.2, count: 50))
    }

    @Test func aChosenMicrophoneThatIsThereButDeadIsTriedOnceMoreBeforeTheDefault() async throws {
        let mic = makeMic()
        setting.device = "yeti"
        try await mic.start()
        factory.inputs[0].emit(0.1, count: 10)
        factory.fail(device: 2)
        mic.checkHealth()  // sees the data
        clock.advance(1.1)  // then none for longer than the stall limit, so a failed reopen counts
        factory.inputs[0].reportStopped()
        try #require(await eventually { factory.inputs.count == 2 })
        factory.inputs[1].emit(0.2, count: 10)
        #expect(await eventually { mic.health == .receiving })
        #expect(factory.requested == [2, 2, nil])
        #expect(mic.deviceName == builtIn.name)
    }

    @Test func aMicrophonePluggedInAgainIsFoundByItsName() async throws {
        let mic = makeMic()
        setting.device = "yeti"
        try await mic.start()
        factory.inputs[0].emit(0.1, count: 10)
        present.withLock { $0 = [builtIn, AudioDeviceInfo(id: 7, name: usb.name)] }
        factory.inputs[0].reportStopped()
        #expect(await eventually { factory.inputs.count == 2 })
        #expect(factory.requested == [2, 7])
    }

    @Test func aReopenThatFailsToOpenCountsAsAFailure() async throws {
        let mic = makeMic()
        try await mic.start()
        factory.fail(device: nil)
        clock.advance(2.1)
        mic.checkHealth()
        #expect(await eventually { mic.health == .stopped })
    }

    // MARK: Stats

    @Test func statsDescribeTheRecordingAndResetAtTheNextStart() async throws {
        let mic = makeMic()
        setting.device = "yeti"
        try await mic.start()
        clock.advance(0.3)
        factory.inputs[0].emit(0.1, count: 100)
        factory.inputs[0].emit(0.1, count: 100)
        mic.checkHealth()
        let stats = mic.stats
        #expect(stats.deviceName == "Blue Yeti USB" && stats.transport == "usb" && !stats.isSystemDefault)
        #expect(stats.sampleRate == 16000 && stats.bufferCount == 2 && stats.reopenCount == 0)
        #expect(abs((stats.firstBufferDelay ?? 0) - 0.3) < 1e-9)
        _ = mic.stop()
        #expect(mic.stats == stats)  // still readable after stop

        setting.device = ""
        try await mic.start()
        let fresh = mic.stats
        #expect(fresh.deviceName == "MacBook Pro麦克风" && fresh.isSystemDefault && fresh.transport == "builtIn")
        #expect(fresh.bufferCount == 0 && fresh.firstBufferDelay == nil)
    }

    @Test func buffersAndReopensAreCountedAcrossAReopen() async throws {
        let mic = makeMic()
        try await mic.start()
        factory.inputs[0].emit(0.1, count: 100)
        mic.checkHealth()
        clock.advance(1.1)
        mic.checkHealth()
        #expect(await eventually { factory.inputs.count == 2 })
        factory.inputs[1].emit(0.1, count: 10)
        #expect(await eventually { mic.health == .receiving })
        let stats = mic.stats
        #expect(stats.reopenCount == 1 && stats.bufferCount == 2)
    }

    // MARK: Review items

    @Test func engineRestartsAreCountedAcrossAReopen() async throws {
        let mic = makeMic()
        try await mic.start()
        factory.inputs[0].setRestarts(2)
        #expect(mic.stats.engineRestarts == 2)
        factory.inputs[0].reportStopped()  // the input gave up restarting by itself: still a reopen
        #expect(await eventually { factory.inputs.count == 2 })
        factory.inputs[1].emit(0.1, count: 10)
        #expect(await eventually { mic.health == .receiving })
        factory.inputs[1].setRestarts(1)
        #expect(mic.stats.engineRestarts == 3)
    }

    @Test func aReopenFollowsTheCurrentDefaultDevice() async throws {
        let mic = makeMic()
        try await mic.start()
        defaultID.withLock { $0 = 2 }
        factory.inputs[0].reportStopped()
        #expect(await eventually { factory.inputs.count == 2 })
        factory.inputs[1].emit(0.1, count: 10)
        #expect(await eventually { mic.health == .receiving })
        #expect(factory.requested == [nil, nil])
        #expect(mic.deviceName == "Blue Yeti USB" && mic.stats.transport == "usb")
    }

    @Test func aConfigurationChangeDoesNotCancelASwitchTheUserStarted() async throws {
        let mic = makeMic()
        try await mic.start()
        let first = factory.inputs[0]
        first.emit(0.1, count: 100)
        let switching = Task { try await mic.switchInput(to: "Yeti") }
        #expect(await eventually { factory.inputs.count == 2 })
        first.reportStopped()
        try await Task.sleep(for: .milliseconds(80))
        #expect(factory.inputs.count == 2 && mic.health == .receiving)
        factory.inputs[1].emit(0.3, count: 10)
        try await switching.value
        #expect(mic.deviceName == "Blue Yeti USB")
    }

    @Test func aReopenIsDoneByTheFirstBufferEvenIfItIsAllZeros() async throws {
        let mic = makeMic()
        try await mic.start()
        clock.advance(2.1)
        mic.checkHealth()
        #expect(await eventually { factory.inputs.count == 2 })
        factory.inputs[1].emit(0, count: 100)
        #expect(await eventually { mic.health == .receiving })
        #expect(mic.peak == 0)  // heard nothing, but the microphone works
    }

    @Test func dataFromTheCurrentInputEndsAReopenWithoutCountingAFailure() async throws {
        let mic = makeMic()
        try await mic.start()
        clock.advance(2.1)
        mic.checkHealth()
        #expect(await eventually { factory.inputs.count == 2 })
        factory.inputs[0].emit(0.1, count: 10)  // it was only slow
        clock.advance(2.1)  // the reopen times out
        #expect(await eventually { mic.health == .receiving })
        clock.advance(0.5)
        mic.checkHealth()
        #expect(mic.health == .receiving && factory.inputs.count == 2)
    }

    @Test func aFailedUserSwitchAfterACancelledReopenDoesNotLeaveReopening() async throws {
        let mic = makeMic()
        try await mic.start()
        clock.advance(2.1)
        mic.checkHealth()
        #expect(await eventually { factory.inputs.count == 2 })
        factory.fail(device: 2)
        await #expect(throws: MicrophoneError.unavailable) { try await mic.switchInput(to: "Yeti") }
        #expect(await eventually { mic.health == .receiving })
    }

    @Test func bluetoothGetsFiveSecondsToStart() async throws {
        let mic = makeMic(transport: "bluetooth")
        try await mic.start()
        clock.advance(4.9)
        mic.checkHealth()
        #expect(mic.health == .receiving)
        clock.advance(0.2)
        mic.checkHealth()
        #expect(await eventually { factory.inputs.count == 2 })
        clock.advance(4.5)  // the reopen is still allowed to wait
        try await Task.sleep(for: .milliseconds(80))
        #expect(mic.health == .reopening && factory.inputs.count == 2)
        clock.advance(1)
        #expect(await eventually { factory.inputs.count == 3 })
    }
}
