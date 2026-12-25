import Foundation

/// design.md section 17 N2: tells the user the microphone seems silent. It only warns; whether to
/// recognise is decided by the peak level when recording stops.
public struct SilenceDetector: Sendable, Equatable {
    public static let threshold: Float = 0.02
    public static let ignoredHead: TimeInterval = 0.6
    public static let leadingLimit: TimeInterval = 3
    public static let afterSpeechLimit: TimeInterval = 10

    /// At or above this (about -46 dBFS) a voice is loud enough: quiet recordings are made louder before recognition
    /// (N26), and only below it do the mistakes grow (docs/plans/0014).
    public static let clearLevel: Float = 0.04

    public private(set) var isSilent = false
    /// Something is heard, but nearly all of it is too quiet (N27).
    public private(set) var isFaint = false
    private var heardCount = 0
    private var clearCount = 0
    private var origin: TimeInterval
    private var quietSince: TimeInterval?
    private var hasSpoken = false

    /// `at` is the recording clock (seconds) when counting starts.
    public init(at start: TimeInterval = 0) { origin = start }

    /// Counting starts over after a microphone switch: the new device gets its own chance.
    public mutating func restart(at time: TimeInterval) {
        self = SilenceDetector(at: time)
    }

    /// Feed the smoothed level (RMS x 8) with the recording clock. Returns whether the state is "silent".
    @discardableResult
    public mutating func update(level: Float, at time: TimeInterval) -> Bool {
        // The start sound plays in the first 0.6 s and can leak into the microphone.
        if time - origin < Self.ignoredHead { return isSilent }
        if level >= Self.threshold {
            hasSpoken = true
            quietSince = nil
            isSilent = false
            // Judged after 3 seconds of sound (one update every 0.1 s).
            heardCount += 1
            if level >= Self.clearLevel { clearCount += 1 }
            isFaint = heardCount >= 30 && clearCount * 10 < heardCount
            return false
        }
        // Before any speech the quiet stretch has lasted since the head ended, whenever we first look.
        let since = quietSince ?? (hasSpoken ? time : origin + Self.ignoredHead)
        quietSince = since
        let limit = hasSpoken ? Self.afterSpeechLimit : Self.leadingLimit
        if time - since >= limit { isSilent = true }
        return isSilent
    }
}
