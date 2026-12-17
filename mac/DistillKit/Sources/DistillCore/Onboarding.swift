import Foundation

/// The four steps of the first-run guide (docs/mac-app/design.md section 5, N15).
public enum OnboardingStep: Int, Sendable, Equatable, CaseIterable, Comparable {
    case microphone, accessibility, model, tryIt

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    public var title: String {
        switch self {
        case .microphone: "先听听你的声音"
        case .accessibility: "让它替你粘贴"
        case .model: "装好两个模型"
        case .tryIt: "随便说一段"
        }
    }

    public var subtitle: String {
        switch self {
        case .microphone: "Distill 在你的 Mac 上识别语音，录音不会上传。"
        case .accessibility: "macOS 把这项权限叫「辅助功能」。有了它，Distill 才能听到快捷键，把文字放进你正在用的输入框。"
        case .model: "一个负责听，一个负责整理。都在本机运行，装好以后断网也能用。"
        case .tryIt: "不用组织语言。说乱一点，看看它会变成什么。"
        }
    }

    /// The last step ends the guide.
    public var continueTitle: String { self == .tryIt ? "开始使用" : "继续" }
}

public enum OnboardingMicrophone: Sendable, Equatable {
    case notDetermined, granted, denied, restricted
}

/// Whether the guide has been finished. It lives in UserDefaults, apart from the settings JSON, so unreadable
/// settings (N13) are not mistaken for a first launch.
public struct OnboardingFlag: @unchecked Sendable {
    public static let key = "onboarding.completed"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    public var isCompleted: Bool {
        get { defaults.object(forKey: Self.key) as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: Self.key) }
    }
}

public enum OnboardingLaunch: Sendable, Equatable {
    case dontOpen
    /// Everything was ready already (an upgrade): remember that and do not open.
    case completeWithoutOpening
    case open(OnboardingStep)
}

public struct OnboardingReadiness: Sendable, Equatable {
    public var microphone: OnboardingMicrophone
    /// The hotkey listener is really running, not only authorised.
    public var listenerRunning: Bool
    public var speechModel: SpeechModelStatus

    public init(microphone: OnboardingMicrophone, listenerRunning: Bool, speechModel: SpeechModelStatus) {
        self.microphone = microphone
        self.listenerRunning = listenerRunning
        self.speechModel = speechModel
    }

    /// Complete files of the right size; a failed load counts as not ready.
    public var isModelReady: Bool { !speechModel.blocksRecording }

    /// The first step that is not ready; "try it" when all three are.
    public var firstUnreadyStep: OnboardingStep {
        if microphone != .granted { return .microphone }
        if !listenerRunning { return .accessibility }
        if !isModelReady { return .model }
        return .tryIt
    }

    /// N15: once per launch, after the hotkey listener was started.
    public func launch(completed: Bool) -> OnboardingLaunch {
        if completed { return isModelReady ? .dontOpen : .open(.model) }
        return firstUnreadyStep == .tryIt ? .completeWithoutOpening : .open(firstUnreadyStep)
    }
}

/// What one step shows below its title: lines of text, an optional button and whether "继续" can be pressed.
public struct OnboardingContent: Sendable, Equatable {
    public var lines: [String] = []
    public var button: String?
    public var showsLevelMeter = false
    public var showsMicrophonePicker = false
    public var canContinue = false
}

public enum Onboarding {
    // MARK: Step 1

    /// `heardDevice` is the microphone that was heard at some time while this step was open.
    public static func microphone(permission: OnboardingMicrophone, test: MicTestState, heardDevice: String?) -> OnboardingContent {
        switch permission {
        case .notDetermined:
            return OnboardingContent(button: "允许使用麦克风")
        case .denied:
            return OnboardingContent(
                lines: ["之前选了不允许，系统不会再问。在「隐私与安全性 → 麦克风」里打开 Distill"], button: "打开系统设置")
        case .restricted:
            return OnboardingContent(lines: ["这台 Mac 的管理设置不允许使用麦克风，需要管理员打开"])
        case .granted:
            break
        }
        if let heardDevice {
            return OnboardingContent(lines: ["听到了，用的是 \(heardDevice)"], showsLevelMeter: true, canContinue: true)
        }
        switch test {
        case .failed:
            return OnboardingContent(lines: ["麦克风打不开，换一个麦克风再试"], button: "再听一次")
        case .finished:
            return OnboardingContent(lines: ["没听到声音。看看麦克风有没有静音，或者换一个"], button: "再听一次")
        case .idle, .opening, .listening:
            return OnboardingContent(
                lines: ["说句话，看电平条会不会动", "不动的话，换一个麦克风"], showsLevelMeter: true, showsMicrophonePicker: true)
        }
    }

    // MARK: Step 2

    /// The extra line appears this long after the button was pressed.
    public static let accessibilityHintDelay: TimeInterval = 20

    /// `buttonPressedAt` and `now` are on the same clock.
    public static func accessibility(listenerRunning: Bool, buttonPressedAt: TimeInterval?, now: TimeInterval) -> OnboardingContent {
        if listenerRunning { return OnboardingContent(lines: ["已经打开，可以继续了。"], canContinue: true) }
        var lines = ["也可以自己去：系统设置 → 隐私与安全性 → 辅助功能 → 打开 Distill"]
        if let buttonPressedAt, now - buttonPressedAt >= accessibilityHintDelay {
            lines.append("打开了还是没反应？在列表里选中 Distill，点 − 删掉，再点 + 重新添加")
        }
        return OnboardingContent(lines: lines, button: "打开系统设置")
    }

    // MARK: Step 3, speech model

    public struct ModelRow: Sendable, Equatable {
        /// Next to the name: a size, a progress, a state.
        public var status: String?
        public var button: String?
        /// 0...1 while downloading.
        public var progress: Double?
        public var note: String?
        /// Failed because no address could be reached: the file addresses and "打开模型文件夹" are shown.
        public var showsManualHelp = false
    }

    /// Megabytes of 1,000,000 bytes, rounded.
    public static func megabytes(_ bytes: Int64) -> Int { Int((Double(bytes) / 1_000_000).rounded()) }

    public static func speechModel(status: SpeechModelStatus, download: SpeechModelDownloadState, totalBytes: Int64) -> ModelRow {
        let total = megabytes(totalBytes)
        // A model that was installed but cannot be loaded is not "installed".
        let download = if case .unloadable = status, download == .installed { SpeechModelDownloadState.idle } else { download }
        switch download {
        case .downloading(let received, let size, let source):
            let fromMirror = source != SpeechModelSource.standard.first?.host
            return ModelRow(
                status: "\(megabytes(received)) / \(megabytes(size)) MB", button: "暂停",
                progress: size > 0 ? Double(received) / Double(size) : 0,
                note: fromMirror ? "\(SpeechModelSource.standard[0].host) 连不上，改从 \(source) 下载" : nil)
        case .paused(let received, let size):
            return ModelRow(
                status: "\(megabytes(received)) / \(megabytes(size)) MB", button: "继续",
                progress: size > 0 ? Double(received) / Double(size) : 0)
        case .verifying:
            return ModelRow(status: "正在校验")
        case .installed:
            return ModelRow(status: "已安装")
        case .failed(.unreachable):
            return ModelRow(button: "重试", note: "下载不了：两个下载地址都连不上。检查网络或代理后再试", showsManualHelp: true)
        case .failed(.insufficientSpace(let missing)):
            return ModelRow(button: "重试", note: "磁盘空间不够，还需要 \(max(1, megabytes(missing))) MB")
        case .failed(.mismatch):
            return ModelRow(button: "重试", note: "下回来的文件和官方的不一致，已经删掉，没有装上")
        case .failed(.writeFailed(let reason)):
            return ModelRow(button: "重试", note: "写不进模型文件夹：\(reason)")
        case .idle:
            break
        }
        switch status {
        case .missing: return ModelRow(status: "\(total) MB", button: "下载")
        case .checking: return ModelRow(status: "正在检查")
        case .ready: return ModelRow(status: "已安装")
        case .unloadable: return ModelRow(button: "重新下载", note: "模型文件无法加载，可能已损坏")
        case .mismatch: return ModelRow(button: "重新下载", note: "模型文件和官方版本不一致，识别可能出错")
        }
    }

    /// "继续" on the model step needs the speech model only.
    public static func canContinueFromModel(status: SpeechModelStatus, download: SpeechModelDownloadState) -> Bool {
        if case .unloadable = status { return false }
        if case .installed = download { return true }
        return !download.isInProgress && !status.blocksRecording && status != .checking
    }

    // MARK: Step 3, model service

    public struct PolishRow: Sendable, Equatable {
        public var status: String?
        public var button: String?
        public var action: Problem.Action?
        public var note: String?
    }

    public static let ollamaPullSize = "在终端里粘贴运行，大约 5 GB"
    public static let withoutOllamaNote = "先不装也能用，说完会粘贴原话，不整理也不发送"

    /// `model` is the name actually used. The remedies come from the problem list, so the commands exist once.
    public static func polish(
        health: LLMHealth, install: OllamaInstall, backend: LLMBackend, baseURL: String, defaultMode: PolishMode, model: String
    ) -> PolishRow {
        if defaultMode == .raw { return PolishRow(status: "原话直出不需要大模型") }
        guard let problem = llmProblem(health, backend: backend, baseURL: baseURL, ollama: install) else {
            if health == .unknown { return PolishRow(status: "正在检查") }
            return PolishRow(status: backend == .ollama ? "已在 Ollama 里找到 \(model)" : "已找到 \(model)")
        }
        if case .modelMissing = health {
            guard backend == .ollama else { return PolishRow(note: problem.message) }
            let big = health == .modelMissing(LLMPolisher.suggestedModel)
            return PolishRow(button: problem.buttonTitle, action: problem.action, note: big ? ollamaPullSize : "在终端里粘贴运行")
        }
        guard backend == .ollama, isLocalURL(baseURL) else { return PolishRow(note: "连不上 \(baseURL)，请先启动它") }
        switch install {
        case .none: return PolishRow(button: "打开 Ollama 官网", action: .openOllamaWebsite, note: withoutOllamaNote)
        case .homebrew, .app: return PolishRow(button: problem.buttonTitle, action: problem.action, note: withoutOllamaNote)
        }
    }

    // MARK: Step 4

    public static let tryPlaceholder = "整理好的话会出现在这里"

    /// `organizingWillFail`: the model service is known to be down, so the words are only pasted as they are.
    public static func tryIt(triggerLabel: String, isToggle: Bool, defaultMode: PolishMode, organizingWillFail: Bool, hasText: Bool)
        -> OnboardingContent
    {
        var lines = ["按 \(triggerLabel) 开始，\(isToggle ? "再按一次结束" : "松开结束")"]
        if defaultMode == .raw {
            lines.append("现在是原话直出，不经过整理")
        } else if organizingWillFail {
            lines.append("大模型没开，这里会是原话")
        }
        return OnboardingContent(lines: lines, canContinue: hasText)
    }
}
