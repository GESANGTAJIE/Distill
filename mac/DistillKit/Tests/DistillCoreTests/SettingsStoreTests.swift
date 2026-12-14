import Foundation
import Testing
@testable import DistillCore

/// Every test gets its own UserDefaults suite and temp directory; the real ones are never touched.
@MainActor
private final class Sandbox {
    let suite = "distill-test-\(UUID().uuidString)"
    let defaults: UserDefaults
    let directory: URL
    var configURL: URL { directory.appendingPathComponent("config.toml") }

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: suite)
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

    @Test func corruptStoredDataFallsBackToDefaultsWithAWarning() throws {
        let box = try Sandbox()
        defer { box.cleanUp() }
        box.defaults.set(Data("garbage".utf8), forKey: SettingsStore.defaultsKey)
        let store = SettingsStore(defaults: box.defaults, configURL: nil)
        #expect(store.settings == AppSettings())
        #expect(store.warnings.count == 1)
    }
}
