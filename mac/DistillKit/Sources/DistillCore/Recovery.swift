import Foundation
import os

private let log = Logger(subsystem: "app.distill", category: "recovery")

/// What one recovery run found, for the notifications.
public struct RecoverySummary: Equatable, Sendable {
    /// The length in seconds of every recording whose words were found.
    public var recovered: [Double] = []
    /// Recordings whose words could not be found.
    public var failed = 0

    public init(recovered: [Double] = [], failed: Int = 0) {
        self.recovered = recovered
        self.failed = failed
    }

    public var successNotice: (title: String, body: String)? {
        switch recovered.count {
        case 0: nil
        case 1: ("找回了上次没说完的话", "录到 \(OverlayContent.clock(recovered[0]))，原文在菜单「最近记录」里")
        default: ("找回了 \(recovered.count) 段没处理完的录音", "原文在菜单「最近记录」里")
        }
    }

    public var failureNotice: (title: String, body: String)? {
        failed > 0 ? (failed == 1 ? "有一段录音没能找回文字" : "有 \(failed) 段录音没能找回文字", "录音还在数据文件夹的 audio 里") : nil
    }
}

/// Finds recordings an earlier run lost: drafts that were still being written, and history rows that were still
/// processing. Each is recognised once; nothing is organised, pasted or sent (docs/plans/0008).
public struct Recovery: Sendable {
    private let history: any HistorySink
    private let journal: any RecordingJournal
    private let pipeline: Pipeline
    private let diagnostics: (any DiagnosticsSink)?

    public init(
        history: any HistorySink, journal: any RecordingJournal, pipeline: Pipeline, diagnostics: (any DiagnosticsSink)?
    ) {
        self.history = history
        self.journal = journal
        self.pipeline = pipeline
        self.diagnostics = diagnostics
    }

    /// `interrupted` and `recoveryFailed` come from `HistoryStore` as it opened.
    /// `untried`: older interrupted rows still waiting; they are only tried when their recording is there, and
    /// leave no diagnostic line when it is not.
    public func run(
        interrupted: [HistoryRecord], recoveryFailed: [HistoryRecord], untried: [HistoryRecord] = [], settings: AppSettings
    ) async -> RecoverySummary {
        var summary = RecoverySummary()
        for row in recoveryFailed {
            // The marker survived a launch: recognising this recording took the app down. Not tried again.
            diagnose(.recoveryFailed, for: row)
            summary.failed += 1
        }
        for row in interrupted { await recover(row, settings, &summary) }
        for row in untried where row.audioPath.map({ FileManager.default.fileExists(atPath: $0) }) == true {
            await recover(row, settings, &summary)
        }
        for draft in journal.pending() { await recover(draft, settings, &summary) }
        return summary
    }

    // MARK: History rows

    private func recover(_ row: HistoryRecord, _ settings: AppSettings, _ summary: inout RecoverySummary) async {
        guard row.rawText.isEmpty, let path = row.audioPath, FileManager.default.fileExists(atPath: path) else {
            diagnose(.interrupted, for: row)  // the words are in the history already, or there is nothing to recognise
            return
        }
        var marked = row
        marked.status = "processing"
        marked.error = HistoryStore.recoveringMessage
        do {
            try await history.update(marked)
        } catch {
            // Without the marker a crash in recognition would repeat at every launch.
            log.error("could not mark a recording for recovery: \(error.localizedDescription, privacy: .public)")
            diagnose(.recoveryFailed, for: row)
            summary.failed += 1
            return
        }
        let samples: [Float]
        do {
            let wav = try parseWAV(Data(contentsOf: URL(fileURLWithPath: path)))
            samples = resample(wav.samples, from: wav.sampleRate, to: Pipeline.sampleRate)
        } catch {
            log.error("could not read a recording: \(error.localizedDescription, privacy: .public)")
            await fail(marked, &summary)
            return
        }
        await recognize(marked, samples, settings, base: nil, &summary)
    }

    // MARK: Drafts

    private func recover(_ draft: PendingDraft, _ settings: AppSettings, _ summary: inout RecoverySummary) async {
        let recording = draft.recording
        let seconds = Double(recording.samples.count) / Double(max(1, recording.sampleRate))
        guard seconds >= settings.audio.minSeconds, peak(recording.samples) >= 1e-4 else {
            // Too short or silent: the same recordings the app does not keep when they end normally.
            var line =
                draft.draftRecord(fallbackMode: settings.effective(bundleID: nil).mode.rawValue)
            line.outcome = .interrupted
            line.recordedSeconds = (seconds * 100).rounded() / 100
            line.peakDbfs = Levels.dbfs(Double(peak(recording.samples)))
            line.averageDbfs = Levels.averageDbfs(recording.samples)
            diagnostics?.record(line)
            draft.remove()
            return
        }
        let samples = resample(recording.samples, from: recording.sampleRate, to: Pipeline.sampleRate)
        let info = draft.info
        let createdAt = info?.record.time ?? HistoryStore.createdAt(draft.date)
        let began = ISO8601DateFormatter().date(from: createdAt) ?? draft.date
        var row = HistoryRecord(
            createdAt: createdAt, mode: info?.record.mode ?? settings.effective(bundleID: nil).mode.rawValue,
            status: "processing", appName: info?.appName, appBundleID: info?.record.targetBundleID,
            audioSeconds: (seconds * 100).rounded() / 100, error: HistoryStore.recoveringMessage, sttEngine: pipeline.sttName)
        // The recording and the marker are both in the history before the draft goes, and before recognition starts.
        // If either fails the draft stays for the next launch and nothing half-made is left.
        let path: String
        do {
            path = try await history.saveAudio(samples, sampleRate: Pipeline.sampleRate, at: began)
        } catch {
            log.error("could not save a recovered recording: \(error.localizedDescription, privacy: .public)")
            return
        }
        row.audioPath = path
        do {
            row.id = try await history.insert(row)
        } catch {
            log.error("could not record a recovered recording: \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.removeItem(atPath: path)
            return
        }
        draft.remove()
        await recognize(row, samples, settings, base: info?.record, &summary)
    }

    // MARK: Shared

    /// `record` is already in the history with the marker. Writes the words and leaves the row closed.
    private func recognize(
        _ record: HistoryRecord, _ samples: [Float], _ settings: AppSettings, base: DiagnosticRecord?,
        _ summary: inout RecoverySummary
    ) async {
        let transcript: Transcript
        do {
            transcript = try await pipeline.transcribe(samples, settings: settings)
        } catch {
            log.error("recognising a recovered recording failed: \(error.localizedDescription, privacy: .public)")
            await fail(record, &summary, base: base, samples: samples)
            return
        }
        var done = record
        done.rawText = transcript.raw
        done.sttMs = transcript.milliseconds
        done.audioSeconds = (transcript.audioSeconds * 100).rounded() / 100
        switch transcript.kind {
        case .text:
            done.status = "error"
            done.error = HistoryStore.recoveredMessage
        case .noText:
            done.status = "empty"
            done.error = transcript.raw.isEmpty ? "没有识别到语音内容" : "没有识别到有效内容"
        case .lowDensity:
            done.status = "empty"
            done.error = Dictation.lowDensityMessage
        }
        // The row is written first; the file goes only once the words are safe in the history.
        var obsolete: String?
        if !settings.history.keepAudio, let path = done.audioPath {
            obsolete = path
            done.audioPath = nil
        }
        do {
            try await history.update(done)
            if let obsolete {
                do {
                    try FileManager.default.removeItem(atPath: obsolete)
                } catch {
                    log.error("could not delete a recording: \(error.localizedDescription, privacy: .public)")
                }
            }
        } catch {
            // The marker stays; the next launch closes the row as failed and does not try again.
            log.error("could not write a recovered text: \(error.localizedDescription, privacy: .public)")
            diagnose(.recoveryFailed, for: record, base: base, samples: samples)
            summary.failed += 1
            return
        }
        diagnose(.interrupted, for: done, base: base, samples: samples)
        if transcript.kind == .text { summary.recovered.append(Double(samples.count) / Double(Pipeline.sampleRate)) }
    }

    private func fail(_ record: HistoryRecord, _ summary: inout RecoverySummary, base: DiagnosticRecord? = nil, samples: [Float]? = nil) async {
        var failed = record
        failed.status = "error"
        failed.error = HistoryStore.recoveryFailedMessage
        do {
            try await history.update(failed)
        } catch {
            log.error("could not close a failed recovery: \(error.localizedDescription, privacy: .public)")
        }
        diagnose(.recoveryFailed, for: record, base: base, samples: samples)
        summary.failed += 1
    }

    /// One line per interrupted recording. Never any text.
    private func diagnose(_ outcome: DiagnosticOutcome, for row: HistoryRecord, base: DiagnosticRecord? = nil, samples: [Float]? = nil) {
        var line =
            base
            ?? DiagnosticRecord(time: row.createdAt, targetBundleID: row.appBundleID, mode: row.mode, outcome: outcome)
        line.outcome = outcome
        line.sttMs = row.sttMs
        if let samples {
            line.recordedSeconds = (Double(samples.count) / Double(Pipeline.sampleRate) * 100).rounded() / 100
            line.peakDbfs = Levels.dbfs(Double(peak(samples)))
            line.averageDbfs = Levels.averageDbfs(samples)
        } else {
            line.recordedSeconds = row.audioSeconds ?? 0
        }
        diagnostics?.record(line)
    }
}

extension PendingDraft {
    /// The record the draft began with, or one made from the file when there is no sidecar.
    fileprivate func draftRecord(fallbackMode: String) -> DiagnosticRecord {
        info?.record ?? DiagnosticRecord(time: HistoryStore.createdAt(date), targetBundleID: nil, mode: fallbackMode, outcome: .interrupted)
    }
}
