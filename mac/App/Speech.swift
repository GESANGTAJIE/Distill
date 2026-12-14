import DistillSpeech
import Foundation

/// Shared recogniser over the models the Python version already downloaded (read only).
enum SpeechProvider {
    static let transcriber: SenseVoiceTranscriber = {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Distill/models")
        return SenseVoiceTranscriber(
            config: SpeechConfig(
                modelDir: root.appendingPathComponent("sensevoice"),
                vadModel: root.appendingPathComponent("silero_vad.onnx")))
    }()
}
