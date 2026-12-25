import Foundation
import Observation
import os

// Raw values are the TOML values from docs/design.md section 5.

public enum HotkeyTrigger: String, Codable, Sendable, CaseIterable {
    case rightOption = "right_option"
    case rightCommand = "right_command"
    case rightControl = "right_control"
    case rightShift = "right_shift"
    case fn
    case f13, f14, f15, f16, f17, f18, f19
}

public enum HotkeyMode: String, Codable, Sendable, CaseIterable {
    case toggle
    case hold
}

public enum SpeechLanguage: String, Codable, Sendable, CaseIterable {
    case auto, zh, en, ja, ko, yue
}

public enum LLMBackend: String, Codable, Sendable, CaseIterable {
    case ollama
    case openai
}

public enum OutputFormat: String, Codable, Sendable, CaseIterable {
    case plain
    case markdown
}

public struct Replacement: Codable, Sendable, Equatable {
    public var from: String
    public var to: String

    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

public struct HotkeySettings: Codable, Sendable, Equatable {
    public var trigger: HotkeyTrigger = .rightOption
    public var mode: HotkeyMode = .toggle
    public var tapThresholdMs = 350
    public init() {}
}

public struct AudioSettings: Codable, Sendable, Equatable {
    public var inputDevice = ""
    public var maxSeconds: Double = 300
    public var minSeconds: Double = 0.5
    public init() {}
}

public struct SpeechSettings: Codable, Sendable, Equatable {
    public var language: SpeechLanguage = .auto
    public var numThreads = 4
    public var vadAlways = true
    public var dropBgm = false
    public var allowedLanguages = ["zh", "en", "yue"]
    public var minRelativeLevelDb: Double = 0
    public var minCharsPerSecond: Double = 0.2
    public var densityCheckMinSeconds: Double = 8
    public init() {}
}

public struct LLMSettings: Codable, Sendable, Equatable {
    public var enabled = true
    public var backend: LLMBackend = .ollama
    public var baseUrl = "http://127.0.0.1:11434"
    public var model = ""
    public var apiKey = ""
    public var temperature = 0.2
    public var numCtx = 8192
    public var keepAlive = "30m"
    public var timeoutSeconds: Double = 60
    public var minChars = 12
    public init() {}
}

public struct OutputSettings: Codable, Sendable, Equatable {
    public var mode: PolishMode = .pyramid
    public var autoSend = true
    public var sendKey: SendKey = .enter
    public var format: OutputFormat = .plain
    public var pasteDelayMs = 250
    public var restoreClipboard = true
    public var restoreDelayMs = 1000
    public init() {}
}

public struct DictionarySettings: Codable, Sendable, Equatable {
    public var terms = ["Distill", "Typeless", "Claude", "Ollama", "Qwen"]
    /// Ordered: pairs run one after another, so the order is part of the meaning.
    public var replace = [Replacement(from: "克劳德", to: "Claude")]
    public init() {}
}

public struct HistorySettings: Codable, Sendable, Equatable {
    public var enabled = true
    public var keepAudio = true
    public var audioRetentionDays = 7
    public init() {}
}

/// The main window's look; the overlay is always dark and the menu bar menu follows the system.
public enum Appearance: String, Codable, Sendable, CaseIterable {
    case system, light, dark
}

public struct UISettings: Codable, Sendable, Equatable {
    public var sounds = true
    public var appearance: Appearance = .system
    public var showInDock = true
    public init() {}
}

public struct AppOverride: Codable, Sendable, Equatable {
    public var mode: PolishMode?
    public var autoSend: Bool?
    public var sendKey: SendKey?

    public init(mode: PolishMode? = nil, autoSend: Bool? = nil, sendKey: SendKey? = nil) {
        self.mode = mode
        self.autoSend = autoSend
        self.sendKey = sendKey
    }
}

public struct AppSettings: Codable, Sendable, Equatable {
    public var hotkey = HotkeySettings()
    public var audio = AudioSettings()
    public var stt = SpeechSettings()
    public var llm = LLMSettings()
    public var output = OutputSettings()
    public var dictionary = DictionarySettings()
    public var history = HistorySettings()
    public var ui = UISettings()
    public var apps: [String: AppOverride] = [:]

    public init() {}

    /// Terminal-like apps never get an automatic Enter unless the user overrides it for that app.
    public static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "dev.warp.Warp",
        "com.mitchellh.ghostty", "org.alacritty", "io.alacritty", "net.kovidgoyal.kitty",
        "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio",
    ]

    /// Global output settings + built-in safety rule + per-app override (the override wins).
    public func effective(bundleID: String?) -> Effective {
        var result = Effective(mode: output.mode, autoSend: output.autoSend, sendKey: output.sendKey)
        guard let bundleID, !bundleID.isEmpty else { return result }
        if Self.terminalBundleIDs.contains(bundleID) { result.autoSend = false }
        if let override = apps[bundleID] {
            if let mode = override.mode { result.mode = mode }
            if let autoSend = override.autoSend { result.autoSend = autoSend }
            if let sendKey = override.sendKey { result.sendKey = sendKey }
        }
        return result
    }
}

/// The parts of the settings that are read one by one (N13). The title is what the settings page calls it.
public enum SettingsSection: String, Sendable, CaseIterable {
    case hotkey, audio, stt, llm, output, dictionary, history, ui, apps

    public var title: String {
        switch self {
        case .hotkey: "快捷键"
        case .audio: "声音"
        case .output: "发送"
        case .llm, .stt: "模型"
        case .history: "历史"
        case .ui: "通用"
        case .dictionary: "词典"
        case .apps: "单独设置的 App"
        }
    }

    /// The order the page lists them in.
    fileprivate var order: Int {
        [SettingsSection.hotkey, .audio, .output, .llm, .stt, .history, .ui, .dictionary, .apps].firstIndex(of: self) ?? 0
    }
}

/// What is said to the user about settings that could not be read.
public enum UnreadableSettings {
    /// The line in the problem list (home page and menu).
    public static let problemMessage = "有设置读不出来，已改回默认值"

    /// The line at the top of the settings page: which parts, in the page's own words.
    public static func pageMessage(_ sections: [SettingsSection]) -> String {
        let tail = "读不出来，已改回默认值。原来的内容另存了一份"
        if Set(sections) == Set(SettingsSection.allCases) { return "全部设置" + tail }
        var titles: [String] = []
        for section in sections.sorted(by: { $0.order < $1.order }) where !titles.contains(section.title) { titles.append(section.title) }
        return titles.map { "「\($0)」" }.joined(separator: "、") + "的设置" + tail
    }
}

// MARK: - Storage format

/// Keys are stored as snake_case, like config.toml. Bundle ids under `apps` are data, not keys: leave them alone.
private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

private func isAppID(_ path: [CodingKey]) -> Bool {
    path.count == 2 && path[0].stringValue == "apps"
}

private func snakeCased(_ camel: String) -> String {
    var out = ""
    for c in camel {
        if c.isUppercase { out += "_" + c.lowercased() } else { out.append(c) }
    }
    return out
}

private func camelCased(_ snake: String) -> String {
    var out = ""
    var upper = false
    for c in snake {
        if c == "_" { upper = true } else if upper { out += c.uppercased(); upper = false } else { out.append(c) }
    }
    return out
}

private func deepMerge(_ base: [String: Any], _ overlay: [String: Any]) -> [String: Any] {
    var result = base
    for (key, value) in overlay {
        if let sub = value as? [String: Any], let baseSub = base[key] as? [String: Any] {
            result[key] = deepMerge(baseSub, sub)
        } else {
            result[key] = value
        }
    }
    return result
}

extension AppSettings {
    /// Defaults first, then the given values on top: keys that are missing keep their default,
    /// so adding a setting later never makes old data unreadable.
    init(overlay: [String: Any]) throws {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .custom { path in
            let key = path.last?.stringValue ?? ""
            return AnyKey(stringValue: isAppID(path) ? key : snakeCased(key))
        }
        let defaults = try JSONSerialization.jsonObject(with: encoder.encode(AppSettings()))
        let merged = deepMerge(defaults as? [String: Any] ?? [:], overlay)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom { path in
            let key = path.last?.stringValue ?? ""
            return AnyKey(stringValue: isAppID(path) ? key : camelCased(key))
        }
        self = try decoder.decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: merged))
    }

    public init(jsonData: Data) throws {
        guard let object = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "设置不是一个 JSON 对象"))
        }
        try self.init(overlay: object)
    }

    private mutating func take(_ section: SettingsSection, from other: AppSettings) {
        switch section {
        case .hotkey: hotkey = other.hotkey
        case .audio: audio = other.audio
        case .stt: stt = other.stt
        case .llm: llm = other.llm
        case .output: output = other.output
        case .dictionary: dictionary = other.dictionary
        case .history: history = other.history
        case .ui: ui = other.ui
        case .apps: apps = other.apps
        }
    }

    /// Reads the stored settings section by section (N13): a part that cannot be read gets its defaults and is named,
    /// every other part keeps all its values. The apps are read app by app. Not JSON at all: everything is default.
    static func recovering(from data: Data) -> (settings: AppSettings, unreadable: [SettingsSection]) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return (AppSettings(), SettingsSection.allCases)
        }
        var result = AppSettings()
        var unreadable: [SettingsSection] = []
        for section in SettingsSection.allCases {
            guard let value = object[section.rawValue] else { continue }
            if section == .apps {
                guard let apps = value as? [String: Any] else {
                    unreadable.append(.apps)
                    continue
                }
                var broken = false
                for (id, entry) in apps {
                    if let one = try? AppSettings(overlay: ["apps": [id: entry]]) { result.apps[id] = one.apps[id] } else { broken = true }
                }
                if broken { unreadable.append(.apps) }
            } else if let one = try? AppSettings(overlay: [section.rawValue: value]) {
                result.take(section, from: one)
            } else {
                unreadable.append(section)
            }
        }
        return (result, unreadable)
    }

    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.keyEncodingStrategy = .custom { path in
            let key = path.last?.stringValue ?? ""
            return AnyKey(stringValue: isAppID(path) ? key : snakeCased(key))
        }
        return try encoder.encode(self)
    }
}

// MARK: - Store

private let log = Logger(subsystem: "app.distill", category: "settings")

/// Settings kept in UserDefaults as one JSON blob. The first time there is none, config.toml is imported once.
@MainActor @Observable
public final class SettingsStore {
    public nonisolated static let defaultsKey = "settings"
    /// Where the stored value goes when part of it could not be read, before the usable part is written back.
    public nonisolated static let unreadableKey = "settings.unreadable"

    public private(set) var settings = AppSettings()
    /// The parts that could not be read when the store was opened and were reset to their defaults (N13).
    public private(set) var unreadableSections: [SettingsSection] = []
    /// What was wrong when the store was opened (importing or reading); never fatal.
    public private(set) var warnings: [String] = []
    /// The last change did not reach the disk. Cleared by the next save that works.
    public private(set) var saveFailed = false

    /// The line in the problem list, the most damaging first; nil when nothing is wrong.
    public var problemMessage: String? {
        if saveFailed { return "设置没有保存，重新打开后会变回原来的" }
        if !unreadableSections.isEmpty { return UnreadableSettings.problemMessage }
        return warnings.isEmpty ? nil : "旧配置有几项没导入，用了默认值"
    }

    /// The same at the top of the settings page, with the details.
    public var pageMessage: String? {
        if saveFailed { return problemMessage }
        if !unreadableSections.isEmpty { return UnreadableSettings.pageMessage(unreadableSections) }
        return warnings.isEmpty ? nil : "导入旧配置时有问题：" + warnings.joined(separator: "；")
    }

    private let defaults: UserDefaults

    /// `configURL` is only read when `defaults` holds no settings yet, and is never modified.
    public init(defaults: UserDefaults, configURL: URL?) {
        self.defaults = defaults
        if let stored = defaults.object(forKey: Self.defaultsKey) {
            let recovered = (stored as? Data).map(AppSettings.recovering(from:)) ?? (AppSettings(), SettingsSection.allCases)
            settings = recovered.0
            if !recovered.1.isEmpty {
                // What was stored is kept first; only then are the usable settings written over it.
                defaults.set(stored, forKey: Self.unreadableKey)
                unreadableSections = recovered.1
                warnings.append("已保存的设置有读不出来的部分，已改回默认值，原来的内容另存在 \(Self.unreadableKey)")
                persist()
            }
            return
        }
        if let configURL, FileManager.default.fileExists(atPath: configURL.path) {
            do {
                let data = try Data(contentsOf: configURL)
                if let text = String(data: data, encoding: .utf8) {
                    let result = ConfigImport.parse(text)
                    settings = result.settings
                    warnings = result.warnings
                } else {
                    warnings.append("config.toml 不是 UTF-8 编码，已使用默认设置")
                }
            } catch {
                warnings.append("无法读取 config.toml，已使用默认设置：\(error.localizedDescription)")
            }
        }
        persist()
    }

    public func update(_ change: (inout AppSettings) -> Void) {
        change(&settings)
        persist()
    }

    public func effective(bundleID: String?) -> Effective {
        settings.effective(bundleID: bundleID)
    }

    private func persist() {
        do {
            defaults.set(try settings.jsonData(), forKey: Self.defaultsKey)
            saveFailed = false
        } catch {
            log.error("设置保存失败：\(error.localizedDescription)")
            saveFailed = true
        }
    }
}
