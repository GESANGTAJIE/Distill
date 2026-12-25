import Foundation
import Testing

@testable import DistillCore

/// N20: short pieces whose language was misjudged get a second look as Chinese.
@Suite struct SegmentRescueTests {
    private let allowed = ["zh", "en", "yue"]
    private func piece(_ text: String, _ lang: String = "zh", seconds: Double = 1, rms: Double = 0.1, event: String = "speech") -> Segment {
        Segment(text: text, lang: lang, event: event, rms: rms, seconds: seconds)
    }

    private func filter(
        _ segs: [Segment], language: String = "auto", allowed: [String]? = nil, dropBgm: Bool = false,
        minRelativeLevelDb: Double = 0, heard: [Int: String]? = [:], asked: ((_ indices: [Int]) -> Void)? = nil
    ) -> (kept: [Segment], counts: SegmentCounts) {
        filterSegments(
            segs, language: language, dropBgm: dropBgm, allowedLanguages: allowed ?? self.allowed,
            minRelativeLevelDb: minRelativeLevelDb,
            asChinese: { indices in
                asked?(indices)
                return heard
            })
    }

    @Test func aRescuedPieceGoesBackToItsPlace() {
        let r = filter([piece("先做这个。"), piece("ですね", "ja"), piece("再做那个。")], heard: [1: "然后测试。"])
        #expect(joinSegments(r.kept.map(\.text)) == "先做这个。然后测试。再做那个。")
        #expect(r.counts.total == 3 && r.counts.rescued == 1 && r.counts.droppedLanguage == 0 && r.counts.droppedSeconds == 0)
    }

    @Test func hesitationSoundsAndPunctuationStayDropped() {
        for text in ["嗯。", "啊，呃", "哦噢", "唔额", "。", ""] {
            let r = filter([piece("好。"), piece("え", "ja", seconds: 0.4)], heard: [1: text])
            #expect(r.kept.count == 1 && r.counts.droppedLanguage == 1 && r.counts.rescued == 0, "\(text)")
            #expect(r.counts.droppedSeconds == 0.4 && r.counts.foreignSeconds == 0)
        }
        #expect(filter([piece("え", "ja")], heard: [0: "嗯对"]).counts.rescued == 1)
    }

    @Test func longForeignSpeechIsNotTouchedButCounted() {
        var asked: [[Int]] = []
        let r = filter([piece("好。"), piece("長い話", "ja", seconds: 2.01)], heard: [1: "乱码"], asked: { asked.append($0) })
        #expect(asked.isEmpty)
        #expect(r.kept.count == 1 && r.counts.foreignSeconds == 2.01 && r.counts.droppedSeconds == 2.01)
        _ = filter([piece("ちょうど", "ja", seconds: 2)], asked: { asked.append($0) })
        #expect(asked == [[0]])
    }

    @Test func onlyThePiecesDroppedForTheirLanguageAreAsked() {
        var asked: [[Int]] = []
        let segs = [
            piece("大声"), piece("ね", "ja"), piece("小声", "ja", rms: 0.0001), piece("曲", "ja", event: "bgm"), piece("よ", "ja"),
        ]
        let r = filter(segs, dropBgm: true, minRelativeLevelDb: -20, heard: [1: "呢", 4: "哟"], asked: { asked.append($0) })
        #expect(asked == [[1, 4]])
        #expect(r.counts.droppedQuiet == 1 && r.counts.droppedBgm == 1 && r.counts.rescued == 2)
    }

    /// The common case must cost nothing: the second model is only loaded when it is needed.
    @Test func nothingIsAskedWhenNothingWasDroppedOrChineseIsNotWanted() {
        var asked = 0
        _ = filter([piece("你好"), piece("hello", "en")], asked: { _ in asked += 1 })
        _ = filter([piece("ね", "ja")], allowed: ["en"], asked: { _ in asked += 1 })
        _ = filter([piece("ね", "ja")], allowed: [], asked: { _ in asked += 1 })
        _ = filter([piece("ね", "ja")], language: "zh", asked: { _ in asked += 1 })
        #expect(asked == 0)
    }

    @Test func whenTheSecondModelCannotLoadThePieceStaysDroppedAndCounted() {
        let r = filter([piece("好。"), piece("ね", "ja")], heard: nil)
        #expect(r.kept.count == 1 && r.counts.droppedLanguage == 1 && r.counts.rescued == 0)
    }
}

/// What the user and the diagnostics get to know about dropped pieces.
@MainActor @Suite struct DroppedSpeechTests {
    private func counts(foreign: Double) -> SegmentCounts {
        var c = SegmentCounts()
        c.total = 3
        c.rescued = 1
        c.droppedLanguage = 1
        c.foreignSeconds = foreign
        c.droppedSeconds = foreign
        return c
    }

    @Test func theNumbersGoIntoTheDiagnosticsAndOldLinesStillDecode() async throws {
        let env = Env()
        let c = counts(foreign: 0)
        env.transcriber.set { $0.segments = c }
        await env.startRecording()
        await env.finishAndWait()
        let record = try #require(env.diagnostics.records.first)
        #expect(record.segments == c)
        #expect(record.readableLine.contains("片段 3（救回 1，丢弃：语言 1、音量 0、音乐 0，共 0.0 秒）"))
        #expect(env.feedback.notifications.isEmpty)
        let old = #"{"averageDbfs":-20,"llmHealth":"available","mode":"raw","outcome":"sent","recordedSeconds":1,"time":"t","usedFallback":false}"#
        #expect(try JSONDecoder().decode(DiagnosticRecord.self, from: Data(old.utf8)).segments == nil)
    }

    @Test func moreThanTwoSecondsOfForeignSpeechIsReported() async {
        let env = Env()
        let (much, little) = (counts(foreign: 5.6), counts(foreign: 2))
        env.transcriber.set { $0.segments = little }
        await env.startRecording()
        await env.finishAndWait()
        #expect(env.feedback.notifications.isEmpty)
        env.transcriber.set { $0.segments = much }
        await env.startRecording()
        await env.finishAndWait()
        #expect(env.feedback.notifications.map(\.title) == ["有 6 秒的话没有写进去"])
        #expect(env.feedback.notifications.first?.body == "识别成了别的语言。录音在历史里")
        #expect(env.delivery.calls.count == 2)  // the rest of the words are delivered as usual
    }

    @Test func aRecordingWithNothingLeftSaysWhy() async {
        let env = Env()
        env.settings.history.keepAudio = false
        let much = counts(foreign: 5.6)
        env.transcriber.set { $0.text = ""; $0.segments = much }
        await env.startRecording()
        await env.finishAndWait()
        #expect(env.fakeHistory.record?.status == "empty" && env.fakeHistory.record?.error == "识别成了别的语言，没有保留文字")
        #expect(env.feedback.notifications.first?.body == "识别成了别的语言。")
    }
}
