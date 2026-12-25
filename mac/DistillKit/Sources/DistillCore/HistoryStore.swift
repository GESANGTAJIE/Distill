import Foundation
import GRDB
import os

private let log = Logger(subsystem: "app.distill", category: "history")

public enum HistoryError: Error, LocalizedError {
    case missingID

    public var errorDescription: String? { "历史记录没有编号，无法更新" }
}

/// The history database (`history.db`) and the recordings (`audio/`). Same table as the Python version,
/// which may open the same file: WAL, and a write waits up to five seconds for a lock.
public final class HistoryStore: Sendable {
    public static let userVersion = 1
    public static let interruptedMessage = "上次没有处理完"
    /// A recovery that started: if it is still there at the next open, recognising it took the app down.
    public static let recoveringMessage = "正在找回"
    public static let recoveryFailedMessage = "找回失败，录音文件还在"
    public static let recoveredMessage = "录音中断，已找回原文，没有整理"

    public let directory: URL
    public var audioDirectory: URL { directory.appendingPathComponent("audio", isDirectory: true) }

    /// Rows this open closed because the app went away while they were processing.
    public let interrupted: [HistoryRecord]
    /// Rows this open closed because a recovery of them never finished. They are never tried again.
    public let recoveryFailed: [HistoryRecord]
    /// Rows an earlier open closed as interrupted that still have no words and still have their recording: the
    /// recovery has not tried them yet (the model did not load, or the app quit first). A try changes `error`.
    public let untried: [HistoryRecord]

    private let pool: DatabasePool

    private static let columns = [
        "created_at", "mode", "status", "raw_text", "final_text", "app_name", "app_bundle_id", "audio_seconds",
        "error", "stt_engine", "stt_ms", "llm_model", "llm_ms", "total_ms", "audio_path",
    ]

    /// Opens (and if needed creates) the database. The first time this app opens a database that already
    /// exists, it saves a copy as `history-before-app.db` and stops if that fails.
    public init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let dbURL = directory.appendingPathComponent("history.db")
        let existed = FileManager.default.fileExists(atPath: dbURL.path)
        var configuration = Configuration()
        configuration.busyMode = .timeout(5)
        // Without this, SQLite only marks a deleted record's space as free and the words stay in the file.
        configuration.prepareDatabase { db in try db.execute(sql: "PRAGMA secure_delete = ON") }
        pool = try DatabasePool(path: dbURL.path, configuration: configuration)

        let version = try pool.read { try Int.fetchOne($0, sql: "PRAGMA user_version") ?? 0 }
        if version == 0, existed { try Self.backUp(pool, in: directory) }
        let (closed, older) = try pool.write { db -> ([HistoryRecord], [HistoryRecord]) in
            try db.execute(sql: Self.createTable)
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_records_created_at ON records(created_at)")
            // A newer version of the app may have raised it: never lower it.
            if version < Self.userVersion { try db.execute(sql: "PRAGMA user_version = \(Self.userVersion)") }
            // Every start: whatever was still processing was cut off by a quit or crash (of either version).
            let older = try Row.fetchAll(
                db,
                sql: """
                    SELECT * FROM records WHERE status = 'error' AND error = ? AND raw_text = ''
                    AND audio_path IS NOT NULL AND audio_path != '' ORDER BY id
                    """, arguments: [Self.interruptedMessage]
            ).map(Self.record)
            var closed: [HistoryRecord] = []
            for row in try Row.fetchAll(db, sql: "SELECT * FROM records WHERE status = 'processing' ORDER BY id") {
                var record = Self.record(row)
                record.status = "error"
                record.error = record.error == Self.recoveringMessage ? Self.recoveryFailedMessage : Self.interruptedMessage
                try db.execute(
                    sql: "UPDATE records SET status = 'error', error = ? WHERE id = ?",
                    arguments: StatementArguments([record.error, record.id] as [(any DatabaseValueConvertible)?]))
                closed.append(record)
            }
            log.info("history opened, \(closed.count) interrupted records closed")
            return (closed, older)
        }
        interrupted = closed.filter { $0.error == Self.interruptedMessage }
        recoveryFailed = closed.filter { $0.error == Self.recoveryFailedMessage }
        untried = older
    }

    private static let createTable = """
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
        )
        """

    /// SQLite's own backup, written under a temporary name first so a half-written copy is never mistaken for a backup.
    private static func backUp(_ source: DatabasePool, in directory: URL) throws {
        let temporary = directory.appendingPathComponent("history-before-app.db.tmp")
        let final = directory.appendingPathComponent("history-before-app.db")
        let manager = FileManager.default
        for suffix in ["", "-wal", "-shm"] { try? manager.removeItem(atPath: temporary.path + suffix) }
        let destination = try DatabaseQueue(path: temporary.path)
        try source.backup(to: destination)
        try destination.close()
        for suffix in ["", "-wal", "-shm"] { try? manager.removeItem(atPath: final.path + suffix) }
        try manager.moveItem(at: temporary, to: final)
        log.info("backed up the existing history before first use")
    }

    // MARK: Time

    /// Local time with its offset, to the second; UTC is written as +00:00 (same as Python's isoformat).
    public static func createdAt(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let offset = timeZone.secondsFromGMT(for: date)
        let minutes = abs(offset) / 60
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d%@%02d:%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0,
            offset < 0 ? "-" : "+", minutes / 60, minutes % 60)
    }

    // MARK: Writing

    /// Runs `body` on a plain dispatch queue. A continuation ignores task cancellation, and writing the
    /// "cancelled" state happens after the task was cancelled, so it must still go through.
    private func background<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try body() })
            }
        }
    }

    private static func arguments(_ r: HistoryRecord) -> StatementArguments {
        let values: [(any DatabaseValueConvertible)?] = [
            r.createdAt, r.mode, r.status, r.rawText, r.finalText, r.appName, r.appBundleID, r.audioSeconds,
            r.error, r.sttEngine, r.sttMs, r.llmModel, r.llmMs, r.totalMs, r.audioPath,
        ]
        return StatementArguments(values)
    }

    /// Returns the new row id.
    @discardableResult
    public func insert(_ record: HistoryRecord) async throws -> Int64 {
        let pool = pool
        return try await background {
            try pool.write { db in
                try db.execute(
                    sql: "INSERT INTO records (\(Self.columns.joined(separator: ", "))) VALUES (\(Self.columns.map { _ in "?" }.joined(separator: ", ")))",
                    arguments: Self.arguments(record))
                return db.lastInsertedRowID
            }
        }
    }

    /// Replaces every column of the row `record.id`. A row that is gone (deleted meanwhile) is left alone.
    public func update(_ record: HistoryRecord) async throws {
        guard let id = record.id else { throw HistoryError.missingID }
        let pool = pool
        try await background {
            try pool.write { db in
                try db.execute(
                    sql: "UPDATE records SET \(Self.columns.map { "\($0) = ?" }.joined(separator: ", ")) WHERE id = ?",
                    arguments: Self.arguments(record) + [id])
            }
        }
    }

    // MARK: Reading

    private static func record(_ row: Row) -> HistoryRecord {
        func value<T: DatabaseValueConvertible>(_ column: String) -> T? { T.fromDatabaseValue(row[column]) }
        return HistoryRecord(
            id: value("id"), createdAt: value("created_at") ?? "", mode: value("mode") ?? "", status: value("status") ?? "",
            rawText: value("raw_text") ?? "", finalText: value("final_text") ?? "",
            appName: value("app_name"), appBundleID: value("app_bundle_id"), audioSeconds: value("audio_seconds"),
            error: value("error"), sttEngine: value("stt_engine"), sttMs: value("stt_ms"),
            llmModel: value("llm_model"), llmMs: value("llm_ms"), totalMs: value("total_ms"), audioPath: value("audio_path"))
    }

    public func record(id: Int64) async throws -> HistoryRecord? {
        try await pool.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM records WHERE id = ?", arguments: [id]).map(Self.record)
        }
    }

    /// Newest row first (by id: a record that was just recovered is the first). `excluding` are records waiting to be
    /// deleted.
    public func recent(limit: Int = 20, excluding: Set<Int64> = []) async throws -> [HistoryRecord] {
        let exclusion = Self.exclusion(excluding)
        return try await pool.read { db in
            try Row.fetchAll(
                db, sql: "SELECT * FROM records \(exclusion.sql.isEmpty ? "" : "WHERE " + exclusion.sql) ORDER BY id DESC LIMIT ?",
                arguments: exclusion.arguments + [limit]
            ).map(Self.record)
        }
    }

    /// `id NOT IN (...)` for the given ids; empty when there are none.
    private static func exclusion(_ ids: Set<Int64>) -> (sql: String, arguments: StatementArguments) {
        guard !ids.isEmpty else { return ("", StatementArguments()) }
        return ("id NOT IN (\(ids.map { _ in "?" }.joined(separator: ", ")))", StatementArguments(ids.sorted()))
    }

    /// Records with words since `start`, counted by moment (`created_at` carries its own offset, so +00:00 and +08:00
    /// rows mix), not by string. Characters are those of the polished text only.
    public func weekSummary(since start: Date) async throws -> WeekSummary {
        let from = Self.createdAt(start, timeZone: TimeZone(secondsFromGMT: 0)!)
        return try await pool.read { db in
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) AS n, COALESCE(SUM(audio_seconds), 0) AS seconds,
                           COALESCE(SUM(LENGTH(final_text)), 0) AS chars
                    FROM records
                    WHERE (raw_text != '' OR final_text != '') AND julianday(created_at) >= julianday(?)
                    """, arguments: [from])
            return WeekSummary(seconds: row?["seconds"] ?? 0, characters: row?["chars"] ?? 0, count: row?["n"] ?? 0)
        }
    }

    /// The history page's one query: browsing (empty `query`) and searching. Newest first by the moment of speaking,
    /// not by id: a recording found again at launch has the newest id and an old time, and `created_at` carries its own
    /// offset, so rows with +00:00 and +08:00 mix. A search matches the original or the final text, and `%`, `_` and
    /// `\` in it are literal. `limit` is the whole page size (loading more asks again with a larger one, so a record
    /// that arrived meanwhile cannot be listed twice or skipped); `excluding` are records waiting to be deleted.
    public func list(query: String = "", limit: Int, excluding: Set<Int64> = []) async throws -> [HistoryRecord] {
        var conditions: [String] = []
        var arguments = StatementArguments()
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty {
            let escaped = words.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
            conditions.append("(raw_text LIKE ? ESCAPE '\\' OR final_text LIKE ? ESCAPE '\\')")
            arguments += ["%\(escaped)%", "%\(escaped)%"]
        }
        let exclusion = Self.exclusion(excluding)
        if !exclusion.sql.isEmpty {
            conditions.append(exclusion.sql)
            arguments += exclusion.arguments
        }
        let filter = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        return try await pool.read { [arguments] db in
            try Row.fetchAll(
                db,
                sql: "SELECT * FROM records \(filter) ORDER BY julianday(created_at) DESC, id DESC LIMIT ?",
                arguments: arguments + [limit]
            ).map(Self.record)
        }
    }

    /// Every app that has words in the history, the one spoken into most recently first, with the name it had then.
    /// There are only a few dozen, so there is no limit.
    public func knownApps() async throws -> [KnownApp] {
        try await pool.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT app_bundle_id, app_name, MAX(julianday(created_at)) AS last
                    FROM records
                    WHERE app_bundle_id IS NOT NULL AND app_bundle_id != ''
                    GROUP BY app_bundle_id ORDER BY last DESC
                    """
            ).map { KnownApp(bundleID: $0["app_bundle_id"], name: ($0["app_name"] as String?) ?? "") }
        }
    }

    /// The polished result of a record, written again after a re-polish: only the mode, the text and what the model
    /// did change. The status and the error describe the delivery of that time and stay. False when the record is gone
    /// or still processing.
    @discardableResult
    public func replacePolish(id: Int64, mode: String, finalText: String, llmModel: String?, llmMs: Int?) async throws -> Bool {
        let pool = pool
        return try await background {
            try pool.write { db in
                try db.execute(
                    sql: "UPDATE records SET mode = ?, final_text = ?, llm_model = ?, llm_ms = ? WHERE id = ? AND status != 'processing'",
                    arguments: StatementArguments([mode, finalText, llmModel, llmMs, id] as [(any DatabaseValueConvertible)?]))
                return db.changesCount > 0
            }
        }
    }

    // MARK: Deleting

    /// What a deletion did: the records that are gone, and the ones that were kept with the reason.
    public struct DeletionReport: Sendable, Equatable {
        public var removed: [Int64] = []
        public var kept: [Int64: String] = [:]
    }

    /// `path` as a file inside `audio/`, with symbolic links and `..` resolved; nil for anything that ends up elsewhere.
    /// The one rule for what this app may delete or play.
    func ownedAudioFile(_ path: String) -> URL? {
        let root = audioDirectory.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        let parts = file.pathComponents
        guard parts.count > root.count, Array(parts.prefix(root.count)) == root else { return nil }
        return file
    }

    /// The recording of a record, when its file is in `audio/` and still there.
    public func playableAudio(of record: HistoryRecord) -> URL? {
        guard let path = record.audioPath, !path.isEmpty, let file = ownedAudioFile(path) else { return nil }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory) && !isDirectory.boolValue ? file : nil
    }

    /// Deletes the records now, and blocks until it is done: the recording first, then the record. A recording that is
    /// already gone counts as deleted; one that cannot be deleted keeps its record. A path outside `audio/` is never
    /// touched, only the record goes. Used when the app quits; everything else uses `delete`.
    public func deleteNow(_ ids: [Int64]) -> DeletionReport {
        var report = DeletionReport()
        let manager = FileManager.default
        for id in ids {
            do {
                let row = try pool.read { try Row.fetchOne($0, sql: "SELECT audio_path, status FROM records WHERE id = ?", arguments: [id]) }
                guard let row else {
                    report.removed.append(id)
                    continue
                }
                // The state may have changed since the user pressed delete (a recovery took the record up again).
                if (row["status"] as String?) == "processing" {
                    report.kept[id] = "还在处理，没有删"
                    continue
                }
                if let path: String = row["audio_path"], !path.isEmpty, let file = ownedAudioFile(path) {
                    do {
                        try manager.removeItem(at: file)
                    } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                        // Already gone.
                    } catch {
                        log.error("could not delete a recording: \(error.localizedDescription, privacy: .public)")
                        report.kept[id] = "录音文件删不掉：\(error.localizedDescription)"
                        continue
                    }
                }
                try pool.write { try $0.execute(sql: "DELETE FROM records WHERE id = ?", arguments: [id]) }
                report.removed.append(id)
            } catch {
                log.error("could not delete a record: \(error.localizedDescription, privacy: .public)")
                report.kept[id] = "记录删不掉：\(error.localizedDescription)"
            }
        }
        if !report.removed.isEmpty {
            // The write-ahead log still holds the old pages; merge and empty it so the words are not left there.
            do { _ = try pool.writeWithoutTransaction { try $0.checkpoint(.truncate) } } catch {
                log.warning("could not empty the write-ahead log: \(error.localizedDescription, privacy: .public)")
            }
        }
        return report
    }

    public func delete(_ ids: [Int64]) async -> DeletionReport {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: self.deleteNow(ids)) }
        }
    }

    // MARK: Recordings

    /// Writes `audio/YYYYMMDD-HHMMSS.wav` (local time; `-2`, `-3`... if the name is taken) and returns its path.
    public func saveAudio(_ samples: [Float], sampleRate: Int, at date: Date = Date()) async throws -> String {
        let directory = audioDirectory
        return try await background {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let stem = formatter.string(from: date)
            let data = encodeWAV(samples, sampleRate: sampleRate)
            var n = 1
            while true {
                let url = directory.appendingPathComponent(n == 1 ? "\(stem).wav" : "\(stem)-\(n).wav")
                do {
                    try data.write(to: url, options: .withoutOverwriting)
                    return url.path
                } catch CocoaError.fileWriteFileExists {
                    n += 1
                }
            }
        }
    }

    /// Deletes `.wav` files in `audio/` older than `days` (0 keeps everything), including ones no record
    /// points to, then clears `audio_path` of every record whose file is gone. Returns the number of files deleted.
    /// A recording whose words are not in the history yet is kept, however old (N21): it is the only copy of what was
    /// said. When the history cannot be read nothing is deleted.
    @discardableResult
    public func pruneAudio(olderThanDays days: Int, now: Date = Date()) async throws -> Int {
        if days <= 0 { return 0 }
        let directory = audioDirectory
        let pool = pool
        return try await background {
            let cutoff = now.addingTimeInterval(-Double(days) * 86400)
            let manager = FileManager.default
            var removed = 0
            // By name: every file here lies directly in `audio/`, and the stored path may spell the folder differently.
            let wordless = try pool.read { db in
                try String.fetchSet(
                    db,
                    sql: "SELECT audio_path FROM records WHERE audio_path IS NOT NULL AND raw_text = '' AND status IN ('processing', 'error')")
            }
            let keep = Set(wordless.map { URL(fileURLWithPath: $0).lastPathComponent })
            let files = (try? manager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files where file.pathExtension == "wav" && !keep.contains(file.lastPathComponent) {
                let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                guard let modified, modified < cutoff else { continue }
                do {
                    try manager.removeItem(at: file)
                    removed += 1
                } catch {
                    log.warning("could not delete an old recording: \(error.localizedDescription, privacy: .public)")
                }
            }
            try pool.write { db in
                let rows = try Row.fetchAll(db, sql: "SELECT id, audio_path FROM records WHERE audio_path IS NOT NULL AND audio_path != ''")
                for row in rows {
                    let path: String = row["audio_path"]
                    if !manager.fileExists(atPath: path) {
                        try db.execute(sql: "UPDATE records SET audio_path = NULL WHERE id = ?", arguments: [row["id"] as Int64])
                    }
                }
            }
            return removed
        }
    }
}
