import CryptoKit
import Foundation
import Testing

@testable import DistillCore

/// A models directory in the temporary folder with a tiny fake manifest. Never the real data folder.
struct FakeModels {
    let directory: URL
    let model: Data
    let tokens = Data("a 0\nb 1\n".utf8)

    init(model: Data = Data("fake model bytes".utf8)) {
        self.model = model
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("distill-models-\(UUID().uuidString)")
    }

    static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    var manifest: [SpeechModelFile] {
        [
            SpeechModelFile(path: "sensevoice/model.int8.onnx", size: Int64(model.count), sha256: Self.sha(model)),
            SpeechModelFile(path: "sensevoice/tokens.txt", size: Int64(tokens.count), sha256: Self.sha(tokens)),
        ]
    }

    var files: SpeechModelFiles { SpeechModelFiles(directory: directory, manifest: manifest) }

    func place(_ file: SpeechModelFile, _ data: Data) throws {
        let url = directory.appendingPathComponent(file.path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    func placeBoth() throws {
        try place(manifest[0], model)
        try place(manifest[1], tokens)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

@Suite struct SpeechModelTests {
    @Test func theFingerprintChangesWithSizeTimeAndPresenceOnly() throws {
        let models = FakeModels()
        defer { models.remove() }
        let files = models.files
        let empty = files.fingerprint()
        try models.placeBoth()
        let placed = files.fingerprint()
        #expect(placed != empty)
        #expect(files.fingerprint() == placed)
        let url = files.url(for: models.manifest[1])
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: url.path)
        let touched = files.fingerprint()
        #expect(touched != placed)
        try Data("longer tokens file\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: url.path)
        #expect(files.fingerprint() != touched)
        try FileManager.default.removeItem(at: url)
        #expect(files.fingerprint() != touched)
        #expect(SpeechModelFiles(directory: models.directory.appendingPathComponent("none"), manifest: models.manifest).fingerprint() == empty)
    }

    @Test func theManifestHoldsTheTwoOfficialFilesAndTheBundledVAD() {
        let files = SpeechModelFile.standard
        #expect(files.map(\.path) == ["sensevoice/model.int8.onnx", "sensevoice/tokens.txt"])
        #expect(files.map(\.size) == [239_233_841, 315_894])
        #expect(files[0].sha256 == "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51")
        #expect(files[1].sha256 == "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc")
        #expect(SpeechModelFile.bundledVAD.size == 643_854)
        #expect(SpeechModelFile.bundledVAD.sha256 == "9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6")
        #expect(SpeechModelFiles(directory: URL(fileURLWithPath: "/nonexistent")).totalSize == 239_549_735)
    }

    @Test func sourcesArePinnedToOneCommitAndTheMirrorComesSecond() {
        let sources = SpeechModelSource.standard
        #expect(sources.map(\.host) == ["huggingface.co", "hf-mirror.com"])
        let commit = "2365baeacb507f821a0c8120fcee3d484dba7a07"
        let tokens = SpeechModelFile.standard[1]
        #expect(
            sources[0].url(for: tokens).absoluteString
                == "https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/\(commit)/tokens.txt")
        #expect(sources[1].url(for: tokens).host == "hf-mirror.com" && sources[1].url(for: tokens).path.contains(commit))
    }

    @Test func missingOrWrongSizedFilesFailTheQuickCheck() throws {
        let models = FakeModels()
        defer { models.remove() }
        #expect(models.files.quickCheck() == .missing)
        try models.place(models.manifest[0], models.model)
        #expect(models.files.quickCheck() == .missing)
        try models.place(models.manifest[1], Data("short".utf8))
        #expect(models.files.quickCheck() == .missing)
    }

    @Test func rightSizesWithoutAStampNeedVerificationAndVerifyingWritesTheStamp() async throws {
        let models = FakeModels()
        defer { models.remove() }
        try models.placeBoth()
        #expect(models.files.quickCheck() == .needsVerification)
        #expect(await models.files.verify() == .ready)
        #expect(models.files.quickCheck() == .trusted)
        let data = try Data(contentsOf: models.directory.appendingPathComponent(".verified.json"))
        let stamp = try #require(try JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
        #expect(Set(stamp.keys) == ["sensevoice/model.int8.onnx", "sensevoice/tokens.txt"])
        let model = try #require(stamp["sensevoice/model.int8.onnx"])
        #expect(model["sha256"] as? String == models.manifest[0].sha256 && model["size"] as? Int == models.model.count)
    }

    @Test func aChangedModificationTimeMakesTheStampStaleAndTheHashIsComputedAgain() async throws {
        let models = FakeModels()
        defer { models.remove() }
        try models.placeBoth()
        _ = await models.files.verify()
        let url = models.directory.appendingPathComponent(models.manifest[0].path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -5000)], ofItemAtPath: url.path)
        #expect(models.files.quickCheck() == .needsVerification)
        #expect(await models.files.verify() == .ready)
        #expect(models.files.quickCheck() == .trusted)
    }

    @Test func rightSizeWrongBytesIsAMismatchAndKeepsNoStamp() async throws {
        let models = FakeModels()
        defer { models.remove() }
        try models.placeBoth()
        try models.place(models.manifest[0], Data(repeating: 0x41, count: models.model.count))
        #expect(await models.files.verify() == .mismatch)
        #expect(models.files.quickCheck(models.manifest[0]) == .needsVerification)
        #expect(models.files.quickCheck() == .needsVerification)
    }

    @Test func verifyReportsMissingFilesWithoutHashing() async {
        let models = FakeModels()
        #expect(await models.files.verify() == .missing)
    }

    /// 5.5 MB: more than five reads of one megabyte, and the result must equal the one-shot hash.
    @Test func theStreamingHashEqualsTheOneShotHash() throws {
        let models = FakeModels()
        defer { models.remove() }
        try FileManager.default.createDirectory(at: models.directory, withIntermediateDirectories: true)
        let data = Data((0..<5_500_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let url = models.directory.appendingPathComponent("big.bin")
        try data.write(to: url)
        #expect(try SpeechModelFiles.sha256(of: url) == FakeModels.sha(data))
    }

    @Test func onlyMissingAndUnloadableBlockRecording() {
        #expect(SpeechModelStatus.missing.blocksRecording && SpeechModelStatus.unloadable("x").blocksRecording)
        #expect(!SpeechModelStatus.checking.blocksRecording && !SpeechModelStatus.ready.blocksRecording)
        #expect(!SpeechModelStatus.mismatch.blocksRecording)
    }
}

@Suite struct BundledFileSizeTests {
    @Test func onlyARegularFileOfTheListedSizePasses() throws {
        let fake = FakeModels()
        defer { fake.remove() }
        try fake.placeBoth()
        let file = fake.manifest[1]
        #expect(file.hasRightSize(at: fake.directory.appendingPathComponent(file.path)))
        #expect(!file.hasRightSize(at: fake.directory.appendingPathComponent("sensevoice/model.int8.onnx")))
        #expect(!file.hasRightSize(at: fake.directory.appendingPathComponent("absent.bin")))
        #expect(!file.hasRightSize(at: fake.directory))
    }
}
