import DistillCore
import Foundation
import os

private let log = Logger(subsystem: "app.distill", category: "diagnostics")

/// Appends one JSON line per recording to `<data directory>/logs/diagnostics.jsonl`, on its own queue.
/// Above `maxBytes` the file becomes `diagnostics.jsonl.1` (replacing an older one) and a new one starts.
/// A failure is logged and goes no further.
public final class DiagnosticsFile: DiagnosticsSink, @unchecked Sendable {
    public static let maxBytes = 1_048_576

    private let file: URL
    private let older: URL
    private let maxBytes: Int
    private let queue = DispatchQueue(label: "app.distill.diagnostics", qos: .utility)

    public init(dataDirectory: URL, maxBytes: Int = DiagnosticsFile.maxBytes) {
        let logs = dataDirectory.appendingPathComponent("logs", isDirectory: true)
        file = logs.appendingPathComponent("diagnostics.jsonl")
        older = logs.appendingPathComponent("diagnostics.jsonl.1")
        self.maxBytes = maxBytes
    }

    public func record(_ record: DiagnosticRecord) {
        queue.async { [self] in
            do {
                let line = try record.jsonLine() + "\n"
                try append(Data(line.utf8))
            } catch {
                log.error("诊断记录写入失败：\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The newest records, oldest first. Waits for pending writes, so call it from a task, not from a hot path.
    public func recent(_ count: Int) async -> [DiagnosticRecord] {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                // The rotated file only matters right after a rotation, when the new file is short.
                let lines = (lines(of: older) + lines(of: file)).suffix(count)
                let decoder = JSONDecoder()
                continuation.resume(returning: lines.compactMap { try? decoder.decode(DiagnosticRecord.self, from: Data($0.utf8)) })
            }
        }
    }

    // MARK: Queue only

    private func lines(of url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    private func append(_ data: Data) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let size = (try? fileManager.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        if size > maxBytes {
            try? fileManager.removeItem(at: older)
            try fileManager.moveItem(at: file, to: older)
        }
        if !fileManager.fileExists(atPath: file.path) {
            guard fileManager.createFile(atPath: file.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }
}
