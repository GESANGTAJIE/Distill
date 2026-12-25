import AppKit
import DistillCore
import DistillSystem
import SwiftUI
import os

private let log = Logger(subsystem: "app.distill", category: "window-demo")

/// Plays nothing: it only pretends, with the clock where the picture wants it.
@MainActor
private final class DemoPlayer: RecordingPlayer {
    var isPlaying = false
    var elapsed: TimeInterval = 0
    var duration: TimeInterval = 21

    func play(_ file: URL) throws { isPlaying = true }
    func stop() { isPlaying = false }
}

private struct DemoTranscriber: Transcriber {
    let name = "demo"
    func transcribe(_ samples: [Float], settings: SpeechSettings) async throws -> RecognizedSpeech { RecognizedSpeech(text: "") }
}

/// A model service that never answers (organising stays "in progress") or always fails with a given reason.
private struct DemoPolisher: Polisher {
    enum Behavior: Sendable { case stalls, fails(String) }
    let behavior: Behavior

    func polish(_ text: String, mode: PolishMode, settings: AppSettings) async throws -> PolishedText {
        switch behavior {
        case .stalls:
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        case .fails(let reason):
            throw PolishFailure(reason: reason, model: "demo")
        }
    }

    func warmup(settings: AppSettings) async {}
}

/// A microphone that opens and closes on command and reports a made-up level.
@MainActor
private final class DemoMicrophone: MicRecorder {
    let elapsed: TimeInterval = 0
    let level: Float
    let deviceName: String
    var peak: Float { level }
    var health = InputHealth.receiving
    private(set) var isOpen = false
    /// The microphone cannot be opened (the guide's "麦克风打不开").
    var failsToOpen = false
    var stats: InputStats {
        InputStats(deviceName: deviceName, transport: "builtIn", isSystemDefault: true, sampleRate: 16000, firstBufferDelay: 0.1, bufferCount: 0, reopenCount: 0)
    }

    init(level: Float, deviceName: String) {
        self.level = level
        self.deviceName = deviceName
    }

    func start() async throws {
        if failsToOpen { throw MicrophoneError.unavailable }
        isOpen = true
    }
    func stop() -> Recording {
        isOpen = false
        return Recording(samples: [], sampleRate: 16000)
    }
    func cancel() { isOpen = false }
    func switchInput(to deviceID: String) async throws {}
    func takeNewSamples() -> [Recording] { [] }
}

/// A model service with a fixed answer, which can take a while.
private struct DemoLister: ModelLister {
    /// Counts the reads, however many copies of the lister there are.
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }

    var answer: Result<[String], LLMError>
    var delay: Duration = .zero
    let calls = Calls()

    func models(for settings: LLMSettings) async throws -> [String] {
        calls.add()
        if delay > .zero { try await Task.sleep(for: delay) }
        return try answer.get()
    }
}

/// A login item whose state and failure are set by hand.
@MainActor
final class DemoLoginItem: LoginItemService {
    struct Failure: LocalizedError { var errorDescription: String? { "系统拒绝了这个请求" } }
    var status = LoginItemStatus.notRegistered
    var fails = false
    func register() throws { if fails { throw Failure() } else { status = .enabled } }
    func unregister() throws { if fails { throw Failure() } else { status = .notRegistered } }
    func openSystemSettings() {}
}

/// Everything the settings page gets from outside, made up: fixed devices, a model list, and microphones that are only
/// counted. It reaches neither the network nor the real microphone nor CoreAudio.
@MainActor
private final class DemoAudio {
    static let devices = [
        AudioDeviceInfo(id: 1, name: "MacBook Pro 麦克风"), AudioDeviceInfo(id: 2, name: "Scarlett 2i2 USB"),
        AudioDeviceInfo(id: 3, name: "BlackHole 2ch", isVirtual: true),
    ]
    static let models = ["qwen2.5:7b", "llama3.1:8b", "qwen2.5vl:7b", "nomic-embed-text"]

    var microphones: [DemoMicrophone] = []
    var level: Float = 0.5
    /// The listeners that are listening now.
    private(set) var listening = 0
    var devices = DemoAudio.devices
    var lister = DemoLister(answer: .success(DemoAudio.models))
    var modelListInterval = Duration.seconds(10)
    var microphonesFail = false
    var ollama = OllamaInstall.app
    var login = DemoLoginItem()

    var openMicrophones: Int { microphones.filter(\.isOpen).count }

    func services() -> SettingsServices {
        SettingsServices(
            devices: DeviceSource(
                list: { self.devices }, defaultID: { 1 },
                watch: { _ in
                    self.listening += 1
                    return { self.listening -= 1 }
                }),
            lister: lister,
            makeMicrophone: {
                let microphone = DemoMicrophone(level: self.level, deviceName: "MacBook Pro 麦克风")
                microphone.failsToOpen = self.microphonesFail
                self.microphones.append(microphone)
                return microphone
            }, ollama: { self.ollama }, modelListInterval: modelListInterval, loginItem: login)
    }
}

/// What the first-run guide reads from outside, made up: every state of the permissions, the speech model and the
/// model service is set by hand, and nothing real is touched.
@MainActor
private final class DemoGuide {
    var microphone = OnboardingMicrophone.granted
    var listener = false
    var speech = SpeechModelStatus.ready
    var download = SpeechModelDownloadState.idle
    var health = LLMHealth.available
    private(set) var downloadStarts: [Bool] = []
    private(set) var paused = 0
    private(set) var completed = 0
    private(set) var accessibilityRequests = 0
    private(set) var folderOpened = 0

    func services() -> OnboardingServices {
        OnboardingServices(
            microphone: { self.microphone }, requestMicrophone: {}, requestAccessibility: { self.accessibilityRequests += 1 },
            listenerRunning: { self.listener }, speechModel: { self.speech }, download: { self.download },
            startDownload: { self.downloadStarts.append($0) }, pauseDownload: { self.paused += 1 },
            openModelFolder: { self.folderOpened += 1 }, llmHealth: { self.health }, complete: { self.completed += 1 })
    }
}

/// One picture of the first-run guide: a step in one state.
private struct GuideScene {
    var slug: String
    var step: OnboardingStep
    var size = MainWindowController.defaultSize
    var guide: @MainActor (DemoGuide) -> Void = { _ in }
    var settings: (inout AppSettings) -> Void = { _ in }
    var audio: @MainActor (DemoAudio) -> Void = { _ in }
    /// What happens after the window is open (a button pressed, a test ended).
    var prepare: @MainActor (WindowModel, DemoGuide) async -> Void = { _, _ in }
    var wait = Duration.milliseconds(0)

    private static let total = SpeechModelFile.standard.reduce(Int64(0)) { $0 + $1.size }

    static var all: [GuideScene] { microphoneScenes + accessibilityScenes + speechScenes + polishScenes + tryItScenes + sizeScenes }

    private static var microphoneScenes: [GuideScene] {
        [
            GuideScene(slug: "mic-not-asked", step: .microphone, guide: { $0.microphone = .notDetermined }),
            GuideScene(slug: "mic-denied", step: .microphone, guide: { $0.microphone = .denied }),
            GuideScene(slug: "mic-restricted", step: .microphone, guide: { $0.microphone = .restricted }),
            GuideScene(slug: "mic-listening", step: .microphone, audio: { $0.level = 0 }, wait: .milliseconds(500)),
            GuideScene(slug: "mic-heard", step: .microphone, wait: .milliseconds(700)),
            GuideScene(
                slug: "mic-heard-nothing", step: .microphone, audio: { $0.level = 0 },
                prepare: { model, _ in
                    try? await Task.sleep(for: .milliseconds(400))
                    model.micTest.toggle()
                }),
            GuideScene(slug: "mic-cannot-open", step: .microphone, audio: { $0.microphonesFail = true }, wait: .milliseconds(500)),
        ]
    }

    private static var accessibilityScenes: [GuideScene] {
        [
            GuideScene(slug: "access-off", step: .accessibility),
            GuideScene(
                slug: "access-off-after-20s", step: .accessibility,
                prepare: { model, _ in
                    model.requestAccessibility(at: ProcessInfo.processInfo.systemUptime - 25)
                    // The page reads the clock once a second.
                    try? await Task.sleep(for: .milliseconds(1300))
                }),
            GuideScene(slug: "access-on", step: .accessibility, guide: { $0.listener = true }, wait: .milliseconds(1300)),
        ]
    }

    private static func speech(
        _ slug: String, _ status: SpeechModelStatus, _ download: SpeechModelDownloadState = .idle
    ) -> GuideScene {
        GuideScene(slug: "speech-\(slug)", step: .model, guide: { $0.speech = status; $0.download = download })
    }

    private static var speechScenes: [GuideScene] {
        [
            speech("missing", .missing),
            speech("checking", .checking),
            speech("downloading", .missing, .downloading(received: 86_000_000, total: total, source: "huggingface.co")),
            speech("downloading-mirror", .missing, .downloading(received: 86_000_000, total: total, source: "hf-mirror.com")),
            speech("paused", .missing, .paused(received: 86_000_000, total: total)),
            speech("verifying", .missing, .verifying),
            speech("installed", .ready, .installed),
            speech("unreachable", .missing, .failed(.unreachable)),
            speech("no-space", .missing, .failed(.insufficientSpace(missingBytes: 320_000_000))),
            speech("wrong-file", .missing, .failed(.mismatch)),
            speech("write-failed", .missing, .failed(.writeFailed("没有写入权限"))),
            speech("unloadable", .unloadable("demo")),
            speech("mismatch", .mismatch),
        ]
    }

    private static func polish(
        _ slug: String, health: LLMHealth, install: OllamaInstall = .app, backend: LLMBackend = .ollama,
        url: String = "http://127.0.0.1:11434", model: String = "qwen3:8b", mode: PolishMode = .pyramid
    ) -> GuideScene {
        GuideScene(
            slug: "polish-\(slug)", step: .model, guide: { $0.speech = .ready; $0.download = .installed; $0.health = health },
            settings: {
                $0.llm.backend = backend
                $0.llm.baseUrl = url
                $0.llm.model = model
                $0.output.mode = mode
            }, audio: { $0.ollama = install })
    }

    private static var polishScenes: [GuideScene] {
        let other = "http://192.168.1.20:1234"
        return [
            polish("checking", health: .unknown),
            polish("found", health: .available),
            polish("found-other-service", health: .available, backend: .openai, url: other, model: "qwen2.5-7b-instruct"),
            polish("raw-mode", health: .unreachable, mode: .raw),
            polish("no-ollama", health: .unreachable, install: .none),
            polish("ollama-app", health: .unreachable, install: .app),
            polish("ollama-homebrew", health: .unreachable, install: .homebrew),
            polish("pull-recommended", health: .modelMissing("qwen3:8b")),
            polish("pull-other", health: .modelMissing("qwen2.5:14b"), model: "qwen2.5:14b"),
            polish("other-service-down", health: .unreachable, backend: .openai, url: other, model: "qwen2.5-7b-instruct"),
            polish("other-service-no-model", health: .modelMissing("qwen2.5-7b-instruct"), backend: .openai, url: other, model: "qwen2.5-7b-instruct"),
        ]
    }

    private static var tryItScenes: [GuideScene] {
        return [
            GuideScene(slug: "try-empty", step: .tryIt),
            GuideScene(slug: "try-empty-hold", step: .tryIt, settings: { $0.hotkey.mode = .hold; $0.hotkey.trigger = .rightCommand }),
            GuideScene(
                slug: "try-with-text", step: .tryIt,
                prepare: { model, _ in
                    model.practiceText = "那个，明天下午三点的会议，嗯，我想把它改到四点半，因为产品那边还要再对一下数据，对，然后你帮我跟大家说一声。"
                }),
            GuideScene(slug: "try-model-off", step: .tryIt, guide: { $0.health = .unreachable }),
            GuideScene(slug: "try-raw-mode", step: .tryIt, settings: { $0.output.mode = .raw }),
        ]
    }

    /// The longest step at the default window and at the smallest: the buttons must stay inside.
    private static var sizeScenes: [GuideScene] {
        func longest(_ slug: String, _ size: NSSize) -> GuideScene {
            GuideScene(
                slug: slug, step: .model, size: size,
                guide: { $0.speech = .missing; $0.download = .failed(.unreachable); $0.health = .unreachable },
                audio: { $0.ollama = .none })
        }
        return [
            longest("size-default-longest", MainWindowController.defaultSize),
            longest("size-min-longest", MainWindowController.minimumSize),
        ]
    }
}

/// `--window-demo <directory>`: the real window, model and views, fed with made-up words (from
/// docs/mac-app/prototype-data.js), an in-memory settings store and a throw-away history in the temporary folder. Saves
/// each state of the home page and of the history page in both appearances and prints the application menu. It starts no
/// hotkey, no microphone, no loudspeaker and no `AppModel`, and reads nothing of the user's.
@MainActor
final class WindowDemoExport {
    private enum Records { case normal, none, unreadable, longText }

    /// The eight states of the home page.
    private enum Scene: CaseIterable {
        case normal, empty, historyUnreadable, problems, longText, holdRaw, minWindow, settingsUnreadable

        var slug: String {
            switch self {
            case .normal: "normal"
            case .empty: "empty"
            case .historyUnreadable: "history-unreadable"
            case .problems: "problems"
            case .longText: "long-text"
            case .holdRaw: "hold-raw"
            case .minWindow: "min-window"
            case .settingsUnreadable: "settings-unreadable"
            }
        }

        var records: Records {
            switch self {
            case .empty: .none
            case .historyUnreadable: .unreadable
            case .longText: .longText
            default: .normal
            }
        }

        var size: NSSize { self == .minWindow ? MainWindowController.minimumSize : MainWindowController.defaultSize }

        func configure(_ settings: inout AppSettings) {
            guard self == .holdRaw else { return }
            settings.hotkey.mode = .hold
            settings.hotkey.trigger = .rightCommand
            settings.output.autoSend = false
            settings.output.mode = .raw
        }

        func configure(_ inputs: inout ProblemInputs) {
            switch self {
            case .historyUnreadable:
                inputs.historyProblem = "历史库打不开，这次的话不会存入历史：unable to open database file"
            case .problems, .minWindow:
                inputs.accessibilityGranted = false
                inputs.llm = .unreachable
                inputs.ollama = .app
            case .longText:
                inputs.llm = .modelMissing("qwen2.5-coder-instruct-extra-long-model-name-for-layout-check:7b-q4_K_M")
            case .settingsUnreadable:
                inputs.settingsUnreadable = true
            default:
                break
            }
        }
    }

    /// The thirteen states of the history page.
    private enum HistoryScene: CaseIterable {
        case normal, raw, empty, noMatches, unreadable, longText, errorNoWords, noAudio, organizing, organizingFailed
        case deletedPending, playing, minWindow

        var slug: String {
            switch self {
            case .normal: "normal"
            case .raw: "raw"
            case .empty: "empty"
            case .noMatches: "no-matches"
            case .unreadable: "unreadable"
            case .longText: "long-text"
            case .errorNoWords: "error-no-words"
            case .noAudio: "no-audio"
            case .organizing: "organizing"
            case .organizingFailed: "organizing-failed"
            case .deletedPending: "deleted-pending"
            case .playing: "playing"
            case .minWindow: "min-window"
            }
        }

        var size: NSSize { self == .minWindow ? MainWindowController.minimumSize : MainWindowController.defaultSize }
        var hasRecords: Bool { self != .empty && self != .unreadable }
        var hasAudio: Bool { self != .noAudio }

        var polisher: DemoPolisher {
            self == .organizingFailed
                ? DemoPolisher(behavior: .fails("连不上大模型，Ollama 没有启动")) : DemoPolisher(behavior: .stalls)
        }

        /// Records added to the usual ones.
        var extra: [Sample] {
            switch self {
            case .normal, .raw, .minWindow:
                [Sample(day: 0, hour: 9, minute: 40, app: "聊天", status: "cancelled", seconds: 3, raw: "", final: "")]
            case .errorNoWords:
                [
                    Sample(
                        day: 0, hour: 15, minute: 40, app: "聊天", status: "error", seconds: 8, raw: "", final: "",
                        error: "识别出错：语音模型没有返回结果")
                ]
            case .longText:
                [
                    Sample(
                        day: 0, hour: 15, minute: 30, app: "一个名字特别特别长的聊天应用 Pro Max", status: "pasted", seconds: 140,
                        raw: WindowDemoExport.longSentence, final: WindowDemoExport.longSentence + "\n" + WindowDemoExport.longSentence,
                        error: "整理失败：" + String(repeating: "原因也写得很长很长，", count: 8))
                ]
            default:
                []
            }
        }
    }

    /// The apps of the picture export: the "installed" ones, and the ones "running" now. Nothing real is looked at.
    private static let installedApps = [
        "com.apple.Terminal": "终端", "com.example.chat": "聊天", "com.example.notes": "备忘录", "com.example.mail": "邮件",
        "com.example.long": "一个名字特别特别长的聊天应用 Pro Max",
    ]
    static let appLookup = AppLookup(
        name: { installedApps[$0] },
        running: { [KnownApp(bundleID: "com.example.mail", name: "邮件"), KnownApp(bundleID: "com.example.chat", name: "聊天")] },
        app: { _ in nil })

    /// The nine states of the dictionary and modes pages.
    private enum PageScene: CaseIterable {
        case dictNormal, dictEmpty, dictMany, dictReminder, dictRefused
        case modesPyramid, modesClean, modesMinWindow, modesApps

        var page: WindowPage {
            switch self {
            case .dictNormal, .dictEmpty, .dictMany, .dictReminder, .dictRefused: .dictionary
            default: .modes
            }
        }

        var slug: String {
            switch self {
            case .dictNormal: "normal"
            case .dictEmpty: "empty"
            case .dictMany: "many-and-long"
            case .dictReminder: "one-character-reminder"
            case .dictRefused: "refused"
            case .modesPyramid: "pyramid-default"
            case .modesClean: "preview-clean"
            case .modesMinWindow: "min-window"
            case .modesApps: "apps-terminal-and-gone"
            }
        }

        /// The pages that are long are shot tall, so the whole of them is in the picture.
        var size: NSSize {
            switch self {
            case .modesMinWindow: MainWindowController.minimumSize
            case .dictMany, .modesApps: NSSize(width: MainWindowController.defaultSize.width, height: 980)
            default: MainWindowController.defaultSize
            }
        }

        func configure(_ settings: inout AppSettings) {
            switch self {
            case .dictNormal, .dictReminder, .dictRefused:
                settings.dictionary.replace.append(Replacement(from: "欧拉玛", to: "Ollama"))
            case .dictEmpty:
                settings.dictionary.terms = []
                settings.dictionary.replace = []
            case .dictMany:
                settings.dictionary.terms += (1...24).map { "专有名词\($0)" }
                    + [String(repeating: "很长很长的一个词", count: 4).prefix(30).description, "Anthropic Claude Code Max Plan"]
                settings.dictionary.replace += [
                    Replacement(from: "欧拉玛", to: "Ollama"),
                    Replacement(from: "一段特别特别长的、听成了别的样子的话，用来看这一行会不会撑破", to: "应该写成这样的一段同样很长的话，换行以后两边都要看得全"),
                ]
                settings.dictionary.replace += (1...6).map { Replacement(from: "听错的词\($0)", to: "对的词\($0)") }
            case .modesPyramid, .modesClean:
                settings.apps["com.example.chat"] = AppOverride(mode: .raw)
            case .modesMinWindow:
                settings.output.mode = .clean
                settings.apps["com.example.chat"] = AppOverride(mode: .raw)
                settings.apps["com.example.notes"] = AppOverride(mode: .pyramid, autoSend: false)
            case .modesApps:
                settings.apps["com.apple.Terminal"] = AppOverride(autoSend: true)
                settings.apps["com.example.chat"] = AppOverride(mode: .raw)
                settings.apps["com.example.notes"] = AppOverride(mode: .clean, autoSend: false, sendKey: .cmdEnter)
                settings.apps["com.example.long"] = AppOverride(autoSend: true)
                settings.apps["com.example.gone"] = AppOverride(mode: .clean)
                settings.apps["dev.warp.Warp-Stable"] = AppOverride(autoSend: true)
            }
        }

        /// What was typed and tried in the boxes, and the mode previewed.
        @MainActor func prepare(_ model: WindowModel) {
            switch self {
            case .dictReminder:
                model.pairDraft.from = "他"
                model.pairDraft.to = "她"
                _ = model.pairDraft.submit(existing: model.settings.settings.dictionary.replace)
            case .dictRefused:
                model.termDraft.text = "claude"
                _ = model.termDraft.submit(existing: model.settings.settings.dictionary.terms)
                model.pairDraft.from = "克劳德"
                model.pairDraft.to = "Claude Code"
                _ = model.pairDraft.submit(existing: model.settings.settings.dictionary.replace)
            case .modesClean:
                model.setMode(.clean)
            default:
                break
            }
        }
    }

    /// The states of the settings page. The page is longer than the window, so the scenes about its lower half are shot tall.
    private enum SettingsScene: CaseIterable {
        case normal, scrolledToEnd, micMissing, micTesting, micSilent, modelServiceDown, modelServiceSlow, modelMissing
        case oldSwitchesOff, oldSwitchesOffEnd, unreadable, consequences, consequencesEnd, minWindow
        case loginOn, loginOff, loginApproval, loginNotFound, loginError, loginTestBuild

        var slug: String {
            switch self {
            case .normal: "normal"
            case .scrolledToEnd: "scrolled-to-end"
            case .micMissing: "mic-missing"
            case .micTesting: "mic-testing"
            case .micSilent: "mic-heard-nothing"
            case .modelServiceDown: "model-service-down"
            case .modelServiceSlow: "model-service-slow"
            case .modelMissing: "model-missing"
            case .oldSwitchesOff: "old-switches-off"
            case .oldSwitchesOffEnd: "old-switches-off-scrolled-to-end"
            case .unreadable: "settings-unreadable"
            case .consequences: "choices-with-consequences"
            case .consequencesEnd: "choices-with-consequences-scrolled-to-end"
            case .minWindow: "min-window"
            case .loginOn: "login-on"
            case .loginOff: "login-off"
            case .loginApproval: "login-requires-approval"
            case .loginNotFound: "login-not-found"
            case .loginError: "login-error"
            case .loginTestBuild: "login-test-build"
            }
        }

        var size: NSSize {
            switch self {
            case .loginOn, .loginOff, .loginApproval, .loginNotFound, .loginError, .loginTestBuild:
                NSSize(width: MainWindowController.defaultSize.width, height: 1500)
            case .minWindow: MainWindowController.minimumSize
            case .modelServiceDown, .modelServiceSlow, .modelMissing, .oldSwitchesOff, .oldSwitchesOffEnd, .unreadable, .consequences, .consequencesEnd:
                NSSize(width: MainWindowController.defaultSize.width, height: 1500)
            default: MainWindowController.defaultSize
            }
        }

        /// What an older or newer version stored, for the scene that is about settings that cannot be read.
        static let unreadableBlob = Data(
            #"{"output": {"mode": "from_the_future", "auto_send": false}, "dictionary": {"terms": ["Distill", "小蜜蜂"]}, "hotkey": {"trigger": "f13"}}"#.utf8)

        func configure(_ settings: inout AppSettings) {
            switch self {
            case .micMissing: settings.audio.inputDevice = "AirPods Pro"
            case .modelMissing: settings.llm.model = "qwen2.5:14b"
            case .oldSwitchesOff, .oldSwitchesOffEnd:
                settings.llm.enabled = false
                settings.history.enabled = false
                settings.history.audioRetentionDays = 14
            case .consequences, .consequencesEnd:
                settings.hotkey.trigger = .fn
                settings.history.keepAudio = false
                settings.ui.showInDock = false
                settings.ui.appearance = .dark
            case .minWindow:
                settings.audio.inputDevice = "scarlett"
            default: break
            }
        }

        @MainActor func configure(_ audio: DemoAudio) {
            switch self {
            case .micSilent: audio.level = 0
            case .modelServiceDown: audio.lister = DemoLister(answer: .failure(LLMError("连不上 Ollama", kind: .connection)))
            case .modelServiceSlow: audio.lister = DemoLister(answer: .failure(LLMError("慢", kind: .timeout)))
            case .loginOn: audio.login.status = .enabled
            case .loginApproval: audio.login.status = .requiresApproval
            case .loginNotFound: audio.login.status = .notFound
            case .loginError: audio.login.fails = true
            case .loginTestBuild: audio.login.status = .unavailableInTestBuild
            default: break
            }
        }
    }

    private let directory: URL
    private(set) var menuLines: [String] = []

    init(directory: URL) { self.directory = directory }

    /// How many pictures a complete run writes: every state in both appearances.
    static var pictureCount: Int {
        (Scene.allCases.count + HistoryScene.allCases.count + PageScene.allCases.count + SettingsScene.allCases.count + GuideScene.all.count) * 2
    }

    private static func noActions(_ settings: SettingsStore, windowClosed: @escaping () -> Void = {}) -> WindowActions {
        WindowActions(
            run: { _ in }, pressTrigger: {}, setMode: { mode in settings.update { $0.output.mode = mode } }, refreshSystem: {},
            copy: { _ in }, windowClosed: windowClosed)
    }

    /// The history the history page works on: pending deletions never expire by themselves, and the model service
    /// stalls or fails as the scene wants.
    private static func services(_ store: HistoryStore, polisher: DemoPolisher = DemoPolisher(behavior: .stalls)) -> HistoryServices {
        HistoryServices(
            store: store, pending: PendingDeletions(store: store, schedule: { _, _ in {} }),
            repolisher: Repolisher(
                store: store, pipeline: Pipeline(transcriber: DemoTranscriber(), polisher: polisher), settings: { AppSettings() }))
    }

    private static func scratchDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("distill-window-demo-\(UUID().uuidString)")
    }

    /// The window's life, step by step. Each line is `名称：通过` or `名称：不通过`; the caller fails on any of the latter.
    func checkLifecycle() async -> [(name: String, passed: Bool)] {
        var results: [(String, Bool)] = []
        let scratch = Self.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard let history = try? HistoryStore(directory: scratch) else { return [("历史库建不起来", false)] }
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        let model = WindowModel(
            settings: settings, services: Self.services(history), historyFailure: nil, player: DemoPlayer(), problems: { [] },
            actions: Self.noActions(settings))
        let controller = MainWindowController(model: model, autosaveName: nil)

        controller.show()
        try? await Task.sleep(for: .milliseconds(300))
        let first = controller.window
        results.append(("打开后可见且有内容", first?.isVisible == true && controller.isShown && model.isOpen))
        results.append(("显示后最小尺寸仍是 820 × 560", first?.minSize == MainWindowController.minimumSize))
        // The hosting view inside the container is what must be released, not only the container.
        weak var page = first?.contentView?.subviews.first
        results.append(("打开时承载视图存在", page != nil))
        controller.show()
        controller.show()
        results.append(("连续打开三次仍是同一个窗口", controller.window === first && NSApp.windows.filter { $0.title == "Distill" }.count == 1))

        controller.close()
        try? await Task.sleep(for: .milliseconds(400))
        results.append(("关闭后内容视图已释放", page == nil && !controller.isShown))
        results.append(("关闭后模型停止", model.isIdle))

        controller.show()
        try? await Task.sleep(for: .milliseconds(300))
        results.append(("关闭再打开后最小尺寸仍在", first?.minSize == MainWindowController.minimumSize))
        results.append(("再次打开可见且有内容", first?.isVisible == true && controller.isShown && model.isOpen))
        results.append(("再次打开仍是同一个窗口", controller.window === first))

        first?.miniaturize(nil)
        try? await Task.sleep(for: .milliseconds(1200))
        let minimised = first?.isMiniaturized == true
        controller.show()
        try? await Task.sleep(for: .milliseconds(1200))
        results.append(("最小化后打开能还原", minimised && first?.isMiniaturized == false && first?.isVisible == true))
        controller.close()

        // A frame saved too small (445 x 640, as an earlier build stored it) must come back at the minimum size with
        // its top left corner where it was. The frame is handed in; nothing real is read or written.
        let tooSmall = NSRect(x: 100, y: 100, width: 445, height: 640)
        let small = MainWindowController(model: model, autosaveName: nil, savedFrame: tooSmall)
        small.show()
        try? await Task.sleep(for: .milliseconds(300))
        let f = small.window?.frame ?? .zero
        results.append((
            "存了过小的尺寸，打开后恢复到最小尺寸",
            f.width >= MainWindowController.minimumSize.width && f.size.height >= MainWindowController.minimumSize.height
                && f.minX == tooSmall.minX && f.maxY == tooSmall.maxY
        ))
        small.close()
        return results + (await checkGuideLifecycle()) + (await checkHistoryLifecycle())
    }

    /// What the guide leaves running: the microphone only on step 1, the timers only while their step is on screen and the
    /// window is open, and the place in the guide kept for the next opening.
    private func checkGuideLifecycle() async -> [(name: String, passed: Bool)] {
        var results: [(String, Bool)] = []
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        let audio = DemoAudio()
        let guide = DemoGuide()
        let model = WindowModel(
            settings: settings, services: nil, historyFailure: nil, player: DemoPlayer(), problems: { [] },
            actions: Self.noActions(settings), apps: Self.appLookup, ownBundleID: "app.distill", settingsServices: audio.services(),
            onboardingServices: guide.services())
        let controller = MainWindowController(model: model, autosaveName: nil)
        func settle(_ milliseconds: Int = 300) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

        model.openGuide(at: .microphone)
        controller.show()
        await settle(500)
        results.append(("引导第 1 步：窗口打开后开始听麦克风，并监听设备", audio.openMicrophones == 1 && audio.listening == 1))
        model.guideNext()
        await settle()
        results.append(("引导：离开第 1 步，麦克风和设备监听都松开", audio.openMicrophones == 0 && audio.listening == 0))
        results.append(("引导第 2 步：每秒刷新的定时器在跑", !model.isIdle))
        model.guideNext()
        await settle()
        results.append(("引导第 3 步：按钮「下载」「重新下载」「暂停」各走各的", {
            model.pressSpeechModelButton("下载")
            model.pressSpeechModelButton("重试")
            model.pressSpeechModelButton("接着下载")
            model.pressSpeechModelButton("重新下载")
            model.pressSpeechModelButton("暂停")
            return guide.downloadStarts == [false, false, false, true] && guide.paused == 1
        }()))
        controller.close()
        await settle(400)
        results.append(("引导：关窗口后定时器、麦克风、设备监听全部停止", model.isIdle && audio.openMicrophones == 0 && audio.listening == 0))
        results.append(("引导：关窗口后仍记得在第 3 步", model.guide.step == .model))
        controller.show()
        await settle()
        results.append(("引导：再打开回到离开的那一步", model.guide.step == .model && !model.isIdle))
        model.openGuide(at: .tryIt)
        model.practiceText = "试试"
        model.finishGuide()
        await settle()
        results.append(("引导：开始使用记为完成，回到首页，输入框清空", guide.completed == 1 && !model.guide.isActive && model.page == .home && model.practiceText.isEmpty))
        results.append(("引导：结束后没有东西还在跑", audio.openMicrophones == 0 && audio.listening == 0))
        model.openGuide(at: .accessibility)
        await settle()
        let completedBefore = guide.completed
        model.go(.settings)
        await settle()
        results.append(("引导开着时从别处去设置页：离开引导、显示设置页、不记为完成", !model.guide.isActive && model.page == .settings && guide.completed == completedBefore && audio.openMicrophones == 0))
        model.go(.settings)
        await settle()
        model.restartGuide()
        await settle()
        results.append(("设置页「重新走一遍」：从第 1 步开始，设置页的监听停掉，换成引导自己的", model.guide.step == .microphone && model.page == .home && audio.listening == 1))
        controller.close()
        await settle(400)
        results.append(("引导重新开始后关窗口：全部停止", model.isIdle && audio.openMicrophones == 0 && audio.listening == 0))
        return results
    }

    /// What the history page leaves running (a playing recording, a waiting search) and where the keyboard goes.
    private func checkHistoryLifecycle() async -> [(name: String, passed: Bool)] {
        var results: [(String, Bool)] = []
        let scratch = Self.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard let store = try? HistoryStore(directory: scratch), (try? await Self.fill(store, extra: [], withAudio: true)) != nil else {
            return [("历史页自查的历史库建不起来", false)]
        }
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        let services = Self.services(store)
        let player = DemoPlayer()
        let model = WindowModel(
            settings: settings, services: services, historyFailure: nil, player: player, problems: { [] },
            actions: Self.noActions(settings) { Task { await services.pending.commit() } })
        let controller = MainWindowController(model: model, autosaveName: nil)

        // Playing, then closing the window.
        model.go(.history)
        controller.show()
        await model.refresh()?.value
        model.historyPage.togglePlayback()
        results.append(("播放前提：开始后确实在播放", player.isPlaying && model.historyPage.playing != nil))
        controller.close()
        try? await Task.sleep(for: .milliseconds(300))
        results.append(("播放中关窗口，播放停止", !player.isPlaying && model.historyPage.playing == nil))
        results.append(("播放中关窗口，模型空闲", model.isIdle))

        // Searching, then closing the window before the search has run.
        controller.show()
        await model.refresh()?.value
        model.historyPage.setQuery("PR")
        results.append(("搜索前提：搜索在等待中", !model.historyPage.isIdle))
        controller.close()
        try? await Task.sleep(for: .milliseconds(500))
        results.append(("搜索中关窗口，模型空闲", model.isIdle && model.historyPage.records.isEmpty))

        // Deleting, then closing the window within the six seconds.
        controller.show()
        await model.refresh()?.value
        let doomed = model.historyPage.selectedID
        model.historyPage.deleteSelected()
        results.append(("删除前提：记录在等待删除", doomed != nil && services.pending.hidden == Set([doomed].compactMap { $0 })))
        controller.close()
        try? await Task.sleep(for: .milliseconds(500))
        var gone = false
        if let doomed {
            do { gone = try await store.record(id: doomed) == nil } catch { log.error("自查读不到记录：\(error.localizedDescription, privacy: .public)") }
        }
        results.append(("删除后关窗口，记录真的删了", gone && services.pending.hidden.isEmpty))

        // Command-F: the cursor goes into the search box. From the home page, to be sure the page switches too.
        model.go(.home)
        controller.show()
        try? await Task.sleep(for: .milliseconds(500))
        func searchBoxHasFocus() -> Bool {
            guard let editor = controller.window?.firstResponder as? NSTextView, editor.isFieldEditor else { return false }
            return (editor.delegate as? NSTextField)?.placeholderString == "搜索说过的话"
        }
        results.append(("查找前提：光标还不在搜索框", !searchBoxHasFocus()))
        model.focusSearch()
        try? await Task.sleep(for: .milliseconds(600))
        results.append(("⌘F 后焦点在搜索框", model.page == .history && searchBoxHasFocus()))
        controller.close()
        return results + (await checkKeyboard(store: store, services: services, settings: settings))
    }

    /// Real events through the window, the way the keyboard reaches the history page: a click on a row, the down arrow,
    /// delete, and Escape in the search box.
    private func checkKeyboard(store: HistoryStore, services: HistoryServices, settings: SettingsStore) async -> [(name: String, passed: Bool)] {
        let model = WindowModel(
            settings: settings, services: services, historyFailure: nil, player: DemoPlayer(), problems: { [] },
            actions: Self.noActions(settings))
        let controller = MainWindowController(model: model, autosaveName: nil)
        model.go(.history)
        controller.show()
        await model.refresh()?.value
        try? await Task.sleep(for: .milliseconds(500))
        guard let window = controller.window, let content = window.contentView else { return [("键盘自查：没有窗口", false)] }
        let page = model.historyPage
        func click(x: CGFloat, y: CGFloat) {
            let point = NSPoint(x: x, y: content.bounds.height - y)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                window.sendEvent(event)
            }
        }
        func press(_ keyCode: UInt16, _ character: String) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character,
                    isARepeat: false, keyCode: keyCode) else { continue }
                window.sendEvent(event)
            }
        }
        var results: [(String, Bool)] = []
        let first = page.selectedID
        log.info("键盘自查：窗口内容 \(content.bounds.width) x \(content.bounds.height)，先选中 \(first ?? -1)")
        // Click down the list: the rows that get chosen must come in the order of the list, none skipped or repeated.
        let order = page.records.compactMap(\.id)
        var chosen: [Int64] = []
        for y in stride(from: 150, to: Int(content.bounds.height) - 40, by: 12) {
            click(x: 360, y: CGFloat(y))
            try? await Task.sleep(for: .milliseconds(50))
            if let now = page.selectedID, now != chosen.last ?? first { chosen.append(now) }
            if chosen.count == 3 { break }  // leaves rows below for the arrow key
        }
        log.info("键盘自查：点选的顺序 \(chosen) ，列表顺序 \(order)")
        results.append(("键盘前提：列表至少有五条", order.count >= 5))
        let expected = Array(order.dropFirst().prefix(chosen.count))
        results.append(("键盘：点选至少连续三行，且恰好是列表顺序", chosen.count >= 3 && chosen == expected))
        if let clicked = chosen.last {
            press(125, String(UnicodeScalar(NSDownArrowFunctionKey)!))
            try? await Task.sleep(for: .milliseconds(200))
            let expectedNext = order.firstIndex(of: clicked).flatMap { order.indices.contains($0 + 1) ? order[$0 + 1] : nil }
            results.append(("键盘：点了列表后，↓ 移动到下一行", expectedNext != nil && page.selectedID == expectedNext))
            let target = page.selectedID
            let targetRecord = page.records.first { $0.id == target }
            press(51, "\u{7f}")  // what the delete key sends
            try? await Task.sleep(for: .milliseconds(200))
            results.append(("键盘：⌫ 待删除的正是选中的那条", target != nil && services.pending.waiting == [target!]))
            let said = targetRecord.flatMap { RecordDisplay.firstLine(of: $0) }
            results.append(("键盘：撤销栏写出了删掉的那条", said != nil && page.undoBar?.detail == said && page.undoBar?.title == "已删除 1 条"))
        }
        model.focusSearch()
        try? await Task.sleep(for: .milliseconds(600))
        page.setQuery("PR")
        try? await Task.sleep(for: .milliseconds(400))
        results.append(("键盘前提：Esc 之前搜索框里有字，且焦点在搜索框", page.query == "PR" && (controller.window?.firstResponder as? NSTextView)?.isFieldEditor == true))
        press(53, "\u{1b}")
        try? await Task.sleep(for: .milliseconds(300))
        results.append(("键盘：搜索框里 Esc 清空搜索", page.query.isEmpty))
        await services.pending.commit()
        controller.close()
        return results + (await checkDictionaryKeyboard()) + (await checkAppLookups()) + (await checkPopUpMouse()) + (await checkSettingsPage())
    }

    /// Key events sent to a window the way the keyboard sends them.
    @MainActor private struct Keys {
        let window: NSWindow

        /// Through the application, as the system delivers keys (an event monitor sees it only that way).
        func press(_ keyCode: UInt16, _ character: String) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character,
                    isARepeat: false, keyCode: keyCode) else { continue }
                NSApp.sendEvent(event)
            }
        }

        func type(_ text: String) { for character in text { press(0, String(character)) } }
        func pressReturn() { press(36, "\r") }
    }

    private static func textField(in view: NSView?, placeholder: String) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.placeholderString == placeholder { return field }
        for child in view.subviews { if let found = textField(in: child, placeholder: placeholder) { return found } }
        return nil
    }

    /// Typing and Return in the dictionary page's boxes, as events through the window: a term is added, the cursor stays
    /// in its box, the left box of a replacement hands over to the right one, and blank boxes add nothing.
    private func checkDictionaryKeyboard() async -> [(name: String, passed: Bool)] {
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        let model = WindowModel(
            settings: settings, services: nil, historyFailure: nil, player: DemoPlayer(), problems: { [] },
            actions: Self.noActions(settings), apps: Self.appLookup, ownBundleID: "app.distill")
        let controller = MainWindowController(model: model, autosaveName: nil)
        model.go(.dictionary)
        controller.show()
        try? await Task.sleep(for: .milliseconds(500))
        guard let window = controller.window else { return [("词典键盘自查：没有窗口", false)] }
        let keys = Keys(window: window)
        func inBox() -> String? { ((window.firstResponder as? NSTextView)?.delegate as? NSTextField)?.placeholderString }
        func settle() async { try? await Task.sleep(for: .milliseconds(250)) }
        func focus(_ placeholder: String) async -> Bool {
            guard let field = Self.textField(in: window.contentView, placeholder: placeholder) else { return false }
            window.makeFirstResponder(field)
            await settle()
            return inBox() == placeholder
        }
        func terms() -> [String] { settings.settings.dictionary.terms }
        func pairs() -> [Replacement] { settings.settings.dictionary.replace }
        var results: [(String, Bool)] = []

        results.append(("词典键盘前提：打开词典页后在监视按键（为了选字时的回车）", FieldEditor.isWatching))
        results.append(("词典键盘前提：光标能放进「添加一个词」", await focus("添加一个词")))
        let termsBefore = terms()
        keys.type("Gemini")
        await settle()
        results.append(("词典键盘：打字进了输入框", model.termDraft.text == "Gemini"))
        keys.pressReturn()
        await settle()
        results.append(("词典键盘：回车后词进了设置，排在最后", terms() == termsBefore + ["Gemini"]))
        results.append(("词典键盘：加完后输入框清空，光标还在第一个框", model.termDraft.text.isEmpty && inBox() == "添加一个词"))

        keys.pressReturn()
        await settle()
        results.append(("词典键盘：空框按回车什么也没加，也没有提示", terms() == termsBefore + ["Gemini"] && model.termDraft.notice == nil))
        keys.type("claude")
        keys.pressReturn()
        await settle()
        results.append(("词典键盘：重复的词不加，写出原因", terms() == termsBefore + ["Gemini"] && model.termDraft.notice == .refusal("已经有「Claude」了")))

        // The input method is still choosing characters: Return belongs to it and adds nothing.
        model.termDraft.text = ""
        await settle()
        if let editor = window.firstResponder as? NSTextView {
            editor.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            results.append(("词典键盘前提：输入框里有未选定的拼音", editor.hasMarkedText()))
            keys.pressReturn()
            await settle()
            results.append(("词典键盘：选字时按回车不添加", terms() == termsBefore + ["Gemini"]))
            editor.unmarkText()
        } else {
            results.append(("词典键盘前提：输入框里有未选定的拼音", false))
        }
        model.termDraft.text = ""

        results.append(("词典键盘前提：光标能放进「听成了」", await focus("听成了")))
        let pairsBefore = pairs()
        keys.pressReturn()
        await settle()
        results.append(("词典键盘：左框空着按回车什么也没加", pairs() == pairsBefore && model.pairDraft.notice == nil && inBox() == "听成了"))
        keys.type("欧拉玛")
        keys.pressReturn()
        await settle()
        results.append(("词典键盘：右框还空着，左框按回车只把光标移到右框", pairs() == pairsBefore && inBox() == "应该是" && model.pairDraft.from == "欧拉玛"))
        keys.pressReturn()
        await settle()
        results.append(("词典键盘：两边都有字之前，右框按回车也不加", pairs() == pairsBefore))
        keys.type("Ollama")
        keys.pressReturn()
        await settle()
        results.append(("词典键盘：右框回车后替换进了设置，排在最后", pairs() == pairsBefore + [Replacement(from: "欧拉玛", to: "Ollama")]))
        results.append(("词典键盘：加完后两个框清空，光标回到左框", model.pairDraft.from.isEmpty && model.pairDraft.to.isEmpty && inBox() == "听成了"))

        // A blank left box with something in the right one adds nothing either.
        results.append(("词典键盘前提：光标能放进「应该是」", await focus("应该是")))
        keys.type("x")
        keys.pressReturn()
        await settle()
        results.append(("词典键盘：左框空着、右框有字，按回车不加", pairs() == pairsBefore + [Replacement(from: "欧拉玛", to: "Ollama")]))

        // Closing the window takes the half-typed words with it.
        controller.close()
        try? await Task.sleep(for: .milliseconds(300))
        results.append(("词典：关窗口后输入框的草稿清空", model.pairDraft.to.isEmpty && model.termDraft.text.isEmpty && model.isIdle))
        results.append(("词典：关窗口后不再监视按键", !FieldEditor.isWatching))
        return results
    }

    /// The modes page looks at apps only while it is open: not on other pages, not once the window is shut.
    private static func popUpViews(in view: NSView?) -> [PopUpMouseView] {
        guard let view else { return [] }
        return (view as? PopUpMouseView).map { [$0] } ?? view.subviews.flatMap { popUpViews(in: $0) }
    }

    /// A pop-up button opens on the mouse-down (the entries are asked once), not on the release; a timer in the tracking
    /// mode closes the menu again, and nothing else opens one.
    private func checkPopUpMouse() async -> [(name: String, passed: Bool)] {
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        settings.update { $0.apps["com.example.mail"] = AppOverride() }
        let model = WindowModel(
            settings: settings, services: nil, historyFailure: nil, player: DemoPlayer(), problems: { [] },
            actions: Self.noActions(settings), apps: Self.appLookup, ownBundleID: "app.distill")
        let controller = MainWindowController(model: model, autosaveName: nil)
        model.go(.modes)
        controller.show()
        try? await Task.sleep(for: .milliseconds(500))
        guard let window = controller.window, let target = Self.popUpViews(in: window.contentView).last else {
            return [("下拉按钮：找不到", false)]
        }
        let before = PopUpTracking.opened
        var items = 0
        var cancelled = false
        let timer = Timer(timeInterval: 0.3, repeats: false) { _ in
            MainActor.assumeIsolated {
                items = PopUpTracking.current?.items.count ?? 0
                PopUpTracking.current?.cancelTracking()
                cancelled = true
            }
        }
        RunLoop.main.add(timer, forMode: .eventTracking)
        let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        let down = NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
        if let down { window.sendEvent(down) }
        let results = [
            ("下拉按钮：按下就打开，且只问了一次", PopUpTracking.opened == before + 1 && items > 0),
            ("下拉按钮：检查用定时器把菜单关掉了", cancelled && PopUpTracking.current == nil),
        ]
        controller.close()
        return results
    }

    private func checkAppLookups() async -> [(name: String, passed: Bool)] {
        @MainActor final class Counter { var calls = 0 }
        let counter = Counter()
        let lookup = AppLookup(
            name: { id in
                counter.calls += 1
                return Self.installedApps[id]
            }, running: { counter.calls += 1; return [] }, app: { _ in nil })
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        let model = WindowModel(
            settings: settings, services: nil, historyFailure: nil, player: DemoPlayer(), problems: { [] },
            actions: Self.noActions(settings), apps: lookup, ownBundleID: "app.distill")
        let controller = MainWindowController(model: model, autosaveName: nil)
        var results: [(String, Bool)] = []

        model.refresh()
        results.append(("App 查询：窗口没开时不查", counter.calls == 0 && model.refresh() == nil))
        controller.show()
        await model.refresh()?.value
        model.go(.dictionary)
        await model.refresh()?.value
        results.append(("App 查询：首页和词典页不查", counter.calls == 0 && model.appCatalog == nil))
        model.go(.modes)
        await model.refresh()?.value
        let opened = counter.calls
        results.append(("App 查询：整理模式页打开时查了", opened > 0 && model.appCatalog?.installed["com.apple.Terminal"] == "终端"))
        results.append(("App 查询：终端那行在，且不能移除", model.overrideRows?.first?.kind == .terminal && model.overrideRows?.first?.canRemove == false))
        _ = model.addAppMenu()
        model.addApp(KnownApp(bundleID: "com.example.mail", name: "邮件"))
        results.append(("App 查询：添加后设置里有一个空的单独设置", settings.settings.apps["com.example.mail"] == AppOverride()))
        results.append(("App 查询：添加后那一行出现且叫「邮件」", model.overrideRows?.contains { $0.id == "com.example.mail" && $0.name == "邮件" } == true))
        settings.update { $0.apps["com.example.mail"] = AppOverride(mode: .clean, autoSend: nil, sendKey: .cmdEnter) }
        model.setOverrideAutoSend("com.example.mail", true)
        results.append(("App 查询：改一项不动其他项", settings.settings.apps["com.example.mail"] == AppOverride(mode: .clean, autoSend: true, sendKey: .cmdEnter)))
        model.setMode(.raw)
        results.append(("整理模式：在页面里选中走同一个入口，马上生效", settings.settings.output.mode == .raw))
        model.go(.home)
        await model.refresh()?.value
        controller.close()
        try? await Task.sleep(for: .milliseconds(300))
        let closed = counter.calls
        results.append(("App 查询：关窗口后清空，模型空闲", model.appCatalog == nil && model.isIdle && model.refresh() == nil && counter.calls == closed))
        model.go(.modes)
        results.append(("App 查询：窗口关着切页也不查", counter.calls == closed))
        controller.show()
        try? await Task.sleep(for: .milliseconds(500))
        results.append(("App 查询：再打开时又查了一次", counter.calls > closed && model.appCatalog != nil))
        controller.close()
        return results
    }

    // MARK: Settings page

    /// A flag a check flips while the model reads it.
    @MainActor private final class Flag { var on = false }

    /// A key with the Command key held, through the application the way the system delivers it.
    private static func command(_ character: String, keyCode: UInt16, window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [.command], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character,
                isARepeat: false, keyCode: keyCode) else { continue }
            NSApp.sendEvent(event)
        }
    }

    /// The settings page's life: what it leaves running (the test microphone, the device listener, the model list) and
    /// the keys that reach it, with the Dock icon on and off.
    private func checkSettingsPage() async -> [(name: String, passed: Bool)] {
        var results: [(String, Bool)] = []
        let audio = DemoAudio()
        audio.modelListInterval = .milliseconds(100)
        let recording = Flag()
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        let actions = WindowActions(
            run: { _ in }, pressTrigger: {}, setMode: { mode in settings.update { $0.output.mode = mode } }, refreshSystem: {},
            copy: { _ in }, windowClosed: {}, isRecording: { recording.on })
        let model = WindowModel(
            settings: settings, services: nil, historyFailure: nil, player: DemoPlayer(), problems: { [] }, actions: actions,
            apps: Self.appLookup, ownBundleID: "app.distill", settingsServices: audio.services())
        let controller = MainWindowController(model: model, autosaveName: nil)
        func settle(_ milliseconds: Int = 300) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
        MainMenu.install(
            MainMenu.Handlers(
                openHome: { model.go(.home) }, openHistory: { model.go(.history) }, openDictionary: { model.go(.dictionary) },
                openModes: { model.go(.modes) }, openSettings: { model.go(.settings) }, find: {}))
        defer { NSApp.mainMenu = nil }

        // Command-comma, a real key event through the menu, opens the page.
        controller.show()
        await settle(500)
        guard let window = controller.window else { return [("设置页自查：没有窗口", false)] }
        results.append(("⌘, 前提：窗口在首页，还没监听设备", model.page == .home && audio.listening == 0))
        Self.command(",", keyCode: 43, window: window)
        await settle(500)
        results.append(("⌘, 打开设置页", model.page == .settings))
        results.append(("设置页打开后监听设备，读到了模型列表", audio.listening == 1 && model.modelList.state == .loaded(DemoAudio.models)))
        results.append(("设置页打开后读到设备", model.devices == DemoAudio.devices))
        let readsOpen = audio.lister.calls.value
        await settle(700)
        results.append(("设置页开着时，模型列表每隔一会儿自己再读", audio.lister.calls.value >= readsOpen + 3 && !model.modelList.isIdle))

        // The test microphone and the window closing.
        model.micTest.toggle()
        await settle()
        results.append(("试麦克风前提：假麦克风开着，只有一个", model.micTest.state.isRunning && audio.openMicrophones == 1))
        controller.close()
        await settle()
        results.append(("试麦克风时关窗口，假麦克风已关闭", audio.openMicrophones == 0 && model.micTest.state == .idle))
        results.append(("关窗口后设备监听已停止，模型空闲", audio.listening == 0 && model.isIdle))
        let readsClosed = audio.lister.calls.value
        await settle(500)
        results.append(("关窗口后定时读取已停，不再有新的读取", audio.lister.calls.value == readsClosed && model.modelList.isIdle))

        // ... the page changing.
        controller.show()
        await settle(500)
        results.append(("再打开设置页时又监听设备", audio.listening == 1 && model.page == .settings))
        model.micTest.toggle()
        await settle()
        results.append(("试麦克风前提：又开了一个", audio.openMicrophones == 1))
        model.go(.home)
        await settle()
        results.append(("试麦克风时切页，假麦克风已关闭", audio.openMicrophones == 0 && model.micTest.state == .idle))
        results.append(("离开设置页后设备监听已停止", audio.listening == 0))
        let readsLeft = audio.lister.calls.value
        await settle(500)
        results.append(("离开设置页后定时读取已停，不再有新的读取", audio.lister.calls.value == readsLeft && model.modelList.isIdle))

        // ... a recording starting: by the app's call, and by itself if that call were missed.
        model.go(.settings)
        await settle(500)
        model.micTest.toggle()
        await settle()
        model.recordingStarted()
        results.append(("试麦克风时开始录音，假麦克风立即关闭", audio.openMicrophones == 0 && model.micTest.state == .idle))
        model.micTest.toggle()
        await settle()
        recording.on = true
        await settle()
        results.append(("试麦克风时录音开始（没人通知），自己发现并关闭", audio.openMicrophones == 0 && model.micTest.state == .idle))
        let before = audio.microphones.count
        model.micTest.toggle()
        await settle()
        results.append(("录音中不能试麦克风", audio.microphones.count == before && model.micTest.state == .idle && model.isRecordingNow))
        recording.on = false

        // ... another microphone chosen.
        model.micTest.toggle()
        await settle()
        let opened = audio.microphones.count
        model.setMicrophone("Scarlett 2i2 USB")
        await settle(500)
        results.append(("试麦克风时换设备，旧的关闭、用新的重新开始", audio.microphones.count == opened + 1 && audio.openMicrophones == 1 && audio.microphones[opened - 1].isOpen == false))
        controller.close()
        await settle()
        results.append(("换设备后关窗口，假麦克风全部关闭", audio.openMicrophones == 0))

        // ... ten seconds.
        controller.show()
        await settle(500)
        model.micTest.toggle()
        await settle()
        results.append(("十秒前提：开着", audio.openMicrophones == 1))
        await settle(10_800)
        let ended: Bool
        if case .finished = model.micTest.state { ended = true } else { ended = false }
        results.append(("试麦克风满十秒自己结束，假麦克风已关闭", ended && audio.openMicrophones == 0 && MicTest.limit == .seconds(10)))
        controller.close()
        await settle()

        // A slow model list that arrives after the page was left is not taken.
        audio.lister = DemoLister(answer: .success(["late-answer"]), delay: .seconds(1))
        controller.show()
        await settle(300)
        model.go(.home)
        await settle(1_400)
        results.append(("离开设置页后才到的模型列表不写入，列表空闲", model.modelList.state != .loaded(["late-answer"]) && model.modelList.isIdle))
        audio.lister = DemoLister(answer: .success(DemoAudio.models))
        controller.close()
        await settle()

        return results + (await checkKeysAndDock()) + (await checkDisabledSelect()) + (await checkSettingsNotices())
    }

    /// Command-V, -W, -Q and -comma with the Dock icon on and off, and the window staying when the icon goes away.
    private func checkKeysAndDock() async -> [(name: String, passed: Bool)] {
        var results: [(String, Bool)] = []
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        let model = WindowModel(
            settings: settings, services: nil, historyFailure: nil, player: DemoPlayer(), problems: { [] },
            actions: Self.noActions(settings), apps: Self.appLookup, ownBundleID: "app.distill", settingsServices: DemoAudio().services())
        let controller = MainWindowController(model: model, autosaveName: nil)
        MainMenu.install(
            MainMenu.Handlers(
                openHome: { model.go(.home) }, openHistory: { model.go(.history) }, openDictionary: { model.go(.dictionary) },
                openModes: { model.go(.modes) }, openSettings: { model.go(.settings) }, find: {}))
        defer {
            NSApp.mainMenu = nil
            NSApp.setActivationPolicy(.accessory)
        }
        func settle(_ milliseconds: Int = 300) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
        func item(_ key: String, in menu: NSMenu?) -> NSMenuItem? {
            menu?.items.compactMap(\.submenu).flatMap(\.items).first { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == .command }
        }

        for showInDock in [true, false] {
            let state = showInDock ? "程序坞图标开着" : "程序坞图标关着"
            DockIcon.apply(showInDock: showInDock) { controller.show() }
            model.go(.dictionary)
            controller.show()
            await settle(600)
            for _ in 0..<5 where !NSApp.isActive {
                NSRunningApplication.current.activate(options: [.activateAllWindows])
                controller.show()
                await settle(400)
            }
            guard let window = controller.window else { return results + [("\(state)：没有窗口", false)] }
            results.append(("\(state)：激活方式正确", NSApp.activationPolicy() == DockIcon.policy(showInDock: showInDock)))
            results.append(("\(state)：窗口可见", window.isVisible && controller.isShown))
            print("键盘自查（\(state)）：应用活跃 \(NSApp.isActive)，窗口是主要窗口 \(window.isKeyWindow)")

            // Without the user, the system will not make an app with no Dock icon the active one, and keys go to the active
            // app only. That is said in the output instead of being counted as a pass or a failure.
            let keysReach = NSApp.isActive && window.isKeyWindow
            if !keysReach { print("未验证（\(state)）：演示进程无法成为活跃应用，⌘V 和 ⌘W 的按键要在真机上试") }
            // Command-V: the menu has Paste, and with a text box in front it reaches the box's editor.
            if let field = Self.textField(in: window.contentView, placeholder: "添加一个词") {
                window.makeFirstResponder(field)
                await settle()
            }
            let pasteTarget = NSApp.target(forAction: #selector(NSText.paste(_:)), to: nil, from: nil)
            if keysReach { results.append(("\(state)：⌘V 有粘贴项，且指向输入框", item("v", in: NSApp.mainMenu)?.action == #selector(NSText.paste(_:)) && pasteTarget is NSTextView)) }
            let quit = item("q", in: NSApp.mainMenu)
            results.append(("\(state)：⌘Q 是退出项，且有对象处理", quit?.action == #selector(NSApplication.terminate(_:)) && NSApp.target(forAction: #selector(NSApplication.terminate(_:)), to: nil, from: nil) != nil))
            results.append(("\(state)：菜单里写着 ⌘, 设置…", MainMenu.describe(NSApp.mainMenu ?? NSMenu()).contains("Distill > 设置…  ⌘,")))
            Self.command(",", keyCode: 43, window: window)
            await settle(500)
            results.append(("\(state)：⌘, 打开设置页", model.page == .settings))
            if keysReach {
                Self.command("w", keyCode: 13, window: window)
                await settle(500)
                results.append(("\(state)：⌘W 关窗口", !controller.isShown))
            } else {
                controller.close()
            }
        }

        // Turning the icon off while the window is open: the window stays.
        NSApp.setActivationPolicy(.regular)
        model.go(.settings)
        controller.show()
        await settle(500)
        DockIcon.apply(showInDock: false) { if controller.isShown { controller.show() } }
        await settle(800)
        results.append(("关掉程序坞图标后窗口还在", controller.isShown && controller.window?.isVisible == true && NSApp.activationPolicy() == .accessory))
        DockIcon.apply(showInDock: true) { if controller.isShown { controller.show() } }
        await settle(500)
        results.append(("再打开程序坞图标，窗口还在", controller.window?.isVisible == true && NSApp.activationPolicy() == .regular))

        // B-007: the window's behaviour follows the icon, so it opens on the desktop, not in a full-screen Space.
        func behaviour(_ on: Bool) -> Bool {
            guard let b = controller.window?.collectionBehavior else { return false }
            return on ? b.contains(.fullScreenPrimary) : (b.contains(.fullScreenNone) && !b.contains(.fullScreenPrimary))
        }
        func setIcon(_ on: Bool) async {
            DockIcon.apply(showInDock: on, window: controller.window) { if controller.isShown { controller.show() } }
            await settle(500)
            controller.show()
        }
        await setIcon(true)
        results.append(("全屏桌面：图标开着，窗口可以全屏", behaviour(true)))
        await setIcon(false)
        results.append(("全屏桌面：图标关着，窗口不进全屏桌面", behaviour(false)))
        await setIcon(true)
        await setIcon(false)
        results.append(("全屏桌面：关、开、再关后设置正确", behaviour(false)))
        controller.close()
        controller.show()
        results.append(("全屏桌面：图标关着，关窗口后再打开设置正确", behaviour(false)))
        // Own full screen, then the icon goes: the window leaves full screen first, then the policy changes.
        await setIcon(true)
        if let window = controller.window {
            controller.onExitFullScreen = { DockIcon.apply(showInDock: false, window: controller.window) { if controller.isShown { controller.show() } } }
            window.toggleFullScreen(nil)
            for _ in 0..<30 where !window.styleMask.contains(.fullScreen) { await settle(200) }
            if window.styleMask.contains(.fullScreen) {
                await settle(1500)
                DockIcon.apply(showInDock: false, window: window) { controller.show() }
                for _ in 0..<50 where window.styleMask.contains(.fullScreen) { await settle(200) }
                await settle(800)
                results.append((
                    "全屏桌面：自己全屏时关图标，最后退出全屏、图标已关、设置正确",
                    !window.styleMask.contains(.fullScreen) && NSApp.activationPolicy() == .accessory && behaviour(false)))
            } else {
                print("未验证：这台 Mac 没有让演示窗口进入全屏，「自己全屏时关图标」要在真机上试")
            }
            controller.onExitFullScreen = nil
        }

        // The look follows the setting, for this window only.
        model.setAppearance(.dark)
        let dark = controller.window?.appearance?.name == .darkAqua
        model.setAppearance(.light)
        let light = controller.window?.appearance?.name == .aqua
        model.setAppearance(.system)
        results.append(("外观：深色、浅色、跟随系统都只改这个窗口", dark && light && controller.window?.appearance == nil && NSApp.appearance == nil))
        controller.close()
        return results
    }

    /// A disabled select box does not open with the mouse either: the view over it takes the mouse first.
    private func checkDisabledSelect() async -> [(name: String, passed: Bool)] {
        func box(disabled: Bool) -> some View {
            SelectBox(label: "试", options: [(1, "一"), (2, "二")], selection: 1) { _ in }.disabled(disabled).padding(20)
        }
        var results: [(String, Bool)] = []
        for disabled in [true, false] {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: box(disabled: disabled))
            window.center()
            window.orderFront(nil)
            try? await Task.sleep(for: .milliseconds(400))
            guard let target = Self.popUpViews(in: window.contentView).first else {
                results.append(("下拉框自查：找不到覆盖的视图", false))
                window.close()
                continue
            }
            let before = PopUpTracking.opened
            let timer = Timer(timeInterval: 0.3, repeats: false) { _ in MainActor.assumeIsolated { PopUpTracking.current?.cancelTracking() } }
            RunLoop.main.add(timer, forMode: .eventTracking)
            let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
            if let down = NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
                window.sendEvent(down)
            }
            timer.invalidate()
            let opened = PopUpTracking.opened - before
            results.append((disabled ? "不可用的下拉框：按下鼠标不弹出菜单" : "可用的下拉框：按下鼠标弹出菜单（对照）", disabled ? (opened == 0 && !target.isEnabled) : (opened == 1 && target.isEnabled)))
            window.close()
        }
        return results
    }

    /// Settings that could not be read are said in the problem list and on the page, from one source.
    private func checkSettingsNotices() async -> [(name: String, passed: Bool)] {
        var results: [(String, Bool)] = []
        let defaults = InMemoryDefaults()
        defaults.set(SettingsScene.unreadableBlob, forKey: SettingsStore.defaultsKey)
        let settings = SettingsStore(defaults: defaults, configURL: nil)
        let problems = { menuProblems(ProblemInputs(settingsUnreadable: !settings.unreadableSections.isEmpty)) }
        let model = WindowModel(
            settings: settings, services: nil, historyFailure: nil, player: DemoPlayer(), problems: problems,
            actions: Self.noActions(settings), apps: Self.appLookup, ownBundleID: "app.distill", settingsServices: DemoAudio().services())
        let controller = MainWindowController(model: model, autosaveName: nil)
        controller.show()
        try? await Task.sleep(for: .milliseconds(400))
        let bar = model.home.problems.first
        results.append(("读不出来的设置：首页提示条写明，按钮是「查看设置」", bar?.message == "有设置读不出来，已改回默认值" && bar?.buttonTitle == "查看设置"))
        results.append(("读不出来的设置：菜单里是同一条", problems().first?.text == "有设置读不出来，已改回默认值：点此查看设置"))
        if let bar { model.run(bar) }
        results.append(("读不出来的设置：点「查看设置」到设置页", model.page == .settings))
        results.append(("读不出来的设置：页面写明是哪一段", UnreadableSettings.pageMessage(settings.unreadableSections) == "「发送」的设置读不出来，已改回默认值。原来的内容另存了一份"))
        results.append(("读不出来的设置：词典没丢，原始内容另存了一份", settings.settings.dictionary.terms == ["Distill", "小蜜蜂"] && defaults.data(forKey: SettingsStore.unreadableKey) == SettingsScene.unreadableBlob))
        controller.close()
        return results
    }

    /// Returns the number of pictures written.
    func run() async -> Int {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            log.error("演示图目录建不了：\(error.localizedDescription, privacy: .public)")
            return 0
        }
        let scratch = Self.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        log.info("SwiftUI 自带的菜单栏：\(NSApp.mainMenu?.items.map(\.title).joined(separator: "、") ?? "无", privacy: .public)")
        menuLines = MainMenu.describe(MainMenu.make(.none))

        var written = 0
        for (index, scene) in Scene.allCases.enumerated() {
            for (appearance, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                let file = String(format: "%02d-home-%@-%@.png", index + 1, scene.slug, name)
                if await shoot(scene, appearance: appearance, file: file, scratch: scratch) { written += 1 }
            }
        }
        for (index, scene) in HistoryScene.allCases.enumerated() {
            for (appearance, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                let file = String(format: "%02d-history-%@-%@.png", index + 1, scene.slug, name)
                if await shoot(scene, appearance: appearance, file: file, scratch: scratch) { written += 1 }
            }
        }
        for (index, scene) in PageScene.allCases.enumerated() {
            for (appearance, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                let prefix = scene.page == .dictionary ? "dictionary" : "modes"
                let file = String(format: "%02d-%@-%@-%@.png", index + 1, prefix, scene.slug, name)
                if await shoot(scene, appearance: appearance, file: file, scratch: scratch) { written += 1 }
            }
        }
        for (index, scene) in SettingsScene.allCases.enumerated() {
            for (appearance, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                let file = String(format: "%02d-settings-%@-%@.png", index + 1, scene.slug, name)
                if await shoot(scene, appearance: appearance, file: file) { written += 1 }
            }
        }
        for (index, scene) in GuideScene.all.enumerated() {
            for (appearance, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                let file = String(format: "%02d-onboarding-step%d-%@-%@.png", index + 1, scene.step.rawValue + 1, scene.slug, name)
                if await shoot(scene, appearance: appearance, file: file) { written += 1 }
            }
        }
        return written
    }

    private func shoot(_ scene: Scene, appearance: NSAppearance.Name, file: String, scratch: URL) async -> Bool {
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        settings.update { scene.configure(&$0) }
        var inputs = ProblemInputs()
        scene.configure(&inputs)
        let problems = menuProblems(inputs)

        let history: HistoryStore?
        var failure: String?
        do {
            history = scene.records == .unreadable ? nil : try HistoryStore(directory: scratch.appendingPathComponent(file))
            failure = history == nil ? "unable to open database file" : nil
            if let history { try await Self.fill(history, scene.records) }
        } catch {
            log.error("演示用的历史建不起来：\(error.localizedDescription, privacy: .public)")
            return false
        }

        let model = WindowModel(
            settings: settings, services: history.map { Self.services($0) }, historyFailure: failure, player: DemoPlayer(),
            problems: { problems }, actions: Self.noActions(settings))
        let controller = MainWindowController(model: model, autosaveName: nil)
        controller.show()
        guard let window = controller.window else { return false }
        window.appearance = NSAppearance(named: appearance)
        window.setContentSize(scene.size)
        Self.placeAwayFromPointer(window)
        await model.refresh()?.value
        // Layout, the first draw and the switch of appearance.
        try? await Task.sleep(for: .milliseconds(700))
        return await save(window, controller: controller, as: file)
    }

    private func shoot(_ scene: HistoryScene, appearance: NSAppearance.Name, file: String, scratch: URL) async -> Bool {
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        let history: HistoryStore?
        do {
            history = scene == .unreadable ? nil : try HistoryStore(directory: scratch.appendingPathComponent(file))
            if let history, scene.hasRecords { try await Self.fill(history, extra: scene.extra, withAudio: scene.hasAudio) }
        } catch {
            log.error("演示用的历史建不起来：\(error.localizedDescription, privacy: .public)")
            return false
        }
        let services = history.map { Self.services($0, polisher: scene.polisher) }
        let player = DemoPlayer()
        let model = WindowModel(
            settings: settings, services: services, historyFailure: history == nil ? "unable to open database file" : nil,
            player: player, problems: { [] }, actions: Self.noActions(settings))
        model.go(.history)
        let controller = MainWindowController(model: model, autosaveName: nil)
        controller.show()
        guard let window = controller.window else { return false }
        window.appearance = NSAppearance(named: appearance)
        window.setContentSize(scene.size)
        Self.placeAwayFromPointer(window)
        await model.refresh()?.value

        let page = model.historyPage
        var organizing: Task<Void, Never>?
        switch scene {
        case .raw:
            page.showRaw(true)
        case .noMatches:
            page.setQuery("不存在的词")
            await page.settled()
        case .longText:
            if let long = page.records.first(where: { ($0.appName ?? "").hasPrefix("一个名字特别") })?.id { page.select(long) }
        case .errorNoWords:
            if let id = page.records.first(where: { $0.status == "error" })?.id { page.select(id) }
        case .organizing, .organizingFailed:
            if let id = page.selectedID, let services { organizing = services.repolisher.start(id: id, mode: .clean) }
            if scene == .organizingFailed { await organizing?.value }
            try? await Task.sleep(for: .milliseconds(100))
        case .deletedPending:
            page.deleteSelected()
            page.deleteSelected()
            await page.settled()
        case .playing:
            player.elapsed = 12
            page.togglePlayback()
        default:
            break
        }
        // Layout, the first draw and the switch of appearance.
        try? await Task.sleep(for: .milliseconds(700))
        let saved = await save(window, controller: controller, as: file)
        organizing?.cancel()
        return saved
    }

    private func shoot(_ scene: PageScene, appearance: NSAppearance.Name, file: String, scratch: URL) async -> Bool {
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        settings.update { scene.configure(&$0) }
        let history: HistoryStore
        do {
            history = try HistoryStore(directory: scratch.appendingPathComponent(file))
            // The name the history remembers for an app that is not on this Mac any more.
            try await Self.insert(
                [Sample(day: 0, hour: 9, minute: 5, app: "旧的记事本", status: "sent", seconds: 4, raw: "原文", final: "终稿", bundle: "com.example.gone")],
                into: history, withAudio: false)
        } catch {
            log.error("演示用的历史建不起来：\(error.localizedDescription, privacy: .public)")
            return false
        }
        let model = WindowModel(
            settings: settings, services: Self.services(history), historyFailure: nil, player: DemoPlayer(), problems: { [] },
            actions: Self.noActions(settings), apps: Self.appLookup, ownBundleID: "app.distill")
        model.go(scene.page)
        scene.prepare(model)
        let controller = MainWindowController(model: model, autosaveName: nil)
        controller.show()
        guard let window = controller.window else { return false }
        window.appearance = NSAppearance(named: appearance)
        window.setContentSize(scene.size)
        Self.placeAwayFromPointer(window)
        await model.refresh()?.value
        // Layout, the first draw and the switch of appearance.
        try? await Task.sleep(for: .milliseconds(700))
        return await save(window, controller: controller, as: file)
    }

    private func shoot(_ scene: SettingsScene, appearance: NSAppearance.Name, file: String) async -> Bool {
        let defaults = InMemoryDefaults()
        if scene == .unreadable { defaults.set(SettingsScene.unreadableBlob, forKey: SettingsStore.defaultsKey) }
        let settings = SettingsStore(defaults: defaults, configURL: nil)
        settings.update { scene.configure(&$0) }
        let audio = DemoAudio()
        scene.configure(audio)
        let model = WindowModel(
            settings: settings, services: nil, historyFailure: nil, player: DemoPlayer(),
            problems: { menuProblems(ProblemInputs(settingsUnreadable: !settings.unreadableSections.isEmpty)) },
            actions: Self.noActions(settings), apps: Self.appLookup, ownBundleID: "app.distill", settingsServices: audio.services())
        model.go(.settings)
        let controller = MainWindowController(model: model, autosaveName: nil)
        controller.show()
        guard let window = controller.window else { return false }
        window.appearance = NSAppearance(named: appearance)
        window.setContentSize(scene.size)
        Self.placeAwayFromPointer(window)
        await model.refresh()?.value
        switch scene {
        case .micTesting:
            model.micTest.toggle()
            try? await Task.sleep(for: .milliseconds(400))
        case .micSilent:
            model.micTest.toggle()
            try? await Task.sleep(for: .milliseconds(300))
            model.micTest.toggle()
        case .loginError:
            model.loginItem.set(true)
        default: break
        }
        // Layout, the first draw and the switch of appearance.
        try? await Task.sleep(for: .milliseconds(700))
        if [.scrolledToEnd, .oldSwitchesOffEnd, .consequencesEnd, .loginOn, .loginOff, .loginApproval, .loginNotFound, .loginError, .loginTestBuild].contains(scene) {
            Self.scrollToEnd(window)
            try? await Task.sleep(for: .milliseconds(400))
        }
        return await save(window, controller: controller, as: file)
    }

    private func shoot(_ scene: GuideScene, appearance: NSAppearance.Name, file: String) async -> Bool {
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        settings.update { scene.settings(&$0) }
        let guide = DemoGuide()
        scene.guide(guide)
        let audio = DemoAudio()
        scene.audio(audio)
        let model = WindowModel(
            settings: settings, services: nil, historyFailure: nil, player: DemoPlayer(), problems: { [] },
            actions: Self.noActions(settings), apps: Self.appLookup, ownBundleID: "app.distill", settingsServices: audio.services(),
            onboardingServices: guide.services())
        model.openGuide(at: scene.step)
        let controller = MainWindowController(model: model, autosaveName: nil)
        controller.show()
        guard let window = controller.window else { return false }
        window.appearance = NSAppearance(named: appearance)
        window.setContentSize(scene.size)
        Self.placeAwayFromPointer(window)
        await model.refresh()?.value
        await scene.prepare(model, guide)
        if scene.wait > .zero { try? await Task.sleep(for: scene.wait) }
        // Layout, the first draw and the switch of appearance.
        try? await Task.sleep(for: .milliseconds(700))
        return await save(window, controller: controller, as: file)
    }

    /// The page's scroll view, moved to its last screen.
    private static func scrollToEnd(_ window: NSWindow) {
        func find(_ view: NSView?) -> NSScrollView? {
            guard let view else { return nil }
            if let scroll = view as? NSScrollView, scroll.documentView != nil { return scroll }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        guard let scroll = find(window.contentView), let document = scroll.documentView else {
            log.error("演示图：找不到设置页的滚动视图")
            return
        }
        let bottom = max(0, document.bounds.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? bottom : 0))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func save(_ window: NSWindow, controller: MainWindowController, as file: String) async -> Bool {
        let png = Self.picture(of: window)
        controller.close()
        try? await Task.sleep(for: .milliseconds(100))
        guard let png else {
            log.error("截图失败：\(file, privacy: .public)")
            return false
        }
        do {
            try png.write(to: directory.appendingPathComponent(file))
            return true
        } catch {
            log.error("演示图写不进去：\(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// SwiftUI's hover follows the pointer even when the window ignores mouse events, so a picture would show a hover
    /// fill wherever the user's mouse happens to be. The window stays in the middle of the screen (a window outside
    /// every screen is drawn with other colours) unless that puts the pointer over it; then it slides sideways until
    /// the pointer is just outside, partly off the screen.
    private static func placeAwayFromPointer(_ window: NSWindow) {
        window.center()
        let pointer = NSEvent.mouseLocation
        if window.frame.contains(pointer) {
            var origin = window.frame.origin
            origin.x = pointer.x - window.frame.width - 1  // left edge of the pointer
            if let screen = NSScreen.main, origin.x < screen.frame.minX - window.frame.width + 40 {
                origin.x = pointer.x + 1
            }
            window.setFrameOrigin(origin)
        }
        print("演示图：指针 \(NSStringFromPoint(pointer))，窗口 \(NSStringFromRect(window.frame))，包含指针：\(window.frame.contains(pointer))")
    }

    /// The window with its title bar buttons, at the screen's scale.
    private static func picture(of window: NSWindow) -> Data? {
        guard let frameView = window.contentView?.superview,
            let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds)
        else { return nil }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: Made-up history

    private struct Sample {
        var day: Int  // 0 today, 1 yesterday
        var hour: Int
        var minute: Int
        var app: String
        var status: String
        var seconds: Double
        var raw: String
        var final: String
        var mode = "pyramid"
        var error: String?
        var bundle: String?
    }

    private nonisolated static let longSentence = String(repeating: "这是一段特别长的话，用来检查单行省略号会不会把右边的应用名和状态挤掉，", count: 6)

    private static let samples: [Sample] = [
        Sample(
            day: 1, hour: 9, minute: 22, app: "聊天", status: "sent", seconds: 12,
            raw: "明天下午三点，不对，是四点，在三楼的那个大会议室开会，记得带上电脑，哦对了，还有上次的那个报价单",
            final: "明天下午四点在三楼大会议室开会，记得带上电脑和上次的报价单。"),
        Sample(
            day: 1, hour: 16, minute: 15, app: "邮件", status: "pasted", seconds: 34,
            raw: "呃跟大家同步一下这周的进展啊，就是那个新版本的首页改版基本上做完了，然后呢，设计稿那边还有两个页面没出",
            final: "新版首页改版基本完成，下周收尾并测试。\n1. 设计稿：还有两个页面没出，大概下周二给到。\n2. 性能：主要是图片太大，已经在压缩。"),
        Sample(day: 1, hour: 18, minute: 40, app: "聊天", status: "empty", seconds: 29, raw: "那边那边。", final: ""),
        Sample(
            day: 0, hour: 10, minute: 31, app: "聊天", status: "sent", seconds: 5, raw: "嗯好的好的，那就这么定了啊，我晚点把文件发你",
            final: "好的，那就这么定了，我晚点把文件发你。", mode: "clean"),
        Sample(
            day: 0, hour: 11, minute: 8, app: "备忘录", status: "pasted", seconds: 18,
            raw: "帮我记一下啊今天要干的事儿，第一个是给王总回个邮件，然后要把那个合同再看一遍",
            final: "帮我记一下今天要做的四件事。\n1. 给王总回邮件。\n2. 把合同再看一遍。\n3. 下午去银行办事。\n4. 晚上给我妈打电话。"),
        Sample(
            day: 0, hour: 14, minute: 52, app: "聊天", status: "sent", seconds: 21,
            raw: "那个PR我review了一下，整体没啥问题，就是有两个地方要改一下，一个是那个API的timeout设得太短了",
            final: "PR整体没问题，有两个地方要改。\n1. API的timeout太短，只有三秒，建议改成十秒。\n2. retry的逻辑没有加backoff，容易把下游打挂。"),
    ]

    /// The home page's records.
    private static func fill(_ store: HistoryStore, _ kind: Records) async throws {
        guard kind != .none else { return }
        var all = samples
        if kind == .longText {
            all.append(
                Sample(
                    day: 0, hour: 15, minute: 30, app: "一个名字特别特别长的聊天应用 Pro Max", status: "pasted", seconds: 140,
                    raw: longSentence, final: longSentence, mode: "clean"))
        }
        try await insert(all, into: store, withAudio: false)
    }

    /// The history page's records: the usual ones and a few more. A recording file exists for each (an empty stand-in),
    /// unless the scene is the one without recordings.
    private static func fill(_ store: HistoryStore, extra: [Sample], withAudio: Bool) async throws {
        try await insert(samples + extra, into: store, withAudio: withAudio)
    }

    private static func insert(_ all: [Sample], into store: HistoryStore, withAudio: Bool) async throws {
        var calendar = Calendar.current
        calendar.timeZone = .current
        try FileManager.default.createDirectory(at: store.audioDirectory, withIntermediateDirectories: true)
        for (index, sample) in all.enumerated() {
            let day = calendar.date(byAdding: .day, value: -sample.day, to: Date()) ?? Date()
            let at = calendar.date(bySettingHour: sample.hour, minute: sample.minute, second: 0, of: day) ?? day
            var audioPath: String?
            if withAudio {
                let file = store.audioDirectory.appendingPathComponent("demo-\(index).wav")
                try Data("RIFF".utf8).write(to: file)
                audioPath = file.path
            }
            try await store.insert(
                HistoryRecord(
                    createdAt: HistoryStore.createdAt(at), mode: sample.mode, status: sample.status, rawText: sample.raw,
                    finalText: sample.final, appName: sample.app, appBundleID: sample.bundle, audioSeconds: sample.seconds, error: sample.error,
                    audioPath: audioPath))
        }
    }
}
