import Foundation
import os

private let log = Logger(subsystem: "app.distill", category: "history")

/// Records the user deleted that are still within the six seconds in which that can be undone. Owned by the app, not
/// by the window: they are gone from the menu, the home page and the history page at once, and are really deleted
/// when the time is up, the window is closed or the app quits.
@MainActor
public final class PendingDeletions {
    public static let undoSeconds: TimeInterval = 6

    /// Runs `fire` once after the given seconds and returns what cancels it. Replaced by a hand-driven one in tests.
    public typealias Schedule = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> @MainActor () -> Void

    public static let realSchedule: Schedule = { seconds, fire in
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { fire() }
        }
        return { task.cancel() }
    }

    private let store: HistoryStore
    private let schedule: Schedule
    private var cancelTimer: (@MainActor () -> Void)?
    private var committing: Set<Int64> = []
    private var commitTask: Task<Void, Never>?

    /// In the order they were deleted.
    public private(set) var waiting: [Int64] = []
    /// Called when the set of hidden records changed, so every place that lists the history reads it again.
    public var onChange: @MainActor () -> Void = {}
    /// Called with the records that could not be deleted, and why. They show up in the lists again.
    public var onKept: @MainActor ([Int64: String]) -> Void = { _ in }

    public init(store: HistoryStore, schedule: @escaping Schedule = PendingDeletions.realSchedule) {
        self.store = store
        self.schedule = schedule
    }

    /// Not shown anywhere: waiting for the undo time to pass, or being deleted right now.
    public var hidden: Set<Int64> { Set(waiting).union(committing) }

    /// Starts (or restarts: the six seconds count from the last delete) the countdown for one more record.
    public func add(_ id: Int64) {
        guard !hidden.contains(id) else { return }
        waiting.append(id)
        cancelTimer?()
        cancelTimer = schedule(Self.undoSeconds) { [weak self] in self?.expire() }
        onChange()
    }

    /// Brings every waiting record back, in the order they were deleted.
    @discardableResult
    public func undo() -> [Int64] {
        let restored = waiting
        guard !restored.isEmpty else { return [] }
        cancelTimer?()
        cancelTimer = nil
        waiting = []
        onChange()
        return restored
    }

    private func expire() {
        commitTask = Task { await commit() }
    }

    /// Deletes what is waiting, without blocking. The records stay hidden until it is done.
    public func commit() async {
        let ids = waiting
        guard !ids.isEmpty else { return }
        cancelTimer?()
        cancelTimer = nil
        waiting = []
        committing.formUnion(ids)
        onChange()  // the undo bar goes now, not when the (possibly slow) deletion is done
        let report = await store.delete(ids)
        committing.subtract(ids)
        finish(report)
    }

    /// Deletes what is waiting and blocks until it is done, for the moment the app quits.
    public func commitNow() {
        let ids = Array(hidden).sorted()
        guard !ids.isEmpty else { return }
        cancelTimer?()
        cancelTimer = nil
        waiting = []
        committing = []
        finish(store.deleteNow(ids))
    }

    /// Returns once a deletion that the timer started is done.
    public func idle() async {
        await commitTask?.value
    }

    private func finish(_ report: HistoryStore.DeletionReport) {
        log.info("deleted \(report.removed.count) records, kept \(report.kept.count)")
        if !report.kept.isEmpty { onKept(report.kept) }
        onChange()
    }
}
