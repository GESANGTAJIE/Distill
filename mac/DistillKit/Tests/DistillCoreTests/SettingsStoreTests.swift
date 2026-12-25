import Foundation
import Testing
@testable import DistillCore

/// Every test gets its own in-memory UserDefaults and temp directory; the real ones are never touched.
@MainActor
private final class Sandbox {
    let suite = "distill-test-\(UUID().uuidString)"
    let defaults = InMemoryDefaults()
    let directory: URL
    var configURL: URL { directory.appendingPathComponent("config.toml") }

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
@Suite struct SettingsStoreTests {
    @Test func firstLaunchImportsConfigTomlOnce() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let toml = "[llm]\nmodel = \"imported\"\n[output]\nauto_send = false\n"
        try toml.write(to: box.configURL, atomically: true, encoding: .utf8)

        let first = SettingsStore(defaults: box.defaults, configURL: box.configURL)
        #expect(first.settings.llm.model == "imported")
        #expect(first.settings.output.autoSend == false)
        #expect(box.defaults.data(forKey: SettingsStore.defaultsKey) != nil)

        // Editing the file afterwards changes nothing; the file itself is never rewritten.
        let edited = "[llm]\nmodel = \"edited\"\n"
        try edited.write(to: box.configURL, atomically: true, encoding: .utf8)
        let second = SettingsStore(defaults: box.defaults, configURL: box.configURL)
        #expect(second.settings.llm.model == "imported")
        #expect(try String(contentsOf: box.configURL, encoding: .utf8) == edited)
    }

    @Test func configTomlIsLeftUntouchedByImport() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let toml = "[llm]\r\nmodel = \"x\"\r\nbroken line\r\n"
        try Data(toml.utf8).write(to: box.configURL)
        let store = SettingsStore(defaults: box.defaults, configURL: box.configURL)
        #expect(store.warnings.count == 1)
        #expect(try Data(contentsOf: box.configURL) == Data(toml.utf8))
    }

    @Test func missingConfigGivesDefaultsAndCountsAsImported() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let store = SettingsStore(defaults: box.defaults, configURL: box.configURL)
        #expect(store.settings == AppSettings())
        #expect(store.warnings.isEmpty)
        try "[llm]\nmodel = \"late\"\n".write(to: box.configURL, atomically: true, encoding: .utf8)
        #expect(SettingsStore(defaults: box.defaults, configURL: box.configURL).settings == AppSettings())
    }

    @Test func nilConfigPathNeverReadsAFile() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        #expect(SettingsStore(defaults: box.defaults, configURL: nil).settings == AppSettings())
    }

    @Test func updatesPersistAndReload() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let store = SettingsStore(defaults: box.defaults, configURL: nil)
        store.update {
            $0.output.mode = .clean
            $0.apps["a.b"] = AppOverride(autoSend: true)
        }
        let again = SettingsStore(defaults: box.defaults, configURL: nil)
        #expect(again.settings.output.mode == .clean)
        #expect(again.settings.apps["a.b"] == AppOverride(autoSend: true))
        #expect(again.effective(bundleID: "a.b").autoSend == true)
    }

    @Test func oldStoredDataWithMissingKeysStillLoads() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        box.defaults.set(Data(#"{"llm": {"model": "old"}}"#.utf8), forKey: SettingsStore.defaultsKey)
        let store = SettingsStore(defaults: box.defaults, configURL: nil)
        #expect(store.settings.llm.model == "old")
        #expect(store.settings.hotkey == HotkeySettings())
        #expect(store.warnings.isEmpty)
    }

    // MARK: The user hears about it (plan 0013)

    @Test func aFailedSaveIsReportedUntilASaveWorksAgain() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        let store = SettingsStore(defaults: box.defaults, configURL: nil)
        #expect(store.problemMessage == nil && store.pageMessage == nil)
        store.update { $0.llm.temperature = .nan }  // JSON has no such number
        #expect(store.problemMessage == "设置没有保存，重新打开后会变回原来的")
        #expect(store.pageMessage == store.problemMessage)
        store.update { $0.llm.temperature = 0.3 }
        #expect(store.problemMessage == nil && store.pageMessage == nil)
    }

    @Test func whatCouldNotBeImportedIsNamedOnTheSettingsPage() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        try "[audio]\nmax_seconds = 0\n[llm]\nmodel = \"kept\"\n".write(to: box.configURL, atomically: true, encoding: .utf8)
        let store = SettingsStore(defaults: box.defaults, configURL: box.configURL)
        #expect(store.settings.llm.model == "kept" && store.settings.audio.maxSeconds == 300)
        #expect(store.problemMessage == "旧配置有几项没导入，用了默认值")
        #expect(store.pageMessage == "导入旧配置时有问题：配置项 audio.max_seconds 非法（必须大于 0），已使用默认值")
        // Imported once: the next start has nothing to report.
        #expect(SettingsStore(defaults: box.defaults, configURL: box.configURL).problemMessage == nil)
    }

    @Test func corruptStoredDataFallsBackToDefaultsWithAWarning() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        box.defaults.set(Data("garbage".utf8), forKey: SettingsStore.defaultsKey)
        let store = SettingsStore(defaults: box.defaults, configURL: nil)
        #expect(store.settings == AppSettings())
        #expect(store.warnings.count == 1)
    }
}

// N13: a value that cannot be read costs only its own section, never the dictionary.

/// Remembers the order of writes, so a test can tell what was already stored when something else was written.
private final class RecordingDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]
    /// Each write: the key, and whether `settings.unreadable` already held something at that moment.
    private(set) var writes: [(key: String, unreadableAlreadyKept: Bool)] = []

    init() { super.init(suiteName: nil)! }

    override func object(forKey key: String) -> Any? { values[key] }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func set(_ value: Any?, forKey key: String) {
        writes.append((key, values[SettingsStore.unreadableKey] != nil))
        values[key] = value
    }
}

@MainActor
@Suite struct UnreadableSettingsTests {
    /// What a newer version might have saved: a mode this version does not know, next to a dictionary.
    static let newerBlob = Data(
        #"{"output": {"mode": "from_the_future", "auto_send": false}, "dictionary": {"terms": ["小蜜蜂"], "replace": [{"from": "a", "to": "b"}]}, "hotkey": {"trigger": "f13"}}"#
            .utf8)

    @Test func oneBadValueDoesNotCostTheDictionary() throws {
        let defaults = InMemoryDefaults()
        defaults.set(Self.newerBlob, forKey: SettingsStore.defaultsKey)
        let store = SettingsStore(defaults: defaults, configURL: nil)
        #expect(store.settings.dictionary.terms == ["小蜜蜂"])
        #expect(store.settings.dictionary.replace == [Replacement(from: "a", to: "b")])
        #expect(store.settings.hotkey.trigger == .f13)
    }

    @Test func onlyTheBrokenSectionGetsItsDefaultsAndIsNamed() {
        let defaults = InMemoryDefaults()
        defaults.set(Self.newerBlob, forKey: SettingsStore.defaultsKey)
        let store = SettingsStore(defaults: defaults, configURL: nil)
        // The whole of `output` is reset, including the valid auto_send: a section is the unit.
        #expect(store.settings.output == OutputSettings())
        #expect(store.unreadableSections == [.output])
        #expect(UnreadableSettings.pageMessage(store.unreadableSections) == "「发送」的设置读不出来，已改回默认值。原来的内容另存了一份")
    }

    @Test func theOriginalBytesAreKeptBeforeTheRepairedSettingsAreWrittenBack() throws {
        let defaults = RecordingDefaults()
        defaults.set(Self.newerBlob, forKey: SettingsStore.defaultsKey)
        let before = defaults.writes.count
        let store = SettingsStore(defaults: defaults, configURL: nil)
        let writes = defaults.writes.dropFirst(before)
        #expect(writes.map(\.key) == [SettingsStore.unreadableKey, SettingsStore.defaultsKey])
        #expect(writes.last?.unreadableAlreadyKept == true)
        #expect(defaults.data(forKey: SettingsStore.unreadableKey) == Self.newerBlob)
        // Written back: the next launch reads it without a problem.
        let again = SettingsStore(defaults: defaults, configURL: nil)
        #expect(again.unreadableSections.isEmpty)
        #expect(again.settings.dictionary.terms == ["小蜜蜂"])
        #expect(store.unreadableSections == [.output])
    }

    @Test func aBlobThatIsNotJSONGivesDefaultsButKeepsTheBytes() {
        let defaults = InMemoryDefaults()
        defaults.set(Data("garbage".utf8), forKey: SettingsStore.defaultsKey)
        let store = SettingsStore(defaults: defaults, configURL: nil)
        #expect(store.settings == AppSettings())
        #expect(Set(store.unreadableSections) == Set(SettingsSection.allCases))
        #expect(defaults.data(forKey: SettingsStore.unreadableKey) == Data("garbage".utf8))
        #expect(UnreadableSettings.pageMessage(store.unreadableSections).hasPrefix("全部设置读不出来"))
    }

    @Test func aStoredValueThatIsNotDataIsKeptToo() {
        let defaults = InMemoryDefaults()
        defaults.set("a string from somewhere", forKey: SettingsStore.defaultsKey)
        let store = SettingsStore(defaults: defaults, configURL: nil)
        #expect(store.settings == AppSettings())
        #expect(defaults.object(forKey: SettingsStore.unreadableKey) as? String == "a string from somewhere")
    }

    @Test func everySectionThatIsFineKeepsEveryValue() throws {
        var expected = AppSettings()
        expected.hotkey.trigger = .fn
        expected.hotkey.mode = .hold
        expected.audio.inputDevice = "USB Mic"
        expected.llm.model = "qwen2.5:7b"
        expected.history.audioRetentionDays = 14
        expected.ui.appearance = .dark
        expected.ui.showInDock = false
        expected.dictionary.terms = ["x"]
        expected.apps["a.b"] = AppOverride(mode: .raw, autoSend: true)
        var object = try #require(JSONSerialization.jsonObject(with: expected.jsonData()) as? [String: Any])
        object["stt"] = ["language": "klingon"]
        let defaults = InMemoryDefaults()
        defaults.set(try JSONSerialization.data(withJSONObject: object), forKey: SettingsStore.defaultsKey)
        let store = SettingsStore(defaults: defaults, configURL: nil)
        var want = expected
        want.stt = SpeechSettings()
        #expect(store.settings == want)
        #expect(store.unreadableSections == [.stt])
        #expect(UnreadableSettings.pageMessage([.stt, .llm, .dictionary]) == "「模型」、「词典」的设置读不出来，已改回默认值。原来的内容另存了一份")
    }

    @Test func perAppOverridesAreReadAppByApp() {
        let blob = Data(#"{"apps": {"good.app": {"mode": "raw"}, "bad.app": {"mode": "from_the_future"}}, "dictionary": {"terms": ["x"]}}"#.utf8)
        let defaults = InMemoryDefaults()
        defaults.set(blob, forKey: SettingsStore.defaultsKey)
        let store = SettingsStore(defaults: defaults, configURL: nil)
        #expect(store.settings.apps == ["good.app": AppOverride(mode: .raw)])
        #expect(store.unreadableSections == [.apps])
        #expect(store.settings.dictionary.terms == ["x"])
        #expect(UnreadableSettings.pageMessage(store.unreadableSections).hasPrefix("「单独设置的 App」"))
    }

    @Test func aFineStoreSaysNothingAndKeepsNothing() {
        let defaults = InMemoryDefaults()
        let first = SettingsStore(defaults: defaults, configURL: nil)
        first.update { $0.output.autoSend = false }
        let store = SettingsStore(defaults: defaults, configURL: nil)
        #expect(store.unreadableSections.isEmpty)
        #expect(defaults.object(forKey: SettingsStore.unreadableKey) == nil)
    }

    @Test func theMainWindowSettingsSurviveARoundTrip() throws {
        var settings = AppSettings()
        settings.ui.appearance = .light
        settings.ui.showInDock = false
        let back = try AppSettings(jsonData: settings.jsonData())
        #expect(back.ui.appearance == .light && back.ui.showInDock == false)
        // Stored before these two existed: they get their defaults.
        let old = try AppSettings(jsonData: Data(#"{"ui": {"sounds": false}}"#.utf8))
        #expect(!old.ui.sounds && old.ui.appearance == .system && old.ui.showInDock)
    }
}
