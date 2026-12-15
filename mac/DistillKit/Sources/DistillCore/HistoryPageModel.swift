import Foundation
import Observation
import os

private let log = Logger(subsystem: "app.distill", category: "history-page")

/// What the history page needs from the app: the database, and the two jobs the app owns so that closing the window
/// does not interrupt them.
@MainActor
public struct HistoryServices {
    public let store: HistoryStore
    public let pending: PendingDeletions
    public let repolisher: Repolisher

    public init(store: HistoryStore, pending: PendingDeletions, repolisher: Repolisher) {
        self.store = store
        self.pending = pending
        self.repolisher = repolisher
    }
}

/// The state and the rules of the history page: the list, the search, the chosen record, playing, deleting and
/// organising again. Belongs to the window: closing the window clears all of it. The views only show it.
@MainActor @Observable
public final class HistoryPageModel {
    public enum Load: Sendable, Equatable {
        case loading
        case loaded
        case failed(String)
    }

    /// The list shows this many records; "load more" adds this many again.
    public static let pageSize = 200
    public static let searchDelay = Duration.milliseconds(150)

    public private(set) var load = Load.loading
    public private(set) var records: [HistoryRecord] = []
    public private(set) var query = ""
    public private(set) var selectedID: Int64?
    /// The chosen record, read by its id: it need not be among the loaded ones (opened from the overlay).
    public private(set) var selected: HistoryRecord?
    public private(set) var showsRaw = false
    /// The moment "today" is counted from; read again with every load, so a window left open past midnight is right.
    public private(set) var now = Date()
    public private(set) var playing: HistoryDetail.Playback?
    public private(set) var playbackError: String?
    /// Why a deletion did not happen; gone when another record is chosen.
    public private(set) var deletionNotice: String?
    /// What the undo bar says; nil when nothing waits.
    public private(set) var undoBar: UndoBarContent?
    /// The records deleted from this page and still waiting, kept to say which one it was (they are hidden from every list).
    @ObservationIgnored private var deletedRecords: [Int64: HistoryRecord] = [:]

    @ObservationIgnored private let services: HistoryServices?
    @ObservationIgnored private let failure: String?
    @ObservationIgnored private let player: any RecordingPlayer
    @ObservationIgnored private let isRecording: @MainActor () -> Bool
    @ObservationIgnored private let copyToPasteboard: @MainActor (String) -> Void
    @ObservationIgnored private let searchDelay: Duration
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var limit = HistoryPageModel.pageSize
    @ObservationIgnored private var hasAudio = false
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?

    /// `services` is nil when the database could not be opened; `failure` then says why.
    public init(
        services: HistoryServices?, failure: String?, player: any RecordingPlayer, isRecording: @escaping @MainActor () -> Bool = { false },
        copy: @escaping @MainActor (String) -> Void,
        searchDelay: Duration = HistoryPageModel.searchDelay, calendar: Calendar = .current
    ) {
        self.services = services
        self.failure = failure
        self.player = player
        self.isRecording = isRecording
        copyToPasteboard = copy
        self.searchDelay = searchDelay
        self.calendar = calendar
    }

    // MARK: What the views show

    public var list: HistoryListContent {
        HistoryListContent.make(load: load, records: records, query: query, now: now, calendar: calendar)
    }

    public var detail: HistoryDetail? {
        guard let record = selected, let id = record.id else { return nil }
        return HistoryDetail.make(
            HistoryDetail.Input(
                record: record, showsRaw: showsRaw, hasAudio: hasAudio, isRepolishing: services?.repolisher.running.contains(id) == true,
                repolishFailure: services?.repolisher.failures[id], playback: playing, playbackError: playbackError, isRecording: isRecording()))
    }

    public var canLoadMore: Bool { load == .loaded && !isLoading && records.count >= limit }

    /// True while nothing of the page is running: no read, no pending search, no playing.
    public var isIdle: Bool { loadTask == nil && searchTask == nil && ticker == nil && playing == nil }

    // MARK: Reading

    /// Reads the list again (the window came up, a dictation ended, something was deleted or organised). The newest
    /// answer wins: an older one that arrives late is dropped.
    @discardableResult
    public func reload() -> Task<Void, Never>? {
        guard let services else {
            load = .failed(failure ?? "历史库没有打开")
            return nil
        }
        generation += 1
        let mine = generation
        isLoading = true
        now = Date()
        let waiting = services.pending.waiting
        deletedRecords = deletedRecords.filter { waiting.contains($0.key) }
        undoBar = UndoBarContent.make(waiting: waiting.compactMap { deletedRecords[$0] }, calendar: calendar)
        let (query, limit, hidden) = (query, limit, services.pending.hidden)
        let task = Task {
            do {
                let rows = try await services.store.list(query: query, limit: limit, excluding: hidden)
                guard mine == generation else { return }
                records = rows
                load = .loaded
                await settleSelection(services)
            } catch {
                guard mine == generation else { return }
                log.error("reading the history failed: \(error.localizedDescription, privacy: .public)")
                load = .failed(error.localizedDescription)
            }
            if mine == generation {
                isLoading = false
                loadTask = nil
            }
        }
        loadTask = task
        return task
    }

    /// Keeps the chosen record up to date, picks the newest when nothing is chosen, and drops one that is gone.
    private func settleSelection(_ services: HistoryServices) async {
        let mine = generation
        if let id = selectedID {
            if services.pending.hidden.contains(id) {
                selectedID = nil
            } else if let record = records.first(where: { $0.id == id }) {
                selected = record
            } else {
                do {
                    let record = try await services.store.record(id: id)
                    guard mine == generation, selectedID == id else { return }
                    selected = record
                    if record == nil { selectedID = nil }
                } catch {
                    // Not the same as gone: keep what is chosen.
                    log.error("reading the chosen record failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        if selectedID == nil, let first = records.first {
            selectedID = first.id
            selected = first
            showsRaw = false
        }
        if selectedID == nil { selected = nil }
        hasAudio = selected.flatMap { services.store.playableAudio(of: $0) } != nil
    }

    /// Returns once the reads and the pending search that are under way are done.
    public func settled() async {
        await searchTask?.value
        await loadTask?.value
    }

    // MARK: Search

    /// Searches after the typing has stopped for a moment; an empty box shows everything at once.
    public func setQuery(_ text: String) {
        guard text != query else { return }
        query = text
        limit = Self.pageSize
        searchTask?.cancel()
        searchTask = nil
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            reload()
            return
        }
        let delay = searchDelay
        searchTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            searchTask = nil
            reload()
        }
    }

    public func clearQuery() { setQuery("") }

    public func loadMore() {
        guard canLoadMore else { return }
        limit += Self.pageSize
        reload()
    }

    // MARK: Choosing

    /// Chooses a record (nil: none). Stops playing, forgets what the old one said went wrong, and shows the polished text.
    public func select(_ id: Int64?) {
        guard id != selectedID else { return }
        stopPlayback()
        playbackError = nil
        deletionNotice = nil
        // Only what was said about the record being left is forgotten; another record's failure waits to be seen.
        if let old = selectedID { services?.repolisher.clearFailure(of: old) }
        showsRaw = false
        selectedID = id
        selected = records.first { $0.id == id }
        hasAudio = selected.flatMap { record in services?.store.playableAudio(of: record) } != nil
        // A record that is not among the loaded ones is read by its id.
        if id != nil, selected == nil { reload() }
    }

    /// The one way in from outside (the home page, the overlay): no search, this record chosen.
    public func open(recordID: Int64) {
        if !query.isEmpty {
            query = ""
            limit = Self.pageSize
            searchTask?.cancel()
            searchTask = nil
        }
        select(recordID)
        reload()
    }

    /// Up (-1) or down (+1) the list; nothing chosen yet goes to the first.
    public func move(by step: Int) {
        guard !records.isEmpty else { return }
        guard let index = records.firstIndex(where: { $0.id == selectedID }) else {
            select(records[0].id)
            return
        }
        select(records[min(max(index + step, 0), records.count - 1)].id)
    }

    public func showRaw(_ on: Bool) { showsRaw = on }

    // MARK: Actions on the chosen record

    public func copySelected() {
        guard let detail, detail.copy.isEnabled else { return }
        copyToPasteboard(detail.copyText)
    }

    public func repolish(as mode: PolishMode) {
        guard let id = selectedID, let services, detail?.repolish.isEnabled == true else { return }
        services.repolisher.start(id: id, mode: mode)
    }

    public func deleteSelected() {
        guard let services, let record = selected, let id = record.id, record.status != "processing" else { return }
        // The next one down takes its place; at the end of the list the one above.
        let index = records.firstIndex { $0.id == id }
        var next: Int64?
        if let index {
            next = records.indices.contains(index + 1) ? records[index + 1].id : (index > 0 ? records[index - 1].id : nil)
        }
        stopPlayback()
        deletedRecords[id] = record
        services.pending.add(id)
        records.removeAll { $0.id == id }
        select(next)
        reload()
    }

    public func undoDelete() {
        guard let services else { return }
        let restored = services.pending.undo()
        if let last = restored.last { select(last) }
        reload()
    }

    /// The app could not delete these; they are back in the list and the reason is shown.
    public func noteDeletionFailure(_ kept: [Int64: String]) {
        guard let reason = kept.sorted(by: { $0.key < $1.key }).first?.value else { return }
        deletionNotice = "没有删掉：\(reason)" + (kept.count > 1 ? "（共 \(kept.count) 条）" : "")
    }

    // MARK: Playing

    public func togglePlayback() {
        if playing != nil {
            stopPlayback()
            return
        }
        guard !isRecording(), let record = selected, let services, let file = services.store.playableAudio(of: record) else { return }
        do {
            try player.play(file)
        } catch {
            log.error("could not play a recording: \(error.localizedDescription, privacy: .public)")
            playbackError = error.localizedDescription
            return
        }
        playbackError = nil
        playing = HistoryDetail.Playback(elapsed: 0, duration: player.duration)
        ticker = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled { tick() }
            }
        }
    }

    /// Stops at once: another record was chosen, this one was deleted, recording began, the window closed.
    public func stopPlayback() {
        ticker?.cancel()
        ticker = nil
        if playing != nil || player.isPlaying { player.stop() }
        playing = nil
    }

    /// Reads the player's clock; the playing ends by itself when the recording does.
    public func tick() {
        guard playing != nil else { return }
        guard player.isPlaying else {
            stopPlayback()
            return
        }
        playing = HistoryDetail.Playback(elapsed: player.elapsed, duration: player.duration)
    }

    // MARK: Window

    /// The window closed: whatever it was doing stops and everything it showed is forgotten.
    public func windowClosed() {
        generation += 1
        loadTask?.cancel()
        loadTask = nil
        searchTask?.cancel()
        searchTask = nil
        isLoading = false
        stopPlayback()
        query = ""
        limit = Self.pageSize
        records = []
        selectedID = nil
        selected = nil
        showsRaw = false
        playbackError = nil
        deletionNotice = nil
        undoBar = nil
        deletedRecords = [:]
        load = .loading
    }
}
