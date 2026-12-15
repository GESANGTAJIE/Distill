import AVFoundation
import DistillCore
import Foundation
import os

private let log = Logger(subsystem: "app.distill", category: "microphone")

// MARK: - Audio input seam

/// One open, running input. `stop()` must return quickly and make the callback go quiet soon after.
public protocol AudioInput: AnyObject, Sendable {
    var sampleRate: Int { get }
    func stop()
}

public protocol AudioInputFactory: Sendable {
    /// Opens and starts an input; this can take seconds, so it is never awaited on the main thread's account.
    /// `onSamples` receives mono samples on the audio thread.
    func open(deviceID: UInt32?, onSamples: @escaping @Sendable ([Float]) -> Void) async throws -> any AudioInput
}

/// The real input: an AVAudioEngine tapping the chosen device.
public struct EngineInputFactory: AudioInputFactory {
    public init() {}

    public func open(deviceID: UInt32?, onSamples: @escaping @Sendable ([Float]) -> Void) async throws -> any AudioInput {
        try await Task.detached { try EngineInput(deviceID: deviceID, onSamples: onSamples) }.value
    }
}

private final class EngineInput: AudioInput, @unchecked Sendable {
    private let engine = AVAudioEngine()
    let sampleRate: Int

    init(deviceID: UInt32?, onSamples: @escaping @Sendable ([Float]) -> Void) throws {
        if let deviceID { try engine.inputNode.auAudioUnit.setDeviceID(deviceID) }
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw MicrophoneError.unavailable }
        sampleRate = Int(format.sampleRate)
        // @Sendable keeps this closure nonisolated: the system calls it on the audio thread, and a closure that
        // inherited main-actor isolation traps there (the M0 crash).
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { @Sendable buffer, _ in
            guard let data = buffer.floatChannelData else { return }
            let n = Int(buffer.frameLength)
            let channels = Int(buffer.format.channelCount)
            var mono = [Float](repeating: 0, count: n)
            for c in 0..<channels {
                for i in 0..<n { mono[i] += data[c][i] }
            }
            if channels > 1 { for i in 0..<n { mono[i] /= Float(channels) } }
            onSamples(mono)
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        // The engine's own shutdown can take a moment; do not make the caller wait for it.
        nonisolated(unsafe) let engine = engine
        DispatchQueue.global(qos: .userInitiated).async {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }
}

// MARK: - Buffers

/// What one input has delivered. The audio thread writes, the main actor reads; everything sits behind one lock.
final class SampleBox: Sendable {
    private struct State {
        var samples: [Float] = []
        var level: Float = 0
        var peak: Float = 0
        var cutOld: Int?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let after: SampleBox?

    /// `after`: this input replaces another one. Silent buffers are dropped until real sound arrives (some wireless
    /// devices start with zeros), and the old input's sample count at that moment is kept as the cut point.
    init(after: SampleBox? = nil) { self.after = after }

    func append(_ chunk: [Float]) {
        guard !chunk.isEmpty else { return }
        let instant = min(1, Float(rms(chunk)) * 8)
        let chunkPeak = DistillCore.peak(chunk)
        state.withLock { s in
            if let after, s.cutOld == nil {
                guard chunk.contains(where: { $0 != 0 }) else { return }
                s.cutOld = after.count
            }
            s.samples.append(contentsOf: chunk)
            s.level = 0.5 * instant + 0.5 * s.level
            s.peak = max(s.peak, chunkPeak)
        }
    }

    var count: Int { state.withLock { $0.samples.count } }
    var samples: [Float] { state.withLock { $0.samples } }
    var level: Float { state.withLock { $0.level } }
    var peak: Float { state.withLock { $0.peak } }
    var cutOld: Int? { state.withLock { $0.cutOld } }
}

/// An earlier device's samples. They are converted in the background to the rate of the device that took over,
/// so `stop()` has little or nothing left to resample on the main thread.
private final class Retired: Sendable {
    private let state: OSAllocatedUnfairLock<(samples: [Float], rate: Int)>
    init(samples: [Float], rate: Int) { state = OSAllocatedUnfairLock(initialState: (samples, rate)) }
    var value: (samples: [Float], rate: Int) { state.withLock { $0 } }
    func replace(_ samples: [Float], rate: Int) { state.withLock { $0 = (samples, rate) } }
}

private struct Segment {
    let input: any AudioInput
    let box: SampleBox
    let name: String
    var rate: Int { input.sampleRate }
}

/// A device switch in flight: the new input is open (or opening) while the old one keeps recording.
@MainActor private final class PendingSwitch {
    let box: SampleBox
    let name: String
    var input: (any AudioInput)?
    var failed = false
    var abandoned = false

    init(box: SampleBox, name: String) {
        self.box = box
        self.name = name
    }

    func opened(_ new: any AudioInput) {
        if abandoned { new.stop() } else { input = new }
    }

    func abandon() {
        abandoned = true
        input?.stop()
        input = nil
    }
}

// MARK: - Microphone

/// Records from the microphone into memory. Lives as long as the app (owned by `AppModel`).
@MainActor
public final class Microphone: MicRecorder {
    private let factory: any AudioInputFactory
    private let devices: @Sendable () -> [AudioDeviceInfo]
    private let defaultInputID: @Sendable () -> UInt32?
    private let deviceSetting: @MainActor () -> String
    private let requestPermission: @Sendable () async -> Bool
    private let clock: @MainActor () -> TimeInterval
    private let switchTimeout: TimeInterval

    private var current: Segment?
    private var retired: [Retired] = []
    private var peakCarry: Float = 0
    private var openedAt: TimeInterval = 0
    /// Bumped by every start, stop and cancel. A start or switch that finds it changed belongs to a dead recording.
    private var generation = 0
    private var startContinuation: CheckedContinuation<Void, any Error>?
    private var pendingSwitch: PendingSwitch?

    public private(set) var deviceName = "系统默认输入"

    /// `deviceSetting` is read at every `start()`. `clock` defaults to the same clock as the state machine.
    public init(
        factory: any AudioInputFactory = EngineInputFactory(),
        devices: @escaping @Sendable () -> [AudioDeviceInfo] = { AudioDevices.inputs() },
        defaultInputID: @escaping @Sendable () -> UInt32? = { AudioDevices.defaultInputID() },
        deviceSetting: @escaping @MainActor () -> String,
        requestPermission: @escaping @Sendable () async -> Bool = { await SystemChecks.requestMicrophone() },
        clock: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        switchTimeout: TimeInterval = 10
    ) {
        self.factory = factory
        self.devices = devices
        self.defaultInputID = defaultInputID
        self.deviceSetting = deviceSetting
        self.requestPermission = requestPermission
        self.clock = clock
        self.switchTimeout = switchTimeout
    }

    public var elapsed: TimeInterval { current == nil ? 0 : clock() - openedAt }
    public var level: Float { current?.box.level ?? 0 }
    public var peak: Float { max(peakCarry, current?.box.peak ?? 0) }

    // MARK: Start

    public func start() async throws {
        teardown()
        let gen = generation
        let allowed = await requestPermission()
        guard gen == generation else { throw CancellationError() }
        guard allowed else { throw MicrophoneError.permissionDenied }

        let choice = chooseDevice(from: devices(), setting: deviceSetting(), systemDefault: defaultInputID())
        if choice.fellBack { log.notice("指定的麦克风不在，改用系统默认输入") }
        let box = SampleBox()
        let factory = factory
        // The open runs in its own task: `cancel()` ends this wait at once, and a late result closes itself.
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
            startContinuation = cont
            Task {
                let result: Result<any AudioInput, any Error>
                do {
                    result = .success(try await factory.open(deviceID: choice.device?.id) { @Sendable in box.append($0) })
                } catch {
                    result = .failure(error)
                }
                finishStart(gen, box: box, name: choice.device?.name ?? "系统默认输入", result)
            }
        }
    }

    private func finishStart(_ gen: Int, box: SampleBox, name: String, _ result: Result<any AudioInput, any Error>) {
        guard gen == generation, let cont = startContinuation else {
            if case .success(let input) = result { input.stop() }  // the recording this belonged to is gone
            return
        }
        startContinuation = nil
        switch result {
        case .failure(let error):
            log.error("打开麦克风失败：\(error.localizedDescription)")
            cont.resume(throwing: (error as? MicrophoneError) ?? MicrophoneError.unavailable)
        case .success(let input):
            current = Segment(input: input, box: box, name: name)
            deviceName = name
            openedAt = clock()
            cont.resume()
        }
    }

    // MARK: Stop

    public func stop() -> Recording {
        let recording = collect()
        teardown()
        return recording
    }

    public func cancel() { teardown() }

    private func collect() -> Recording {
        guard let current else { return Recording(samples: [], sampleRate: 16000) }
        let rate = current.rate
        var samples: [Float] = []
        for part in retired {
            let (s, r) = part.value
            samples += resample(s, from: r, to: rate)  // no-op when the background conversion has finished
        }
        samples += current.box.samples
        return Recording(samples: samples, sampleRate: rate)
    }

    /// Ends everything: a pending start, a pending switch and the running input.
    private func teardown() {
        generation += 1
        if let cont = startContinuation {
            startContinuation = nil
            cont.resume(throwing: CancellationError())
        }
        pendingSwitch?.abandon()
        pendingSwitch = nil
        current?.input.stop()
        current = nil
        retired = []
        peakCarry = 0
    }

    // MARK: Switching (N2)

    /// `deviceID` is a device name (case-insensitive substring), like the setting.
    public func switchInput(to deviceID: String) async throws {
        guard let old = current else { throw MicrophoneError.unavailable }
        let choice = chooseDevice(from: devices(), setting: deviceID, systemDefault: defaultInputID())
        guard !choice.fellBack else { throw MicrophoneError.unavailable }
        pendingSwitch?.abandon()
        let gen = generation
        let box = SampleBox(after: old.box)
        let pending = PendingSwitch(box: box, name: choice.device?.name ?? "系统默认输入")
        pendingSwitch = pending
        let began = clock()
        let factory = factory
        Task {
            do {
                pending.opened(try await factory.open(deviceID: choice.device?.id) { @Sendable in box.append($0) })
            } catch {
                log.error("新麦克风打开失败：\(error.localizedDescription)")
                pending.failed = true
            }
        }
        while true {
            guard gen == generation, pending === pendingSwitch, !pending.abandoned else { throw CancellationError() }
            if pending.failed {
                pendingSwitch = nil
                throw MicrophoneError.unavailable
            }
            if let input = pending.input, let cut = box.cutOld {
                commitSwitch(from: old, to: input, cut: cut, pending: pending)
                return
            }
            if clock() - began > switchTimeout {
                log.notice("新麦克风 \(self.switchTimeout) 秒内没有声音，继续用旧的")
                pending.abandon()
                pendingSwitch = nil
                throw MicrophoneError.unavailable
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func commitSwitch(from old: Segment, to input: any AudioInput, cut: Int, pending: PendingSwitch) {
        old.input.stop()
        peakCarry = max(peakCarry, old.box.peak)
        let part = Retired(samples: Array(old.box.samples.prefix(cut)), rate: old.rate)
        retired.append(part)
        let (kept, from, to) = (part.value.samples, old.rate, input.sampleRate)
        Task.detached(priority: .utility) { part.replace(resample(kept, from: from, to: to), rate: to) }
        current = Segment(input: input, box: pending.box, name: pending.name)
        deviceName = pending.name
        pendingSwitch = nil
    }
}
