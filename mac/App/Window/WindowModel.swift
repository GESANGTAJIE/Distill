import DistillCore
import Foundation
import Observation
import os

private let log = Logger(subsystem: "app.distill", category: "window")

/// What the window can make the rest of the app do.
struct WindowActions {
    var run: (Problem.Action) -> Void
    /// The same as pressing the hotkey once.
    var pressTrigger: () -> Void
    /// Changes the default mode the way the menu does (and checks the model service again).
    var setMode: (PolishMode) -> Void
    /// Permissions, Ollama, notifications, the model service and the devices: read again, so a notice goes away once
    /// the user has fixed what it said.
    var refreshSystem: () -> Void
    /// Puts text on the clipboard.
    var copy: @MainActor (String) -> Void
    /// The window was closed: whatever was deleted and is only waiting for its six seconds is deleted now.
    var windowClosed: () -> Void
    /// The microphone is open (starting or recording): playing a recording now would be recorded as well.
    var isRecording: @MainActor () -> Bool = { false }
}

enum WindowPage: Hashable {
    case home
    case history
}

/// The state behind the main window. Works the same for the real app and for `--window-demo`: the demo only hands it
/// a temporary settings store and history. While the window is closed it holds no task and reads nothing.
@MainActor @Observable
final class WindowModel {
    let settings: SettingsStore
    private(set) var page = WindowPage.home
    /// The history page: its list, search, chosen record, playing and deleting. Cleared when the window closes.
    let historyPage: HistoryPageModel
    /// Set by the menu's Find (and the keyboard): the history page puts the cursor in the search box and clears it.
    var wantsSearchFocus = false
    private(set) var historyLoad = HistoryLoad.loading
    /// The problem whose copy button was just pressed: it says "已复制" for two seconds.
    private(set) var copiedProblemID: Int?

    @ObservationIgnored private let services: HistoryServices?
    @ObservationIgnored private let historyFailure: String?
    @ObservationIgnored private let problemsProvider: () -> [Problem]
    @ObservationIgnored private let actions: WindowActions
    @ObservationIgnored private(set) var isOpen = false
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var copyTask: Task<Void, Never>?

    init(
        settings: SettingsStore, services: HistoryServices?, historyFailure: String?, player: any RecordingPlayer,
        problems: @escaping () -> [Problem], actions: WindowActions
    ) {
        self.settings = settings
        self.services = services
        self.historyFailure = historyFailure
        historyPage = HistoryPageModel(services: services, failure: historyFailure, player: player, isRecording: actions.isRecording, copy: actions.copy)
        problemsProvider = problems
        self.actions = actions
    }

    /// Everything the home page shows. Read inside a view, so the page follows the settings, the problems and the history.
    var home: HomeContent {
        HomeContent.make(settings: settings.settings, problems: problemsProvider(), history: historyLoad)
    }

    // MARK: Window life

    func windowOpened() {
        isOpen = true
        historyLoad = .loading
        windowBecameCurrent()
    }

    /// Opened, or the user came back to it: the system state and the history are both read again.
    func windowBecameCurrent() {
        guard isOpen else { return }
        actions.refreshSystem()
        refresh()
    }

    /// True while the window is shut and nothing of the model is running.
    var isIdle: Bool { !isOpen && refreshTask == nil && copyTask == nil && historyPage.isIdle }

    func windowClosed() {
        isOpen = false
        refreshTask?.cancel()
        refreshTask = nil
        copyTask?.cancel()
        copyTask = nil
        copiedProblemID = nil
        wantsSearchFocus = false
        historyPage.windowClosed()
        actions.windowClosed()
    }

    /// Reads what the current page shows again: the window opened or became the current one, a dictation ended, the
    /// history changed, the mode changed. Does nothing while the window is closed. Returns when the read is done (the
    /// demo waits on it).
    @discardableResult
    func refresh() -> Task<Void, Never>? {
        guard isOpen else { return nil }
        refreshTask?.cancel()
        let task = Task {
            switch page {
            case .home: await load()
            case .history: _ = await historyPage.reload()?.value
            }
        }
        refreshTask = task
        return task
    }

    // MARK: Pages

    func go(_ page: WindowPage) {
        guard page != self.page else { return }
        self.page = page
        if page != .history { historyPage.stopPlayback() }
        refresh()
    }

    /// One way to a record, for the home page's lines and the overlay's button: no search, this record chosen.
    func open(recordID: Int64) {
        page = .history
        historyPage.open(recordID: recordID)
    }

    /// The menu's Find and Command-F: the history page, the cursor in the search box.
    func focusSearch() {
        go(.history)
        wantsSearchFocus = true
    }

    private func load() async {
        guard let store = services?.store else {
            historyLoad = .failed(historyFailure ?? "历史库没有打开")
            return
        }
        do {
            let hidden = services?.pending.hidden ?? []
            async let records = store.recent(limit: 30, excluding: hidden)
            async let week = store.weekSummary(since: WeekSummary.weekStart(of: Date()))
            let loaded = try await (records, week)
            guard !Task.isCancelled else { return }
            historyLoad = .loaded(records: loaded.0, summary: loaded.1)
        } catch {
            guard !Task.isCancelled else { return }
            log.error("首页读取历史失败：\(error.localizedDescription, privacy: .public)")
            historyLoad = .failed(error.localizedDescription)
        }
    }

    // MARK: Actions

    func setMode(_ mode: PolishMode) {
        guard mode != settings.settings.output.mode else { return }
        actions.setMode(mode)
    }

    func setAutoSend(_ on: Bool) {
        settings.update { $0.output.autoSend = on }
    }

    func pressTrigger() { actions.pressTrigger() }

    func buttonTitle(of problem: HomeProblem) -> String? {
        copiedProblemID == problem.id ? "已复制，去终端粘贴" : problem.buttonTitle
    }

    func run(_ problem: HomeProblem) {
        guard let action = problem.action else { return }
        actions.run(action)
        guard case .copy = action else { return }
        copiedProblemID = problem.id
        copyTask?.cancel()
        copyTask = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copiedProblemID = nil }
        }
    }
}
