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
}

enum WindowPage: Hashable {
    case home
}

/// The state behind the main window. Works the same for the real app and for `--window-demo`: the demo only hands it
/// a temporary settings store and history. While the window is closed it holds no task and reads nothing.
@MainActor @Observable
final class WindowModel {
    let settings: SettingsStore
    var page = WindowPage.home
    private(set) var historyLoad = HistoryLoad.loading
    /// The problem whose copy button was just pressed: it says "已复制" for two seconds.
    private(set) var copiedProblemID: Int?

    @ObservationIgnored private let history: HistoryStore?
    @ObservationIgnored private let historyFailure: String?
    @ObservationIgnored private let problemsProvider: () -> [Problem]
    @ObservationIgnored private let actions: WindowActions
    @ObservationIgnored private(set) var isOpen = false
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var copyTask: Task<Void, Never>?

    init(
        settings: SettingsStore, history: HistoryStore?, historyFailure: String?, problems: @escaping () -> [Problem],
        actions: WindowActions
    ) {
        self.settings = settings
        self.history = history
        self.historyFailure = historyFailure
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
    var isIdle: Bool { !isOpen && refreshTask == nil && copyTask == nil }

    func windowClosed() {
        isOpen = false
        refreshTask?.cancel()
        refreshTask = nil
        copyTask?.cancel()
        copyTask = nil
        copiedProblemID = nil
    }

    /// Reads the history again: the window opened or became the current one, a dictation ended, the mode changed.
    /// Does nothing while the window is closed. Returns when the read is done (the demo waits on it).
    @discardableResult
    func refresh() -> Task<Void, Never>? {
        guard isOpen else { return nil }
        refreshTask?.cancel()
        let task = Task { await load() }
        refreshTask = task
        return task
    }

    private func load() async {
        guard let history else {
            historyLoad = .failed(historyFailure ?? "历史库没有打开")
            return
        }
        do {
            async let records = history.recent(limit: 30)
            async let week = history.weekSummary(since: WeekSummary.weekStart(of: Date()))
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
