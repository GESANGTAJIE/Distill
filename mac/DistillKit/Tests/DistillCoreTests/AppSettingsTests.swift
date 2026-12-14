import Foundation
import Testing
@testable import DistillCore

private func settings(from object: Any) throws -> AppSettings {
    try AppSettings(overlay: object as! [String: Any])
}

@Suite struct AppSettingsTests {
    let fixture: [String: Any]

    init() throws {
        fixture = try Fixtures.object("settings")
    }

    @Test func defaultsMatchPython() throws {
        #expect(try sameScalars(AppSettings(), settings(from: fixture["defaults"] as Any)))
    }

    @Test func terminalListMatchesPython() {
        let scalars = { (ids: [String]) in Set(ids.map { $0.unicodeScalars.map { $0.value } }) }
        #expect(scalars(Array(AppSettings.terminalBundleIDs)) == scalars(fixture["terminal_bundle_ids"] as! [String]))
    }

    @Test func effectiveMatchesPython() throws {
        let cases = fixture["effective"] as! [[String: Any]]
        #expect(cases.count >= 5)
        for c in cases {
            let name = c["name"] as! String
            let s = try settings(from: c["settings"] as Any)
            for check in c["checks"] as! [[String: Any]] {
                let bundleID = check["bundle_id"] as? String
                let expected = check["expected"] as! [String: Any]
                let got = s.effective(bundleID: bundleID)
                #expect(got.mode.rawValue == expected["mode"] as? String, "[\(name)] \(bundleID ?? "nil") mode")
                #expect(got.autoSend == expected["auto_send"] as? Bool, "[\(name)] \(bundleID ?? "nil") auto_send")
                #expect(got.sendKey.rawValue == expected["send_key"] as? String, "[\(name)] \(bundleID ?? "nil") send_key")
            }
        }
    }

    @Test func terminalsDoNotAutoSendButOverridesWin() {
        var s = AppSettings()
        #expect(s.effective(bundleID: "com.apple.Terminal").autoSend == false)
        #expect(s.effective(bundleID: "com.tencent.xinWeChat").autoSend == true)
        s.apps["com.apple.Terminal"] = AppOverride(autoSend: true)
        #expect(s.effective(bundleID: "com.apple.Terminal").autoSend == true)
        s.apps["x.y"] = AppOverride(mode: .clean, sendKey: .cmdEnter)
        let e = s.effective(bundleID: "x.y")
        #expect(e == Effective(mode: .clean, autoSend: true, sendKey: .cmdEnter))
    }

    @Test func storageRoundTripKeepsBundleIDsVerbatim() throws {
        var s = AppSettings()
        s.apps["com.Foo_bar.BazQux"] = AppOverride(mode: .raw, autoSend: false, sendKey: .cmdEnter)
        s.dictionary.replace = [Replacement(from: "b", to: "c"), Replacement(from: "a", to: "b")]
        s.stt.minRelativeLevelDb = -12
        let back = try AppSettings(jsonData: s.jsonData())
        #expect(back == s)
        let text = String(decoding: try s.jsonData(), as: UTF8.self)
        #expect(text.contains("\"com.Foo_bar.BazQux\""))
        #expect(text.contains("\"tap_threshold_ms\""))
    }

    @Test func missingKeysTakeTheirDefaults() throws {
        let old = try AppSettings(jsonData: Data(#"{"llm": {"model": "qwen"}, "output": {"auto_send": false}}"#.utf8))
        var expected = AppSettings()
        expected.llm.model = "qwen"
        expected.output.autoSend = false
        #expect(old == expected)
        #expect(try AppSettings(jsonData: Data("{}".utf8)) == AppSettings())
    }

    @Test func unreadableDataThrows() {
        #expect(throws: (any Error).self) { try AppSettings(jsonData: Data(#"{"output": {"mode": "weird"}}"#.utf8)) }
        #expect(throws: (any Error).self) { try AppSettings(jsonData: Data("[1]".utf8)) }
        #expect(throws: (any Error).self) { try AppSettings(jsonData: Data("not json".utf8)) }
    }
}
