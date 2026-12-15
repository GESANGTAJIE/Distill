import Foundation

/// An app as the system or the history knows it.
public struct KnownApp: Equatable, Hashable, Sendable {
    public var bundleID: String
    public var name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

/// What the modes page needs from the system, so the page works the same on a real Mac and in the picture export.
/// All of it only reads.
public struct AppLookup: Sendable {
    /// The display name of an installed app (not one in the Trash), by bundle id.
    public var name: @MainActor @Sendable (String) -> String?
    /// The ordinary apps that are running now.
    public var running: @MainActor @Sendable () -> [KnownApp]
    /// The app at a place the user chose in the Applications folder; the id is nil when it has none.
    public var app: @MainActor @Sendable (URL) -> (bundleID: String?, name: String)?

    public init(
        name: @escaping @MainActor @Sendable (String) -> String?, running: @escaping @MainActor @Sendable () -> [KnownApp],
        app: @escaping @MainActor @Sendable (URL) -> (bundleID: String?, name: String)?
    ) {
        self.name = name
        self.running = running
        self.app = app
    }

    public static let none = AppLookup(name: { _ in nil }, running: { [] }, app: { _ in nil })
}

/// One line of "单独设置某个 App".
public struct OverrideRow: Equatable, Sendable, Identifiable {
    public enum Kind: Sendable, Equatable {
        /// A built-in terminal that is installed: it is always listed and cannot be removed.
        case terminal
        case added
        /// Set for an app that is not on this Mac any more.
        case missing
    }

    public var id: String
    public var name: String
    public var kind: Kind
    /// Under the name; nil when there is nothing to say.
    public var note: String?
    /// nil follows the default mode.
    public var mode: PolishMode?
    /// nil follows the default way of sending (a terminal shows "不自动发送": it never sends unless told to).
    public var autoSend: Bool?

    public var canRemove: Bool { kind != .terminal }
    /// A terminal has only "自动发送" and "不自动发送": there is no default way for it to follow.
    public var hasDefaultSend: Bool { kind != .terminal }
}

public enum AppOverrideList {
    public static let terminalAutoSendNote = "会自动按回车，说的话会被当成命令执行"
    public static let terminalDefaultNote = "回车会执行命令，所以默认不自动发送"
    public static let missingNote = "已不在这台 Mac 上"

    public static func sendKeyName(_ key: SendKey) -> String {
        switch key {
        case .enter: "回车"
        case .cmdEnter: "⌘ 回车"
        }
    }

    /// `installed` and `history` are names by bundle id: the apps found on this Mac, and the names the history has seen.
    /// The installed terminals come first, then every other app in the list by name.
    public static func rows(apps: [String: AppOverride], installed: [String: String], history: [String: String]) -> [OverrideRow] {
        func make(_ id: String, kind: OverrideRow.Kind, name: String) -> OverrideRow {
            let stored = apps[id] ?? AppOverride()
            var notes: [String] = []
            switch kind {
            case .terminal: notes.append(stored.autoSend == true ? terminalAutoSendNote : terminalDefaultNote)
            case .missing: notes.append(missingNote)
            case .added: break
            }
            if let key = stored.sendKey { notes.append("发送键：\(sendKeyName(key))") }
            return OverrideRow(
                id: id, name: name, kind: kind, note: notes.isEmpty ? nil : notes.joined(separator: " · "), mode: stored.mode,
                autoSend: kind == .terminal ? (stored.autoSend ?? false) : stored.autoSend)
        }
        func byName(_ a: OverrideRow, _ b: OverrideRow) -> Bool {
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
        let terminals = AppSettings.terminalBundleIDs.compactMap { id in installed[id].map { make(id, kind: .terminal, name: $0) } }
        let others = apps.keys.filter { !(AppSettings.terminalBundleIDs.contains($0) && installed[$0] != nil) }.map { id in
            installed[id].map { make(id, kind: .added, name: $0) } ?? make(id, kind: .missing, name: history[id] ?? id)
        }
        return terminals.sorted(by: byName) + others.sorted(by: byName)
    }
}

extension AppSettings {
    /// Changing one item of an app's own settings leaves the others as they are (an imported `send_key`, for one).
    public mutating func setOverride(_ id: String, _ change: (inout AppOverride) -> Void) {
        var stored = apps[id] ?? AppOverride()
        change(&stored)
        apps[id] = stored
    }
}

/// The "添加 App" menu: what the user may pick, in groups.
public struct AddAppMenu: Equatable, Sendable {
    public var running: [KnownApp]
    public var recent: [KnownApp]

    public var isEmpty: Bool { running.isEmpty && recent.isEmpty }

    public static let recentLimit = 10

    /// `history` is newest first. An app already in the list, Distill itself and an app with no id are left out; the
    /// second group does not repeat the first.
    public static func make(running: [KnownApp], history: [KnownApp], existing: Set<String>, ownBundleID: String) -> AddAppMenu {
        func allowed(_ app: KnownApp) -> Bool {
            !app.bundleID.isEmpty && app.bundleID != ownBundleID && !existing.contains(app.bundleID)
        }
        var seen = Set<String>()
        let first = running.filter(allowed).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .filter { seen.insert($0.bundleID).inserted }
        let second = history.filter(allowed).filter { seen.insert($0.bundleID).inserted }
        return AddAppMenu(running: first, recent: Array(second.prefix(recentLimit)))
    }

    /// Why an app chosen in the Applications folder cannot be set on its own; nil when it can.
    public static func refusal(bundleID: String?, existing: Set<String>, ownBundleID: String) -> String? {
        guard let bundleID, !bundleID.isEmpty else { return "这个 App 没有编号，不能单独设置" }
        if bundleID == ownBundleID { return "在 Distill 里说话只粘贴或复制，不用单独设置" }
        if existing.contains(bundleID) { return "已经在列表里了" }
        return nil
    }
}
