import Foundation
import Observation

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

public struct UISettings: Codable, Sendable, Equatable {
    public var sounds = true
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

/// Settings kept in UserDefaults as one JSON blob. The first time there is none, config.toml is imported once.
@MainActor @Observable
public final class SettingsStore {
    public static let defaultsKey = "settings"

    public private(set) var settings = AppSettings()
    /// Problems found while importing or saving; shown to the user, never fatal.
    public private(set) var warnings: [String] = []

    private let defaults: UserDefaults

    /// `configURL` is only read when `defaults` holds no settings yet, and is never modified.
    public init(defaults: UserDefaults, configURL: URL?) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey) {
            do {
                settings = try AppSettings(jsonData: data)
            } catch {
                warnings.append("已保存的设置无法读取，已使用默认值：\(error.localizedDescription)")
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
        } catch {
            warnings.append("设置保存失败：\(error.localizedDescription)")
        }
    }
}
