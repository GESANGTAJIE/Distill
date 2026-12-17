import DistillCore
import Foundation
import Testing

@testable import DistillSpeech

@Suite struct SenseVoiceTranscriberTests {
    private func modelDir(model: Data?, tokens: Data? = Data("a 0\n".utf8)) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("distill-speech-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let model { try model.write(to: dir.appendingPathComponent("model.int8.onnx")) }
        if let tokens { try tokens.write(to: dir.appendingPathComponent("tokens.txt")) }
        return dir
    }

    @Test func nameMatchesThePythonVersion() {
        let t = SenseVoiceTranscriber(config: SpeechConfig(modelDir: URL(fileURLWithPath: "/nonexistent"), vadModel: nil))
        #expect(t.name == "sensevoice")
    }

    /// Files that exist but are cut off to a few bytes: the Swift wrapper of sherpa-onnx would fatalError here.
    @Test func truncatedModelThrowsInsteadOfCrashing() async throws {
        let dir = try modelDir(model: Data([0x08, 0x07, 0x12]))
        defer { try? FileManager.default.removeItem(at: dir) }
        let t = SenseVoiceTranscriber(config: SpeechConfig(modelDir: dir, vadModel: nil))
        await #expect(throws: SpeechError.self) { try await t.load() }
        // The same through the Transcriber interface, with real-looking audio.
        let audio = (0..<16000).map { Float(sin(Double($0) / 20)) * 0.3 }
        await #expect(throws: SpeechError.self) { try await t.transcribe(audio, settings: SpeechSettings()) }
    }

    @Test func emptyModelFileThrows() async throws {
        let dir = try modelDir(model: Data())
        defer { try? FileManager.default.removeItem(at: dir) }
        let t = SenseVoiceTranscriber(config: SpeechConfig(modelDir: dir, vadModel: nil))
        await #expect(throws: SpeechError.self) { try await t.load() }
    }

    @Test func missingFilesAreNamed() async throws {
        let dir = try modelDir(model: nil, tokens: nil)
        defer { try? FileManager.default.removeItem(at: dir) }
        let t = SenseVoiceTranscriber(config: SpeechConfig(modelDir: dir, vadModel: nil))
        do {
            try await t.load()
            Issue.record("应该抛错")
        } catch let error as SpeechError {
            #expect(error.localizedDescription.contains("model.onnx"))
        }
    }

    /// `reload()` reads the files as they are now: the first call finds nothing, the second finds broken files.
    @Test func reloadLooksAtTheFilesAgain() async throws {
        let dir = try modelDir(model: nil, tokens: nil)
        defer { try? FileManager.default.removeItem(at: dir) }
        let t = SenseVoiceTranscriber(config: SpeechConfig(modelDir: dir, vadModel: nil))
        do {
            try await t.reload()
            Issue.record("应该抛错")
        } catch let error as SpeechError {
            #expect(error.localizedDescription.hasPrefix("找不到语音模型文件"))
        }
        try Data([0x08, 0x07, 0x12]).write(to: dir.appendingPathComponent("model.int8.onnx"))
        try Data("a 0\n".utf8).write(to: dir.appendingPathComponent("tokens.txt"))
        do {
            try await t.reload()
            Issue.record("应该抛错")
        } catch let error as SpeechError {
            #expect(error.localizedDescription.hasPrefix("语音模型无法加载"))
        }
    }

    @Test func errorsAreChinese() {
        #expect(SpeechError.modelLoadFailed("识别模型").localizedDescription.contains("重新下载"))
        #expect(SpeechError.missingFile("tokens.txt").localizedDescription == "找不到语音模型文件：tokens.txt")
    }
}
