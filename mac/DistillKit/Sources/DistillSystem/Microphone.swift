import AVFoundation
import DistillCore
import Foundation
import os

private let log = Logger(subsystem: "app.distill", category: "microphone")

// MARK: - Audio input seam

/// One open, running input. `stop()` must return quickly and make the callback go quiet soon after.
public protocol AudioInput: AnyObject, Sendable {
    var sampleRate: Int { get }
    /// Times the input restarted its engine by itself after a configuration change.
    var restarts: Int { get }
    func stop()
}

public protocol AudioInputFactory: Sendable {
    /// Opens and starts an input; this can take seconds, so it is never awaited on the main thread's account.
    /// `onSamples` receives mono samples on the audio thread. `onStopped` fires when the system stopped the input
    /// by itself (the engine's configuration changed); it may come from any thread.
    func open(
        deviceID: UInt32?, onSamples: @escaping @Sendable ([Float]) -> Void, onStopped: @escaping @Sendable () -> Void
    ) async throws -> any AudioInput
}

/// The real input: an AVAudioEngine tapping the chosen device.
public struct EngineInputFactory: AudioInputFactory {
    public init() {}

    public func open(
        deviceID: UInt32?, onSamples: @escaping @Sendable ([Float]) -> Void, onStopped: @escaping @Sendable () -> Void
    ) async throws -> any AudioInput {
        try await Task.detached { try EngineInput(deviceID: deviceID, onSamples: onSamples, onStopped: onStopped) }.value
    }
}

private final class EngineInput: AudioInput, @unchecked Sendable {
    private static let maxRestarts = 3
    private let engine = AVAudioEngine()
    /// Engine work (restart, shutdown) runs here, one at a time, never inside the notification callback.
    private let queue = DispatchQueue(label: "app.distill.engine-input", qos: .userInitiated)
    private struct State {
        var stopped = false
        var restarts = 0
    }
    private var observer: (any NSObjectProtocol)?  // set once in init, removed once in stop
    private let state = OSAllocatedUnfairLock(initialState: State())
    private var channels: AVAudioChannelCount = 0
    private(set) var sampleRate = 0
    var restarts: Int { state.withLock { $0.restarts } }

    init(
        deviceID: UInt32?, onSamples: @escaping @Sendable ([Float]) -> Void, onStopped: @escaping @Sendable () -> Void
    ) throws {
        // The whole setup runs on `queue`, so a restart queued by an early notification waits for the first start.
        try queue.sync {
            if let deviceID { try engine.inputNode.auAudioUnit.setDeviceID(deviceID) }
            let format = engine.inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw MicrophoneError.unavailable }
            sampleRate = Int(format.sampleRate)
            channels = format.channelCount
            // The engine stops itself when its configuration changes; only the notification says so.
            observer = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
            ) { @Sendable [weak self] _ in
                guard let self else { return }
                queue.async { self.configurationChanged(onStopped) }
            }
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
    }

    /// Runs on `queue`. Same hardware format: start the same engine again (the tap stays). Otherwise tell the owner.
    private func configurationChanged(_ onStopped: @Sendable () -> Void) {
        let (stopped, count) = state.withLock { ($0.stopped, $0.restarts) }
        // Already running: the change came before the first start or was handled; nothing to restart.
        guard !stopped, !engine.isRunning else { return }
        let format = engine.inputNode.outputFormat(forBus: 0)
        if Int(format.sampleRate) == sampleRate, format.channelCount == channels, count < Self.maxRestarts {
            do {
                try engine.start()
                state.withLock { $0.restarts += 1 }
                log.notice("引擎配置变化，原地重启，第 \(count + 1, privacy: .public) 次")
                return
            } catch {
                log.error("原地重启失败：\(error.localizedDescription, privacy: .public)")
            }
        }
        onStopped()
    }

    func stop() {
        state.withLock { $0.stopped = true }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        // The engine's own shutdown can take a moment; do not make the caller wait for it.
        nonisolated(unsafe) let engine = engine
        queue.async {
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
        var buffers = 0
        var cutOld: Int?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let after: SampleBox?
    private let requiresSound: Bool

    /// `after`: this input replaces another one. Silent buffers are dropped until real sound arrives (some wireless
    /// devices start with zeros), and the old input's sample count at that moment is kept as the cut point.
    /// `requiresSound: false` (a reopen of the same device): the first buffer of any content is enough.
    init(after: SampleBox? = nil, requiresSound: Bool = true) {
        self.after = after
        self.requiresSound = requiresSound
    }

    func append(_ chunk: [Float]) {
        guard !chunk.isEmpty else { return }
        let instant = min(1, Float(rms(chunk)) * 8)
        let chunkPeak = DistillCore.peak(chunk)
        state.withLock { s in
            if let after, s.cutOld == nil {
                guard !requiresSound || chunk.contains(where: { $0 != 0 }) else { return }
                s.cutOld = after.count
            }
            s.samples.append(contentsOf: chunk)
            s.buffers += 1
            s.level = 0.5 * instant + 0.5 * s.level
            s.peak = max(s.peak, chunkPeak)
        }
    }

    var count: Int { state.withLock { $0.samples.count } }
    var samples: [Float] { state.withLock { $0.samples } }
    /// Only `range`, clamped to what has arrived; the rest stays where it is.
    func samples(from start: Int, to end: Int) -> [Float] {
        state.withLock { s in
            let upper = min(end, s.samples.count)
            return start < upper ? Array(s.samples[start..<upper]) : []
        }
    }
    var level: Float { state.withLock { $0.level } }
    var peak: Float { state.withLock { $0.peak } }
    var buffers: Int { state.withLock { $0.buffers } }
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

/// Which device an input was opened on.
private struct Route {
    var name: String
    /// What was asked of the factory; nil follows the system default.
    var deviceID: UInt32?
    var isSystemDefault: Bool
    var transport: String
}

private struct Segment {
    let input: any AudioInput
    let box: SampleBox
    let route: Route
    var rate: Int { input.sampleRate }
}

/// A device switch in flight: the new input is open (or opening) while the old one keeps recording.
@MainActor private final class PendingSwitch {
    let box: SampleBox
    let route: Route
    let isReopen: Bool
    var input: (any AudioInput)?
    var failed = false
    var abandoned = false

    init(box: SampleBox, route: Route, isReopen: Bool) {
        self.box = box
        self.route = route
        self.isReopen = isReopen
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
/// While recording, a watchdog reopens the device when it delivers nothing (docs/mac-app/failure-modes.md 2.4).
@MainActor
public final class Microphone: MicRecorder {
    private let factory: any AudioInputFactory
    private let devices: @Sendable () -> [AudioDeviceInfo]
    private let defaultInputID: @Sendable () -> UInt32?
    private let transportOf: @Sendable (UInt32?) -> String
    private let deviceSetting: @MainActor () -> String
    private let requestPermission: @Sendable () async -> Bool
    private let clock: @MainActor () -> TimeInterval
    private let switchTimeout: TimeInterval
    private let watchdogInterval: TimeInterval

    private static let stallTimeout: TimeInterval = 1
    /// Waiting for the first buffer, on open and on reopen. Bluetooth microphones take seconds to start.
    private static func startTimeout(_ route: Route) -> TimeInterval { route.transport == "bluetooth" ? 5 : 2 }
    private static let maxFailedReopens = 2

    private var current: Segment?
    private var retired: [Retired] = []
    /// For `takeNewSamples`: how much of the running input has been handed out, and what a switch left behind.
    private var takenFrom = 0
    private var untaken: [Recording] = []
    private var peakCarry: Float = 0
    private var openedAt: TimeInterval = 0
    /// Bumped by every start, stop and cancel. A start or switch that finds it changed belongs to a dead recording.
    private var generation = 0
    private var startContinuation: CheckedContinuation<Void, any Error>?
    private var pendingSwitch: PendingSwitch?

    // Watchdog
    private var watchdog: Task<Void, Never>?
    private var reopenTask: Task<Void, Never>?
    private var failedReopens = 0
    private var reopenCount = 0
    private var bufferBase = 0
    private var restartBase = 0
    private var seenBuffers = 0
    private var lastDataAt: TimeInterval = 0
    private var firstDelay: Double?
    private var frozenStats: InputStats?

    public private(set) var deviceName = "系统默认输入"
    private var missingDevice: String?
    public private(set) var health = InputHealth.receiving

    /// `deviceSetting` is read at every `start()`. `clock` defaults to the same clock as the state machine.
    public init(
        factory: any AudioInputFactory = EngineInputFactory(),
        devices: @escaping @Sendable () -> [AudioDeviceInfo] = { AudioDevices.inputs() },
        defaultInputID: @escaping @Sendable () -> UInt32? = { AudioDevices.defaultInputID() },
        transportOf: @escaping @Sendable (UInt32?) -> String = { AudioDevices.transport(of: $0) },
        deviceSetting: @escaping @MainActor () -> String,
        requestPermission: @escaping @Sendable () async -> Bool = { await SystemChecks.requestMicrophone() },
        clock: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        switchTimeout: TimeInterval = 10,
        watchdogInterval: TimeInterval = 0.1
    ) {
        self.factory = factory
        self.devices = devices
        self.defaultInputID = defaultInputID
        self.transportOf = transportOf
        self.deviceSetting = deviceSetting
        self.requestPermission = requestPermission
        self.clock = clock
        self.switchTimeout = switchTimeout
        self.watchdogInterval = watchdogInterval
    }

    public var elapsed: TimeInterval { current == nil ? 0 : clock() - openedAt }
    public var level: Float { current?.box.level ?? 0 }
    public var peak: Float { max(peakCarry, current?.box.peak ?? 0) }

    /// The recording in progress, or the last one once it has ended; reset by `start()`.
    public var stats: InputStats {
        if let frozenStats { return frozenStats }
        return InputStats(
            deviceName: current?.route.name ?? deviceName, transport: current?.route.transport ?? "other",
            isSystemDefault: current?.route.isSystemDefault ?? true, sampleRate: current?.rate ?? 0,
            firstBufferDelay: firstDelay, bufferCount: bufferBase + (current?.box.buffers ?? 0), reopenCount: reopenCount,
            engineRestarts: restartBase + (current?.input.restarts ?? 0), missingDevice: missingDevice)
    }

    /// The system default follows the engine (`deviceID` nil) unless the menu asked for a device explicitly:
    /// setting the default device again makes the engine change configuration right after it started.
    private func route(for device: AudioDeviceInfo?, followDefault: Bool) -> Route {
        let isDefault = device == nil || device?.id == defaultInputID()
        return Route(
            name: device?.name ?? "系统默认输入", deviceID: followDefault && isDefault ? nil : device?.id,
            isSystemDefault: isDefault, transport: transportOf(device?.id))
    }

    private func stopHandler(for box: SampleBox) -> @Sendable () -> Void {
        { @Sendable [weak self] in Task { @MainActor in self?.inputStopped(box) } }
    }

    // MARK: Start

    public func start() async throws {
        teardown()
        frozenStats = nil
        reopenCount = 0
        failedReopens = 0
        bufferBase = 0
        restartBase = 0
        seenBuffers = 0
        firstDelay = nil
        health = .receiving
        let gen = generation
        let allowed = await requestPermission()
        guard gen == generation else { throw CancellationError() }
        guard allowed else { throw MicrophoneError.permissionDenied }

        let wanted = deviceSetting()
        let choice = chooseDevice(from: devices(), setting: wanted, systemDefault: defaultInputID())
        missingDevice = choice.fellBack ? wanted : nil
        if choice.fellBack { log.notice("指定的麦克风不在，改用系统默认输入") }
        let route = route(for: choice.device, followDefault: true)
        let box = SampleBox()
        let factory = factory
        let onStopped = stopHandler(for: box)
        // The open runs in its own task: `cancel()` ends this wait at once, and a late result closes itself.
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
            startContinuation = cont
            Task {
                let result: Result<any AudioInput, any Error>
                do {
                    result = .success(
                        try await factory.open(deviceID: route.deviceID, onSamples: { @Sendable in box.append($0) }, onStopped: onStopped))
                } catch {
                    result = .failure(error)
                }
                finishStart(gen, box: box, route: route, result)
            }
        }
    }

    private func finishStart(_ gen: Int, box: SampleBox, route: Route, _ result: Result<any AudioInput, any Error>) {
        guard gen == generation, let cont = startContinuation else {
            if case .success(let input) = result { input.stop() }  // the recording this belonged to is gone
            return
        }
        startContinuation = nil
        switch result {
        case .failure(let error):
            log.error("打开麦克风失败：\(error.localizedDescription, privacy: .public)")
            cont.resume(throwing: (error as? MicrophoneError) ?? MicrophoneError.unavailable)
        case .success(let input):
            current = Segment(input: input, box: box, route: route)
            deviceName = route.name
            openedAt = clock()
            lastDataAt = openedAt
            startWatchdog()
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

    public func takeNewSamples() -> [Recording] {
        var parts = untaken
        untaken = []
        if let current {
            // Read the count before the cut: a cut that appears in between can only be at or after this count.
            var end = current.box.count
            if let cut = pendingSwitch?.box.cutOld { end = min(end, cut) }  // what follows the cut is dropped by the switch
            if end > takenFrom {
                parts.append(Recording(samples: current.box.samples(from: takenFrom, to: end), sampleRate: current.rate))
                takenFrom = end
            }
        }
        return parts
    }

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
        if current != nil { frozenStats = stats }
        generation += 1
        if let cont = startContinuation {
            startContinuation = nil
            cont.resume(throwing: CancellationError())
        }
        watchdog?.cancel()
        watchdog = nil
        reopenTask?.cancel()
        reopenTask = nil
        pendingSwitch?.abandon()
        pendingSwitch = nil
        current?.input.stop()
        current = nil
        retired = []
        peakCarry = 0
        takenFrom = 0
        untaken = []
    }

    // MARK: Watchdog

    private func startWatchdog() {
        let interval = watchdogInterval
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                self?.checkHealth()
            }
        }
    }

    private func observeBuffers() {
        guard let current else { return }
        let n = current.box.buffers
        guard n != seenBuffers else { return }
        seenBuffers = n
        lastDataAt = clock()
        if firstDelay == nil { firstDelay = lastDataAt - openedAt }
        // Data is back without a reopen having to finish (the engine restarted in place, or a reopen is not pending).
        if health == .reopening, pendingSwitch == nil { recovered() }
    }

    private func recovered() {
        health = .receiving
        failedReopens = 0
    }

    /// Called by the watchdog task; tests call it directly.
    func checkHealth() {
        guard let current, health != .stopped else { return }
        observeBuffers()
        guard reopenTask == nil, pendingSwitch == nil else { return }
        let now = clock()
        if firstDelay == nil {
            if now - openedAt > Self.startTimeout(current.route) { reopen("打开后没有收到第一块数据") }
        } else if now - lastDataAt > Self.stallTimeout {
            reopen("数据中断超过 1 秒")
        }
    }

    private func inputStopped(_ box: SampleBox) {
        if current?.box === box {
            // A switch the user started finishes by itself; if it fails the stall check reopens.
            if pendingSwitch == nil { reopen("引擎配置变化") }
        } else if let pending = pendingSwitch, pending.box === box {
            pending.failed = true
        }
    }

    /// Opens the same device again, or the system default when that one is gone; what was recorded so far is kept (the switch machinery cuts it at the new input's first sound).
    private func reopen(_ reason: String) {
        guard let old = current, reopenTask == nil, health != .stopped else { return }
        // Following the default device: it may be another one by now.
        var route = old.route
        if let id = route.deviceID {
            // A chosen device that is gone, or gave nothing after a reopen, will not come back by trying again (N22). By
            // name first: a microphone that was plugged in again has a new id.
            let found = devices()
            if failedReopens > 0 || !found.contains(where: { $0.id == id }) {
                let choice = chooseDevice(from: found, setting: failedReopens > 0 ? "" : route.name, systemDefault: defaultInputID())
                route = self.route(for: choice.device, followDefault: true)
                log.notice("选的麦克风不能用了，换到系统默认输入")
            }
        } else if 
            let id = defaultInputID(), let device = devices().first(where: { $0.id == id })
        {
            route = self.route(for: device, followDefault: true)
        }
        health = .reopening
        reopenCount += 1
        log.notice("重开麦克风：\(reason, privacy: .public)，第 \(self.reopenCount, privacy: .public) 次，已收 \(self.stats.bufferCount, privacy: .public) 块")
        let gen = generation
        reopenTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await swap(to: route, timeout: Self.startTimeout(route), isReopen: true)
            } catch {
                guard gen == generation else { return }
                reopenTask = nil
                if error is CancellationError {  // the user switched meanwhile
                    if health == .reopening, pendingSwitch == nil { health = .receiving }
                    return
                }
                observeBuffers()
                if firstDelay != nil, clock() - lastDataAt <= Self.stallTimeout { return recovered() }
                failedReopens += 1
                if failedReopens >= Self.maxFailedReopens {
                    health = .stopped
                    log.error("重开 \(self.failedReopens, privacy: .public) 次仍没有数据，停止尝试；共 \(self.reopenCount, privacy: .public) 次")
                } else {
                    reopen("重开后仍没有数据")
                }
                return
            }
            guard gen == generation else { return }
            reopenTask = nil
        }
    }

    // MARK: Switching (N2)

    /// `deviceID` is a device name (case-insensitive substring), like the setting.
    public func switchInput(to deviceID: String) async throws {
        guard current != nil else { throw MicrophoneError.unavailable }
        let choice = chooseDevice(from: devices(), setting: deviceID, systemDefault: defaultInputID())
        guard !choice.fellBack else { throw MicrophoneError.unavailable }
        do {
            try await swap(to: route(for: choice.device, followDefault: false), timeout: switchTimeout, isReopen: false)
        } catch {
            // A switch that cancelled a reopen and then failed must not leave the health stuck on reopening.
            if health == .reopening, reopenTask == nil { health = .receiving }
            throw error
        }
    }

    /// Opens `route` next to the running input and replaces it once the new one delivers sound.
    private func swap(to route: Route, timeout: TimeInterval, isReopen: Bool) async throws {
        guard let old = current else { throw MicrophoneError.unavailable }
        pendingSwitch?.abandon()
        let gen = generation
        let box = SampleBox(after: old.box, requiresSound: !isReopen)
        let pending = PendingSwitch(box: box, route: route, isReopen: isReopen)
        pendingSwitch = pending
        let began = clock()
        let factory = factory
        let onStopped = stopHandler(for: box)
        Task {
            do {
                pending.opened(
                    try await factory.open(deviceID: route.deviceID, onSamples: { @Sendable in box.append($0) }, onStopped: onStopped))
            } catch {
                log.error("新麦克风打开失败：\(error.localizedDescription, privacy: .public)")
                pending.failed = true
            }
        }
        while true {
            guard gen == generation, pending === pendingSwitch, !pending.abandoned else { throw CancellationError() }
            if pending.failed {
                pending.abandon()
                pendingSwitch = nil
                throw MicrophoneError.unavailable
            }
            if let input = pending.input, let cut = box.cutOld {
                commitSwitch(from: old, to: input, cut: cut, pending: pending)
                return
            }
            if clock() - began > timeout {
                log.notice("新麦克风 \(timeout, privacy: .public) 秒内没有声音，继续用旧的")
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
        bufferBase += old.box.buffers
        restartBase += old.input.restarts
        let part = Retired(samples: Array(old.box.samples.prefix(cut)), rate: old.rate)
        retired.append(part)
        // What of the old device's part has not been handed out yet goes out before the new device's samples.
        if takenFrom < cut {
            untaken.append(Recording(samples: old.box.samples(from: takenFrom, to: cut), sampleRate: old.rate))
        }
        takenFrom = 0
        let (kept, from, to) = (part.value.samples, old.rate, input.sampleRate)
        Task.detached(priority: .utility) { part.replace(resample(kept, from: from, to: to), rate: to) }
        current = Segment(input: input, box: pending.box, route: pending.route)
        deviceName = pending.route.name
        pendingSwitch = nil
        health = .receiving
        failedReopens = 0
        seenBuffers = 0
        observeBuffers()
    }
}
