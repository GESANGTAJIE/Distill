import DistillCore
import Foundation
import Testing

@testable import DistillSystem

private func record(_ n: Int = 0, outcome: DiagnosticOutcome = .sent) -> DiagnosticRecord {
    DiagnosticRecord(
        time: "2026-12-15T10:00:\(String(format: "%02d", n))+08:00", targetBundleID: "com.example.chat", mode: "pyramid",
        outcome: outcome, input: InputStats(deviceName: "麦克风", transport: "builtIn", isSystemDefault: true, sampleRate: 48000, firstBufferDelay: 0.1, bufferCount: 9, reopenCount: 0),
        recordedSeconds: 2, peakDbfs: -6, averageDbfs: -20, sttMs: 700, organizeMs: 1200, deliveryMs: 300,
        llmHealth: "available", usedFallback: false, fallbackReason: nil, delivery: "sent")
}

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("distill-diag-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// The diagnostics file (plan 0007, R5). Every test uses its own temporary directory.
@Suite struct DiagnosticsFileTests {
    @Test func appendsOneJSONLinePerRecordUnderLogs() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sink = DiagnosticsFile(dataDirectory: dir)
        for n in 0..<3 { sink.record(record(n)) }
        let recent = await sink.recent(20)
        #expect(recent == (0..<3).map { record($0) })
        let text = try String(contentsOf: dir.appendingPathComponent("logs/diagnostics.jsonl"), encoding: .utf8)
        let lines = text.split(separator: "\n")
        #expect(lines.count == 3)
        #expect(lines.allSatisfy { $0.hasPrefix("{") && $0.hasSuffix("}") })
    }

    @Test func recentReturnsTheNewestOnesOldestFirst() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sink = DiagnosticsFile(dataDirectory: dir)
        for n in 0..<30 { sink.record(record(n)) }
        let recent = await sink.recent(20)
        #expect(recent.count == 20 && recent.first == record(10) && recent.last == record(29))
    }

    @Test func rotatesAboveTheLimitAndReplacesTheOlderFile() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let limit = 2000
        let sink = DiagnosticsFile(dataDirectory: dir, maxBytes: limit)
        let logs = dir.appendingPathComponent("logs")
        var rotations = 0
        var sizeBefore = 0
        for n in 0..<40 {
            sink.record(record(n % 60))
            _ = await sink.recent(1)  // waits for the write
            let size = (try? FileManager.default.attributesOfItem(atPath: logs.appendingPathComponent("diagnostics.jsonl").path)[.size] as? Int) ?? 0
            if size < sizeBefore { rotations += 1 }
            sizeBefore = size
        }
        #expect(rotations >= 2)
        #expect(FileManager.default.fileExists(atPath: logs.appendingPathComponent("diagnostics.jsonl.1").path))
        #expect(!FileManager.default.fileExists(atPath: logs.appendingPathComponent("diagnostics.jsonl.2").path))
        // Both files stay near the limit: the older one was replaced, not appended to.
        let older = try FileManager.default.attributesOfItem(atPath: logs.appendingPathComponent("diagnostics.jsonl.1").path)[.size] as? Int
        #expect((older ?? 0) < limit + 1000)
    }

    @Test func theDefaultLimitIsOneMegabyte() {
        #expect(DiagnosticsFile.maxBytes == 1_048_576)
    }

    @Test func aWriteFailureIsSwallowed() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        // A plain file where the logs folder should be.
        try Data().write(to: dir.appendingPathComponent("logs"))
        let sink = DiagnosticsFile(dataDirectory: dir)
        sink.record(record())
        #expect(await sink.recent(20).isEmpty)
    }
}
