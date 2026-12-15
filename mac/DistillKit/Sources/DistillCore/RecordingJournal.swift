import Darwin
import Foundation
import os

private let log = Logger(subsystem: "app.distill", category: "journal")

/// Deletes a file; a failure is logged (a file that is already gone is not one).
private func removeLogged(_ url: URL) {
    do {
        try FileManager.default.removeItem(at: url)
    } catch let error as CocoaError where error.code == .fileNoSuchFile {
        return
    } catch {
        log.error("录音草稿文件删不掉：\(error.localizedDescription, privacy: .public)")
    }
}

/// Lets go of a draft file's lock, then closes it. A `flock` belongs to the open file, not to the descriptor: while
/// another thread is starting a child process, the child briefly holds a copy of the same open file, so a bare
/// `close` does not release the lock at once (B-004). Unlocking first does.
private func unlockAndClose(_ fd: Int32) {
    flock(fd, LOCK_UN)
    close(fd)
}

/// What the sidecar of a draft holds: how the recording began. Never anything the user said.
public struct DraftInfo: Codable, Sendable, Equatable {
    public var record: DiagnosticRecord
    public var appName: String?

    public init(record: DiagnosticRecord, appName: String?) {
        self.record = record
        self.appName = appName
    }
}

/// One recording's draft. Calls return at once; the work happens elsewhere, in order.
public protocol RecordingDraft: AnyObject, Sendable {
    /// Adds samples after the ones already added.
    func append(_ recording: Recording)
    /// Removes the draft. Later appends are ignored.
    func discard()
}

/// A draft left behind by a process that went away, as found by `pending()`.
public struct PendingDraft: Sendable {
    public var info: DraftInfo?
    public var recording: Recording
    /// When the draft was created; the fallback when there is no sidecar.
    public var date: Date
    /// Deletes the draft files.
    public var remove: @Sendable () -> Void
}

/// Keeps what is being recorded on disk, so a quit or a crash does not lose it (docs/plans/0008).
public protocol RecordingJournal: Sendable {
    /// Starts a draft. Several can be alive at once.
    func begin(_ info: DraftInfo) -> any RecordingDraft
    /// Waits until everything given so far is on disk. Only for quitting.
    func flush()
    /// Drafts no running process owns. Empty ones are removed on the way.
    func pending() -> [PendingDraft]
}

/// `<directory>/<name>.wav` (16-bit mono, header sizes at the maximum so any prefix can be read) and `<name>.json`.
/// One serial queue does all the file work. The WAV stays `flock`ed while its draft is open.
public final class FileRecordingJournal: RecordingJournal, @unchecked Sendable {
    private let directory: URL
    private let queue = DispatchQueue(label: "app.distill.journal", qos: .utility)

    public init(directory: URL) {
        self.directory = directory
    }

    public func begin(_ info: DraftInfo) -> any RecordingDraft {
        let draft = Draft(queue: queue)
        let directory = directory
        queue.async { draft.open(in: directory, info: info) }
        return draft
    }

    public func flush() { queue.sync {} }

    public func pending() -> [PendingDraft] {
        queue.sync {
            let manager = FileManager.default
            let files = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            var found: [PendingDraft] = []
            for wav in files where wav.pathExtension == "wav" {
                let json = wav.deletingPathExtension().appendingPathExtension("json")
                guard let hold = Self.lock(wav) else { continue }  // logged inside: unreadable, or another process holds it
                defer { hold() }
                let remove: @Sendable () -> Void = {
                    removeLogged(wav)
                    removeLogged(json)
                }
                let data: Data
                do {
                    data = try Data(contentsOf: wav)
                } catch {
                    log.error("录音草稿读不出来，先留着：\(error.localizedDescription, privacy: .public)")
                    continue
                }
                // Only a file that was read and holds no samples (the header, at most an odd byte) is worth nothing.
                if data.count <= 45 {
                    remove()
                    continue
                }
                guard let parsed = try? parseWAV(data), !parsed.samples.isEmpty else {
                    log.error("录音草稿的文件头读不懂，先留着")
                    continue
                }
                let info = (try? Data(contentsOf: json)).flatMap { try? JSONDecoder().decode(DraftInfo.self, from: $0) }
                if info == nil { log.notice("录音草稿没有可用的说明文件，按文件时间处理") }
                let attributes = try? manager.attributesOfItem(atPath: wav.path)
                let date = (attributes?[.creationDate] as? Date) ?? (attributes?[.modificationDate] as? Date) ?? Date()
                found.append(
                    PendingDraft(
                        info: info, recording: Recording(samples: parsed.samples, sampleRate: parsed.sampleRate), date: date, remove: remove))
            }
            // A sidecar whose WAV is gone (the process stopped between the two deletions).
            for json in files where json.pathExtension == "json" {
                let wav = json.deletingPathExtension().appendingPathExtension("wav")
                if !manager.fileExists(atPath: wav.path) { removeLogged(json) }
            }
            return found
        }
    }

    /// Takes the exclusive lock on `url`; nil when somebody else holds it. The returned closure lets go again.
    private static func lock(_ url: URL) -> (() -> Void)? {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else {
            log.error("录音草稿打不开，这次先跳过：\(String(cString: strerror(errno)), privacy: .public)")
            return nil
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            log.notice("录音草稿被占用，这次先跳过")
            close(fd)
            return nil
        }
        return { unlockAndClose(fd) }
    }

    /// Touched on the queue only.
    private final class Draft: RecordingDraft, @unchecked Sendable {
        private let queue: DispatchQueue
        private var handle: FileHandle?
        private var wav: URL?
        private var json: URL?
        private var rate = 0
        private var failed = false
        private var discarded = false

        init(queue: DispatchQueue) { self.queue = queue }

        deinit { release() }

        /// The one place a draft's file is let go: unlock, then close.
        private func release() {
            guard let handle else { return }
            self.handle = nil
            flock(handle.fileDescriptor, LOCK_UN)
            try? handle.close()
        }

        func append(_ recording: Recording) {
            queue.async { [self] in write(recording) }
        }

        func discard() {
            queue.async { [self] in
                discarded = true
                release()
                if let wav { removeLogged(wav) }
                if let json { removeLogged(json) }
            }
        }

        func open(in directory: URL, info: DraftInfo) {
            guard !discarded else { return }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyyMMdd-HHmmss"
                let name = "\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(8))"
                let wav = directory.appendingPathComponent("\(name).wav")
                let json = directory.appendingPathComponent("\(name).json")
                // The WAV first: a sidecar always has a WAV, so a lone sidecar is a leftover.
                guard FileManager.default.createFile(atPath: wav.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
                self.wav = wav
                self.json = json
                let fd = Darwin.open(wav.path, O_WRONLY | O_CLOEXEC)
                guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                self.handle = handle
                guard flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileLocking) }
                // The rate is not known yet; it is filled in with the first samples.
                try handle.write(contentsOf: wavHeader(sampleRate: 16000, riffSize: .max, dataSize: .max))
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                try encoder.encode(info).write(to: json)
            } catch {
                fail(error)
            }
        }

        private func write(_ recording: Recording) {
            guard !failed, !discarded, let handle, !recording.samples.isEmpty else { return }
            do {
                var samples = recording.samples
                if rate == 0 {
                    rate = recording.sampleRate
                    try handle.seek(toOffset: 24)  // sample rate and byte rate
                    try handle.write(contentsOf: wavHeader(sampleRate: rate, riffSize: .max, dataSize: .max).subdata(in: 24..<32))
                    try handle.seekToEnd()
                } else if recording.sampleRate != rate {
                    samples = resample(samples, from: recording.sampleRate, to: rate)
                }
                try handle.write(contentsOf: pcm16Data(samples))
                try handle.synchronize()
            } catch {
                fail(error)
            }
        }

        /// Logged once; this recording's draft stops here and nothing else changes.
        private func fail(_ error: any Error) {
            guard !failed else { return }
            failed = true
            log.error("录音草稿写入失败，这一段不再写草稿：\(error.localizedDescription, privacy: .public)")
            release()
        }
    }
}
