import Foundation

/// How one recording ended. The strings are written to the diagnostics file, so they must stay stable.
public enum DiagnosticOutcome: String, Codable, Sendable, CaseIterable {
    case sent, pasted, copied
    /// Nothing could be put on the clipboard.
    case deliveryFailed
    case cancelled
    /// Dropped because the trigger key became part of a key combination.
    case abandoned
    case tooShort
    case noSignal
    case microphoneStopped
    case microphoneDenied
    case microphoneFailed
    /// Refused at the key press because the speech model is missing or cannot be loaded (N17).
    case speechModelMissing
    case noText
    case backgroundNoise
    case recognitionFailed
    /// Found at launch: the app went away while this recording was in progress.
    case interrupted
    /// Found at launch: recognising an interrupted recording failed or took the app down.
    case recoveryFailed
}

/// What ended a recording. The strings are written to the diagnostics file, so they must stay stable.
public enum DiagnosticEndedBy: String, Codable, Sendable, CaseIterable {
    /// The key, the overlay's check mark, or a second press.
    case user
    case maxDuration
    /// The microphone stopped delivering and the watchdog gave up.
    case microphoneStopped
    /// The user left (N19): system sleep, screen lock, user switch.
    case sleep, lock, sessionSwitch
}

/// One line of the diagnostics file. It never holds anything the user said: no text, no excerpt, no length.
public struct DiagnosticRecord: Codable, Sendable, Equatable {
    /// ISO 8601, when the recording began.
    public var time: String
    public var targetBundleID: String?
    public var mode: String
    public var outcome: DiagnosticOutcome
    public var input: InputStats?
    public var recordedSeconds: Double
    /// dBFS; nil for digital silence.
    public var peakDbfs: Double?
    public var averageDbfs: Double?
    public var sttMs: Int?
    public var organizeMs: Int?
    public var deliveryMs: Int?
    /// `LLMHealth.diagnosticName` when the recording began.
    public var llmHealth: String
    public var usedFallback: Bool
    /// The error kind and the error's own description without any server reply.
    public var fallbackReason: String?
    /// sent, pasted, copied or failed.
    public var delivery: String?
    /// What ended the recording; nil for rows from before it was recorded or where no recording ended.
    public var endedBy: DiagnosticEndedBy?
    /// From the end of the recording to the start of recognition (resample and saving the audio file).
    public var prepareMs: Int?
    /// `AwayReason` raw value when the user left between the end of the recording and delivery (N19).
    public var away: String?
    /// What the segment filter kept, rescued and dropped (N20).
    public var segments: SegmentCounts?

    public init(
        time: String, targetBundleID: String?, mode: String, outcome: DiagnosticOutcome, input: InputStats? = nil,
        recordedSeconds: Double = 0, peakDbfs: Double? = nil, averageDbfs: Double? = nil, sttMs: Int? = nil,
        organizeMs: Int? = nil, deliveryMs: Int? = nil, llmHealth: String = "unknown", usedFallback: Bool = false,
        fallbackReason: String? = nil, delivery: String? = nil,
        endedBy: DiagnosticEndedBy? = nil, prepareMs: Int? = nil, away: String? = nil,
        segments: SegmentCounts? = nil
    ) {
        self.time = time
        self.targetBundleID = targetBundleID
        self.mode = mode
        self.outcome = outcome
        self.input = input
        self.recordedSeconds = recordedSeconds
        self.peakDbfs = peakDbfs
        self.averageDbfs = averageDbfs
        self.sttMs = sttMs
        self.organizeMs = organizeMs
        self.deliveryMs = deliveryMs
        self.llmHealth = llmHealth
        self.usedFallback = usedFallback
        self.fallbackReason = fallbackReason
        self.delivery = delivery
        self.endedBy = endedBy
        self.prepareMs = prepareMs
        self.away = away
        self.segments = segments
    }

    /// One line of JSON with a fixed key order.
    public func jsonLine() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    /// For the "copy diagnostics" text.
    public var readableLine: String {
        func db(_ x: Double?) -> String { x.map { String(format: "%.1f", $0) } ?? "无信号" }
        func ms(_ x: Int?) -> String { x.map { "\($0) ms" } ?? "-" }
        var parts = [
            time, outcome.rawValue, targetBundleID ?? "无目标", "模式 \(mode)",
            "录 \(String(format: "%.1f", recordedSeconds)) 秒", "峰值 \(db(peakDbfs)) dBFS", "平均 \(db(averageDbfs)) dBFS",
            "准备 \(ms(prepareMs))", "识别 \(ms(sttMs))", "整理 \(ms(organizeMs))", "送达 \(ms(deliveryMs))", "大模型 \(llmHealth)",
        ]
        if let input {
            let first = input.firstBufferDelay.map { String(format: "%.2f 秒", $0) } ?? "无数据"
            parts.append(
                "麦克风 \(input.deviceName)（\(input.transport)\(input.isSystemDefault ? "，系统默认" : "")，\(input.sampleRate) Hz，"
                    + "首块 \(first)，\(input.bufferCount) 块，重开 \(input.reopenCount)，引擎重启 \(input.engineRestarts)）")
            if let missing = input.missingDevice { parts.append("选的 \(missing) 没接上") }
        }
        if let segments {
            parts.append(
                "片段 \(segments.total)（救回 \(segments.rescued)，丢弃：语言 \(segments.droppedLanguage)、音量 \(segments.droppedQuiet)、"
                    + "音乐 \(segments.droppedBgm)，共 \(String(format: "%.1f", segments.droppedSeconds)) 秒）")
            if let gain = segments.gainDb { parts.append("识别前放大 \(String(format: "%.1f", gain)) dB") }
        }
        if usedFallback { parts.append("退回原文：\(fallbackReason ?? "原因未知")") }
        if let delivery { parts.append("送达方式 \(delivery)") }
        if let away { parts.append("离开 \(away)") }
        if let endedBy { parts.append("结束方式 \(endedBy.rawValue)") }
        return parts.joined(separator: " | ")
    }
}

/// Receives one record per recording. `record` must return at once and never throw: a failure to write is the
/// sink's own business and must not touch the dictation.
public protocol DiagnosticsSink: Sendable {
    func record(_ record: DiagnosticRecord)
}

extension LLMHealth {
    /// Stable name for the diagnostics.
    public var diagnosticName: String {
        switch self {
        case .unknown: "unknown"
        case .available: "available"
        case .unreachable: "unreachable"
        case .modelMissing: "modelMissing"
        }
    }
}

/// Level helpers for the diagnostics.
enum Levels {
    /// `20 log10 x`, rounded to 0.1 and floored at -120; nil for silence.
    static func dbfs(_ x: Double) -> Double? {
        guard x > 0 else { return nil }
        return (max(-120, 20 * log10(x)) * 10).rounded() / 10
    }

    /// RMS over all samples, in dBFS.
    static func averageDbfs(_ samples: [Float]) -> Double? {
        guard !samples.isEmpty else { return nil }
        var sum = 0.0
        for sample in samples { sum += Double(sample) * Double(sample) }
        return dbfs((sum / Double(samples.count)).squareRoot())
    }
}

/// The text behind "复制诊断信息".
public enum DiagnosticsReport {
    public static func text(
        appVersion: String, build: String, osVersion: String, problems: [Problem], llm: LLMHealth,
        records: [DiagnosticRecord], speechModelDownloadFailure: SpeechModelDownloadFailureInfo? = nil
    ) -> String {
        var lines = ["Distill \(appVersion)（\(build)）", "macOS \(osVersion)", "大模型：\(llm.diagnosticName)"]
        lines.append(problems.isEmpty ? "当前问题：无" : "当前问题：")
        lines += problems.map { "- \($0.text)" }
        if let speechModelDownloadFailure { lines.append(speechModelDownloadFailure.text) }
        lines.append("最近 \(records.count) 次录音：")
        lines += records.map(\.readableLine)
        return lines.joined(separator: "\n")
    }
}
