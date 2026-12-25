import DistillCore
import Foundation
import SherpaOnnx
import SherpaOnnxC
import os

private let log = Logger(subsystem: "app.distill", category: "speech")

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
    public var counts: SegmentCounts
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

    /// Where every finished speech segment lies in the audio, oldest first.
    func drain() -> [Range<Int>] {
        var out: [Range<Int>] = []
        while SherpaOnnxVoiceActivityDetectorEmpty(handle) == 0 {
            if let segment = SherpaOnnxVoiceActivityDetectorFront(handle) {
                let start = Int(segment.pointee.start)
                out.append(start..<(start + Int(segment.pointee.n)))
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
        recognizer = try makeRecognizer(language: config.language)
        loadedWith = (config.language, config.numThreads)
    }

    private func makeRecognizer(language: String) throws -> Recognizer {
        let fm = FileManager.default
        var model = config.modelDir.appendingPathComponent("model.int8.onnx")
        if !fm.fileExists(atPath: model.path) { model = config.modelDir.appendingPathComponent("model.onnx") }
        let tokens = config.modelDir.appendingPathComponent("tokens.txt")
        for url in [model, tokens] where !fm.fileExists(atPath: url.path) {
            throw SpeechError.missingFile(url.lastPathComponent)
        }
        let senseVoice = sherpaOnnxOfflineSenseVoiceModelConfig(
            model: model.path,
            language: language == "auto" ? "" : language,
            useInverseTextNormalization: true
        )
        let modelConfig = sherpaOnnxOfflineModelConfig(
            tokens: tokens.path, numThreads: config.numThreads, senseVoice: senseVoice)
        var recognizerConfig = sherpaOnnxOfflineRecognizerConfig(
            featConfig: sherpaOnnxFeatureConfig(sampleRate: speechSampleRate, featureDim: 80),
            modelConfig: modelConfig)
        return try Recognizer(config: &recognizerConfig)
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
    public func transcribe(_ samples: [Float], settings: SpeechSettings) throws -> RecognizedSpeech {
        config.language = settings.language.rawValue
        config.numThreads = settings.numThreads
        config.vadAlways = settings.vadAlways
        config.dropBgm = settings.dropBgm
        config.allowedLanguages = settings.allowedLanguages
        config.minRelativeLevelDb = settings.minRelativeLevelDb
        let result = try transcribe(samples, sampleRate: speechSampleRate)
        return RecognizedSpeech(text: result.text, segments: result.counts)
    }

    /// `audio` is mono Float in [-1, 1] at `sampleRate`.
    public func transcribe(_ audio: [Float], sampleRate: Int) throws -> TranscriptionResult {
        try load()
        let empty = TranscriptionResult(text: "", segments: [], keptCount: 0, counts: SegmentCounts())
        let raw = resample(audio, from: sampleRate, to: speechSampleRate)
        if raw.count < speechSampleRate / 10 { return empty }  // < 0.1 s
        if peak(raw) < 1e-3 { return empty }  // near-digital silence: the model hallucinates filler words
        let (a, gainDb) = preparedForRecognition(raw, sampleRate: speechSampleRate)

        let haveVad = config.vadModel.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let chunks: [[Float]]
        if haveVad && (config.vadAlways || Double(a.count) > vadThresholdSeconds * Double(speechSampleRate)) {
            chunks = try speechRanges(loud: vadSegments(a), heard: vadSegments(raw), margin: speechSampleRate)
                .map { Array(a[$0.clamped(to: 0..<a.count)]) }
                .filter { $0.count >= speechSampleRate / 10 }
            if chunks.isEmpty { return empty }
        } else {
            chunks = [a]
        }
        let decoded = decode(chunks)
        var (kept, counts) = filterSegments(
            decoded, language: config.language, dropBgm: config.dropBgm, allowedLanguages: config.allowedLanguages,
            minRelativeLevelDb: config.minRelativeLevelDb, asChinese: { decodeAsChinese(chunks, at: $0) })
        counts.gainDb = (gainDb * 10).rounded() / 10
        log.info(
            "segments \(counts.total): kept \(kept.count), rescued \(counts.rescued), dropped language \(counts.droppedLanguage) quiet \(counts.droppedQuiet) bgm \(counts.droppedBgm), \(counts.droppedSeconds, format: .fixed(precision: 1)) s, made \(gainDb, format: .fixed(precision: 1)) dB louder"
        )
        return TranscriptionResult(text: joinSegments(kept.map(\.text)), segments: decoded, keptCount: kept.count, counts: counts)
    }

    /// Recognises some pieces again with the language fixed to Chinese (N20). The recogniser for it is loaded here and
    /// freed at the end: about 0.6 s and 145 MB, only for recordings that need it. Never switch the main one with
    /// SherpaOnnxOfflineRecognizerSetConfig instead: that also resets the feature settings the library derived from the
    /// model, and everything recognised afterwards gets worse.
    private func decodeAsChinese(_ chunks: [[Float]], at indices: [Int]) -> [Int: String]? {
        do {
            let chinese = try makeRecognizer(language: "zh")
            var out: [Int: String] = [:]
            for i in indices { out[i] = chinese.decode(chunks[i])?.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            return out
        } catch {
            log.error("could not load the model for a second look: \(error.localizedDescription, privacy: .public)")
            return nil
        }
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

    private func vadSegments(_ audio: [Float]) throws -> [Range<Int>] {
        let silero = sherpaOnnxSileroVadModelConfig(
            model: config.vadModel?.path ?? "", threshold: 0.5, minSilenceDuration: 0.4,
            minSpeechDuration: 0.15, windowSize: 512, maxSpeechDuration: 15.0)
        var cfg = sherpaOnnxVadModelConfig(
            sileroVad: silero, sampleRate: Int32(speechSampleRate), numThreads: 1)
        let vad = try VoiceActivityDetector(config: &cfg, bufferSeconds: 60)
        var out: [Range<Int>] = []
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
