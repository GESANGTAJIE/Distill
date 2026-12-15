import Foundation

/// Plays a saved recording. The real one (AVAudioPlayer) lives in DistillSystem; the page logic only sees this.
@MainActor
public protocol RecordingPlayer: AnyObject {
    var isPlaying: Bool { get }
    /// Seconds played so far.
    var elapsed: TimeInterval { get }
    var duration: TimeInterval { get }
    /// Starts playing from the beginning; throws when the file cannot be played.
    func play(_ file: URL) throws
    /// Stops at once. Does nothing when nothing is playing.
    func stop()
}
