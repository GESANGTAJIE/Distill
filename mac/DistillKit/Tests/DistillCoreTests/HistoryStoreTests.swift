import Foundation
import Testing

@testable import DistillCore

/// The table exactly as src/distill/history.py creates it.
private let pythonSchema = """
    CREATE TABLE IF NOT EXISTS records (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        created_at TEXT NOT NULL,
        mode TEXT NOT NULL,
        status TEXT NOT NULL,
        raw_text TEXT NOT NULL DEFAULT '',
        final_text TEXT NOT NULL DEFAULT '',
        app_name TEXT,
        app_bundle_id TEXT,
        audio_seconds REAL,
        error TEXT,
        stt_engine TEXT,
        stt_ms INTEGER,
        llm_model TEXT,
        llm_ms INTEGER,
        total_ms INTEGER,
        audio_path TEXT
    );
    CREATE INDEX IF NOT EXISTS idx_records_created_at ON records(created_at);
    """

func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("distill-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Runs the system sqlite3 (what the Python version links against) and returns its output.
@discardableResult
private func sqlite3(_ path: String, _ sql: String) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    process.arguments = [path, sql]
    let out = Pipe()
    process.standardOutput = out
    try process.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

private func sample(_ n: Int = 1, status: String = "sent") -> HistoryRecord {
    HistoryRecord(
        createdAt: "2026-12-14T10:00:0\(n)+08:00", mode: "pyramid", status: status, rawText: "原文\(n)", finalText: "终稿\(n)",
        appName: "聊天", appBundleID: "com.example.chat", audioSeconds: 3.5, error: nil, sttEngine: "sensevoice",
        sttMs: 100, llmModel: "qwen", llmMs: 200, totalMs: 300, audioPath: nil)
}

@Suite struct HistoryStoreTests {
    // MARK: Python test_history.py equivalents

    @Test func insertAndReadBack() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(directory: dir)
        var expected = sample()
        let id = try await store.insert(expected)
        expected.id = id
        #expect(try await store.record(id: id) == expected)
        #expect(try await store.record(id: 9999) == nil)
    }

    @Test func updateReplacesTheWholeRecord() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(directory: dir)
        var r = sample(status: "processing")
        r.finalText = ""
        r.id = try await store.insert(r)
        r.status = "sent"
        r.finalText = "好"
        r.totalMs = 12
        r.error = "x"
        try await store.update(r)
        #expect(try await store.record(id: r.id!) == r)
        await #expect(throws: HistoryError.self) { try await store.update(sample()) }
    }

    @Test func recentIsNewestFirstAndLimited() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(directory: dir)
        var ids: [Int64] = []
        for i in 1...5 { ids.append(try await store.insert(sample(i))) }
        #expect(try await store.recent(limit: 3).map(\.id) == ids.reversed().prefix(3).map { $0 })
    }

    @Test func searchEscapesWildcards() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(directory: dir)
        var a = sample(1)
        a.rawText = "今天开会"
        a.finalText = "今天开会。"
        var b = sample(2)
        b.rawText = "吃饭"
        b.finalText = "去吃饭 100%"
        var c = sample(3)
        c.rawText = "a_b"
        c.finalText = "axb"
        for r in [a, b, c] { try await store.insert(r) }
        #expect(try await store.list(query: "开会", limit: 50).count == 1)
        #expect(try await store.list(query: "吃饭", limit: 50).count == 1)
        #expect(try await store.list(query: "100%", limit: 50).count == 1)
        #expect(try await store.list(query: "%", limit: 50).count == 1)
        #expect(try await store.list(query: "a_b", limit: 50).count == 1)
        #expect(try await store.list(query: "\\", limit: 50).isEmpty)
        #expect(try await store.list(query: "没有", limit: 50).isEmpty)
    }

    @Test func usesWALAndSurvivesReopen() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(directory: dir)
        try await store.insert(sample())
        let path = dir.appendingPathComponent("history.db").path
        #expect(try sqlite3(path, "PRAGMA journal_mode;").trimmingCharacters(in: .whitespacesAndNewlines) == "wal")
        let again = try HistoryStore(directory: dir)
        #expect(try await again.recent().count == 1)
    }

    @Test func pruneDeletesOldWavFilesByDirectory() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(directory: dir)
        let audio = store.audioDirectory
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        let old = audio.appendingPathComponent("old.wav")
        let orphan = audio.appendingPathComponent("orphan.wav")
        let fresh = audio.appendingPathComponent("new.wav")
        let note = audio.appendingPathComponent("keep.txt")
        for url in [old, orphan, fresh, note] { try Data("x".utf8).write(to: url) }
        let tenDaysAgo = Date().addingTimeInterval(-10 * 86400)
        for url in [old, orphan, note] { try FileManager.default.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: url.path) }
        var a = sample(1)
        a.audioPath = old.path
        var b = sample(2)
        b.audioPath = fresh.path
        a.id = try await store.insert(a)
        b.id = try await store.insert(b)

        #expect(try await store.pruneAudio(olderThanDays: 0) == 0)
        #expect(FileManager.default.fileExists(atPath: old.path))
        #expect(try await store.pruneAudio(olderThanDays: 7) == 2)
        #expect(!FileManager.default.fileExists(atPath: old.path) && !FileManager.default.fileExists(atPath: orphan.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path) && FileManager.default.fileExists(atPath: note.path))
        #expect(try await store.record(id: a.id!)?.audioPath == nil)
        #expect(try await store.record(id: b.id!)?.audioPath == fresh.path)
    }

    /// N21: a recording that has no words yet is the only copy of what was said.
    @Test func pruneKeepsRecordingsWhoseWordsAreNotInTheHistoryYet() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(directory: dir)
        try FileManager.default.createDirectory(at: store.audioDirectory, withIntermediateDirectories: true)
        let cases: [(name: String, status: String, words: String, kept: Bool)] = [
            ("interrupted", "processing", "", true), ("failed", "error", "", true), ("recovered", "error", "找回的话", false),
            ("organizing", "processing", "说过的话", false), ("empty", "empty", "", false), ("cancelled", "cancelled", "", false),
            ("sent", "sent", "发出的话", false),
        ]
        var ids: [String: Int64] = [:]
        for c in cases {
            let url = store.audioDirectory.appendingPathComponent("\(c.name).wav")
            try Data("x".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-30 * 86400)], ofItemAtPath: url.path)
            var record = sample(1)
            (record.status, record.rawText, record.audioPath) = (c.status, c.words, url.path)
            ids[c.name] = try await store.insert(record)
        }
        #expect(try await store.pruneAudio(olderThanDays: 7) == cases.filter { !$0.kept }.count)
        for c in cases {
            let file = store.audioDirectory.appendingPathComponent("\(c.name).wav")
            #expect(FileManager.default.fileExists(atPath: file.path) == c.kept, "\(c.name)")
            #expect(try await store.record(id: ids[c.name]!)?.audioPath == (c.kept ? file.path : nil), "\(c.name)")
        }
        // Once the words are there it is an ordinary recording again.
        var done = try #require(try await store.record(id: ids["interrupted"]!))
        (done.status, done.rawText) = ("error", "找回的话")
        try await store.update(done)
        #expect(try await store.pruneAudio(olderThanDays: 7) == 1)
    }

    @Test func concurrentInsertsAllLand() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(directory: dir)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask { for _ in 0..<20 { _ = try? await store.insert(sample()) } }
            }
        }
        let all = try await store.recent(limit: 1000)
        #expect(all.count == 80)
        #expect(Set(all.compactMap(\.id)).count == 80)
    }

    // Python's export test has no counterpart: the app has no export.

    // MARK: Cancellation

    @Test func writesStillLandInACancelledTask() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(directory: dir)
        let task = Task { () -> (Int64, Bool) in
            while !Task.isCancelled { await Task.yield() }
            var r = sample(status: "processing")
            r.id = try await store.insert(r)
            r.status = "cancelled"
            try await store.update(r)
            let path = try await store.saveAudio([0.1, 0.2], sampleRate: 16000)
            return (r.id!, FileManager.default.fileExists(atPath: path))
        }
        task.cancel()
        let (id, saved) = try await task.value
        #expect(try await store.record(id: id)?.status == "cancelled")
        #expect(saved)
    }

    // MARK: Opening

    @Test func newDirectoryGetsTableAndVersionAndNoBackup() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try HistoryStore(directory: dir)
        let path = dir.appendingPathComponent("history.db").path
        #expect(try sqlite3(path, "PRAGMA user_version;").trimmingCharacters(in: .whitespacesAndNewlines) == "1")
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("history-before-app.db").path))
    }

    @Test func staleProcessingRecordsBecomeErrorsOnEveryOpen() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("history.db").path
        _ = try HistoryStore(directory: dir)
        for round in 1...3 {
            // The app (or the other version) was killed with a record still processing.
            try sqlite3(
                path,
                """
                INSERT INTO records (created_at, mode, status, raw_text) VALUES ('t','pyramid','processing','没说完\(round)');
                INSERT INTO records (created_at, mode, status, raw_text) VALUES ('t','pyramid','cancelled','c\(round)');
                """)
            let store = try HistoryStore(directory: dir)
            let all = try await store.recent(limit: 100).reversed().map { $0 }
            #expect(all.count == round * 2)
            for r in all where r.rawText.hasPrefix("没说完") {
                #expect(r.status == "error" && r.error == "上次没有处理完")
            }
            #expect(all.filter { $0.rawText.hasPrefix("c") }.allSatisfy { $0.status == "cancelled" && $0.error == nil })
        }
    }

    /// Builds a database the way Python does: schema from history.py, rows of every status, NULLs everywhere possible.
    private func pythonDatabase(in dir: URL) throws {
        let path = dir.appendingPathComponent("history.db").path
        let rows = """
            INSERT INTO records (created_at, mode, status, raw_text, final_text) VALUES ('2026-01-01T08:00:00+08:00','pyramid','sent','原文','终稿');
            INSERT INTO records VALUES (NULL,'2026-01-02T08:00:00+00:00','raw','pasted','a','b','备忘录','com.apple.Notes',2.25,NULL,'sensevoice',120,'qwen',340,500,'/tmp/x.wav');
            INSERT INTO records VALUES (NULL,'2026-01-03T08:00:00-05:00','clean','copied','','',NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL);
            INSERT INTO records VALUES (NULL,'2026-01-04T08:00:00+08:00','pyramid','empty','嗯','',NULL,NULL,1.0,'没有识别到有效内容','sensevoice',5,NULL,NULL,NULL,NULL);
            INSERT INTO records VALUES (NULL,'2026-01-05T08:00:00+08:00','pyramid','cancelled','说到一半','',NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL);
            INSERT INTO records VALUES (NULL,'2026-01-06T08:00:00+08:00','pyramid','failed','x','y',NULL,NULL,NULL,'整理失败：大模型超时',NULL,NULL,'qwen',60000,60100,NULL);
            INSERT INTO records VALUES (NULL,'2026-01-07T08:00:00+08:00','pyramid','processing','没处理完','',NULL,NULL,3.0,NULL,NULL,NULL,NULL,NULL,NULL,NULL);
            """
        try sqlite3(path, "PRAGMA journal_mode=WAL;" + pythonSchema + rows)
    }

    @Test func opensAPythonDatabaseFieldForField() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try pythonDatabase(in: dir)
        let store = try HistoryStore(directory: dir)
        let all = try await store.recent(limit: 100).reversed().map { $0 }
        #expect(all.count == 7)
        #expect(try all.element(0) == HistoryRecord(id: 1, createdAt: "2026-01-01T08:00:00+08:00", mode: "pyramid", status: "sent", rawText: "原文", finalText: "终稿"))
        #expect(
            all[1] == HistoryRecord(
                id: 2, createdAt: "2026-01-02T08:00:00+00:00", mode: "raw", status: "pasted", rawText: "a", finalText: "b",
                appName: "备忘录", appBundleID: "com.apple.Notes", audioSeconds: 2.25, error: nil, sttEngine: "sensevoice",
                sttMs: 120, llmModel: "qwen", llmMs: 340, totalMs: 500, audioPath: "/tmp/x.wav"))
        #expect(try all.element(2) == HistoryRecord(id: 3, createdAt: "2026-01-03T08:00:00-05:00", mode: "clean", status: "copied"))
        #expect(try all.element(3).status == "empty" && all.element(3).error == "没有识别到有效内容" && all.element(3).audioSeconds == 1.0)
        #expect(try all.element(4).status == "cancelled" && all.element(4).rawText == "说到一半")
        #expect(try all.element(5).status == "failed" && all.element(5).llmMs == 60000 && all.element(5).totalMs == 60100)
        // The leftover "processing" row is closed; everything else is untouched.
        #expect(try all.element(6).status == "error" && all.element(6).error == "上次没有处理完" && all.element(6).rawText == "没处理完")
        // The other version can still read and add to the same file.
        let path = dir.appendingPathComponent("history.db").path
        try sqlite3(path, "INSERT INTO records (created_at, mode, status) VALUES ('2026-02-01T00:00:00+08:00','pyramid','sent');")
        #expect(try await store.recent(limit: 100).count == 8)
    }

    @Test func existingDatabaseIsBackedUpOnceAndTheBackupIsIdentical() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try pythonDatabase(in: dir)
        let path = dir.appendingPathComponent("history.db").path
        let original = try sqlite3(path, ".dump")
        let backup = dir.appendingPathComponent("history-before-app.db")

        _ = try HistoryStore(directory: dir)
        #expect(try sqlite3(backup.path, ".dump") == original)
        #expect(!FileManager.default.fileExists(atPath: backup.path + ".tmp"))

        // Opening again must not overwrite the backup, even after the database changed.
        let store = try HistoryStore(directory: dir)
        try await store.insert(sample())
        let stamp = try FileManager.default.attributesOfItem(atPath: backup.path)[.modificationDate] as? Date
        _ = try HistoryStore(directory: dir)
        #expect(try sqlite3(backup.path, ".dump") == original)
        #expect(try FileManager.default.attributesOfItem(atPath: backup.path)[.modificationDate] as? Date == stamp)
    }

    @Test func aFailedBackupStopsOpening() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try pythonDatabase(in: dir)
        // A locked file sits where the temporary copy must go, so the copy cannot be made.
        let blocker = dir.appendingPathComponent("history-before-app.db.tmp")
        try Data("x".utf8).write(to: blocker)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: blocker.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: blocker.path) }
        #expect(throws: (any Error).self) { try HistoryStore(directory: dir) }
        // Nothing was changed: the version is still 0 and the processing row is still there.
        let path = dir.appendingPathComponent("history.db").path
        #expect(try sqlite3(path, "PRAGMA user_version;").trimmingCharacters(in: .whitespacesAndNewlines) == "0")
        #expect(try sqlite3(path, "SELECT status FROM records WHERE id = 7;").trimmingCharacters(in: .whitespacesAndNewlines) == "processing")
    }

    // MARK: Files and time

    @Test func recordingsAreNamedByLocalTimeWithASequenceOnClash() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(directory: dir)
        var parts = DateComponents()
        parts.year = 2026
        parts.month = 12
        parts.day = 14
        parts.hour = 9
        parts.minute = 5
        parts.second = 7
        let date = try #require(Calendar.current.date(from: parts))
        let first = try await store.saveAudio([0.5, -0.5], sampleRate: 16000, at: date)
        let second = try await store.saveAudio([0.5], sampleRate: 16000, at: date)
        let third = try await store.saveAudio([0.5], sampleRate: 16000, at: date)
        #expect(URL(fileURLWithPath: first).lastPathComponent == "20261214-090507.wav")
        #expect(URL(fileURLWithPath: second).lastPathComponent == "20261214-090507-2.wav")
        #expect(URL(fileURLWithPath: third).lastPathComponent == "20261214-090507-3.wav")
        let parsed = try parseWAV(Data(contentsOf: URL(fileURLWithPath: first)))
        #expect(parsed.sampleRate == 16000 && parsed.samples.count == 2)
    }

    @Test func createdAtFormat() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)  // 2027-01-15 08:00:00 UTC
        #expect(HistoryStore.createdAt(date, timeZone: try #require(TimeZone(secondsFromGMT: 0))) == "2027-01-15T08:00:00+00:00")
        #expect(HistoryStore.createdAt(date, timeZone: try #require(TimeZone(secondsFromGMT: 8 * 3600))) == "2027-01-15T16:00:00+08:00")
        #expect(HistoryStore.createdAt(date, timeZone: try #require(TimeZone(secondsFromGMT: -(5 * 3600 + 1800)))) == "2027-01-15T02:30:00-05:30")
    }
}

/// The week summary counts by moment, not by string, and only records with words.
@Suite struct WeekSummaryQueryTests {
    private func add(_ store: HistoryStore, _ createdAt: String, raw: String = "", final: String = "", seconds: Double? = 10) async throws {
        try await store.insert(
            HistoryRecord(createdAt: createdAt, mode: "pyramid", status: "sent", rawText: raw, finalText: final, audioSeconds: seconds))
    }

    @Test func recordsInDifferentOffsetsAreComparedByTheMoment() async throws {
        let store = try HistoryStore(directory: try makeTempDirectory())
        // The week started at 2026-12-14T00:00+08:00 = 2026-12-13T16:00Z.
        let start = ISO8601DateFormatter().date(from: "2026-12-14T00:00:00+08:00")!
        try await add(store, "2026-12-14T00:30:00+08:00", final: "在周内的话")  // after the start
        try await add(store, "2026-12-13T16:30:00+00:00", final: "同一时刻，写成世界时")  // 00:30 +08:00, after
        try await add(store, "2026-12-13T23:30:00+08:00", final: "上周日晚")  // 15:30Z: before, although the string sorts after
        try await add(store, "2026-12-13T15:59:59+00:00", final: "早一秒")  // before
        let summary = try await store.weekSummary(since: start)
        #expect(summary.count == 2)
        #expect(summary.characters == "在周内的话".count + "同一时刻，写成世界时".count)
        #expect(summary.seconds == 20)
    }

    @Test func onlyRecordsWithWordsCountAndOnlyPolishedTextIsCountedAsCharacters() async throws {
        let store = try HistoryStore(directory: try makeTempDirectory())
        let start = Date(timeIntervalSince1970: 0)
        let now = HistoryStore.createdAt()
        try await add(store, now, raw: "只有原文")  // time counts, characters do not
        try await add(store, now, raw: "原文", final: "整理后")
        try await add(store, now, seconds: 99)  // no words: not counted, not its seconds either
        try await add(store, now, raw: "没有时长", seconds: nil)
        let summary = try await store.weekSummary(since: start)
        #expect(summary.count == 3 && summary.characters == 3 && summary.seconds == 20)
    }

    @Test func anEmptyHistoryHasNothingToSay() async throws {
        let store = try HistoryStore(directory: try makeTempDirectory())
        let summary = try await store.weekSummary(since: Date(timeIntervalSince1970: 0))
        #expect(summary == WeekSummary(seconds: 0, characters: 0, count: 0) && summary.line == nil)
    }

    @Test func theWeekStartsOnMonday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        // Sunday 2026-12-13 and Wednesday 2026-12-16, both +08:00.
        let sunday = ISO8601DateFormatter().date(from: "2026-12-13T12:00:00+08:00")!
        let wednesday = ISO8601DateFormatter().date(from: "2026-12-16T12:00:00+08:00")!
        #expect(WeekSummary.weekStart(of: wednesday, calendar: calendar) == ISO8601DateFormatter().date(from: "2026-12-14T00:00:00+08:00"))
        #expect(WeekSummary.weekStart(of: sunday, calendar: calendar) == ISO8601DateFormatter().date(from: "2026-12-07T00:00:00+08:00"))
    }
}
