import Foundation

/// Which Ollama is installed on this Mac, if any.
public enum OllamaInstall: Sendable, Equatable {
    case homebrew, app, none

    public static func detect(exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> OllamaInstall {
        if exists("/opt/homebrew/opt/ollama") || exists("/usr/local/opt/ollama") { return .homebrew }
        if exists("/Applications/Ollama.app") { return .app }
        return .none
    }
}

/// One thing that stops Distill from working fully: shown at the top of the menu, one button each.
public struct Problem: Sendable, Equatable, Identifiable {
    /// Declaration order is the order in the menu: the most damaging first.
    public enum Kind: Int, Sendable, Equatable, Comparable {
        case accessibility, microphone, speechModel, pythonVersion, llm, history, settings, notifications
        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }

        /// Whether this problem puts the dot on the menu bar icon. Notifications may be off on purpose and do not
        /// affect recording or polishing, so they only show in the menu.
        public var lightsMenuBarDot: Bool { self != .notifications }
    }

    public enum Action: Sendable, Equatable {
        case openAccessibilitySettings
        case openMicrophoneSettings
        case openNotificationSettings
        case copy(String)
        case openOllamaApp
        /// The window's settings page.
        case openSettingsPage
    }

    public var kind: Kind
    /// What happened (and, when no button helps, what to do).
    public var message: String
    /// The "click here to ..." half of a menu line; empty when there is nothing to click.
    public var menuHint: String
    /// What the button says in the window; nil when there is no action.
    public var buttonTitle: String?
    public var action: Action?
    public var id: Int { kind.rawValue }

    public init(kind: Kind, message: String, menuHint: String = "", buttonTitle: String? = nil, action: Action? = nil) {
        self.kind = kind
        self.message = message
        self.menuHint = menuHint
        self.buttonTitle = buttonTitle
        self.action = action
    }

    /// The menu line: "what happened: what to do".
    public var text: String { menuHint.isEmpty ? message : "\(message)：\(menuHint)" }

    /// Problems that stop Distill from working: the ones the window shows and the menu bar dot marks.
    public var affectsUse: Bool { kind.lightsMenuBarDot }
}

public func shouldShowMenuBarDot(_ problems: [Problem]) -> Bool {
    problems.contains { $0.kind.lightsMenuBarDot }
}

public struct ProblemInputs: Sendable, Equatable {
    public var accessibilityGranted: Bool
    public var microphoneDenied: Bool
    public var speechProblem: String?
    public var pythonRunning: Bool
    public var llm: LLMHealth
    public var backend: LLMBackend
    public var baseURL: String
    public var ollama: OllamaInstall
    public var historyProblem: String?
    /// Part of the stored settings could not be read (N13).
    public var settingsUnreadable: Bool
    public var notificationsDenied: Bool

    public init(
        accessibilityGranted: Bool = true, microphoneDenied: Bool = false, speechProblem: String? = nil,
        pythonRunning: Bool = false, llm: LLMHealth = .available, backend: LLMBackend = .ollama,
        baseURL: String = "http://127.0.0.1:11434", ollama: OllamaInstall = .none, historyProblem: String? = nil,
        settingsUnreadable: Bool = false, notificationsDenied: Bool = false
    ) {
        self.accessibilityGranted = accessibilityGranted
        self.microphoneDenied = microphoneDenied
        self.speechProblem = speechProblem
        self.pythonRunning = pythonRunning
        self.llm = llm
        self.backend = backend
        self.baseURL = baseURL
        self.ollama = ollama
        self.historyProblem = historyProblem
        self.settingsUnreadable = settingsUnreadable
        self.notificationsDenied = notificationsDenied
    }
}

/// The problems in menu order. Wording follows docs/mac-app/design.md section 4.
public func menuProblems(_ input: ProblemInputs) -> [Problem] {
    var found: [Problem] = []
    func add(_ kind: Problem.Kind, _ message: String, hint: String = "", button: String? = nil, _ action: Problem.Action? = nil) {
        found.append(Problem(kind: kind, message: message, menuHint: hint, buttonTitle: button, action: action))
    }
    if !input.accessibilityGranted {
        add(.accessibility, "没有辅助功能权限，快捷键不能用", hint: "点此打开设置", button: "打开设置", .openAccessibilitySettings)
    }
    if input.microphoneDenied {
        add(.microphone, "没有麦克风权限，不能录音", hint: "点此打开设置", button: "打开设置", .openMicrophoneSettings)
    }
    if let problem = input.speechProblem {
        add(.speechModel, "语音模型不可用，说完无法识别：\(problem)")
    }
    if input.pythonRunning {
        add(.pythonVersion, "Python 版还在运行，会重复录音：请先退出它")
    }
    let ollama = input.backend == .ollama
    switch input.llm {
    case .unknown, .available:
        break
    case .unreachable:
        let lead = "大模型没开，整理会退回原文"
        switch (ollama && isLocalURL(input.baseURL) ? input.ollama : .none) {
        case .homebrew: add(.llm, lead, hint: "点此复制启动命令", button: "复制启动命令", .copy("brew services start ollama"))
        case .app: add(.llm, lead, hint: "点此打开 Ollama", button: "打开 Ollama", .openOllamaApp)
        case .none: add(.llm, lead + "：连不上 \(input.baseURL)，请先启动它")
        }
    case .modelMissing(let name):
        if ollama {
            add(.llm, "找不到模型 \(name)", hint: "点此复制下载命令", button: "复制下载命令", .copy("ollama pull \(name)"))
        } else {
            add(.llm, "找不到模型 \(name)：请在 \(input.baseURL) 的服务里加载它")
        }
    }
    if let problem = input.historyProblem {
        add(.history, problem)
    }
    if input.settingsUnreadable {
        add(.settings, UnreadableSettings.problemMessage, hint: "点此查看设置", button: "查看设置", .openSettingsPage)
    }
    if input.notificationsDenied {
        add(.notifications, "没有通知权限，整理失败时不会提醒你", hint: "点此打开设置", button: "打开设置", .openNotificationSettings)
    }
    return found
}
