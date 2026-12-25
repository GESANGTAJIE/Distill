import AppKit
import DistillCore
import DistillSpeech
import DistillSystem
import Foundation
import Observation
import os

private let log = Logger(subsystem: "app.distill", category: "app")

/// One line of the "recent" submenu.
struct RecentItem: Identifiable {
    let id: Int64
    let title: String
    let time: String
    let text: String
}

/// Stands in when the history database cannot be opened: the state machine keeps working, and because no record
/// ever gets an id, the notices do not claim the words are in the history.
private struct UnavailableHistory: HistorySink {
    struct Failure: LocalizedError { var errorDescription: String? { "历史库不可用" } }
    func saveAudio(_ samples: [Float], sampleRate: Int, at date: Date) async throws -> String { throw Failure() }
    func insert(_ record: HistoryRecord) async throws -> Int64 { throw Failure() }
    func update(_ record: HistoryRecord) async throws { throw Failure() }
}

extension MicrophoneStatus {
    var onboarding: OnboardingMicrophone {
        switch self {
        case .notDetermined: .notDetermined
        case .authorized: .granted
        case .denied: .denied
        case .restricted: .restricted
        }
    }
}

extension SpeechModelStatus {
    /// For the log: the state, never the reason text.
    var diagnosticName: String {
        switch self {
        case .missing: "missing"
        case .checking: "checking"
        case .ready: "ready"
        case .mismatch: "mismatch"
        case .unloadable: "unloadable"
        }
    }
}

/// Owns everything that has to live as long as the process: settings, history, the model, the microphone, the
/// hotkey and the overlay. The menu and the overlay only read from it.
@MainActor @Observable
final class AppModel {
    let settings: SettingsStore
    let dictation: Dictation
    let dataDirectory: URL

    private(set) var accessibilityGranted = false
    private(set) var speechModel = SpeechModelStatus.checking
    /// Owned here, so closing the window does not stop a download (N16).
    let speechDownloader: SpeechModelDownloader
    private(set) var historyProblem: String?
    private(set) var pythonRunning = false
    @ObservationIgnored private var watchingPython = false
    private(set) var microphoneDenied = false
    private(set) var notificationsDenied = false
    private(set) var ollama = OllamaInstall.none
    private(set) var devices: [AudioDeviceInfo] = []
    private(set) var recent: [RecentItem] = []

    /// What is wrong now, most damaging first.
    var problems: [Problem] {
        let llm = settings.settings.llm
        return menuProblems(
            ProblemInputs(
                accessibilityGranted: accessibilityGranted, microphoneDenied: microphoneDenied, speechModel: speechModel,
                speechModelDownloading: speechDownloader.state.isInProgress, appFilesBroken: appFilesBroken, pythonRunning: pythonRunning, llm: dictation.llmHealth, backend: llm.backend, baseURL: llm.baseUrl,
                ollama: ollama, historyProblem: historyProblem, settingsProblem: settings.problemMessage,
                notificationsDenied: notificationsDenied))
    }

    @ObservationIgnored private let microphone: Microphone
    @ObservationIgnored private let transcriber: SenseVoiceTranscriber
    @ObservationIgnored private let feedback: Feedback
    @ObservationIgnored private let hotkey: Hotkey
    @ObservationIgnored private let history: HistoryStore?
    @ObservationIgnored private let historyServices: HistoryServices?
    @ObservationIgnored private let player = AVRecordingPlayer()
    @ObservationIgnored private let overlay: OverlayController
    @ObservationIgnored private let overlayDemo: OverlayDemoPlayer
    @ObservationIgnored private let diagnostics: DiagnosticsFile
    @ObservationIgnored private let journal: FileRecordingJournal
    @ObservationIgnored private let pipeline: Pipeline
    /// Decides when old recordings are deleted (N14); built last, because it calls back into this model.
    @ObservationIgnored private var pruner: AudioPruner?
    @ObservationIgnored private let speechFiles: SpeechModelFiles
    @ObservationIgnored private let onboardingFlag = OnboardingFlag(defaults: .standard)
    /// The voice-detection file inside the app is missing or the wrong size: shown in the problem list, never blocks.
    @ObservationIgnored private let appFilesBroken: Bool
    /// Set at launch when the guide has to open; the window picks it up when it is first made.
    @ObservationIgnored private var launchGuideStep: OnboardingStep?
    /// Every speech model check takes the next number; only the newest one may write its result.
    @ObservationIgnored private var speechCheckGeneration = 0
    /// The files as they were when the last check began: a broken model is not checked again while they are the same.
    @ObservationIgnored private var speechFingerprint: SpeechModelFiles.Fingerprint?
    /// N15 is decided again once, when the first check of this run has its final answer.
    @ObservationIgnored private var launchDecisionPending = true
    @ObservationIgnored private var recoveredThisRun = false
    @ObservationIgnored private var lastDownloadState = SpeechModelDownloadState.idle
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    @ObservationIgnored private var historyFailure: String?
    @ObservationIgnored private var mainWindow: MainWindowController?

    init() {
        // The debug build is a new user: it reads nothing of the installed app's settings, history or models.
        #if DEBUG
        let folder = "Distill-Debug"
        #else
        let folder = "Distill"
        #endif
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folder, isDirectory: true)
        dataDirectory = directory
        let settings = SettingsStore(defaults: .standard, configURL: directory.appendingPathComponent("config.toml"))
        self.settings = settings

        let sink: any HistorySink
        do {
            let store = try HistoryStore(directory: directory)
            history = store
            sink = store
        } catch {
            log.error("历史库打不开：\(error.localizedDescription, privacy: .public)")
            history = nil
            historyFailure = error.localizedDescription
            sink = UnavailableHistory()
            historyProblem = "历史库打不开，这次的话不会存入历史：\(error.localizedDescription)"
        }

        let models = directory.appendingPathComponent("models", isDirectory: true)
        let bundledVAD = Bundle.main.url(forResource: "silero_vad", withExtension: "onnx")
        appFilesBroken = !(bundledVAD.map { SpeechModelFile.bundledVAD.hasRightSize(at: $0) } ?? false)
        var speech = SpeechConfig(
            modelDir: models.appendingPathComponent("sensevoice", isDirectory: true),
            vadModel: appFilesBroken ? nil : bundledVAD)
        speech.language = settings.settings.stt.language.rawValue
        speech.numThreads = settings.settings.stt.numThreads
        speechFiles = SpeechModelFiles(directory: models)
        speechDownloader = SpeechModelDownloader(files: speechFiles)
        transcriber = SenseVoiceTranscriber(config: speech)

        var sounds: [FeedbackSound: URL] = [:]
        for (sound, name) in [(FeedbackSound.start, "start"), (.stop, "stop"), (.error, "error")] {
            if let url = Bundle.main.url(forResource: name, withExtension: "wav") {
                sounds[sound] = url
            } else {
                log.error("安装包里没有提示音 \(name, privacy: .public).wav")
            }
        }
        let feedback = Feedback(sounds: sounds)
        self.feedback = feedback

        let microphone = Microphone(deviceSetting: { settings.settings.audio.inputDevice })
        self.microphone = microphone
        let delivery = Delivery(
            pasteboard: SystemPasteboard(), keys: SystemKeyPoster(), frontmost: { Focus.frontmostApp() },
            focus: { Focus.snapshot() }, settings: { settings.settings.output },
            canPressKeys: { SystemChecks.isAccessibilityTrusted() })
        let polisher = LLMPolisher()
        let diagnostics = DiagnosticsFile(dataDirectory: directory)
        self.diagnostics = diagnostics
        let journal = FileRecordingJournal(directory: directory.appendingPathComponent("recording", isDirectory: true))
        self.journal = journal
        let pipeline = Pipeline(transcriber: transcriber, polisher: polisher)
        self.pipeline = pipeline
        historyServices = history.map { store in
            HistoryServices(
                store: store, pending: PendingDeletions(store: store),
                repolisher: Repolisher(store: store, pipeline: pipeline, settings: { settings.settings }))
        }
        let dictation = Dictation(
            recorder: microphone, delivery: delivery, feedback: feedback, history: sink,
            pipeline: pipeline, settings: { settings.settings },
            healthChecker: polisher, diagnostics: diagnostics, journal: journal)
        self.dictation = dictation
        hotkey = Hotkey(
            trigger: { settings.settings.hotkey.trigger }, isBusy: { dictation.phase != .idle },
            onEvent: { event, time in dictation.handle(event, at: time) })
        let live = LiveOverlaySource(dictation: dictation, microphone: microphone, settings: settings)
        let overlay = OverlayController(source: live)
        self.overlay = overlay
        overlayDemo = OverlayDemoPlayer(controller: overlay, live: live)

        // Everything is built: the pieces can now call back into the model.
        live.openRecord = { [unowned self] id in openRecord(id) }
        historyServices?.pending.onChange = { [unowned self] in historyChanged() }
        historyServices?.pending.onKept = { [unowned self] kept in deletionKept(kept) }
        historyServices?.repolisher.onChange = { [unowned self] in historyChanged() }
        live.openSettings = { [unowned self] in openMainWindow()?.go(.settings) }
        live.openSpeechModel = { [unowned self] in run(.openSpeechModelStep) }
        dictation.speechModel = { [unowned self] in speechModel }
        pruner = AudioPruner(days: { settings.settings.history.audioRetentionDays }, run: { [unowned self] in pruneOldRecordings(days: $0) })
    }

    func start() {
        // 1. The listener, without the system's prompt: the guide's step 2 asks for it when the guide opens.
        let listening = hotkey.start()
        // 2. The files only; the check and the loading run in the background below.
        let quick = speechFiles.quickCheck()
        speechModel = quick == .missing ? .missing : quick == .trusted ? .ready : .checking
        // 3. N15.
        log.info("App 位置：\(SystemLoginItem.bundlePathForLog, privacy: .public)")
        let readiness = OnboardingReadiness(
            microphone: SystemChecks.microphoneStatus().onboarding, listenerRunning: listening, speechModel: speechModel)
        let completed = onboardingFlag.isCompleted
        let decision = readiness.launch(completed: completed)
        log.info(
            "引导判断：已完成=\(completed, privacy: .public) 麦克风=\(String(describing: readiness.microphone), privacy: .public) 监听=\(listening, privacy: .public) 语音模型=\(self.speechModel.diagnosticName, privacy: .public) → \(String(describing: decision), privacy: .public)"
        )
        // 4.
        switch decision {
        case .completeWithoutOpening: onboardingFlag.isCompleted = true
        case .open(let step): launchGuideStep = step
        case .dontOpen: break
        }
        // 5. Two system windows at once would hide each other.
        if !listening {
            if launchGuideStep == nil { _ = SystemChecks.isAccessibilityTrusted(prompt: true) }
            hotkey.startWhenPermitted()
        }
        watchAccessibility()
        Task {
            await Feedback.requestNotificationPermission()
            await refreshNotificationStatus()
        }
        dictation.refreshLLMHealth()
        checkSpeechModel(reload: false)
        watchDownload()
        pruner?.launch()
        watchPhase()
        watchSettings()
        refreshMenuData()
        // A recording in progress goes to the disk before the process ends (quit from the menu, logout, shutdown).
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated {
                self?.dictation.prepareToQuit()
                // The microphone test lets go of the microphone.
                self?.mainWindow?.model.appWillQuit()
                // Whatever was deleted in the last six seconds is really deleted before the process ends.
                self?.historyServices?.pending.commitNow()
            }
        }
        observeAwayEvents()
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.refreshMenuData() }
        }
    }

    // MARK: Start-up work

    /// Checks the speech model files and loads them. Recording is refused while the files are missing or cannot be
    /// loaded (N17); a mismatch only shows in the problem list. `reload` throws away a model that is already loaded:
    /// the files may have changed (a download, a file put there by hand, one deleted in Finder). `afterInstall` is the
    /// downloader's own finish: the files were verified there, so they are only loaded. This is the only place that
    /// writes `speechModel` after launch.
    private func checkSpeechModel(reload: Bool, afterInstall: Bool = false) {
        guard afterInstall || !speechDownloader.state.isInProgress else { return }
        speechCheckGeneration += 1
        let generation = speechCheckGeneration
        let files = speechFiles
        let fingerprint = files.fingerprint()
        let quick: SpeechModelFiles.QuickCheck = afterInstall ? .trusted : files.quickCheck()
        if quick == .missing {
            finishSpeechCheck(.missing, generation: generation, fingerprint: fingerprint)
            return
        }
        if afterInstall || (quick == .needsVerification && !isUnloadable) { speechModel = .checking }
        Task {
            var status = SpeechModelStatus.ready
            if quick == .needsVerification { status = await files.verify() }
            if status != .missing {
                do {
                    if reload { try await transcriber.reload() } else { try await transcriber.load() }
                } catch {
                    log.error("语音模型加载失败：\(error.localizedDescription, privacy: .public)")
                    status = .unloadable(error.localizedDescription)
                }
            }
            finishSpeechCheck(status, generation: generation, fingerprint: fingerprint)
        }
    }

    private func finishSpeechCheck(_ status: SpeechModelStatus, generation: Int, fingerprint: SpeechModelFiles.Fingerprint) {
        guard generation == speechCheckGeneration else { return }
        speechModel = status
        speechFingerprint = fingerprint
        if launchDecisionPending {
            launchDecisionPending = false
            decideGuideAgain(after: status)
        }
        if !status.blocksRecording { recoverInterruptedRecordings() }
    }

    /// N15 once more with the final answer: the first decision was made on the quick check, which cannot tell that a
    /// model fails to load.
    private func decideGuideAgain(after status: SpeechModelStatus) {
        guard status.blocksRecording, launchGuideStep == nil, mainWindow?.model.guide.isActive != true else { return }
        let readiness = OnboardingReadiness(
            microphone: SystemChecks.microphoneStatus().onboarding, listenerRunning: hotkey.isRunning, speechModel: status)
        let decision = readiness.launch(completed: onboardingFlag.isCompleted)
        log.info(
            "引导判断（检查结束）：已完成=\(self.onboardingFlag.isCompleted, privacy: .public) 语音模型=\(status.diagnosticName, privacy: .public) → \(String(describing: decision), privacy: .public)"
        )
        if case .open(let step) = decision { openGuide(at: step) }
    }

    private var isUnloadable: Bool {
        if case .unloadable = speechModel { return true }
        return false
    }

    /// The window came to the front: files that were missing, wrong or unloadable may have been fixed by hand. A
    /// mismatch or a failed load costs a hash of 240 MB and a reload, so it is only looked at again when the files changed.
    private func recheckSpeechModelIfBroken() {
        switch speechModel {
        case .missing: checkSpeechModel(reload: true)
        case .mismatch, .unloadable:
            if speechFiles.fingerprint() != speechFingerprint { checkSpeechModel(reload: true) }
        case .checking, .ready: break
        }
    }

    /// A finished download: the new files are loaded at once, without a restart (N16).
    private func watchDownload() {
        withObservationTracking {
            _ = speechDownloader.state
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.downloadChanged()
                self?.watchDownload()
            }
        }
    }

    private func downloadChanged() {
        let state = speechDownloader.state
        defer { lastDownloadState = state }
        guard state == .installed, lastDownloadState != .installed else { return }
        checkSpeechModel(reload: true, afterInstall: true)
    }

    /// Once per launch, after the model is loaded and only if the history opened. Recognition queues behind
    /// whatever the user dictates meanwhile.
    private func recoverInterruptedRecordings() {
        guard let history, !recoveredThisRun else { return }
        recoveredThisRun = true
        let recovery = Recovery(history: history, journal: journal, pipeline: pipeline, diagnostics: diagnostics)
        let current = settings.settings
        Task {
            let summary = await recovery.run(
                interrupted: history.interrupted, recoveryFailed: history.recoveryFailed, untried: history.untried,
                settings: current)
            if let notice = summary.successNotice { feedback.notify(title: notice.title, body: notice.body) }
            if let notice = summary.failureNotice { feedback.notify(title: notice.title, body: notice.body) }
            log.info("找回完成：\(summary.recovered.count) 段成功，\(summary.failed) 段失败")
            historyChanged()
        }
    }

    private func pruneOldRecordings(days: Int) {
        guard let history else { return }
        Task {
            do {
                let removed = try await history.pruneAudio(olderThanDays: days)
                log.info("清理了 \(removed) 段过期录音")
            } catch {
                log.error("清理过期录音失败：\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The permission can be taken away while the app runs, and the listener then goes quiet without a word (N24). Looks
    /// every second until it works, every 5 seconds after that. Once gone, the listener is taken down and tried again.
    private func watchAccessibility() {
        Task {
            while !Task.isCancelled {
                let works = hotkey.isRunning && SystemChecks.isAccessibilityTrusted()
                if works, !accessibilityGranted {
                    accessibilityGranted = true
                } else if !works, accessibilityGranted {
                    log.error("辅助功能权限被关掉了，快捷键停用")
                    accessibilityGranted = false
                    hotkey.stop()
                    hotkey.startWhenPermitted()
                    feedback.notify(title: "辅助功能权限被关掉了，快捷键不能用", body: "在系统设置里重新打开 Distill，会自动恢复")
                }
                try? await Task.sleep(for: .seconds(works ? 5 : 1), tolerance: .seconds(works ? 2 : 0.5))
            }
        }
    }

    /// `isPythonVersionRunning` blocks, so it runs off the main thread. While the other version is running, look
    /// again now and then so the warning goes away once it is closed. Called at launch and whenever the menu opens or
    /// the window comes to the front: the other version may have been started later.
    private func watchPython() {
        guard !watchingPython else { return }
        watchingPython = true
        Task {
            defer { watchingPython = false }
            var running = await Task.detached { SystemChecks.isPythonVersionRunning() }.value
            pythonRunning = running
            guard running else { return }
            feedback.notify(title: "Python 版还在运行", body: "两个版本会同时录音，请先退出 Python 版")
            while running {
                try? await Task.sleep(for: .seconds(10))
                running = await Task.detached { SystemChecks.isPythonVersionRunning() }.value
                pythonRunning = running
            }
        }
    }

    // MARK: Settings that act at once

    /// Looks at every change of the settings: the retention restarts the day for cleaning up recordings (N14), and the
    /// Dock icon follows its setting. One chain for the life of the process.
    private func watchSettings() {
        withObservationTracking {
            _ = settings.settings
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.settingsChanged()
                self?.watchSettings()
            }
        }
    }

    private func settingsChanged() {
        pruner?.retentionMayHaveChanged()
        applyDockIcon()
    }

    /// Reads the setting as it is now; also runs when the window has left full screen to let the icon go.
    private func applyDockIcon() {
        DockIcon.apply(showInDock: settings.settings.ui.showInDock, window: mainWindow?.window) { [weak self] in
            if let controller = self?.mainWindow, controller.isShown { controller.show() }
        }
    }

    // MARK: Phase

    private func watchPhase() {
        withObservationTracking {
            _ = dictation.phase
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.phaseChanged()
                self?.watchPhase()
            }
        }
    }

    /// Holding an activity while busy keeps App Nap from slowing the timers; while idle nothing is held.
    private func phaseChanged() {
        if dictation.phase != .idle {
            if activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep, reason: "录音和整理")
            }
            overlayDemo.stop()
            // The speaker's sound would be recorded with the voice.
            mainWindow?.model.historyPage.stopPlayback()
            // The microphone is needed for the dictation: the settings page's test lets go of it now.
            if dictation.phase == .starting || dictation.phase == .recording { mainWindow?.model.recordingStarted() }
        } else {
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            activity = nil
            historyChanged()
            pruner?.dictationEnded()
        }
    }

    // MARK: Menu data

    func refreshMenuData() {
        refreshSystemStatus()
        historyChanged()
    }

    /// Permissions, Ollama, the model service, the devices and the notification permission.
    func refreshSystemStatus() {
        devices = AudioDevices.inputs()
        let microphone = SystemChecks.microphoneStatus()
        microphoneDenied = microphone == .denied || microphone == .restricted
        ollama = OllamaInstall.detect()
        dictation.refreshLLMHealth()
        watchPython()
        Task { await refreshNotificationStatus() }
    }

    /// The history changed (a dictation ended, a recording was recovered, the menu opened): the menu and the window
    /// both read it again. Every place that changes the history calls this one.
    private func historyChanged() {
        refreshRecent()
        mainWindow?.model.refresh()
    }

    /// The default mode, from the menu or the window: saved, and the model service checked again for it.
    func setMode(_ mode: PolishMode) {
        guard settings.settings.output.mode != mode else { return }
        settings.update { $0.output.mode = mode }
        dictation.refreshLLMHealth()
    }

    private func refreshNotificationStatus() async {
        notificationsDenied = await SystemChecks.notificationsDenied()
    }

    private func refreshRecent() {
        guard let history else { return }
        Task {
            do {
                let rows = try await history.recent(limit: 30, excluding: historyServices?.pending.hidden ?? [])
                recent = RecordDisplay.withWords(rows, limit: 10).compactMap(Self.recentItem)
            } catch {
                log.error("读取最近记录失败：\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func recentItem(_ record: HistoryRecord) -> RecentItem? {
        guard let id = record.id, let first = RecordDisplay.firstLine(of: record) else { return nil }
        let title = first.count > 30 ? String(first.prefix(30)) + "…" : first
        return RecentItem(id: id, title: title, time: timeLabel(record.createdAt), text: RecordDisplay.text(of: record))
    }

    private static func timeLabel(_ createdAt: String) -> String {
        guard let date = ISO8601DateFormatter().date(from: createdAt) else { return "" }
        let formatter = DateFormatter()
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "M月d日 HH:mm"
        return formatter.string(from: date)
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// The main window, to the front: from launch, the Dock icon, the menu and the overlay's buttons.
    @discardableResult
    func openMainWindow() -> WindowModel? {
        if mainWindow == nil {
            let model = WindowModel(
                settings: settings, services: historyServices, historyFailure: historyFailure, player: player,
                problems: { [unowned self] in problems },
                actions: WindowActions(
                    run: { [unowned self] in run($0) }, pressTrigger: { [unowned self] in pressTriggerFromWindow() },
                    setMode: { [unowned self] in setMode($0) }, refreshSystem: { [unowned self] in refreshSystemStatus() },
                    copy: { [unowned self] in copy($0) },
                    windowClosed: { [unowned self] in
                        if let pending = historyServices?.pending { Task { await pending.commit() } }
                    },
                    isRecording: { [unowned self] in dictation.phase == .starting || dictation.phase == .recording },
                    checkModel: { [unowned self] in dictation.refreshLLMHealth() },
                    openKeyboardSettings: { SystemChecks.openSettings(.keyboard) },
                    windowCameToFront: { [unowned self] in recheckSpeechModelIfBroken() }),
                apps: InstalledApps.lookup, ownBundleID: Bundle.main.bundleIdentifier ?? "",
                settingsServices: SettingsServices(
                    devices: DeviceSource(
                        list: { AudioDevices.inputs() }, defaultID: { AudioDevices.defaultInputID() },
                        watch: { handler in
                            let watch = DeviceWatch(onChange: handler)
                            return { watch.stop() }
                        }),
                    lister: ServiceModelLister(),
                    // The test has a microphone of its own: the one for dictation is never touched.
                    makeMicrophone: { [settings = self.settings] in Microphone(deviceSetting: { settings.settings.audio.inputDevice }) },
                    ollama: { [unowned self] in ollama }, loginItem: SystemLoginItem()),
                onboardingServices: OnboardingServices(
                    microphone: { SystemChecks.microphoneStatus().onboarding },
                    requestMicrophone: { _ = await SystemChecks.requestMicrophone() },
                    // The prompt makes the system list Distill; the settings page is opened for the switch.
                    requestAccessibility: {
                        _ = SystemChecks.isAccessibilityTrusted(prompt: true)
                        SystemChecks.openSettings(.accessibility)
                    },
                    listenerRunning: { [unowned self] in hotkey.isRunning },
                    speechModel: { [unowned self] in speechModel },
                    download: { [unowned self] in speechDownloader.state },
                    downloadSize: speechFiles.totalSize,
                    startDownload: { [unowned self] in speechDownloader.start(replacingExisting: $0) },
                    pauseDownload: { [unowned self] in speechDownloader.pause() },
                    openModelFolder: { [unowned self] in openModelFolder() },
                    llmHealth: { [unowned self] in dictation.llmHealth },
                    complete: { [unowned self] in onboardingFlag.isCompleted = true }))
            mainWindow = MainWindowController(model: model)
            mainWindow?.onExitFullScreen = { [weak self] in self?.applyDockIcon() }
        }
        if let step = launchGuideStep {
            launchGuideStep = nil
            mainWindow?.model.openGuide(at: step)
        }
        mainWindow?.show()
        return mainWindow?.model
    }

    /// The guide at one step: "去下载" and the first launch.
    func openGuide(at step: OnboardingStep) {
        openMainWindow()?.openGuide(at: step)
    }

    /// The history page on this record: from the overlay's "查看" button.
    func openRecord(_ id: Int64) {
        openMainWindow()?.open(recordID: id)
    }

    func openHistory() {
        openMainWindow()?.go(.history)
    }

    /// Command-F: the history page with the cursor in the search box.
    func findInHistory() {
        openMainWindow()?.focusSearch()
    }

    /// Records the app could not delete are back in the lists. The window says why; with no window, a notification does.
    private func deletionKept(_ kept: [Int64: String]) {
        log.error("没有删掉 \(kept.count) 条记录")
        if let page = mainWindow?.model, page.isOpen {
            page.historyPage.noteDeletionFailure(kept)
        } else {
            feedback.notify(title: "有记录没有删掉", body: kept.sorted { $0.key < $1.key }.first?.value ?? "")
        }
    }

    /// N19: sleep, screen lock and user switch mean the user left; waking, unlocking and coming back re-check the
    /// parts that can fail quietly. Display sleep is not observed on purpose.
    private func observeAwayEvents() {
        func observe(_ center: NotificationCenter, _ name: Notification.Name, _ handler: @escaping @MainActor (AppModel) -> Void) {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { handler(self) } }
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        observe(workspace, NSWorkspace.willSleepNotification) { $0.dictation.userLeft(.sleep) }
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.dictation.userLeft(.lock) }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.dictation.userLeft(.sessionSwitch) }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.recheckAfterAway() }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.recheckAfterAway() }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.recheckAfterAway() }
    }

    private func recheckAfterAway() {
        hotkey.ensureEnabled()
        dictation.refreshLLMHealth()
    }

    /// The same as pressing the hotkey once. The target is Distill itself, so the words are only copied (N10).
    private func pressTriggerFromWindow() {
        let now = ProcessInfo.processInfo.systemUptime
        dictation.handle(.triggerDown, at: now)
        dictation.handle(.triggerUp, at: now + 0.01)
    }

    /// Opens `models/` in Finder; the folder is made first, so the button works before anything was downloaded.
    private func openModelFolder() {
        let folder = speechFiles.directory
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            log.error("模型文件夹建不了：\(error.localizedDescription, privacy: .public)")
            return
        }
        NSWorkspace.shared.open(folder)
    }

    func openDataFolder() {
        NSWorkspace.shared.open(dataDirectory)
    }

    func run(_ action: Problem.Action) {
        switch action {
        case .openAccessibilitySettings: SystemChecks.openSettings(.accessibility)
        case .openMicrophoneSettings: SystemChecks.openSettings(.microphone)
        case .openNotificationSettings: SystemChecks.openSettings(.notifications)
        case .copy(let text): copy(text)
        case .openOllamaApp: NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Ollama.app"))
        case .openOllamaWebsite: NSWorkspace.shared.open(URL(string: "https://ollama.com/download")!)
        case .openSpeechModelStep: openGuide(at: .model)
        case .openSettingsPage: openMainWindow()?.go(.settings)
        }
    }

    // MARK: Diagnostics

    /// The app version, the system, what is wrong now and the last 20 recordings. Nothing the user said.
    func copyDiagnostics() {
        Task {
            let records = await diagnostics.recent(20)
            let info = Bundle.main.infoDictionary
            copy(
                DiagnosticsReport.text(
                    appVersion: info?["CFBundleShortVersionString"] as? String ?? "?", build: info?["CFBundleVersion"] as? String ?? "?",
                    osVersion: ProcessInfo.processInfo.operatingSystemVersionString, problems: problems,
                    llm: dictation.llmHealth, records: records,
                    speechModelDownloadFailure: speechDownloader.lastFailure))
        }
    }

    /// Plays every overlay state, 2 seconds each. Not while a dictation is running.
    func playOverlayDemo() {
        guard dictation.phase == .idle else { return }
        overlayDemo.start()
    }
}
