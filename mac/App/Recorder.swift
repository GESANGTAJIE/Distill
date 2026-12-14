import AVFoundation
import Foundation
import os

struct RecordedChunk: Sendable {
    var samples: [Float]
    var rate: Int
    var device: String
}

struct RecordedResult {
    var chunks: [RecordedChunk]
    /// Time from the first sample of the first device until finish, in seconds.
    var wallSeconds: Double
}

enum SwitchResult {
    /// The new device delivers samples and now owns the recording.
    case switched(startSeconds: Double, lostEstimate: Double)
    /// Switching did not work; the old device keeps recording.
    case keptOld(reason: String)
    case aborted
}

/// What the audio-thread tap writes. `cutOld` is the old device's sample count at the moment the first
/// batch of this device arrived; it is the point where the old segment ends and this one starts.
private struct TapState {
    var samples: [Float] = []
    var firstArrival: UInt64 = 0
    var cutOld: Int?
}

private func nowNanos() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

/// One running AVAudioEngine plus its capture buffer.
final class RecorderSession {
    fileprivate let engine: AVAudioEngine
    fileprivate let box: OSAllocatedUnfairLock<TapState>
    let rate: Int
    let device: InputDevice?
    let deviceName: String

    fileprivate init(engine: AVAudioEngine, box: OSAllocatedUnfairLock<TapState>, rate: Int, device: InputDevice?) {
        self.engine = engine
        self.box = box
        self.rate = rate
        self.device = device
        self.deviceName = device?.name ?? "系统默认输入"
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    var hasSamples: Bool { box.withLock { $0.firstArrival != 0 } }
}

/// AVAudioEngine microphone capture into memory. Tap blocks run on the audio thread and only touch
/// lock-protected buffers; everything else stays on the main actor.
@MainActor
final class Recorder {
    private final class Pending {
        var session: RecorderSession?
        var error: Error?
        var abandoned = false
    }

    private var current: RecorderSession?
    private var pending: Pending?
    private var chunks: [RecordedChunk] = []
    private var firstArrival: UInt64 = 0
    /// Bumped by begin() and finish(); a start() that finishes after a bump belongs to a dead recording.
    private var generation = 0

    var sampleCount: Int { current?.box.withLock { $0.samples.count } ?? 0 }
    var currentDevice: InputDevice? { current?.device }

    func begin() {
        generation += 1
        chunks = []
        firstArrival = 0
    }

    /// Creates and starts an engine. `engine.start()` can block for seconds, so this runs off the main thread.
    private nonisolated static func launch(device: InputDevice?, old: OSAllocatedUnfairLock<TapState>?) async throws
        -> sending RecorderSession
    {
        let engine = AVAudioEngine()
        if let device { try engine.inputNode.auAudioUnit.setDeviceID(device.id) }
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(
                domain: "Distill", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "输入设备没有可用的音频格式（可能没有麦克风权限）"])
        }
        let box = OSAllocatedUnfairLock(initialState: TapState())
        // @Sendable keeps this closure nonisolated: it is called on the audio thread, and a closure
        // inheriting @MainActor isolation traps at runtime there. It may only touch `box` and `old`.
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { @Sendable buf, _ in
            guard let data = buf.floatChannelData else { return }
            let n = Int(buf.frameLength)
            let channels = Int(buf.format.channelCount)
            var mono = [Float](repeating: 0, count: n)
            for c in 0..<channels {
                for i in 0..<n { mono[i] += data[c][i] }
            }
            if channels > 1 { for i in 0..<n { mono[i] /= Float(channels) } }
            let chunk = mono
            // While switching, some wireless devices first deliver all-zero buffers: drop them until real data arrives.
            if old != nil && !chunk.contains(where: { $0 != 0 }) && box.withLock({ $0.firstArrival == 0 }) { return }
            box.withLock { state in
                if state.firstArrival == 0 {
                    state.firstArrival = nowNanos()
                    if let old { state.cutOld = old.withLock { $0.samples.count } }
                }
                state.samples.append(contentsOf: chunk)
            }
        }
        engine.prepare()
        try engine.start()
        return RecorderSession(engine: engine, box: box, rate: Int(format.sampleRate), device: device)
    }

    func start(device: InputDevice?) async throws {
        let g = generation
        let s = try await Self.launch(device: device, old: nil)
        if g != generation {  // stopped (or restarted) while the engine was starting
            s.stop()
            throw CancellationError()
        }
        current = s
    }

    /// Starts `device` in the background while the old engine keeps recording. Once the new engine delivers
    /// its first samples, the old one is stopped and trimmed at that moment (the overlap is kept once).
    /// Alignment error: the new device's first buffer holds up to one buffer (2048 frames, ~43 ms at 48 kHz)
    /// captured before it arrived, plus the two devices' own latency differences: roughly 0.1 s at most.
    func switchDevice(to device: InputDevice) async -> SwitchResult {
        guard let old = current else { return .aborted }
        let began = Date()
        let p = Pending()
        pending = p
        defer { pending = nil }
        let oldBox = old.box
        Task {
            do {
                let s = try await Self.launch(device: device, old: oldBox)
                if p.abandoned { s.stop() } else { p.session = s }
            } catch {
                p.error = error
            }
        }
        while true {
            if p.abandoned || current == nil { return .aborted }
            if let e = p.error {
                return .keptOld(reason: "新设备启动失败（\(e.localizedDescription)），继续用旧设备录。")
            }
            if let s = p.session, s.hasSamples {
                let (cut, arrival) = s.box.withLock { ($0.cutOld ?? 0, $0.firstArrival) }
                let kept = old.box.withLock { Array($0.samples.prefix(cut)) }
                old.stop()
                chunks.append(RecordedChunk(samples: kept, rate: old.rate, device: old.deviceName))
                let first = firstArrival != 0 ? firstArrival : old.box.withLock { $0.firstArrival }
                firstArrival = first
                let elapsed = Double(arrival &- first) / 1e9
                let lost = elapsed - chunks.reduce(0.0) { $0 + Double($1.samples.count) / Double($1.rate) }
                current = s
                return .switched(startSeconds: Date().timeIntervalSince(began), lostEstimate: lost)
            }
            if Date().timeIntervalSince(began) > 10 {
                p.abandoned = true
                p.session?.stop()
                return .keptOld(reason: "新设备 10 秒内没有声音数据，继续用旧设备录。")
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    /// Stops every engine (including one still starting) and returns what was recorded.
    func finish() -> RecordedResult {
        generation += 1
        let stopNs = nowNanos()  // before stopping the engine, so its shutdown time is not counted as lost audio
        if let pending {
            pending.abandoned = true
            pending.session?.stop()
        }
        var wall = 0.0
        if let cur = current {
            cur.stop()
            let (samples, arrival) = cur.box.withLock { ($0.samples, $0.firstArrival) }
            chunks.append(RecordedChunk(samples: samples, rate: cur.rate, device: cur.deviceName))
            let first = firstArrival != 0 ? firstArrival : arrival
            if first != 0 { wall = Double(stopNs &- first) / 1e9 }
        }
        current = nil
        let out = RecordedResult(chunks: chunks, wallSeconds: wall)
        chunks = []
        firstArrival = 0
        return out
    }
}
