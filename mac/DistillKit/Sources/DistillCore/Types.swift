import Foundation

/// How the recognised text is organised before delivery. Raw values match config.toml and the history database.
public enum PolishMode: String, Codable, Sendable, CaseIterable {
    case pyramid
    case clean
    case raw
}

public enum SendKey: String, Codable, Sendable, CaseIterable {
    case enter
    case cmdEnter = "cmd_enter"
}

public enum DeliveryStatus: String, Codable, Sendable {
    case sent
    case pasted
    /// Pasted, but the send key was held back because the window or the user was no longer there (N23).
    case pastedNotSent
    case copied
    case failed

    /// The word in the history, which knows only where the text ended up.
    var historyStatus: String { self == .pastedNotSent ? Self.pasted.rawValue : rawValue }
}

/// The app that was in front when recording started, i.e. where the text should end up.
public struct AppInfo: Sendable, Equatable {
    public var name: String
    public var bundleID: String
    public var pid: Int32

    public init(name: String, bundleID: String, pid: Int32) {
        self.name = name
        self.bundleID = bundleID
        self.pid = pid
    }
}

/// Output settings that apply to one target app: global settings + built-in safety rules + per-app override.
public struct Effective: Sendable, Equatable {
    public var mode: PolishMode
    public var autoSend: Bool
    public var sendKey: SendKey

    public init(mode: PolishMode, autoSend: Bool, sendKey: SendKey) {
        self.mode = mode
        self.autoSend = autoSend
        self.sendKey = sendKey
    }
}

/// One row of the history database (same columns as the Python version).
/// `mode` and `status` stay strings: status also holds processing / cancelled / empty / error,
/// and rows written by other versions must round-trip untouched.
public struct HistoryRecord: Sendable, Equatable {
    public var id: Int64?
    public var createdAt: String
    public var mode: String
    public var status: String
    public var rawText: String
    public var finalText: String
    public var appName: String?
    public var appBundleID: String?
    public var audioSeconds: Double?
    public var error: String?
    public var sttEngine: String?
    public var sttMs: Int?
    public var llmModel: String?
    public var llmMs: Int?
    public var totalMs: Int?
    public var audioPath: String?

    public init(
        id: Int64? = nil, createdAt: String, mode: String, status: String,
        rawText: String = "", finalText: String = "",
        appName: String? = nil, appBundleID: String? = nil, audioSeconds: Double? = nil,
        error: String? = nil, sttEngine: String? = nil, sttMs: Int? = nil,
        llmModel: String? = nil, llmMs: Int? = nil, totalMs: Int? = nil, audioPath: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.mode = mode
        self.status = status
        self.rawText = rawText
        self.finalText = finalText
        self.appName = appName
        self.appBundleID = appBundleID
        self.audioSeconds = audioSeconds
        self.error = error
        self.sttEngine = sttEngine
        self.sttMs = sttMs
        self.llmModel = llmModel
        self.llmMs = llmMs
        self.totalMs = totalMs
        self.audioPath = audioPath
    }
}
