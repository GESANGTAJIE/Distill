import Foundation
import Testing

@testable import DistillCore

@Suite struct HistoryInterruptedTests {
    private func row(_ status: String, error: String? = nil, raw: String = "") -> HistoryRecord {
        HistoryRecord(createdAt: "2026-12-14T10:00:00+08:00", mode: "pyramid", status: status, rawText: raw, error: error)
    }

    @Test func openingReturnsWhatItClosedAndTellsTheRecoveryMarkerApart() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try HistoryStore(directory: dir)
        #expect(first.interrupted.isEmpty && first.recoveryFailed.isEmpty)
        let cut = try await first.insert(row("processing"))
        let cutWithWords = try await first.insert(row("processing", raw: "说了一半"))
        let recovering = try await first.insert(row("processing", error: HistoryStore.recoveringMessage))
        let done = try await first.insert(row("sent"))

        let second = try HistoryStore(directory: dir)
        #expect(second.interrupted.map(\.id) == [cut, cutWithWords])
        #expect(second.interrupted.allSatisfy { $0.status == "error" && $0.error == "上次没有处理完" })
        #expect(second.recoveryFailed.map(\.id) == [recovering])
        #expect(second.recoveryFailed[0].status == "error" && second.recoveryFailed[0].error == "找回失败，录音文件还在")
        #expect(try await second.record(id: recovering)?.error == "找回失败，录音文件还在")
        #expect(try await second.record(id: done)?.status == "sent")

        // Closed rows are never reported twice.
        let third = try HistoryStore(directory: dir)
        #expect(third.interrupted.isEmpty && third.recoveryFailed.isEmpty)
    }
}
