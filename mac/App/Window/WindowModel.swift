import DistillCore
import DistillSystem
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
    /// The model was changed: the service is checked again at once, so the notice follows the new choice.
    var checkModel: () -> Void = {}
    /// The system's keyboard settings (the fn key needs a change there).
    var openKeyboardSettings: () -> Void = {}
    /// The window came to the front: whatever may have been fixed by hand (the speech model files) is looked at again.
    var windowCameToFront: () -> Void = {}
}

/// What only the first-run guide needs from outside. The defaults are an app where everything is ready.
@MainActor struct OnboardingServices {
    var microphone: () -> OnboardingMicrophone = { .granted }
    var requestMicrophone: () async -> Void = {}
    /// The system's prompt, then the accessibility page of System Settings.
    var requestAccessibility: () -> Void = {}
    var listenerRunning: () -> Bool = { true }
    var speechModel: () -> SpeechModelStatus = { .ready }
    var download: () -> SpeechModelDownloadState = { .idle }
    var downloadSize: Int64 = SpeechModelFile.standard.reduce(0) { $0 + $1.size }
    /// The argument says whether files that are already in place are downloaded again.
    var startDownload: (Bool) -> Void = { _ in }
    var pauseDownload: () -> Void = {}
    var openModelFolder: () -> Void = {}
    var llmHealth: () -> LLMHealth = { .available }
    /// The guide is finished: remembered, so it does not open again at launch.
    var complete: () -> Void = {}

    static let none = OnboardingServices()
}

/// Where the settings page gets the audio devices from, and how it hears about a change.
@MainActor struct DeviceSource {
    var list: () -> [AudioDeviceInfo]
    var defaultID: () -> UInt32?
    /// Calls the handler at every change; the closure that comes back stops the listening.
    var watch: (@escaping @MainActor () -> Void) -> () -> Void

    static let none = DeviceSource(list: { [] }, defaultID: { nil }, watch: { _ in {} })
}

/// What only the settings page needs from outside: the devices, the model service, a microphone of its own for the
/// test and whether Ollama is installed (for the remedy under an unreachable service).
@MainActor struct SettingsServices {
    var devices: DeviceSource
    var lister: any ModelLister
    /// A new recorder, never the one a dictation uses.
    var makeMicrophone: @MainActor () -> any MicRecorder
    var ollama: () -> OllamaInstall
    /// How often the model list is read again while the page is open.
    var modelListInterval: Duration = .seconds(10)
    /// The "登录时打开" row (N18). The default is the test build's: no switch.
    var loginItem: any LoginItemService = StaticLoginItem(.unavailableInTestBuild)

    private struct NoModels: ModelLister { func models(for settings: LLMSettings) async throws -> [String] { [] } }

    /// A microphone that cannot be opened: the services of a window that never shows the settings page.
    @MainActor private final class ClosedMicrophone: MicRecorder {
        let elapsed: TimeInterval = 0
        let level: Float = 0
        let peak: Float = 0
        let deviceName = ""
        let health = InputHealth.stopped
        var stats: InputStats { InputStats(deviceName: "", transport: "other", isSystemDefault: true, sampleRate: 0, firstBufferDelay: nil, bufferCount: 0, reopenCount: 0) }
        func start() async throws { throw MicrophoneError.unavailable }
        func stop() -> Recording { Recording(samples: [], sampleRate: 0) }
        func cancel() {}
        func switchInput(to deviceID: String) async throws {}
        func takeNewSamples() -> [Recording] { [] }
    }

    static let none = SettingsServices(devices: .none, lister: NoModels(), makeMicrophone: { ClosedMicrophone() }, ollama: { .none })
}

/// A login item that never changes: the test build's, and the default of a window that has no settings page.
@MainActor final class StaticLoginItem: LoginItemService {
    let status: LoginItemStatus
    init(_ status: LoginItemStatus) { self.status = status }
    func register() throws {}
    func unregister() throws {}
    func openSystemSettings() {}
}

enum WindowPage: Hashable {
    case home
    case history
    case dictionary
    case modes
    case settings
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
    /// Nil until the apps have been looked up, so the list does not flash "已不在这台 Mac 上".
    private(set) var appCatalog: AppCatalog?
    /// Why the app chosen in the Applications folder was not added.
    private(set) var addAppNotice: String?
    /// The problem whose copy button was just pressed: it says "已复制" for two seconds.
    private(set) var copiedProblemID: Int?
    /// The settings page: the models of the service, the microphone test, the devices.
    let modelList: ModelList
    let micTest: MicTest
    /// The "登录时打开" row; read again whenever the settings page is entered.
    let loginItem: LoginItemModel
    private(set) var devices: [AudioDeviceInfo] = []
    private(set) var defaultDeviceID: UInt32?
    /// A shorter time for keeping recordings was just chosen: the page says when they are cleaned up.
    private(set) var retentionShortened = false
    /// The first-run guide: while a step is set, it replaces the pages.
    private(set) var guide = OnboardingProgress()
    private(set) var microphonePermission = OnboardingMicrophone.granted
    /// Read once a second on the accessibility step, with the time the 20-second line needs.
    private(set) var listenerRunning = true
    private(set) var clock: TimeInterval = ProcessInfo.processInfo.systemUptime
    /// The box of the last step, here so it survives a closed window.
    var practiceText = ""
    /// Counts the requests to put the cursor back in the box of the last step.
    private(set) var practiceFocusRequest = 0

    @ObservationIgnored private let services: HistoryServices?
    @ObservationIgnored private let historyFailure: String?
    @ObservationIgnored private let problemsProvider: () -> [Problem]
    @ObservationIgnored private let actions: WindowActions
    @ObservationIgnored private let apps: AppLookup
    @ObservationIgnored private let ownBundleID: String
    @ObservationIgnored private let settingsServices: SettingsServices
    @ObservationIgnored private let onboarding: OnboardingServices
    @ObservationIgnored private var guideTask: Task<Void, Never>?
    @ObservationIgnored private var micRequest: Task<Void, Never>?
    /// Set by the window: the look it shows follows `ui.appearance`.
    @ObservationIgnored var appearanceChanged: () -> Void = {}
    @ObservationIgnored private var stopWatchingDevices: (() -> Void)?
    @ObservationIgnored private(set) var isOpen = false
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var copyTask: Task<Void, Never>?

    init(
        settings: SettingsStore, services: HistoryServices?, historyFailure: String?, player: any RecordingPlayer,
        problems: @escaping () -> [Problem], actions: WindowActions, apps: AppLookup = .none, ownBundleID: String = "",
        settingsServices: SettingsServices = .none, onboardingServices: OnboardingServices = .none
    ) {
        self.settings = settings
        self.services = services
        self.historyFailure = historyFailure
        historyPage = HistoryPageModel(services: services, failure: historyFailure, player: player, isRecording: actions.isRecording, copy: actions.copy)
        problemsProvider = problems
        self.actions = actions
        self.apps = apps
        self.ownBundleID = ownBundleID
        self.settingsServices = settingsServices
        onboarding = onboardingServices
        loginItem = LoginItemModel(service: settingsServices.loginItem)
        modelList = ModelList(lister: settingsServices.lister, settings: { settings.settings.llm }, interval: settingsServices.modelListInterval)
        micTest = MicTest(
            makeRecorder: settingsServices.makeMicrophone, isRecording: actions.isRecording,
            deviceSetting: { settings.settings.audio.inputDevice })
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
        actions.windowCameToFront()
        refresh()
        syncGuide()
    }

    /// True while the window is shut and nothing of the model is running.
    var isIdle: Bool {
        !isOpen && refreshTask == nil && copyTask == nil && guideTask == nil && micRequest == nil && historyPage.isIdle && stopWatchingDevices == nil && modelList.isIdle && micTest.isIdle
    }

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
        appCatalog = nil
        addAppNotice = nil
        leaveSettings()
        stopGuide()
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
            case .settings: await enterSettings()
            }
        }
        refreshTask = task
        return task
    }

    // MARK: Pages

    func go(_ page: WindowPage) {
        // The guide covers every page: an entry from outside (menu, overlay, find) leaves it for this run.
        if guide.isActive { leaveGuide() }
        guard page != self.page else { return }
        if self.page == .settings { leaveSettings() }
        self.page = page
        if page != .history { historyPage.stopPlayback() }
        addAppNotice = nil
        refresh()
    }

    /// One way to a record, for the home page's lines and the overlay's button: no search, this record chosen.
    func open(recordID: Int64) {
        if guide.isActive { leaveGuide() }
        if page == .settings { leaveSettings() }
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

    // MARK: First-run guide

    /// Shows the guide at a step. The step stays while the window is closed and opened again.
    func openGuide(at step: OnboardingStep) {
        leaveForGuide()
        guide.open(at: step)
        syncGuide()
    }

    /// The settings page's "重新走一遍".
    func restartGuide() {
        leaveForGuide()
        guide.restart()
        practiceText = ""
        syncGuide()
    }

    private func leaveForGuide() {
        if page == .settings { leaveSettings() }
        page = .home
        historyPage.stopPlayback()
    }

    func guideNext() {
        guide.next()
        syncGuide()
    }

    func guideBack() {
        guide.back()
        syncGuide()
    }

    /// "开始使用" or "跳过": the guide is remembered as done and the home page comes back.
    func finishGuide() {
        onboarding.complete()
        leaveGuide()
    }

    /// Back to the main window without recording the guide as done: it opens again the next time it is asked for.
    private func leaveGuide() {
        guide.finish()
        practiceText = ""
        stopGuide()
        page = .home
        refresh()
    }

    /// What the current step shows. Everything is decided in DistillCore; this only gathers the inputs.
    func guideContent(_ step: OnboardingStep) -> OnboardingContent {
        switch step {
        case .microphone:
            return Onboarding.microphone(permission: microphonePermission, test: micTest.state, heardDevice: guide.heardDevice)
        case .accessibility:
            return Onboarding.accessibility(listenerRunning: listenerRunning, buttonPressedAt: guide.accessibilityPressedAt, now: clock)
        case .model:
            let status = onboarding.speechModel()
            var content = OnboardingContent()
            content.canContinue = Onboarding.canContinueFromModel(status: status, download: onboarding.download())
            return content
        case .tryIt:
            let output = settings.settings.output
            let trigger = settings.settings.hotkey
            return Onboarding.tryIt(
                triggerLabel: trigger.trigger.label, isToggle: trigger.mode == .toggle, defaultMode: output.mode,
                organizingWillFail: onboarding.llmHealth() == .unreachable, hasText: !practiceText.isEmpty)
        }
    }

    var speechModelRow: Onboarding.ModelRow {
        Onboarding.speechModel(status: onboarding.speechModel(), download: onboarding.download(), totalBytes: onboarding.downloadSize)
    }

    var polishRow: Onboarding.PolishRow {
        let llm = settings.settings.llm
        return Onboarding.polish(
            health: onboarding.llmHealth(), install: ollama, backend: llm.backend, baseURL: llm.baseUrl,
            defaultMode: settings.settings.output.mode)
    }

    /// The model organizing really uses: the chosen one, or the one picked from the service's list.
    var polishModelName: String {
        let chosen = settings.settings.llm.model
        if !chosen.isEmpty { return chosen }
        if case .loaded(let names) = modelList.state, let picked = pickModel(names) { return picked }
        return LLMPolisher.suggestedModel
    }

    /// The button of the speech model row: what it says decides what it does.
    func pressSpeechModelButton(_ title: String) {
        switch title {
        case "暂停": onboarding.pauseDownload()
        case "重新下载": onboarding.startDownload(true)
        default: onboarding.startDownload(false)
        }
    }

    func runPolishRow(_ row: Onboarding.PolishRow) {
        guard let action = row.action else { return }
        perform(action, flashing: Problem.Kind.llm.rawValue)
    }

    func openModelFolder() { onboarding.openModelFolder() }

    func requestMicrophone() {
        guard micRequest == nil else { return }
        micRequest = Task {
            await onboarding.requestMicrophone()
            micRequest = nil
            guard isOpen else { return }
            microphonePermission = onboarding.microphone()
            syncGuide()
        }
    }

    func listenAgain() {
        micTest.start()
    }

    func requestAccessibility(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guide.noteAccessibilityButton(at: time)
        onboarding.requestAccessibility()
    }

    /// The key on the page: the cursor goes back into the box first, so the words are pasted there (N10).
    func pressTriggerInGuide() {
        practiceFocusRequest += 1
        actions.pressTrigger()
    }

    /// Starts what the current step needs and stops what the others left. Timers and the microphone exist only while
    /// the window is open and their step is on screen.
    private func syncGuide() {
        guard isOpen, let step = guide.step else {
            stopGuide()
            return
        }
        guideTask?.cancel()
        guideTask = nil
        if step != .microphone { micTest.cancel() }
        if step != .microphone { stopWatchingGuideDevices() }
        if step != .model { modelList.stop() }
        switch step {
        case .microphone:
            microphonePermission = onboarding.microphone()
            readDevices()
            if stopWatchingDevices == nil {
                stopWatchingDevices = settingsServices.devices.watch { [weak self] in self?.readDevices() }
            }
            if microphonePermission == .granted, micTest.state == .idle { micTest.start() }
            guideTask = Task {
                // What was heard is remembered at once: the test ends after ten seconds.
                while !Task.isCancelled {
                    guide.noteMicrophoneTest(micTest.state)
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        case .accessibility:
            guideTick(every: .seconds(1)) { [self] in
                listenerRunning = onboarding.listenerRunning()
                clock = ProcessInfo.processInfo.systemUptime
            }
            listenerRunning = onboarding.listenerRunning()
            clock = ProcessInfo.processInfo.systemUptime
        case .model:
            actions.checkModel()
            modelList.load()
            guideTick(every: .seconds(3)) { [self] in
                actions.refreshSystem()
                modelList.load()
            }
        case .tryIt:
            actions.checkModel()
            practiceFocusRequest += 1
        }
    }

    private func guideTick(every interval: Duration, _ work: @escaping @MainActor () -> Void) {
        guideTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                work()
            }
        }
    }

    private func stopGuide() {
        guideTask?.cancel()
        guideTask = nil
        micRequest?.cancel()
        micRequest = nil
        micTest.cancel()
        stopWatchingGuideDevices()
        modelList.stop()
    }

    private func stopWatchingGuideDevices() {
        stopWatchingDevices?()
        stopWatchingDevices = nil
    }

    // MARK: Settings page

    /// The settings page was opened (or the window came back): the devices are read, listened to, and the models of the
    /// service are read. Returns when the models are in.
    private func enterSettings() async {
        loginItem.refresh()
        readDevices()
        if stopWatchingDevices == nil {
            stopWatchingDevices = settingsServices.devices.watch { [weak self] in self?.readDevices() }
        }
        await modelList.load().value
    }

    /// Everything the page left running stops: the listening for devices, the model list, the microphone test.
    private func leaveSettings() {
        stopWatchingDevices?()
        stopWatchingDevices = nil
        modelList.stop()
        micTest.cancel()
        retentionShortened = false
    }

    private func readDevices() {
        devices = settingsServices.devices.list()
        defaultDeviceID = settingsServices.devices.defaultID()
    }

    /// A dictation is starting: the test lets the microphone go at once.
    func recordingStarted() { micTest.cancel() }

    /// The window is going away for good (the app quits).
    func appWillQuit() { micTest.cancel() }

    var ollama: OllamaInstall { settingsServices.ollama() }

    /// The microphone is open for a dictation.
    var isRecordingNow: Bool { actions.isRecording() }

    /// What is wrong with the speech model, in the problem list's words.
    var speechProblem: String? { problemsProvider().first { $0.kind == .speechModel }?.message }

    func setTrigger(_ trigger: HotkeyTrigger) { settings.update { $0.hotkey.trigger = trigger } }
    func setHoldToTalk(_ hold: Bool) { settings.update { $0.hotkey.mode = hold ? .hold : .toggle } }
    func setMicrophone(_ name: String) { settings.update { $0.audio.inputDevice = name } }
    func setSounds(_ on: Bool) { settings.update { $0.ui.sounds = on } }
    func setSendKey(_ key: SendKey) { settings.update { $0.output.sendKey = key } }
    func setRestoreClipboard(_ on: Bool) { settings.update { $0.output.restoreClipboard = on } }
    func setAppearance(_ appearance: Appearance) {
        settings.update { $0.ui.appearance = appearance }
        appearanceChanged()
    }
    func setShowInDock(_ on: Bool) { settings.update { $0.ui.showInDock = on } }
    func openKeyboardSettings() { actions.openKeyboardSettings() }

    func setModel(_ name: String) {
        guard name != settings.settings.llm.model else { return }
        settings.update { $0.llm.model = name }
        actions.checkModel()
    }

    func setRetention(_ value: Int) {
        let before = settings.settings.history
        settings.update { RetentionChoices.apply(value, to: &$0.history) }
        retentionShortened = RetentionChoices.isShortened(from: before, to: settings.settings.history)
    }

    /// Settings an older version could switch off and nothing else in this app switches on.
    func enableOrganizing() {
        settings.update { $0.llm.enabled = true }
        actions.checkModel()
    }

    func enableHistory() { settings.update { $0.history.enabled = true } }

    func runNote(_ note: SettingsNote) {
        switch note.action {
        case .retry: modelList.load()
        case .run(let action): perform(action, flashing: Problem.Kind.llm.rawValue)
        case nil: break
        }
    }

    func buttonTitle(of note: SettingsNote) -> String? {
        if copiedProblemID == Problem.Kind.llm.rawValue, case .run(.copy) = note.action { return "已复制，去终端粘贴" }
        return note.buttonTitle
    }

    func openMicrophoneSettings() { actions.run(.openMicrophoneSettings) }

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
        perform(action, flashing: problem.id)
    }

    /// What a button of a notice does; a copy says "已复制" on that button for two seconds.
    private func perform(_ action: Problem.Action, flashing id: Int) {
        if action == .openSettingsPage {
            go(.settings)
            return
        }
        actions.run(action)
        guard case .copy = action else { return }
        copiedProblemID = id
        copyTask?.cancel()
        copyTask = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copiedProblemID = nil }
        }
    }
}
