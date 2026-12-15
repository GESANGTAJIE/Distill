import Foundation
import Testing
import os

@testable import DistillCore

private let spoken = "我觉得这个方案整体没有问题可以按计划推进"
private let began = Date(timeIntervalSince1970: 1_800_000_000)

private func draftInfo() -> DraftInfo {
    DraftInfo(
        record: DiagnosticRecord(
            time: HistoryStore.createdAt(began), targetBundleID: "com.example.chat", mode: "pyramid", outcome: .cancelled),
        appName: "Chat")
}

private func tone(_ seconds: Double, _ value: Float = 0.1) -> [Float] {
    [Float](repeating: value, count: Int(seconds * 16000))
}

/// A history that saves the recording but cannot take the row.
private struct RefusesRows: HistorySink {
    let store: HistoryStore
    struct Failure: Error {}
    func saveAudio(_ samples: [Float], sampleRate: Int, at date: Date) async throws -> String {
        try await store.saveAudio(samples, sampleRate: sampleRate, at: date)
    }
    func insert(_ record: HistoryRecord) async throws -> Int64 { throw Failure() }
    func update(_ record: HistoryRecord) async throws { try await store.update(record) }
}

/// A history whose second update (the words) fails.
private final class RefusesTheWords: HistorySink, @unchecked Sendable {
    let store: HistoryStore
    private let updates = OSAllocatedUnfairLock(initialState: 0)
    struct Failure: Error {}
    init(store: HistoryStore) { self.store = store }
    func saveAudio(_ samples: [Float], sampleRate: Int, at date: Date) async throws -> String {
        try await store.saveAudio(samples, sampleRate: sampleRate, at: date)
    }
    func insert(_ record: HistoryRecord) async throws -> Int64 { try await store.insert(record) }
    func update(_ record: HistoryRecord) async throws {
        let n = updates.withLock { count -> Int in
            count += 1
            return count
        }
        if n >= 2 { throw Failure() }
        try await store.update(record)
    }
}

/// A history that refuses the recording.
private struct RefusesAudio: HistorySink {
    let store: HistoryStore
    struct Failure: Error {}
    func saveAudio(_ samples: [Float], sampleRate: Int, at date: Date) async throws -> String { throw Failure() }
    func insert(_ record: HistoryRecord) async throws -> Int64 { try await store.insert(record) }
    func update(_ record: HistoryRecord) async throws { try await store.update(record) }
}

@Suite struct RecoveryTests {
    final class World {
        let root: URL
        var store: HistoryStore
        let journal: FileRecordingJournal
        let transcriber = FakeTranscriber()
        let diagnostics = FakeDiagnostics()
        var settings = AppSettings()
        var recordingDirectory: URL { root.appendingPathComponent("recording") }

        init() throws {
            root = try makeTempDirectory()
            store = try HistoryStore(directory: root)
            journal = FileRecordingJournal(directory: root.appendingPathComponent("recording"))
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func recovery(history: (any HistorySink)? = nil) -> Recovery {
            Recovery(
                history: history ?? store, journal: journal, pipeline: Pipeline(transcriber: transcriber, polisher: nil),
                diagnostics: diagnostics)
        }

        /// Leaves a draft behind the way a dead process does.
        func leaveDraft(_ samples: [Float], rate: Int = 16000, info: DraftInfo? = draftInfo()) {
            var draft: (any RecordingDraft)? = journal.begin(info ?? draftInfo())
            draft?.append(Recording(samples: samples, sampleRate: rate))
            journal.flush()
            draft = nil
            if info == nil {
                for json in files("json") { try? FileManager.default.removeItem(at: json) }
            }
        }

        func files(_ ext: String, in directory: URL? = nil) -> [URL] {
            ((try? FileManager.default.contentsOfDirectory(at: directory ?? recordingDirectory, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == ext }
        }

        var audioFiles: [URL] { files("wav", in: store.audioDirectory) }

        func records() async throws -> [HistoryRecord] { try await store.recent(limit: 100).reversed().map { $0 } }

        /// A row the way a dead process leaves it: processing, with its recording saved.
        @discardableResult
        func leaveRow(rawText: String = "", saveAudio: Bool = true) async throws -> HistoryRecord {
            let path = saveAudio ? try await store.saveAudio(tone(2), sampleRate: 16000, at: began) : nil
            var row = HistoryRecord(
                createdAt: HistoryStore.createdAt(began), mode: "pyramid", status: "processing", rawText: rawText,
                appName: "Chat", appBundleID: "com.example.chat", audioSeconds: 2, audioPath: path)
            row.id = try await store.insert(row)
            return row
        }

        func reopen() throws { store = try HistoryStore(directory: root) }
    }

    // MARK: Drafts

    @Test func aDraftBecomesARecordingAndItsWords() async throws {
        let w = try World()
        w.leaveDraft(tone(2))
        w.transcriber.set { $0.text = spoken }
        let summary = await w.recovery().run(interrupted: [], recoveryFailed: [], settings: w.settings)

        let rows = try await w.records()
        #expect(rows.count == 1)
        let row = try rows.element(0)
        #expect(row.status == "error" && row.error == "录音中断，已找回原文，没有整理" && row.rawText == spoken)
        #expect(row.createdAt == HistoryStore.createdAt(began) && row.finalText.isEmpty)
        #expect(row.appName == "Chat" && row.appBundleID == "com.example.chat" && row.mode == "pyramid")
        #expect(row.sttEngine == "fake-stt" && row.audioSeconds == 2)
        // The recording is named after when it began, not when it was found.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        #expect(row.audioPath?.hasSuffix("\(formatter.string(from: began)).wav") == true)
        #expect(w.audioFiles.count == 1 && w.files("wav").isEmpty && w.files("json").isEmpty)
        #expect(summary == RecoverySummary(recovered: [2], failed: 0))
        #expect(w.diagnostics.records.map(\.outcome) == [.interrupted])
        #expect(try w.diagnostics.records.element(0).recordedSeconds == 2 && w.diagnostics.records.element(0).time == row.createdAt)
    }

    @Test func tooShortAndSilentDraftsAreSimplyDeleted() async throws {
        let w = try World()
        w.leaveDraft(tone(0.2))
        w.leaveDraft(tone(2, 0))
        let summary = await w.recovery().run(interrupted: [], recoveryFailed: [], settings: w.settings)
        #expect(try await w.records().isEmpty && w.files("wav").isEmpty && w.files("json").isEmpty)
        #expect(summary == RecoverySummary() && w.transcriber.received.isEmpty)
        #expect(w.diagnostics.records.map(\.outcome) == [.interrupted, .interrupted])  // dropped, but not without a trace
    }

    @Test func aDraftWithoutASidecarUsesTheFileTimeAndTheCurrentMode() async throws {
        let w = try World()
        w.settings.output.mode = .clean
        w.leaveDraft(tone(2), info: nil)
        _ = await w.recovery().run(interrupted: [], recoveryFailed: [], settings: w.settings)
        let rows = try await w.records()
        #expect(try rows.count == 1 && rows.element(0).mode == "clean" && rows.element(0).appName == nil && !rows.element(0).createdAt.isEmpty)
        #expect(try rows.element(0).rawText == spoken)
    }

    @Test func aDraftInAnotherRateIsSavedAtSixteenThousand() async throws {
        let w = try World()
        w.leaveDraft([Float](repeating: 0.1, count: 96000), rate: 48000)
        _ = await w.recovery().run(interrupted: [], recoveryFailed: [], settings: w.settings)
        #expect(w.transcriber.received == [32000])
        let wav = try try parseWAV(Data(contentsOf: w.audioFiles.element(0)))
        #expect(wav.sampleRate == 16000 && wav.samples.count == 32000)
    }

    @Test func theMarkerIsInTheDatabaseAndTheDraftIsGoneBeforeRecognitionStarts() async throws {
        let w = try World()
        w.leaveDraft(tone(2))
        let gate = Gate()
        w.transcriber.set { $0.gate = gate }
        let recovery = w.recovery()
        let settings = w.settings
        let running = Task { await recovery.run(interrupted: [], recoveryFailed: [], settings: settings) }
        #expect(await gate.waitUntilEntered())

        // The app crashes here: recognition never returns.
        #expect(w.files("wav").isEmpty && w.files("json").isEmpty)
        let reopened = try HistoryStore(directory: w.root)
        #expect(reopened.interrupted.isEmpty && reopened.recoveryFailed.count == 1)
        #expect(try reopened.recoveryFailed.element(0).error == "找回失败，录音文件还在")
        #expect(try reopened.recoveryFailed.element(0).audioPath.map { FileManager.default.fileExists(atPath: $0) } == true)

        // The next launch does not try again, and says so.
        let secondTranscriber = FakeTranscriber()
        let second = Recovery(
            history: reopened, journal: w.journal, pipeline: Pipeline(transcriber: secondTranscriber, polisher: nil),
            diagnostics: w.diagnostics)
        let summary = await second.run(
            interrupted: reopened.interrupted, recoveryFailed: reopened.recoveryFailed, settings: w.settings)
        #expect(secondTranscriber.received.isEmpty)
        #expect(summary == RecoverySummary(recovered: [], failed: 1))
        #expect(w.diagnostics.records.map(\.outcome) == [.recoveryFailed])

        await gate.release()
        _ = await running.value
    }

    @Test func ifTheRecordingCannotBeSavedTheDraftStaysAndNothingIsLeftBehind() async throws {
        let w = try World()
        w.leaveDraft(tone(2))
        let summary = await w.recovery(history: RefusesAudio(store: w.store)).run(
            interrupted: [], recoveryFailed: [], settings: w.settings)
        #expect(w.files("wav").count == 1 && w.files("json").count == 1)
        #expect(try await w.records().isEmpty && w.audioFiles.isEmpty && w.transcriber.received.isEmpty)
        #expect(summary == RecoverySummary())
    }

    @Test func ifTheRowCannotBeStoredTheDraftStaysAndNoStrayWAVRemains() async throws {
        let w = try World()
        w.leaveDraft(tone(2))
        let summary = await w.recovery(history: RefusesRows(store: w.store)).run(
            interrupted: [], recoveryFailed: [], settings: w.settings)
        #expect(w.files("wav").count == 1 && w.files("json").count == 1)
        #expect(try await w.records().isEmpty && w.audioFiles.isEmpty && w.transcriber.received.isEmpty)
        #expect(summary == RecoverySummary())
        // The next launch, with a working history, gets it.
        _ = await w.recovery().run(interrupted: [], recoveryFailed: [], settings: w.settings)
        #expect(try await w.records().count == 1 && w.files("wav").isEmpty)
    }

    @Test func aDraftThatIsStillBeingWrittenIsNotTouched() async throws {
        let w = try World()
        let live = w.journal.begin(draftInfo())
        live.append(Recording(samples: tone(2), sampleRate: 16000))
        w.journal.flush()
        let summary = await w.recovery().run(interrupted: [], recoveryFailed: [], settings: w.settings)
        #expect(summary == RecoverySummary() && w.transcriber.received.isEmpty && w.files("wav").count == 1)
        live.discard()
    }

    @Test func recognitionFailureKeepsTheRecordingAndSaysSo() async throws {
        let w = try World()
        w.leaveDraft(tone(2))
        w.transcriber.set { $0.error = MicrophoneError.unavailable }
        let summary = await w.recovery().run(interrupted: [], recoveryFailed: [], settings: w.settings)
        let rows = try await w.records()
        #expect(try rows.count == 1 && rows.element(0).status == "error" && rows.element(0).error == "找回失败，录音文件还在")
        #expect(try w.audioFiles.count == 1 && rows.element(0).audioPath != nil && w.files("wav").isEmpty)
        #expect(summary == RecoverySummary(recovered: [], failed: 1))
        #expect(w.diagnostics.records.map(\.outcome) == [.recoveryFailed])
    }

    @Test func nothingRecognisedIsRecordedAsEmptyWithoutANotification() async throws {
        let w = try World()
        w.leaveDraft(tone(2))
        w.transcriber.set { $0.text = "" }
        let summary = await w.recovery().run(interrupted: [], recoveryFailed: [], settings: w.settings)
        let rows = try await w.records()
        #expect(try rows.count == 1 && rows.element(0).status == "empty" && rows.element(0).error == "没有识别到语音内容")
        #expect(summary.successNotice == nil && summary.failureNotice == nil)
    }

    @Test func notKeepingAudioDeletesTheRecordingAfterRecognition() async throws {
        let w = try World()
        w.settings.history.keepAudio = false
        w.leaveDraft(tone(2))
        try await w.leaveRow()
        try w.reopen()
        let summary = await w.recovery().run(
            interrupted: w.store.interrupted, recoveryFailed: [], settings: w.settings)
        let rows = try await w.records()
        #expect(rows.count == 2 && rows.allSatisfy { $0.audioPath == nil && $0.rawText == spoken })
        #expect(w.audioFiles.isEmpty && summary.recovered.count == 2)
    }

    @Test func theAudioIsDeletedOnlyAfterTheWordsAreWritten() async throws {
        let w = try World()
        w.settings.history.keepAudio = false
        let row = try await w.leaveRow()
        try w.reopen()
        let summary = await w.recovery(history: RefusesTheWords(store: w.store)).run(
            interrupted: w.store.interrupted, recoveryFailed: [], settings: w.settings)
        #expect(w.audioFiles.count == 1)  // the update failed: the file is all that is left
        #expect(summary.failed == 1 && row.audioPath != nil)
    }

    // MARK: History rows

    @Test func aRowNotTriedYetIsOfferedAgainAtTheNextOpenUntilItIsTried() async throws {
        let w = try World()
        let row = try await w.leaveRow()
        let withWords = try await w.leaveRow(rawText: "有原文")
        let noFile = try await w.leaveRow(saveAudio: false)
        try w.reopen()  // closes them; the model never loads, nothing is recovered
        #expect(w.store.interrupted.count == 3 && w.store.untried.isEmpty)
        try w.reopen()
        #expect(w.store.interrupted.isEmpty && w.store.untried.map(\.id) == [row.id])
        #expect(withWords.id != nil && noFile.id != nil)
        // A row whose file is gone costs no diagnostic line at a later launch.
        let summary = await w.recovery().run(interrupted: [], recoveryFailed: [], untried: w.store.untried, settings: w.settings)
        #expect(summary == RecoverySummary(recovered: [2], failed: 0))
        #expect(w.diagnostics.records.map(\.outcome) == [.interrupted])
        try w.reopen()
        #expect(w.store.untried.isEmpty && w.store.interrupted.isEmpty)
    }

    @Test func anOlderRowWhoseFileIsGoneIsSkippedSilently() async throws {
        let w = try World()
        try await w.leaveRow()
        try w.reopen()
        for file in w.audioFiles { try FileManager.default.removeItem(at: file) }
        try w.reopen()
        let summary = await w.recovery().run(interrupted: [], recoveryFailed: [], untried: w.store.untried, settings: w.settings)
        #expect(summary == RecoverySummary() && w.diagnostics.records.isEmpty && w.transcriber.received.isEmpty)
    }

    @Test func aRowCutOffWhileRecognisingGetsItsWords() async throws {
        let w = try World()
        let row = try await w.leaveRow()
        try w.reopen()
        #expect(w.store.interrupted.map(\.id) == [row.id] && w.store.recoveryFailed.isEmpty)
        let summary = await w.recovery().run(interrupted: w.store.interrupted, recoveryFailed: [], settings: w.settings)
        let after = try #require(try await w.store.record(id: row.id!))
        #expect(after.status == "error" && after.error == "录音中断，已找回原文，没有整理" && after.rawText == spoken)
        #expect(after.audioPath == row.audioPath && after.createdAt == row.createdAt && after.id == row.id)
        #expect(summary == RecoverySummary(recovered: [2], failed: 0))
        #expect(w.diagnostics.records.map(\.outcome) == [.interrupted])
    }

    @Test func aRowThatAlreadyHasItsWordsOnlyGetsADiagnosticRecord() async throws {
        let w = try World()
        try await w.leaveRow(rawText: "已经有原文")
        try w.reopen()
        let summary = await w.recovery().run(interrupted: w.store.interrupted, recoveryFailed: [], settings: w.settings)
        #expect(w.transcriber.received.isEmpty && summary == RecoverySummary())
        #expect(w.diagnostics.records.map(\.outcome) == [.interrupted])
        let rows = try await w.records()
        #expect(try rows.element(0).rawText == "已经有原文" && rows.element(0).error == "上次没有处理完")
    }

    @Test func aRowWithoutAFileOnlyGetsADiagnosticRecord() async throws {
        let w = try World()
        try await w.leaveRow(saveAudio: false)
        let missing = try await w.leaveRow()
        for file in w.audioFiles { try FileManager.default.removeItem(at: file) }
        try w.reopen()
        #expect(w.store.interrupted.count == 2 && missing.audioPath != nil)
        _ = await w.recovery().run(interrupted: w.store.interrupted, recoveryFailed: [], settings: w.settings)
        #expect(w.transcriber.received.isEmpty && w.diagnostics.records.map(\.outcome) == [.interrupted, .interrupted])
    }

    @Test func aRowThatFailsToRecogniseIsClosedAsFailed() async throws {
        let w = try World()
        let row = try await w.leaveRow()
        try w.reopen()
        w.transcriber.set { $0.error = MicrophoneError.unavailable }
        let summary = await w.recovery().run(interrupted: w.store.interrupted, recoveryFailed: [], settings: w.settings)
        let after = try #require(try await w.store.record(id: row.id!))
        #expect(after.status == "error" && after.error == "找回失败，录音文件还在" && after.audioPath == row.audioPath)
        #expect(summary.failed == 1 && w.diagnostics.records.map(\.outcome) == [.recoveryFailed])
        // Not interrupted again at the next open.
        try w.reopen()
        #expect(w.store.interrupted.isEmpty && w.store.recoveryFailed.isEmpty)
    }

    // MARK: Summary and diagnostics

    @Test func theNoticesUseTheExactWords() throws {
        #expect(RecoverySummary(recovered: [41.9]).successNotice?.title == "找回了上次没说完的话")
        #expect(RecoverySummary(recovered: [41.9]).successNotice?.body == "录到 0:41，原文在菜单「最近记录」里")
        #expect(RecoverySummary(recovered: [3, 4]).successNotice?.title == "找回了 2 段没处理完的录音")
        #expect(RecoverySummary(recovered: [3, 4]).successNotice?.body == "原文在菜单「最近记录」里")
        #expect(RecoverySummary(failed: 1).failureNotice?.title == "有一段录音没能找回文字")
        #expect(RecoverySummary(failed: 3).failureNotice?.title == "有 3 段录音没能找回文字")
        #expect(RecoverySummary(failed: 3).failureNotice?.body == "录音还在数据文件夹的 audio 里")
        #expect(RecoverySummary().successNotice == nil && RecoverySummary().failureNotice == nil)
    }

    @Test func diagnosticRecordsCarryNoText() async throws {
        let w = try World()
        w.leaveDraft(tone(2))
        try await w.leaveRow()
        try await w.leaveRow(rawText: "原来就有的字")
        try w.reopen()
        _ = await w.recovery().run(interrupted: w.store.interrupted, recoveryFailed: [], settings: w.settings)
        #expect(w.diagnostics.records.count == 3)
        for record in w.diagnostics.records {
            let line = try record.jsonLine()
            #expect(!line.contains(spoken) && !line.contains("原来就有的字"))
        }
    }
}
