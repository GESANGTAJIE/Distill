import DistillCore
import Foundation
import SherpaOnnx

public let speechSampleRate = 16000

public struct SpeechConfig: Sendable {
    public var modelDir: URL
    public var vadModel: URL?
    public var language = "auto"
    public var numThreads = 4
    public var vadAlways = true
    public var dropBgm = false
    public var allowedLanguages = ["zh", "en", "yue"]
    public var minRelativeLevelDb = 0.0

    public init(modelDir: URL, vadModel: URL?) {
        self.modelDir = modelDir
        self.vadModel = vadModel
    }
}

public struct TranscriptionResult: Sendable {
    /// Final text after filtering and joining.
    public var text: String
    /// Every decoded segment before filtering.
    public var segments: [Segment]
    public var keptCount: Int
}

public enum SpeechError: Error, CustomStringConvertible {
    case missingFile(String)

    public var description: String {
        switch self {
        case .missingFile(let name): "找不到语音模型文件：\(name)"
        }
    }
}

private let vadThresholdSeconds = 20.0

/// Port of `SenseVoiceTranscriber` in stt/sensevoice.py. An actor because sherpa recognizers and VADs
/// are not thread safe (the Python version serialises with a lock).
public actor SenseVoiceTranscriber {
    private let config: SpeechConfig
    private var recognizer: SherpaOnnxOfflineRecognizer?

    public init(config: SpeechConfig) {
        self.config = config
    }

    public func load() throws {
        if recognizer != nil { return }
        let fm = FileManager.default
        var model = config.modelDir.appendingPathComponent("model.int8.onnx")
        if !fm.fileExists(atPath: model.path) { model = config.modelDir.appendingPathComponent("model.onnx") }
        let tokens = config.modelDir.appendingPathComponent("tokens.txt")
        for url in [model, tokens] where !fm.fileExists(atPath: url.path) {
            throw SpeechError.missingFile(url.lastPathComponent)
        }
        let senseVoice = sherpaOnnxOfflineSenseVoiceModelConfig(
            model: model.path,
            language: config.language == "auto" ? "" : config.language,
            useInverseTextNormalization: true
        )
        let modelConfig = sherpaOnnxOfflineModelConfig(
            tokens: tokens.path, numThreads: config.numThreads, senseVoice: senseVoice)
        var recognizerConfig = sherpaOnnxOfflineRecognizerConfig(
            featConfig: sherpaOnnxFeatureConfig(sampleRate: speechSampleRate, featureDim: 80),
            modelConfig: modelConfig)
        recognizer = SherpaOnnxOfflineRecognizer(config: &recognizerConfig)
    }

    /// `audio` is mono Float in [-1, 1] at `sampleRate`.
    public func transcribe(_ audio: [Float], sampleRate: Int) throws -> TranscriptionResult {
        try load()
        let empty = TranscriptionResult(text: "", segments: [], keptCount: 0)
        let a = resample(audio, from: sampleRate, to: speechSampleRate)
        if a.count < speechSampleRate / 10 { return empty }  // < 0.1 s
        if peak(a) < 1e-3 { return empty }  // near-digital silence: the model hallucinates filler words

        let haveVad = config.vadModel.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let chunks: [[Float]]
        if haveVad && (config.vadAlways || Double(a.count) > vadThresholdSeconds * Double(speechSampleRate)) {
            chunks = vadSegments(a).filter { $0.count >= speechSampleRate / 10 }
            if chunks.isEmpty { return empty }
        } else {
            chunks = [a]
        }
        let decoded = decode(chunks)
        let sel = selectSegments(
            decoded, language: config.language, dropBgm: config.dropBgm,
            allowedLanguages: config.allowedLanguages, minRelativeLevelDb: config.minRelativeLevelDb)
        return TranscriptionResult(
            text: joinSegments(sel.kept.map(\.text)), segments: decoded, keptCount: sel.kept.count)
    }

    private func decode(_ chunks: [[Float]]) -> [Segment] {
        guard let recognizer else { return [] }
        return chunks.map { c in
            let r = recognizer.decode(samples: c, sampleRate: speechSampleRate)
            return Segment(
                text: r.text.trimmingCharacters(in: .whitespacesAndNewlines),
                lang: normTag(r.lang), event: normTag(r.event),
                rms: rms(c), seconds: Double(c.count) / Double(speechSampleRate))
        }
    }

    private func vadSegments(_ audio: [Float]) -> [[Float]] {
        let silero = sherpaOnnxSileroVadModelConfig(
            model: config.vadModel?.path ?? "", threshold: 0.5, minSilenceDuration: 0.4,
            minSpeechDuration: 0.15, windowSize: 512, maxSpeechDuration: 15.0)
        var cfg = sherpaOnnxVadModelConfig(
            sileroVad: silero, sampleRate: Int32(speechSampleRate), numThreads: 1)
        let vad = SherpaOnnxVoiceActivityDetectorWrapper(config: &cfg, buffer_size_in_seconds: 60)
        var out: [[Float]] = []
        func drain() {
            while !vad.isEmpty() {
                out.append(vad.front().samples)
                vad.pop()
            }
        }
        let win = 512
        var i = 0
        while i < audio.count {
            vad.acceptWaveform(samples: Array(audio[i..<min(i + win, audio.count)]))
            drain()
            i += win
        }
        vad.flush()
        drain()
        return out
    }
}
