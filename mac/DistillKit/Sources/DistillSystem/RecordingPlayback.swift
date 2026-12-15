import AVFoundation
import DistillCore
import Foundation
import os

private let log = Logger(subsystem: "app.distill", category: "playback")

/// Plays a saved recording with AVAudioPlayer. One at a time: a new `play` replaces the old one.
@MainActor
public final class AVRecordingPlayer: RecordingPlayer {
    private var player: AVAudioPlayer?

    public init() {}

    public var isPlaying: Bool { player?.isPlaying == true }
    public var elapsed: TimeInterval { player?.currentTime ?? 0 }
    public var duration: TimeInterval { player?.duration ?? 0 }

    public func play(_ file: URL) throws {
        stop()
        let next = try AVAudioPlayer(contentsOf: file)
        guard next.play() else { throw PlaybackError.couldNotStart }
        log.info("playing a recording, \(next.duration, format: .fixed(precision: 1)) s")
        player = next
    }

    public func stop() {
        player?.stop()
        player = nil
    }

    public enum PlaybackError: Error, LocalizedError {
        case couldNotStart

        public var errorDescription: String? { "系统没有让它开始播放，请看看声音输出" }
    }
}
