import Foundation
import Testing

@testable import DistillCore

private func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

@Suite struct HistoryDeletionTests {
    /// A record with a recording of its own in `audio/`.
    private func recorded(_ store: HistoryStore, _ name: String = "a.wav") async throws -> (id: Int64, file: URL) {
        let file = store.audioDirectory.appendingPathComponent(name)
        try write("RIFF", to: file)
        let id = try await store.insert(historyRecord("2026-12-14T10:00:00+08:00", audioPath: file.path))
        return (id, file)
    }

    @Test func deletesTheRecordingAndTheRecord() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (id, file) = try await recorded(store)
        let report = await store.delete([id])
        #expect(report.removed == [id] && report.kept.isEmpty)
        #expect(!exists(file))
        #expect(try await store.record(id: id) == nil)
    }

    @Test func aRecordThatIsProcessingAgainIsKeptWithItsRecording() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = store.audioDirectory.appendingPathComponent("p.wav")
        try write("RIFF", to: file)
        let id = try await store.insert(historyRecord("2026-12-14T10:00:00+08:00", status: "processing", audioPath: file.path))
        let report = await store.delete([id])
        #expect(report.removed.isEmpty && report.kept == [id: "还在处理，没有删"])
        let still = try await store.record(id: id)
        #expect(exists(file) && still != nil)
    }

    @Test func aRecordingThatIsAlreadyGoneCountsAsDeleted() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (id, file) = try await recorded(store)
        try FileManager.default.removeItem(at: file)
        let report = await store.delete([id])
        #expect(report.removed == [id] && report.kept.isEmpty)
        #expect(try await store.record(id: id) == nil)
        // No recording at all, and a record that is not there any more.
        let plain = try await store.insert(historyRecord("2026-12-14T10:00:00+08:00"))
        #expect(await store.delete([plain, 9999]).removed == [plain, 9999])
    }

    @Test func aRecordingThatCannotBeDeletedKeepsItsRecord() async throws {
        let (store, dir) = try openTemporaryStore()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.audioDirectory.path)
            try? FileManager.default.removeItem(at: dir)
        }
        let (id, file) = try await recorded(store)
        let other = try await recorded(store, "b.wav")
        // A folder that cannot be written to: the file stays, so the record must stay too (file first, then record).
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: store.audioDirectory.path)
        #expect(!FileManager.default.isWritableFile(atPath: store.audioDirectory.path), "premise: the folder is locked")
        let report = await store.delete([id, other.id])
        #expect(report.removed.isEmpty)
        #expect(Set(report.kept.keys) == [id, other.id])
        #expect(report.kept[id]?.hasPrefix("录音文件删不掉") == true)
        #expect(exists(file))
        #expect(try await store.record(id: id) != nil)
        // Unlocked, the same deletion goes through.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.audioDirectory.path)
        #expect(await store.delete([id, other.id]).removed.count == 2)
        #expect(!exists(file))
    }

    @Test func aPathOutsideAudioIsNeverTouched() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let elsewhere = dir.appendingPathComponent("elsewhere/mine.wav")
        try write("keep", to: elsewhere)
        let id = try await store.insert(historyRecord("2026-12-14T10:00:00+08:00", audioPath: elsewhere.path))
        let report = await store.delete([id])
        #expect(report.removed == [id])
        #expect(exists(elsewhere), "only the record goes")
    }

    @Test func dotDotAndSymbolicLinksDoNotLeaveAudio() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: store.audioDirectory, withIntermediateDirectories: true)
        let secret = dir.appendingPathComponent("secret.wav")
        try write("secret", to: secret)
        let outsideDirectory = dir.appendingPathComponent("outside", isDirectory: true)
        let inner = outsideDirectory.appendingPathComponent("inner.wav")
        try write("inner", to: inner)

        // `audio/../secret.wav` is the data folder's own file, not a recording.
        let dotDot = store.audioDirectory.path + "/../secret.wav"
        // A link inside audio/ to a file outside, and a folder link inside audio/ to a folder outside.
        let fileLink = store.audioDirectory.appendingPathComponent("link.wav")
        try FileManager.default.createSymbolicLink(at: fileLink, withDestinationURL: secret)
        let folderLink = store.audioDirectory.appendingPathComponent("folder")
        try FileManager.default.createSymbolicLink(at: folderLink, withDestinationURL: outsideDirectory)
        let throughFolder = folderLink.appendingPathComponent("inner.wav").path

        var ids: [Int64] = []
        for path in [dotDot, fileLink.path, throughFolder] {
            ids.append(try await store.insert(historyRecord("2026-12-14T10:00:00+08:00", audioPath: path)))
            let record = try #require(try await store.record(id: ids.last!))
            #expect(store.playableAudio(of: record) == nil, "not playable: \(path)")
        }
        let report = await store.delete(ids)
        #expect(Set(report.removed) == Set(ids))
        #expect(exists(secret) && exists(inner), "nothing outside audio/ was deleted")
    }

    @Test func onlyAFileInAudioIsPlayable() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (id, file) = try await recorded(store)
        let record = try #require(try await store.record(id: id))
        #expect(store.playableAudio(of: record)?.lastPathComponent == "a.wav")
        try FileManager.default.removeItem(at: file)
        #expect(store.playableAudio(of: record) == nil, "the file is gone")
        var none = record
        none.audioPath = nil
        #expect(store.playableAudio(of: none) == nil)
        none.audioPath = ""
        #expect(store.playableAudio(of: none) == nil)
        none.audioPath = store.audioDirectory.path
        #expect(store.playableAudio(of: none) == nil, "the folder itself is not a recording")
    }

    // MARK: Gone from the file

    @Test func deletedWordsAreGoneFromTheDatabaseFile() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let secret = "绝密暗号青岛啤酒零点七三"
        let keep = "另一条保留的话"
        let id = try await store.insert(historyRecord("2026-12-14T10:00:00+08:00", raw: secret, final: secret + "。"))
        try await store.insert(historyRecord("2026-12-14T10:01:00+08:00", raw: keep, final: keep))
        let database = dir.appendingPathComponent("history.db")
        let log = dir.appendingPathComponent("history.db-wal")
        func bytes(_ url: URL) -> Data { (try? Data(contentsOf: url)) ?? Data() }
        func contains(_ url: URL, _ text: String) -> Bool { bytes(url).range(of: Data(text.utf8)) != nil }

        // Premise: before the deletion the words are in the file once the log is merged into it.
        try runSQLite(database.path, "PRAGMA wal_checkpoint(TRUNCATE);")
        #expect(contains(database, secret), "premise: the words are in history.db")

        #expect(await store.delete([id]).removed == [id])
        #expect(!contains(database, secret), "gone from history.db")
        #expect(!contains(log, secret), "gone from the write-ahead log")
        try runSQLite(database.path, "PRAGMA wal_checkpoint(TRUNCATE);")
        #expect(!contains(database, secret) && !contains(log, secret), "still gone after the log is merged")
        #expect(contains(database, keep), "the other record is still there")
    }

    @Test func wordsThatNeverLeftTheLogAreGoneToo() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let secret = "只在日志里的暗号赤峰路七号"
        let id = try await store.insert(historyRecord("2026-12-14T10:00:00+08:00", raw: secret, final: ""))
        let log = dir.appendingPathComponent("history.db-wal")
        #expect((try? Data(contentsOf: log))?.range(of: Data(secret.utf8)) != nil, "premise: the words are only in the log")
        #expect(await store.delete([id]).removed == [id])
        for name in ["history.db", "history.db-wal"] {
            let data = (try? Data(contentsOf: dir.appendingPathComponent(name))) ?? Data()
            #expect(data.range(of: Data(secret.utf8)) == nil, "gone from \(name)")
        }
    }
}

@MainActor @Suite struct PendingDeletionsTests {
    private func make(_ store: HistoryStore, _ timers: ManualTimers) -> PendingDeletions {
        PendingDeletions(store: store, schedule: timers.schedule)
    }

    private func insert(_ store: HistoryStore, _ n: Int = 1) async throws -> [Int64] {
        var ids: [Int64] = []
        for i in 0..<n { ids.append(try await store.insert(historyRecord("2026-12-14T10:0\(i):00+08:00"))) }
        return ids
    }

    @Test func theUndoTimeIsSixSeconds() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let timers = ManualTimers()
        let pending = make(store, timers)
        let ids = try await insert(store)
        pending.add(ids[0])
        #expect(PendingDeletions.undoSeconds == 6 && timers.live.map(\.seconds) == [6])
        #expect(pending.hidden == [ids[0]])
    }

    @Test func eachDeleteRestartsTheCountdown() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let timers = ManualTimers()
        let pending = make(store, timers)
        let ids = try await insert(store, 3)
        pending.add(ids[0])
        pending.add(ids[1])
        #expect(timers.timers.count == 2 && timers.timers[0].isCancelled && timers.live.count == 1)
        pending.add(ids[1])  // the same one again changes nothing
        #expect(timers.timers.count == 2 && pending.waiting == [ids[0], ids[1]])
    }

    @Test func oneUndoBringsEverythingBack() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let timers = ManualTimers()
        let pending = make(store, timers)
        var changes = 0
        pending.onChange = { changes += 1 }
        let ids = try await insert(store, 3)
        pending.add(ids[0])
        pending.add(ids[2])
        #expect(pending.undo() == [ids[0], ids[2]])
        #expect(pending.hidden.isEmpty && timers.live.isEmpty && changes == 3)
        #expect(pending.undo().isEmpty && changes == 3, "nothing to undo")
        await pending.idle()
        for id in ids { #expect(try await store.record(id: id) != nil) }
    }

    @Test func whenTheTimeIsUpTheRecordsAreReallyDeleted() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let timers = ManualTimers()
        let pending = make(store, timers)
        var changes = 0
        pending.onChange = { changes += 1 }
        let ids = try await insert(store, 3)
        pending.add(ids[0])
        pending.add(ids[1])
        let before = changes
        let timer = try #require(timers.live.first)
        timer.fire()
        await pending.idle()
        #expect(try await store.record(id: ids[0]) == nil)
        #expect(try await store.record(id: ids[1]) == nil)
        #expect(try await store.record(id: ids[2]) != nil)
        #expect(pending.hidden.isEmpty && changes > before)
    }

    @Test func closingTheWindowDeletesAtOnce() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let timers = ManualTimers()
        let pending = make(store, timers)
        let ids = try await insert(store, 2)
        pending.add(ids[0])
        await pending.commit()
        #expect(try await store.record(id: ids[0]) == nil && timers.live.isEmpty)
        #expect(pending.hidden.isEmpty)
        await pending.commit()  // nothing waiting: nothing happens
    }

    @Test func quittingDeletesBeforeItReturns() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let timers = ManualTimers()
        let pending = make(store, timers)
        let file = store.audioDirectory.appendingPathComponent("q.wav")
        try write("RIFF", to: file)
        let id = try await store.insert(historyRecord("2026-12-14T10:00:00+08:00", audioPath: file.path))
        let other = try await store.insert(historyRecord("2026-12-14T10:01:00+08:00"))
        pending.add(id)
        pending.add(other)
        pending.commitNow()
        // Synchronous: what is checked next is already done, not "soon".
        #expect(!exists(file))
        #expect(try await store.record(id: id) == nil)
        #expect(try await store.record(id: other) == nil)
        #expect(pending.hidden.isEmpty && timers.live.isEmpty)
    }

    @Test func aRecordThatCouldNotBeDeletedComesBackWithTheReason() async throws {
        let (store, dir) = try openTemporaryStore()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.audioDirectory.path)
            try? FileManager.default.removeItem(at: dir)
        }
        let timers = ManualTimers()
        let pending = make(store, timers)
        let file = store.audioDirectory.appendingPathComponent("stuck.wav")
        try write("RIFF", to: file)
        let id = try await store.insert(historyRecord("2026-12-14T10:00:00+08:00", audioPath: file.path))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: store.audioDirectory.path)
        var kept: [Int64: String] = [:]
        pending.onKept = { kept = $0 }
        pending.add(id)
        await pending.commit()
        #expect(kept[id]?.hasPrefix("录音文件删不掉") == true)
        #expect(pending.hidden.isEmpty, "it shows in the lists again")
        #expect(try await store.record(id: id) != nil)
    }
}
