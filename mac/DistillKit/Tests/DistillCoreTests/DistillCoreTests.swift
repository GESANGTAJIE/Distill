import Foundation
import Testing
@testable import DistillCore

@Suite struct JoinSegmentsTests {
    @Test func chineseSegmentsJoinWithoutSpace() {
        #expect(joinSegments(["你好。", "再见。"]) == "你好。再见。")
    }

    @Test func latinSegmentsGetOneSpace() {
        #expect(joinSegments(["hello", "world"]) == "hello world")
        #expect(joinSegments(["版本 2", "3 来了"]) == "版本 2 3 来了")
    }

    @Test func blankSegmentsAreSkipped() {
        #expect(joinSegments(["  ", "你好", ""]) == "你好")
        #expect(joinSegments([]) == "")
    }
}

@Suite struct SelectSegmentsTests {
    let zh = Segment(text: "你好", lang: "zh", event: "speech", rms: 0.1, seconds: 1)

    @Test func keepsEverythingByDefault() {
        let r = selectSegments([zh, Segment(text: "x", lang: "ja", event: "bgm", rms: 0.001)])
        #expect(r.kept.count == 2 && r.dropped.isEmpty)
    }

    @Test func dropsBgmWhenEnabled() {
        let bgm = Segment(text: "la", lang: "zh", event: "bgm", rms: 0.1)
        let r = selectSegments([zh, bgm], dropBgm: true)
        #expect(r.kept == [zh])
        #expect(r.dropped.first?.reason == "bgm")
    }

    @Test func dropsDisallowedLanguage() {
        let ja = Segment(text: "こんにちは", lang: "ja", rms: 0.1)
        let r = selectSegments([zh, ja], allowedLanguages: ["zh", "en", "yue"])
        #expect(r.kept == [zh])
        #expect(r.dropped.first?.reason == "language")
    }

    @Test func quietCheckNeedsTwoSegments() {
        let quiet = Segment(text: "x", lang: "zh", rms: 0.001)
        #expect(selectSegments([quiet], minRelativeLevelDb: -20).kept.count == 1)
        let r = selectSegments([zh, quiet], minRelativeLevelDb: -20)
        #expect(r.dropped.first?.reason == "quiet")
    }

    @Test func normTagStripsMarkers() {
        #expect(normTag("<|ZH|>") == "zh")
        #expect(normTag(nil) == "")
    }
}

@Suite struct AudioTests {
    @Test func resampleSameRateIsIdentity() {
        let a: [Float] = [0, 0.5, -0.5]
        #expect(resample(a, from: 16000, to: 16000) == a)
    }

    @Test func downsampleLengthAndTonePreserved() {
        let src = 48000
        let a = (0..<src).map { Float(sin(2 * Double.pi * 440 * Double($0) / Double(src))) * 0.5 }
        let r = resample(a, from: src, to: 16000)
        #expect(r.count == 16000)
        let mid = Array(r[2000..<14000])
        #expect(abs(peak(mid) - 0.5) < 0.02)
        #expect(abs(rms(mid) - 0.5 / 2.0.squareRoot()) < 0.01)
    }

    @Test func peakAndRms() {
        #expect(peak([0.1, -0.7, 0.3]) == 0.7)
        #expect(rms([]) == 0)
        #expect(abs(rms([1, -1, 1, -1]) - 1) < 1e-9)
    }
}

@Suite struct FocusRuleTests {
    @Test func secureFieldWins() {
        let f = FocusSnapshot(role: "AXTextField", subrole: "AXSecureTextField")
        #expect(classifyFocus(f) == .secure)
    }

    @Test func secureInputWinsOverReadError() {
        #expect(classifyFocus(FocusSnapshot(secureInput: true, readError: -25212)) == .secure)
    }

    @Test func secureInputWinsOverEditableRole() {
        #expect(classifyFocus(FocusSnapshot(role: "AXTextField", secureInput: true)) == .secure)
    }

    @Test func textRolesAreEditable() {
        for role in ["AXTextField", "AXTextArea", "AXComboBox"] {
            #expect(classifyFocus(FocusSnapshot(role: role)) == .editable)
        }
    }

    @Test func writableSelectionMakesUnknownRoleEditable() {
        #expect(classifyFocus(FocusSnapshot(role: "AXGroup", selectedRangeSettable: true)) == .editable)
    }

    @Test func buttonsAndListsAreNotEditable() {
        for role in ["AXButton", "AXList", "AXImage", "AXMenuItem"] {
            #expect(classifyFocus(FocusSnapshot(role: role)) == .notEditable)
        }
    }

    @Test func unknownRolesAndReadErrorsAreUndetermined() {
        #expect(classifyFocus(FocusSnapshot(role: "AXGroup")) == .undetermined)
        #expect(classifyFocus(FocusSnapshot(role: "AXWebArea")) == .undetermined)
        #expect(classifyFocus(FocusSnapshot(role: nil)) == .undetermined)
        #expect(classifyFocus(FocusSnapshot(role: "AXTextField", readError: -25212)) == .undetermined)
    }
}

@Suite struct WAVTests {
    private func wav(samples: [Int16], rate: Int, channels: Int = 1) -> Data {
        var d = Data()
        func le32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func le16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); le32(36 + samples.count * 2)
        d.append("WAVEfmt ".data(using: .ascii)!); le32(16); le16(1); le16(channels)
        le32(rate); le32(rate * channels * 2); le16(channels * 2); le16(16)
        d.append("data".data(using: .ascii)!); le32(samples.count * 2)
        for s in samples { le16(Int(UInt16(bitPattern: s))) }
        return d
    }

    @Test func parsesMono16() throws {
        let r = try parseWAV(wav(samples: [0, 16384, -32768], rate: 16000))
        #expect(r.sampleRate == 16000)
        #expect(r.samples == [0, 0.5, -1])
    }

    @Test func averagesChannels() throws {
        let r = try parseWAV(wav(samples: [16384, -16384, 32767, 0], rate: 8000, channels: 2))
        #expect(r.samples.count == 2)
        #expect(r.samples[0] == 0)
    }

    @Test func rejectsGarbage() {
        #expect(throws: WAVError.self) { try parseWAV(Data([1, 2, 3])) }
    }
}

@Suite struct EncodeWAVTests {
    @Test func roundTrips() throws {
        let src: [Float] = [0, 0.25, -0.25, 1, -1]
        let r = try parseWAV(encodeWAV(src, sampleRate: 16000))
        #expect(r.sampleRate == 16000)
        #expect(r.samples.count == src.count)
        for (a, b) in zip(src, r.samples) { #expect(abs(a - b) < 1e-3) }
    }
}
