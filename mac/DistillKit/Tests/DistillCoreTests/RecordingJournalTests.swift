import Foundation
import Testing

@testable import DistillCore

private let info = DraftInfo(
    record: DiagnosticRecord(
        time: "2026-12-14T10:00:01+08:00", targetBundleID: "com.example.chat", mode: "pyramid", outcome: .cancelled),
    appName: "Chat")

private func tone(_ count: Int, _ value: Float = 0.25) -> [Float] { [Float](repeating: value, count: count) }

private func files(_ directory: URL, _ ext: String) -> [URL] {
    ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.pathExtension == ext }
}

@Suite struct WAVGrowingTests {
    @Test func aHeaderWithTheMaximumSizeReadsAsFarAsTheDataGoes() throws {
        var data = wavHeader(sampleRate: 16000, riffSize: .max, dataSize: .max)
        data.append(pcm16Data(tone(100)))
        let parsed = try parseWAV(data)
        #expect(parsed.sampleRate == 16000 && parsed.samples.count == 100)
        #expect(abs(parsed.samples[0] - 0.25) < 0.001)
    }

    @Test func anOddTrailingByteIsDropped() throws {
        var data = wavHeader(sampleRate: 16000, riffSize: .max, dataSize: .max)
        data.append(pcm16Data(tone(10)))
        data.append(0x7f)  // half of the next sample
        #expect(try parseWAV(data).samples.count == 10)
    }

    @Test func encodingStaysTheSame() throws {
        let samples: [Float] = [0, 1, -1, 0.5, 2, -3]
        let parsed = try parseWAV(encodeWAV(samples, sampleRate: 22050))
        #expect(parsed.sampleRate == 22050 && parsed.samples.count == 6)
        #expect(abs(parsed.samples[1] - 32767 / 32768.0) < 1e-6 && abs(parsed.samples[2] + 32767 / 32768.0) < 1e-6)
        #expect(encodeWAV(samples, sampleRate: 22050).count == 44 + 12)
    }
}

@Suite struct RecordingJournalTests {
    private func makeJournal() throws -> (FileRecordingJournal, URL) {
        let directory = try makeTempDirectory()
        return (FileRecordingJournal(directory: directory.appendingPathComponent("recording")), directory)
    }

    @Test func whatWasWrittenCanBeReadAtAnyMomentWithoutDiscard() throws {
        let (journal, root) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("recording")
        let draft = journal.begin(info)
        draft.append(Recording(samples: tone(16000), sampleRate: 16000))
        journal.flush()
        // Read while the writer is still open: the file is complete as far as it goes.
        let live = try parseWAV(Data(contentsOf: #require(files(directory, "wav").first)))
        #expect(live.sampleRate == 16000 && live.samples.count == 16000)
        draft.append(Recording(samples: tone(8000, 0.5), sampleRate: 16000))
        journal.flush()
        #expect(try parseWAV(Data(contentsOf: #require(files(directory, "wav").first))).samples.count == 24000)
    }

    @Test func aCrashLeavesTheSamplesAndTheSidecarForTheNextLaunch() throws {
        let (journal, root) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: root) }
        var draft: (any RecordingDraft)? = journal.begin(info)
        draft?.append(Recording(samples: tone(16000), sampleRate: 16000))
        draft?.append(Recording(samples: tone(4000, 0.5), sampleRate: 16000))
        journal.flush()
        draft = nil  // the process goes away: no discard

        let next = FileRecordingJournal(directory: root.appendingPathComponent("recording"))
        let found = next.pending()
        #expect(found.count == 1)
        #expect(found[0].recording.sampleRate == 16000 && found[0].recording.samples.count == 20000)
        #expect(abs(found[0].recording.samples[19999] - 0.5) < 0.001)
        #expect(found[0].info == info)
        found[0].remove()
        #expect(next.pending().isEmpty && files(root.appendingPathComponent("recording"), "json").isEmpty)
    }

    @Test func theSidecarHoldsNoSpokenContent() throws {
        let (journal, root) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = journal.begin(info)
        draft.append(Recording(samples: tone(100), sampleRate: 16000))
        journal.flush()
        let json = try String(contentsOf: #require(files(root.appendingPathComponent("recording"), "json").first), encoding: .utf8)
        for key in ["time", "targetBundleID", "mode", "outcome", "appName"] { #expect(json.contains("\"\(key)\"")) }
        for key in ["rawText", "raw_text", "text", "samples"] { #expect(!json.contains("\"\(key)\"")) }
    }

    @Test func laterChunksAtAnotherRateAreConvertedToTheFirstRate() throws {
        let (journal, root) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: root) }
        var draft: (any RecordingDraft)? = journal.begin(info)
        draft?.append(Recording(samples: tone(16000), sampleRate: 16000))
        draft?.append(Recording(samples: tone(48000, 0.5), sampleRate: 48000))  // one second from another device
        draft?.append(Recording(samples: tone(16000), sampleRate: 16000))
        journal.flush()
        draft = nil
        let found = try #require(journal.pending().first).recording
        #expect(found.sampleRate == 16000 && found.samples.count == 48000)
        #expect(abs(found.samples[16000 + 8000] - 0.5) < 0.01)
    }

    @Test func theRateOfTheFirstChunkIsTheRateOfTheFile() throws {
        let (journal, root) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: root) }
        var draft: (any RecordingDraft)? = journal.begin(info)
        draft?.append(Recording(samples: tone(4800), sampleRate: 48000))
        journal.flush()
        draft = nil
        let found = try #require(journal.pending().first).recording
        #expect(found.sampleRate == 48000 && found.samples.count == 4800)
    }

    @Test func aDraftThatIsStillOpenIsLeftAlone() throws {
        let (journal, root) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: root) }
        var draft: (any RecordingDraft)? = journal.begin(info)
        draft?.append(Recording(samples: tone(16000), sampleRate: 16000))
        journal.flush()
        // Another process (a debug build) scans while this one is recording.
        let other = FileRecordingJournal(directory: root.appendingPathComponent("recording"))
        #expect(other.pending().isEmpty)
        #expect(files(root.appendingPathComponent("recording"), "wav").count == 1)
        draft = nil
        journal.flush()
        #expect(other.pending().count == 1)
    }

    /// B-004: a child process started on another thread holds the open file for a moment. Without unlocking before the
    /// close, `pending()` finds the finished draft still locked and skips it.
    @Test func aFinishedDraftIsFoundEvenWhileOtherThreadsStartProcesses() async throws {
        let (journal, root) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: root) }
        let spawner = Task.detached {
            while !Task.isCancelled {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
                try? process.run()
                process.waitUntilExit()
            }
        }
        defer { spawner.cancel() }
        for round in 0..<400 {
            var draft: (any RecordingDraft)? = journal.begin(info)
            draft?.append(Recording(samples: tone(1600), sampleRate: 16000))
            journal.flush()
            draft = nil
            journal.flush()
            let found = journal.pending()
            #expect(found.count == 1, "round \(round)")
            guard let one = found.first else { return }
            one.remove()
        }
    }

    @Test func discardRemovesBothFilesAndLaterAppendsAreIgnored() throws {
        let (journal, root) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("recording")
        let draft = journal.begin(info)
        draft.append(Recording(samples: tone(16000), sampleRate: 16000))
        draft.discard()
        draft.append(Recording(samples: tone(16000), sampleRate: 16000))
        journal.flush()
        #expect(files(directory, "wav").isEmpty && files(directory, "json").isEmpty)
    }

    @Test func severalDraftsLiveSideBySide() throws {
        let (journal, root) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = journal.begin(info)
        let second = journal.begin(info)
        first.append(Recording(samples: tone(1000), sampleRate: 16000))
        second.append(Recording(samples: tone(2000), sampleRate: 16000))
        first.discard()
        journal.flush()
        let directory = root.appendingPathComponent("recording")
        #expect(files(directory, "wav").count == 1)
        #expect(try parseWAV(Data(contentsOf: #require(files(directory, "wav").first))).samples.count == 2000)
    }

    @Test func anEmptyDraftIsDeletedWhenFound() throws {
        let (journal, root) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: root) }
        var draft: (any RecordingDraft)? = journal.begin(info)  // nothing was ever appended
        journal.flush()
        draft = nil
        #expect(journal.pending().isEmpty)
        #expect(files(root.appendingPathComponent("recording"), "wav").isEmpty)
        #expect(files(root.appendingPathComponent("recording"), "json").isEmpty)
    }

    @Test func aDraftWithoutASidecarIsStillFound() throws {
        let (journal, root) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: root) }
        var draft: (any RecordingDraft)? = journal.begin(info)
        draft?.append(Recording(samples: tone(16000), sampleRate: 16000))
        journal.flush()
        draft = nil
        for json in files(root.appendingPathComponent("recording"), "json") { try FileManager.default.removeItem(at: json) }
        let found = journal.pending()
        #expect(found.count == 1 && found[0].info == nil && found[0].recording.samples.count == 16000)
    }

    @Test func aFileThatCannotBeReadOrParsedIsKeptNotDeleted() throws {
        let (journal, root) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("recording")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Content behind a header that cannot be understood.
        let broken = directory.appendingPathComponent("broken.wav")
        try Data(repeating: 0x41, count: 4000).write(to: broken)
        // A real draft that cannot be read right now.
        let locked = directory.appendingPathComponent("locked.wav")
        try encodeWAV(tone(1000), sampleRate: 16000).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }
        // A file with nothing in it is the only thing that goes.
        try Data().write(to: directory.appendingPathComponent("empty.wav"))
        #expect(journal.pending().isEmpty)
        #expect(FileManager.default.fileExists(atPath: broken.path) && FileManager.default.fileExists(atPath: locked.path))
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("empty.wav").path))
    }

    @Test func aLeftoverSidecarWithoutAWAVIsRemoved() throws {
        let (journal, root) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("recording")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: directory.appendingPathComponent("x.json"))
        #expect(journal.pending().isEmpty && files(directory, "json").isEmpty)
    }

    @Test func aFolderThatCannotBeMadeStopsOnlyThatDraft() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let blocker = root.appendingPathComponent("blocked")
        try Data("x".utf8).write(to: blocker)
        let journal = FileRecordingJournal(directory: blocker.appendingPathComponent("recording"))
        let draft = journal.begin(info)
        draft.append(Recording(samples: tone(16000), sampleRate: 16000))
        draft.append(Recording(samples: tone(16000), sampleRate: 16000))
        draft.discard()
        journal.flush()
        #expect(journal.pending().isEmpty)
    }
}
