import Foundation
import Testing
@testable import DistillCore

@Suite struct ConfigImportTests {
    /// The one difference from the frozen Python prototype: case "numbers" sets num_threads to 0, which the app refuses.
    @Test func importMatchesPythonExceptForZeroThreads() throws {
        let fixture = try Fixtures.object("settings")
        let cases = fixture["import"] as! [[String: Any]]
        #expect(cases.count >= 20)
        for (n, c) in cases.enumerated() {
            let name = c["name"] as! String
            let toml = c["toml"] as! String
            var expected = try AppSettings(overlay: c["settings"] as! [String: Any])
            let refused = expected.stt.numThreads == 0
            if refused { expected.stt.numThreads = AppSettings().stt.numThreads }
            #expect(refused == (name == "numbers"))
            let got = ConfigImport.parse(toml)
            #expect(try sameScalars(got.settings, expected), "case \(n) [\(name)] settings differ\n got: \(got.settings)\n expected: \(expected)")
            #expect(
                got.warnings.count == (c["warnings"] as! Int) + (refused ? 1 : 0),
                "case \(n) [\(name)] warnings: \(got.warnings)")
        }
    }

    @Test func unreadableLinesAreSkippedWithTheirLineNumber() {
        let text = """
            [llm]
            model = "kept"
            this is not toml
            temperature = 0.5

            [output]
            mode = "clean
            auto_send = false
            """
        let result = ConfigImport.parse(text)
        #expect(result.settings.llm.model == "kept")
        #expect(result.settings.llm.temperature == 0.5)
        #expect(result.settings.output.mode == .pyramid)
        #expect(result.settings.output.autoSend == false)
        #expect(result.warnings.count == 2)
        #expect(result.warnings.contains { $0.contains("第 3 行") })
        #expect(result.warnings.contains { $0.contains("第 7 行") })
    }

    @Test func unsupportedSyntaxIsReportedNotGuessed() {
        let cases = [
            "[[arr]]", "a.b = 1", "x = {a = 1}", "x = \"\"\"multi\"\"\"", "x = 0x10", "x = [1, 2", "x = 1 2",
            "x = \"bad \\q escape\"", "x = \"\\ud800\"", "= 1", "x = ", "[a", "[a] junk", "x = tru",
        ]
        for text in cases {
            let result = ConfigImport.parse(text)
            #expect(result.warnings.count == 1, "\(text.debugDescription): \(result.warnings)")
            #expect(result.settings == AppSettings(), "\(text.debugDescription)")
        }
    }

    @Test func keysAfterABrokenHeaderDoNotLandInTheWrongTable() {
        let result = ConfigImport.parse("[llm]\nmodel = \"a\"\n[[oops]]\nmodel = \"b\"\n[output]\nauto_send = false\n")
        #expect(result.settings.llm.model == "a")
        #expect(result.settings.output.autoSend == false)
        #expect(result.warnings.count == 1)
    }

    @Test func duplicateKeysKeepTheFirstValue() {
        let result = ConfigImport.parse("[llm]\nmodel = \"a\"\nmodel = \"b\"\n")
        #expect(result.settings.llm.model == "a")
        #expect(result.warnings.count == 1)
    }

    @Test func lineNumbersCountCRLFOnce() {
        let result = ConfigImport.parse("[llm]\r\nmodel = \"a\"\r\nbroken\r\n")
        #expect(result.warnings.count == 1)
        #expect(result.warnings.first?.contains("第 3 行") == true)
    }

    /// Zero would mean no recording, no threads, no context or an instant timeout. The Python prototype accepts it.
    @Test func zeroIsRefusedWhereNothingWouldWork() {
        for (section, key) in [("audio", "max_seconds"), ("stt", "num_threads"), ("llm", "num_ctx"), ("llm", "timeout_seconds")] {
            let result = ConfigImport.parse("[\(section)]\n\(key) = 0\n")
            #expect(result.settings == AppSettings(), "\(key)")
            #expect(result.warnings == ["配置项 \(section).\(key) 非法（必须大于 0），已使用默认值"])
        }
        #expect(ConfigImport.parse("[audio]\nmin_seconds = 0\n[llm]\nmin_chars = 0\n").warnings.isEmpty)
    }

    @Test func emptyInputGivesDefaultsWithoutWarnings() {
        let result = ConfigImport.parse("")
        #expect(result.settings == AppSettings())
        #expect(result.warnings.isEmpty)
    }
}
