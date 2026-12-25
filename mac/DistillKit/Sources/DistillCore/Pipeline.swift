import Foundation
import os

private let log = Logger(subsystem: "app.distill", category: "pipeline")

/// Speech recognition for 16 kHz mono samples.
public protocol Transcriber: Sendable {
    var name: String { get }
    func transcribe(_ samples: [Float], settings: SpeechSettings) async throws -> RecognizedSpeech
}

public struct RecognizedSpeech: Sendable, Equatable {
    public var text: String
    /// nil when the recogniser does not work in pieces.
    public var segments: SegmentCounts?

    public init(text: String, segments: SegmentCounts? = nil) {
        self.text = text
        self.segments = segments
    }
}

public struct Transcript: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// There is text to organise.
        case text
        /// Nothing, or only punctuation and blanks. `raw` is empty when the recogniser returned nothing at all.
        case noText
        /// Too few characters for the length of the recording: probably background sound.
        case lowDensity
    }

    public var kind: Kind
    /// Recognised text with leading and trailing blanks removed; kept for every kind so it can go to the history.
    public var raw: String
    public var audioSeconds: Double
    public var milliseconds: Int
    public var segments: SegmentCounts? = nil

    /// Why the history row holds no words.
    var emptyReason: String {
        if kind == .lowDensity { return Dictation.lowDensityMessage }
        if raw.isEmpty, (segments?.foreignSeconds ?? 0) > 0 { return "识别成了别的语言，没有保留文字" }
        return raw.isEmpty ? "没有识别到语音内容" : "没有识别到有效内容"
    }
}

public struct Organized: Sendable, Equatable {
    /// After rule clean-up and replacements.
    public var cleaned: String
    /// What to deliver: the model's text, or `cleaned` when the model was skipped or failed.
    public var final: String
    public var usedLLM: Bool
    public var model: String?
    public var fallback: Bool
    /// Why there is nothing to deliver, or why the model failed (without any "整理失败" prefix).
    public var error: String?
    /// Why the model failed, when it did; `errorSummary` is `error` without anything the server sent.
    public var errorKind: LLMError.Kind? = nil
    public var errorSummary: String? = nil
    /// Time spent in the model.
    public var milliseconds: Int
}

public struct Pipeline: Sendable {
    public static let sampleRate = 16_000

    private let transcriber: any Transcriber
    private let polisher: (any Polisher)?

    public init(transcriber: any Transcriber, polisher: (any Polisher)?) {
        self.transcriber = transcriber
        self.polisher = polisher
    }

    public var sttName: String { transcriber.name }

    /// Loads the model ahead of time; does nothing when there is no model service.
    public func warmup(settings: AppSettings) async {
        await polisher?.warmup(settings: settings)
    }

    /// Recognises the samples, then applies the no-words and low-density guards.
    /// "Too short" and "no signal" are decided by the caller when recording stops.
    public func transcribe(_ samples: [Float], settings: AppSettings) async throws -> Transcript {
        let start = ContinuousClock.now
        let speech: RecognizedSpeech
        do {
            speech = try await transcriber.transcribe(samples, settings: settings.stt)
        } catch {
            throw Task.isCancelled ? CancellationError() : error
        }
        let raw = String(scalars: speech.text.scalarArray.stripped())
        let seconds = Double(samples.count) / Double(Self.sampleRate)
        let milliseconds = start.millisecondsUntilNow()
        log.info("recognised \(visibleLength(raw)) characters from \(seconds, format: .fixed(precision: 1)) s in \(milliseconds) ms")

        func result(_ kind: Transcript.Kind) -> Transcript {
            Transcript(kind: kind, raw: raw, audioSeconds: seconds, milliseconds: milliseconds, segments: speech.segments)
        }
        if !hasWordChars(raw) { return result(.noText) }
        let stt = settings.stt
        if stt.minCharsPerSecond > 0, seconds >= stt.densityCheckMinSeconds,
            Double(visibleLength(raw)) / seconds < stt.minCharsPerSecond
        {
            return result(.lowDensity)
        }
        return result(.text)
    }

    /// Cleans, polishes and guards. Throws only CancellationError: every other failure falls back to the cleaned text.
    public func organize(_ raw: String, mode: PolishMode, settings: AppSettings) async throws -> Organized {
        let replacements = settings.dictionary.replace
        let cleaned = applyReplacements(ruleClean(raw), replacements)
        var organized = Organized(
            cleaned: cleaned, final: cleaned, usedLLM: false, model: nil, fallback: false, error: nil, milliseconds: 0)
        if !hasWordChars(cleaned) {
            return Organized(
                cleaned: "", final: "", usedLLM: false, model: nil, fallback: false, error: "没有识别到有效内容", milliseconds: 0)
        }

        let llm = settings.llm
        guard mode != .raw, llm.enabled, let polisher, visibleLength(cleaned) >= llm.minChars else { return organized }

        let start = ContinuousClock.now
        do {
            let polished = try await polisher.polish(cleaned, mode: mode, settings: settings)
            organized.final = polished.text
            organized.usedLLM = true
            organized.model = polished.model
        } catch {
            // A failure of another kind that arrives after the task was cancelled is still a cancellation.
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            let failure = error as? PolishFailure
            log.warning("polish failed, using the cleaned text: \(failure?.kind.rawValue ?? "other", privacy: .public)")
            organized.fallback = true
            organized.error = failure?.reason ?? error.localizedDescription
            organized.errorKind = failure?.kind ?? .other
            organized.errorSummary = failure?.summary
            organized.model = failure?.model
        }
        organized.milliseconds = start.millisecondsUntilNow()
        organized.final = applyReplacements(organized.final, replacements)
        return organized
    }
}
