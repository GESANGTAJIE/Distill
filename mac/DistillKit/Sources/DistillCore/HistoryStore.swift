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

    public func recent(limit: Int = 20) async throws -> [HistoryRecord] {
        try await pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM records ORDER BY id DESC LIMIT ?", arguments: [limit]).map(Self.record)
        }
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

    /// Matches the original or the final text; `%`, `_` and `\` in the query are literal.
    public func search(_ query: String, limit: Int = 50) async throws -> [HistoryRecord] {
        let escaped = query.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
        let like = "%\(escaped)%"
        return try await pool.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT * FROM records WHERE raw_text LIKE ? ESCAPE '\\' OR final_text LIKE ? ESCAPE '\\' ORDER BY id DESC LIMIT ?",
                arguments: [like, like, limit]
            ).map(Self.record)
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
    @discardableResult
    public func pruneAudio(olderThanDays days: Int, now: Date = Date()) async throws -> Int {
        if days <= 0 { return 0 }
        let directory = audioDirectory
        let pool = pool
        return try await background {
            let cutoff = now.addingTimeInterval(-Double(days) * 86400)
            let manager = FileManager.default
            var removed = 0
            let files = (try? manager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files where file.pathExtension == "wav" {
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
