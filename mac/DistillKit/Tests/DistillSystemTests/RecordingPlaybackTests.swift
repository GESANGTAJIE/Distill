import Foundation
import Testing

@testable import DistillSystem

@MainActor @Suite struct RecordingPlaybackTests {
    private func temporaryFile(_ name: String, _ bytes: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("distill-playback-\(UUID().uuidString)-\(name)")
        try bytes.write(to: url)
        return url
    }

    @Test func aMissingFileThrowsAndNothingPlays() {
        let player = AVRecordingPlayer()
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID().uuidString).wav")
        #expect(throws: (any Error).self) { try player.play(missing) }
        #expect(!player.isPlaying && player.elapsed == 0 && player.duration == 0)
    }

    @Test func aFileThatIsNotAudioThrows() throws {
        let file = try temporaryFile("bad.wav", Data("not audio at all".utf8))
        defer { try? FileManager.default.removeItem(at: file) }
        let player = AVRecordingPlayer()
        #expect(throws: (any Error).self) { try player.play(file) }
        #expect(!player.isPlaying)
    }

    @Test func stoppingWhenNothingPlaysIsHarmless() {
        let player = AVRecordingPlayer()
        player.stop()
        player.stop()
        #expect(!player.isPlaying)
    }
}
