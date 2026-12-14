import AVFoundation
import Foundation
import os

struct RecordedChunk {
    var samples: [Float]
    var rate: Int
    var device: String
}

/// AVAudioEngine microphone capture into memory. The tap block runs on the audio thread and only touches
/// an OSAllocatedUnfairLock-protected buffer; everything else stays on the main actor.
@MainActor
final class Recorder {
    private var engine: AVAudioEngine?
    private let buffer = OSAllocatedUnfairLock(initialState: [Float]())
    private var rate = 0
    private var deviceName = ""
    private var chunks: [RecordedChunk] = []

    var sampleCount: Int { buffer.withLock { $0.count } }
    var currentRate: Int { rate }

    func start(device: InputDevice?) throws {
        let engine = AVAudioEngine()
        if let device {
            try engine.inputNode.auAudioUnit.setDeviceID(device.id)
        }
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(
                domain: "Distill", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "输入设备没有可用的音频格式（可能没有麦克风权限）"])
        }
        rate = Int(format.sampleRate)
        deviceName = device?.name ?? "系统默认输入"
        buffer.withLock { $0.removeAll(keepingCapacity: true) }
        let box = buffer
        // @Sendable keeps this closure nonisolated: it is called on the audio thread, and a closure
        // inheriting @MainActor isolation traps at runtime there. It may only touch `box`, never self.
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
            box.withLock { $0.append(contentsOf: chunk) }
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    /// Stops the current engine and keeps what was captured as a chunk.
    @discardableResult
    func stopCurrent() -> RecordedChunk? {
        guard let engine else { return nil }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        let chunk = RecordedChunk(samples: buffer.withLock { $0 }, rate: rate, device: deviceName)
        chunks.append(chunk)
        return chunk
    }

    /// Stops and returns every chunk since `begin()`.
    func finish() -> [RecordedChunk] {
        stopCurrent()
        let out = chunks
        chunks = []
        return out
    }

    func begin() { chunks = [] }
}
