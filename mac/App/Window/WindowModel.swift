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
    case dictionary
    case modes
}

/// What the modes page found out about apps: the names of the installed ones it needs, and the apps the history has
/// seen. Read when the page opens or the window comes back; gone when the window closes.
struct AppCatalog: Equatable {
    var installed: [String: String]
    var history: [KnownApp]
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
    /// The dictionary page's two boxes. Here and not in the view, so the picture export can fill them in.
    var termDraft = TermDraft()
    var pairDraft = ReplacementDraft()
    /// The mode the modes page shows the sample in; nil is the default mode (so it follows a change of default).
    var modesPreview: PolishMode?
    /// Nil until the apps have been looked up, so the list does not flash "已不在这台 Mac 上".
    private(set) var appCatalog: AppCatalog?
    /// Why the app chosen in the Applications folder was not added.
    private(set) var addAppNotice: String?
    /// The problem whose copy button was just pressed: it says "已复制" for two seconds.
    private(set) var copiedProblemID: Int?

    @ObservationIgnored private let services: HistoryServices?
    @ObservationIgnored private let historyFailure: String?
    @ObservationIgnored private let problemsProvider: () -> [Problem]
    @ObservationIgnored private let actions: WindowActions
    @ObservationIgnored private let apps: AppLookup
    @ObservationIgnored private let ownBundleID: String
    @ObservationIgnored private(set) var isOpen = false
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var copyTask: Task<Void, Never>?

    init(
        settings: SettingsStore, services: HistoryServices?, historyFailure: String?, player: any RecordingPlayer,
        problems: @escaping () -> [Problem], actions: WindowActions, apps: AppLookup = .none, ownBundleID: String = ""
    ) {
        self.settings = settings
        self.services = services
        self.historyFailure = historyFailure
        historyPage = HistoryPageModel(services: services, failure: historyFailure, player: player, isRecording: actions.isRecording, copy: actions.copy)
        problemsProvider = problems
        self.actions = actions
        self.apps = apps
        self.ownBundleID = ownBundleID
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
        termDraft = TermDraft()
        pairDraft = ReplacementDraft()
        modesPreview = nil
        appCatalog = nil
        addAppNotice = nil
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
            case .dictionary: break
            case .modes: await loadApps()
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
        modesPreview = nil
        addAppNotice = nil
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

    /// The names of the apps the list may show, then the apps of the history. Only while the modes page is open.
    private func loadApps() async {
        // The history is asked first; the ids and names are read after it, so an app added while it ran is not lost.
        var seen: [KnownApp] = []
        if let store = services?.store {
            do {
                seen = try await store.knownApps()
            } catch {
                log.error("读取历史里的 App 失败：\(error.localizedDescription, privacy: .public)")
            }
        }
        guard !Task.isCancelled else { return }
        let ids = AppSettings.terminalBundleIDs.union(settings.settings.apps.keys)
        let installed = Dictionary(uniqueKeysWithValues: ids.compactMap { id in apps.name(id).map { (id, $0) } })
        appCatalog = AppCatalog(installed: installed, history: seen)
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

    // MARK: Dictionary

    func addTerm(_ term: String) { settings.update { $0.dictionary.terms.append(term) } }

    func removeTerm(at index: Int) {
        settings.update { if $0.dictionary.terms.indices.contains(index) { $0.dictionary.terms.remove(at: index) } }
    }

    func addReplacement(_ pair: Replacement) { settings.update { $0.dictionary.replace.append(pair) } }

    func removeReplacement(at index: Int) {
        settings.update { if $0.dictionary.replace.indices.contains(index) { $0.dictionary.replace.remove(at: index) } }
    }

    // MARK: Modes

    /// The mode the sample is shown in.
    var previewedMode: PolishMode { modesPreview ?? settings.settings.output.mode }

    /// The lines of "单独设置某个 App".
    var overrideRows: [OverrideRow]? {
        guard let appCatalog else { return nil }
        let seen = Dictionary(appCatalog.history.map { ($0.bundleID, $0.name) }, uniquingKeysWith: { first, _ in first })
        return AppOverrideList.rows(apps: settings.settings.apps, installed: appCatalog.installed, history: seen)
    }

    func setOverrideMode(_ id: String, _ mode: PolishMode?) { settings.update { $0.setOverride(id) { $0.mode = mode } } }

    func setOverrideAutoSend(_ id: String, _ autoSend: Bool?) { settings.update { $0.setOverride(id) { $0.autoSend = autoSend } } }

    func removeOverride(_ id: String) { settings.update { $0.apps[id] = nil } }

    private var listedApps: Set<String> { Set(overrideRows?.map(\.id) ?? []) }

    /// Built when the button is pressed: the apps that are running now are not the ones from a minute ago.
    func addAppMenu() -> AddAppMenu {
        let seen = (appCatalog?.history ?? []).compactMap { app in apps.name(app.bundleID).map { KnownApp(bundleID: app.bundleID, name: $0) } }
        return AddAppMenu.make(running: apps.running(), history: seen, existing: listedApps, ownBundleID: ownBundleID)
    }

    func addApp(_ app: KnownApp) {
        addAppNotice = nil
        appCatalog?.installed[app.bundleID] = app.name
        settings.update { $0.setOverride(app.bundleID) { _ in } }
    }

    /// An app chosen in the Applications folder.
    func addApp(at url: URL) {
        guard let found = apps.app(url) else {
            addAppNotice = "这个 App 读不出来，不能单独设置"
            return
        }
        if let reason = AddAppMenu.refusal(bundleID: found.bundleID, existing: listedApps, ownBundleID: ownBundleID) {
            addAppNotice = reason
        } else if let id = found.bundleID {
            addApp(KnownApp(bundleID: id, name: found.name))
        }
    }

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
