import DistillCore
import Foundation
import os

@testable import DistillSystem

@MainActor final class TestClock {
    var time: TimeInterval = 100
    func advance(_ seconds: TimeInterval) { time += seconds }
}

/// Holds whoever calls `pass()` until `release()`.
actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

final class FakeInput: AudioInput {
    let sampleRate: Int
    let deviceID: UInt32?
    private let onSamples: @Sendable ([Float]) -> Void
    private let onStopped: @Sendable () -> Void
    private let stops = OSAllocatedUnfairLock(initialState: 0)
    private let restartCount = OSAllocatedUnfairLock(initialState: 0)

    init(
        sampleRate: Int, deviceID: UInt32?, onSamples: @escaping @Sendable ([Float]) -> Void,
        onStopped: @escaping @Sendable () -> Void = {}
    ) {
        self.sampleRate = sampleRate
        self.deviceID = deviceID
        self.onSamples = onSamples
        self.onStopped = onStopped
    }

    var restarts: Int { restartCount.withLock { $0 } }
    /// What the real input reports after restarting its engine in place.
    func setRestarts(_ n: Int) { restartCount.withLock { $0 = n } }
    var stopCount: Int { stops.withLock { $0 } }
    var isStopped: Bool { stopCount > 0 }
    func stop() { stops.withLock { $0 += 1 } }
    /// What the audio thread would deliver.
    func emit(_ samples: [Float]) { onSamples(samples) }
    /// The system stopped the engine by itself.
    func reportStopped() { onStopped() }
    func emit(_ value: Float, count: Int) { onSamples([Float](repeating: value, count: count)) }
}

final class FakeFactory: AudioInputFactory {
    private struct State {
        var requested: [UInt32?] = []
        var inputs: [FakeInput] = []
        var rates: [UInt32?: Int] = [:]
        var holds: [Gate] = []
        var failing: Set<UInt32?> = []
        var holdNext = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Sample rate of the next inputs opened on `device` (default 16000).
    func setRate(_ rate: Int, for device: UInt32?) { state.withLock { $0.rates[device] = rate } }
    func fail(device: UInt32?) { state.withLock { _ = $0.failing.insert(device) } }
    /// The next `count` opens wait until their gate is released.
    func hold(_ count: Int = 1) { state.withLock { $0.holdNext = count } }

    var requested: [UInt32?] { state.withLock { $0.requested } }
    var inputs: [FakeInput] { state.withLock { $0.inputs } }
    var holds: [Gate] { state.withLock { $0.holds } }

    func open(
        deviceID: UInt32?, onSamples: @escaping @Sendable ([Float]) -> Void, onStopped: @escaping @Sendable () -> Void
    ) async throws -> any AudioInput {
        let (gate, fails, rate): (Gate?, Bool, Int) = state.withLock { s in
            s.requested.append(deviceID)
            var gate: Gate?
            if s.holdNext > 0 {
                s.holdNext -= 1
                gate = Gate()
                s.holds.append(gate!)
            }
            return (gate, s.failing.contains(deviceID), s.rates[deviceID] ?? 16000)
        }
        if let gate { await gate.pass() }
        if fails { throw MicrophoneError.unavailable }
        let input = FakeInput(sampleRate: rate, deviceID: deviceID, onSamples: onSamples, onStopped: onStopped)
        state.withLock { $0.inputs.append(input) }
        return input
    }
}

/// Polls until `condition` holds; false after three seconds.
@MainActor func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<3000 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return condition()
}
