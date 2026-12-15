import Foundation
import Testing

@testable import DistillCore

@Suite struct AppOverrideListTests {
    private let terminal = "com.apple.Terminal"
    private let iterm = "com.googlecode.iterm2"
    private let chat = "com.example.chat"

    private func rows(
        _ apps: [String: AppOverride] = [:], installed: [String: String] = ["com.apple.Terminal": "终端"], history: [String: String] = [:]
    ) -> [OverrideRow] {
        AppOverrideList.rows(apps: apps, installed: installed, history: history)
    }

    // MARK: Order and kinds

    @Test func anInstalledTerminalIsListedEvenWithNothingStored() throws {
        let list = rows()
        #expect(list.map(\.id) == [terminal])
        let row = try list.element(0)
        #expect(row.name == "终端" && row.kind == .terminal && !row.canRemove && !row.hasDefaultSend)
        #expect(row.mode == nil && row.autoSend == false)
        #expect(row.note == "回车会执行命令，所以默认不自动发送")
    }

    @Test func aTerminalThatIsNotInstalledIsNotListed() {
        #expect(rows(installed: [:]).isEmpty)
    }

    @Test func terminalsComeFirstThenTheRestByName() {
        let installed = [terminal: "终端", iterm: "iTerm", chat: "聊天", "com.example.mail": "邮件", "com.example.a": "Alpha"]
        let apps = [chat: AppOverride(), "com.example.mail": AppOverride(), "com.example.a": AppOverride()]
        #expect(rows(apps, installed: installed).map(\.name) == ["iTerm", "终端", "Alpha", "聊天", "邮件"])
    }

    @Test func aTerminalSwitchedToSendingSaysWhatThatMeans() throws {
        let row = try rows([terminal: AppOverride(autoSend: true)]).element(0)
        #expect(row.autoSend == true)
        #expect(row.note == "会自动按回车，说的话会被当成命令执行")
        // A stored "no" reads the same as nothing stored.
        let no = try rows([terminal: AppOverride(autoSend: false)]).element(0)
        #expect(no.autoSend == false && no.note == "回车会执行命令，所以默认不自动发送")
    }

    @Test func anAppThatIsGoneKeepsItsNameFromTheHistoryOrFallsBackToTheId() throws {
        let apps = [chat: AppOverride(mode: .raw), "com.example.old": AppOverride()]
        let list = rows(apps, installed: [:], history: [chat: "聊天"])
        #expect(list.map(\.name) == ["com.example.old", "聊天"])
        let gone = try list.element(1)
        #expect(gone.kind == .missing && gone.canRemove && gone.hasDefaultSend && gone.note == "已不在这台 Mac 上" && gone.mode == .raw)
        #expect(try list.element(0).note == "已不在这台 Mac 上")
    }

    @Test func aTerminalThatIsGoneButWasSetUpFallsIntoTheMissingOnes() throws {
        let row = try rows([terminal: AppOverride(autoSend: true)], installed: [:], history: [terminal: "终端"]).element(0)
        #expect(row.kind == .missing && row.name == "终端" && row.autoSend == true && row.canRemove)
    }

    @Test func aStoredSendKeyIsShownInTheNote() throws {
        let cmd = try rows([chat: AppOverride(sendKey: .cmdEnter)], installed: [chat: "聊天"]).element(0)
        #expect(cmd.note == "发送键：⌘ 回车" && cmd.kind == .added)
        let enter = try rows([chat: AppOverride(sendKey: .enter)], installed: [chat: "聊天"]).element(0)
        #expect(enter.note == "发送键：回车")
        let terminalRow = try rows([terminal: AppOverride(sendKey: .cmdEnter)]).element(0)
        #expect(terminalRow.note == "回车会执行命令，所以默认不自动发送 · 发送键：⌘ 回车")
        #expect(try rows([chat: AppOverride()], installed: [chat: "聊天"]).element(0).note == nil)
    }

    // MARK: Changing one item

    @Test func changingOneItemKeepsTheOthers() {
        var settings = AppSettings()
        settings.apps[chat] = AppOverride(mode: .clean, autoSend: true, sendKey: .cmdEnter)
        settings.setOverride(chat) { $0.mode = .raw }
        #expect(settings.apps[chat] == AppOverride(mode: .raw, autoSend: true, sendKey: .cmdEnter))
        settings.setOverride(chat) { $0.autoSend = nil }
        #expect(settings.apps[chat] == AppOverride(mode: .raw, autoSend: nil, sendKey: .cmdEnter))
        settings.setOverride("com.example.new") { $0.mode = .pyramid }
        #expect(settings.apps["com.example.new"] == AppOverride(mode: .pyramid))
    }

    @Test func settingBackToDefaultKeepsTheRowUntilItIsRemoved() {
        var settings = AppSettings()
        settings.setOverride(chat) { $0.mode = .raw }
        settings.setOverride(chat) { $0.mode = nil }
        #expect(settings.apps[chat] == AppOverride())
        #expect(rows(settings.apps, installed: [chat: "聊天"]).map(\.id) == [chat])
    }

    @MainActor @Test func anOverrideWithNothingSetSurvivesSavingAndLoading() throws {
        let defaults = InMemoryDefaults()
        let store = SettingsStore(defaults: defaults, configURL: nil)
        store.update { $0.setOverride("com.example.chat") { _ in } }
        store.update { $0.setOverride("com.example.mail") { $0.sendKey = .cmdEnter } }
        let again = SettingsStore(defaults: defaults, configURL: nil)
        #expect(again.settings.apps["com.example.chat"] == AppOverride())
        #expect(again.settings.apps["com.example.mail"] == AppOverride(sendKey: .cmdEnter))
        #expect(again.warnings.isEmpty)
    }

    @MainActor @Test func theOtherItemsOfAnImportedOverrideSurviveAChange() throws {
        let toml = "[apps.\"com.example.chat\"]\nmode = \"clean\"\nsend_key = \"cmd_enter\"\n"
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.toml")
        try toml.write(to: url, atomically: true, encoding: .utf8)
        let store = SettingsStore(defaults: InMemoryDefaults(), configURL: url)
        #expect(store.settings.apps["com.example.chat"]?.sendKey == .cmdEnter)
        store.update { $0.setOverride("com.example.chat") { $0.mode = .raw } }
        #expect(store.settings.apps["com.example.chat"] == AppOverride(mode: .raw, autoSend: nil, sendKey: .cmdEnter))
    }

    // MARK: The add menu

    private func app(_ id: String, _ name: String) -> KnownApp { KnownApp(bundleID: id, name: name) }

    @Test func theMenuHasRunningAppsThenRecentOnesWithoutRepeats() {
        let menu = AddAppMenu.make(
            running: [app("b", "备忘录"), app("a", "Alpha"), app("m", "邮件")],
            history: [app("m", "邮件"), app("c", "聊天"), app("d", "文档")], existing: [], ownBundleID: "own")
        #expect(menu.running.map(\.bundleID) == ["a", "b", "m"])
        #expect(menu.recent.map(\.bundleID) == ["c", "d"])
    }

    @Test func theMenuLeavesOutWhatIsListedItselfAndAppsWithoutAnId() {
        let menu = AddAppMenu.make(
            running: [app("own", "Distill"), app("", "无编号"), app("a", "Alpha"), app("listed", "已有")],
            history: [app("own", "Distill"), app("", "无编号"), app("listed", "已有"), app("z", "Zed")], existing: ["listed"], ownBundleID: "own")
        #expect(menu.running.map(\.bundleID) == ["a"])
        #expect(menu.recent.map(\.bundleID) == ["z"])
    }

    @Test func theRecentGroupHoldsTenAtMostAndNothingIsEmpty() {
        let history = (0..<15).map { app("id\($0)", "App \($0)") }
        let menu = AddAppMenu.make(running: [], history: history, existing: [], ownBundleID: "own")
        #expect(menu.recent.map(\.bundleID) == (0..<10).map { "id\($0)" })
        #expect(menu.running.isEmpty && !menu.isEmpty)
        #expect(AddAppMenu.make(running: [], history: [], existing: [], ownBundleID: "own").isEmpty)
    }

    @Test func anAppPickedInTheApplicationsFolderIsRefusedWithAReason() {
        #expect(AddAppMenu.refusal(bundleID: "a", existing: ["a"], ownBundleID: "own") == "已经在列表里了")
        #expect(AddAppMenu.refusal(bundleID: "own", existing: [], ownBundleID: "own") == "在 Distill 里说话只粘贴或复制，不用单独设置")
        #expect(AddAppMenu.refusal(bundleID: nil, existing: [], ownBundleID: "own") == "这个 App 没有编号，不能单独设置")
        #expect(AddAppMenu.refusal(bundleID: "", existing: [], ownBundleID: "own") == "这个 App 没有编号，不能单独设置")
        #expect(AddAppMenu.refusal(bundleID: "b", existing: ["a"], ownBundleID: "own") == nil)
    }

    // MARK: Apps seen in the history

    @Test func theHistoryKnowsItsAppsNewestFirstWithTheirLatestName() async throws {
        let (store, directory) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        func record(_ at: String, _ id: String?, _ name: String?) -> HistoryRecord {
            var r = historyRecord(at, app: name)
            r.appBundleID = id
            return r
        }
        _ = try await store.insert(record("2026-12-14T10:00:00+00:00", "com.a", "旧名字"))
        _ = try await store.insert(record("2026-12-15T10:00:00+00:00", "com.b", "邮件"))
        _ = try await store.insert(record("2026-12-15T11:00:00+00:00", "com.a", "聊天"))
        _ = try await store.insert(record("2026-12-15T12:00:00+00:00", nil, "没编号"))
        _ = try await store.insert(record("2026-12-15T12:30:00+00:00", "", "空编号"))
        #expect(try await store.knownApps() == [KnownApp(bundleID: "com.a", name: "聊天"), KnownApp(bundleID: "com.b", name: "邮件")])
    }
}
