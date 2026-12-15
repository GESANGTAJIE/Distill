import Foundation

/// When old recordings are deleted (N14): at launch, and when a dictation ends and the last clean-up is more than a
/// day old. No timer. A new retention starts the 24 hours again, which leaves time to change one's mind. 0 days never
/// deletes. What is deleted is `run`'s business; this only decides when.
@MainActor
public final class AudioPruner {
    public nonisolated static let interval: TimeInterval = 24 * 3600

    private let days: @MainActor () -> Int
    private let now: @MainActor () -> Date
    private let run: @MainActor (Int) -> Void
    private var lastDays: Int
    /// When the 24 hours began: the last clean-up, or the last change of the retention.
    private var since: Date?

    public init(days: @escaping @MainActor () -> Int, now: @escaping @MainActor () -> Date = { Date() }, run: @escaping @MainActor (Int) -> Void) {
        self.days = days
        self.now = now
        self.run = run
        lastDays = days()
    }

    /// The app started: clean up now.
    public func launch() { cleanUp() }

    /// A dictation ended: clean up when it is time.
    public func dictationEnded() {
        retentionMayHaveChanged()
        if days() > 0, since.map({ now().timeIntervalSince($0) >= Self.interval }) ?? true { cleanUp() }
    }

    /// Call whenever the settings change: the 24 hours start from the moment the retention changed.
    public func retentionMayHaveChanged() {
        let current = days()
        if current != lastDays {
            lastDays = current
            since = now()
        }
    }

    private func cleanUp() {
        since = now()
        run(days())
    }
}
