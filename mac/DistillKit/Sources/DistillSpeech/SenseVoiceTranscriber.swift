import DistillCore
import Foundation
import SherpaOnnx
import SherpaOnnxC
import os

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

public enum SpeechError: Error, LocalizedError, CustomStringConvertible {
    case missingFile(String)
    /// The files exist but sherpa-onnx cannot load them (damaged or incomplete download).
    case modelLoadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingFile(let name): "找不到语音模型文件：\(name)"
        case .modelLoadFailed(let what): "语音模型无法加载（\(what)），文件可能已损坏，请重新下载"
        }
    }

    public var description: String { errorDescription ?? "语音模型错误" }
}

/// Owns a sherpa-onnx recogniser. The Swift wrapper calls fatalError when loading fails, so this talks to the C
/// interface and checks for a null pointer instead.
private final class Recognizer: @unchecked Sendable {
    private let handle: OpaquePointer

    init(config: UnsafePointer<SherpaOnnxOfflineRecognizerConfig>) throws {
        guard let handle = SherpaOnnxCreateOfflineRecognizer(config) else {
            throw SpeechError.modelLoadFailed("识别模型")
        }
        self.handle = handle
    }

    deinit { SherpaOnnxDestroyOfflineRecognizer(handle) }

    func decode(_ samples: [Float]) -> (text: String, lang: String, event: String)? {
        guard let stream = SherpaOnnxCreateOfflineStream(handle) else { return nil }
        defer { SherpaOnnxDestroyOfflineStream(stream) }
        SherpaOnnxAcceptWaveformOffline(stream, Int32(speechSampleRate), samples, Int32(samples.count))
        SherpaOnnxDecodeOfflineStream(handle, stream)
        guard let result = SherpaOnnxGetOfflineStreamResult(stream) else { return nil }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }
        func string(_ p: UnsafePointer<CChar>?) -> String { p.map { String(cString: $0) } ?? "" }
        return (string(result.pointee.text), string(result.pointee.lang), string(result.pointee.event))
    }
}

private final class VoiceActivityDetector {
    private let handle: OpaquePointer

    init(config: UnsafePointer<SherpaOnnxVadModelConfig>, bufferSeconds: Float) throws {
        guard let handle = SherpaOnnxCreateVoiceActivityDetector(config, bufferSeconds) else {
            throw SpeechError.modelLoadFailed("语音检测模型")
        }
        self.handle = handle
    }

    deinit { SherpaOnnxDestroyVoiceActivityDetector(handle) }

    func accept(_ samples: [Float]) { SherpaOnnxVoiceActivityDetectorAcceptWaveform(handle, samples, Int32(samples.count)) }
    func flush() { SherpaOnnxVoiceActivityDetectorFlush(handle) }

    /// Every finished speech segment, oldest first.
    func drain() -> [[Float]] {
        var out: [[Float]] = []
        while SherpaOnnxVoiceActivityDetectorEmpty(handle) == 0 {
            if let segment = SherpaOnnxVoiceActivityDetectorFront(handle) {
                out.append(Array(UnsafeBufferPointer(start: segment.pointee.samples, count: Int(segment.pointee.n))))
                SherpaOnnxDestroySpeechSegment(segment)
            }
            SherpaOnnxVoiceActivityDetectorPop(handle)
        }
        return out
    }
}

private let vadThresholdSeconds = 20.0

/// Port of `SenseVoiceTranscriber` in stt/sensevoice.py. An actor because sherpa recognizers and VADs
/// are not thread safe (the Python version serialises with a lock).
public actor SenseVoiceTranscriber: Transcriber {
    /// The name the Python version writes to the history database.
    public nonisolated let name = "sensevoice"
    private var config: SpeechConfig
    private var recognizer: Recognizer?
    private var loadedWith: (language: String, numThreads: Int)?

    public init(config: SpeechConfig) {
        self.config = config
    }

    /// Loads the model now (the app calls this in the background at start-up). Throws, never crashes, on bad files.
    public func load() throws {
        if recognizer != nil, loadedWith?.language == config.language, loadedWith?.numThreads == config.numThreads { return }
        recognizer = nil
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
        recognizer = try Recognizer(config: &recognizerConfig)
        loadedWith = (config.language, config.numThreads)
    }

    /// Drops the loaded recogniser and loads again from the files as they are now. The app calls this after new model
    /// files were installed. Throws, never crashes, on bad files.
    public func reload() throws {
        recognizer = nil
        loadedWith = nil
        try load()
    }

    /// Transcriber: `samples` are 16 kHz mono. The filter settings apply to this call; a changed language or thread
    /// count reloads the model first.
    public func transcribe(_ samples: [Float], settings: SpeechSettings) throws -> String {
        config.language = settings.language.rawValue
        config.numThreads = settings.numThreads
        config.vadAlways = settings.vadAlways
        config.dropBgm = settings.dropBgm
        config.allowedLanguages = settings.allowedLanguages
        config.minRelativeLevelDb = settings.minRelativeLevelDb
        return try transcribe(samples, sampleRate: speechSampleRate).text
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
            chunks = try vadSegments(a).filter { $0.count >= speechSampleRate / 10 }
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
            let r = recognizer.decode(c)
            return Segment(
                text: (r?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                lang: normTag(r?.lang ?? ""), event: normTag(r?.event ?? ""),
                rms: rms(c), seconds: Double(c.count) / Double(speechSampleRate))
        }
    }

    private func vadSegments(_ audio: [Float]) throws -> [[Float]] {
        let silero = sherpaOnnxSileroVadModelConfig(
            model: config.vadModel?.path ?? "", threshold: 0.5, minSilenceDuration: 0.4,
            minSpeechDuration: 0.15, windowSize: 512, maxSpeechDuration: 15.0)
        var cfg = sherpaOnnxVadModelConfig(
            sileroVad: silero, sampleRate: Int32(speechSampleRate), numThreads: 1)
        let vad = try VoiceActivityDetector(config: &cfg, bufferSeconds: 60)
        var out: [[Float]] = []
        let win = 512
        var i = 0
        while i < audio.count {
            vad.accept(Array(audio[i..<min(i + win, audio.count)]))
            out += vad.drain()
            i += win
        }
        vad.flush()
        out += vad.drain()
        return out
    }
}
