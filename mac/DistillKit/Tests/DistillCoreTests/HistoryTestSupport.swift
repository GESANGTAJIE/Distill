import Foundation

@testable import DistillCore

/// A history in a temporary folder; the folder is removed by the caller.
func openTemporaryStore() throws -> (store: HistoryStore, directory: URL) {
    let directory = try makeTempDirectory()
    return (try HistoryStore(directory: directory), directory)
}

func historyRecord(
    _ createdAt: String, raw: String = "原文", final: String = "终稿", status: String = "sent", mode: String = "pyramid",
    audioPath: String? = nil, app: String? = "聊天"
) -> HistoryRecord {
    HistoryRecord(
        createdAt: createdAt, mode: mode, status: status, rawText: raw, finalText: final, appName: app, audioSeconds: 12,
        audioPath: audioPath)
}

/// Runs the system sqlite3 on a database file and returns what it printed.
@discardableResult
func runSQLite(_ path: String, _ sql: String) throws -> String {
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

/// Adds `count` records a minute apart, the newest at `2026-12-15T12:00:00+00:00`, without going through the app code
/// one by one: ten thousand inserts with a sync each would take minutes.
func bulkInsert(_ count: Int, into directory: URL) throws {
    let sql = """
        WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM c WHERE n < \(count))
        INSERT INTO records (created_at, mode, status, raw_text, final_text, app_name, audio_seconds)
        SELECT strftime('%Y-%m-%dT%H:%M:%S+00:00', 1797336000 - n * 60, 'unixepoch'), 'pyramid', 'sent',
               '第' || n || '条原文，说了一些话', '第' || n || '条整理结果。', '聊天', 12.5 FROM c;
        """
    try runSQLite(directory.appendingPathComponent("history.db").path, sql)
}

@MainActor final class FakePlayer: RecordingPlayer {
    var isPlaying = false
    var elapsed: TimeInterval = 0
    var duration: TimeInterval = 52
    var failure: (any Error)?
    private(set) var played: [URL] = []
    private(set) var stopCalls = 0

    struct Failure: LocalizedError { var errorDescription: String? { "格式不对" } }

    func play(_ file: URL) throws {
        if let failure { throw failure }
        played.append(file)
        isPlaying = true
    }

    func stop() {
        stopCalls += 1
        isPlaying = false
    }
}

/// A timer the test fires by hand: records every schedule and whether it was cancelled.
@MainActor final class ManualTimers {
    final class Timer {
        let seconds: TimeInterval
        let fire: @MainActor () -> Void
        var isCancelled = false
        init(seconds: TimeInterval, fire: @escaping @MainActor () -> Void) {
            self.seconds = seconds
            self.fire = fire
        }
    }

    private(set) var timers: [Timer] = []
    var live: [Timer] { timers.filter { !$0.isCancelled } }

    var schedule: PendingDeletions.Schedule {
        { [unowned self] seconds, fire in
            let timer = Timer(seconds: seconds, fire: fire)
            timers.append(timer)
            return { timer.isCancelled = true }
        }
    }
}
