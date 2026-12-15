import Foundation
import Testing

@testable import DistillCore

private let shanghai = TimeZone(identifier: "Asia/Shanghai")!

private func calendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = shanghai
    return calendar
}

/// 2026-12-15 `time` in Shanghai.
private func moment(_ time: String, day: String = "2026-12-15") -> Date {
    ISO8601DateFormatter().date(from: "\(day)T\(time)+08:00")!
}

@Suite struct HistoryContentTests {
    // MARK: Days

    @Test func dayTitles() {
        let now = moment("14:30:00")
        func title(_ createdAt: String) -> String { RecordDisplay.dayTitle(createdAt: createdAt, now: now, calendar: calendar()) }
        #expect(title("2026-12-15T00:00:00+08:00") == "今天")
        #expect(title("2026-12-14T23:59:59+08:00") == "昨天")
        #expect(title("2026-12-13T12:00:00+08:00") == "12月13日")
        #expect(title("2026-01-02T12:00:00+08:00") == "1月2日")
        #expect(title("2025-12-14T12:00:00+08:00") == "2025年12月14日")
        #expect(title("garbage") == "")
        // The moment decides, not the offset written in the record: 20:00 UTC is already tomorrow in Shanghai.
        #expect(title("2026-12-14T20:00:00+00:00") == "今天")
        #expect(RecordDisplay.clock(createdAt: "2026-12-14T20:00:00+00:00", calendar: calendar()) == "04:00")
        #expect(RecordDisplay.clock(createdAt: "2026-12-15T14:52:10+08:00", calendar: calendar()) == "14:52")
        #expect(RecordDisplay.clock(createdAt: "garbage", calendar: calendar()) == "")
    }

    @Test func midnightMovesTodayToYesterday() {
        var record = historyRecord("2026-12-15T23:50:00+08:00")
        record.id = 1
        func titles(at now: Date) -> [String] {
            guard case .sections(let sections) = HistoryListContent.make(load: .loaded, records: [record], query: "", now: now, calendar: calendar())
            else { return [] }
            return sections.map(\.title)
        }
        #expect(titles(at: moment("23:59:59")) == ["今天"])
        #expect(titles(at: moment("00:00:01", day: "2026-12-16")) == ["昨天"])
        #expect(titles(at: moment("12:00:00", day: "2026-12-17")) == ["12月15日"])
    }

    // MARK: The list

    private func content(_ records: [HistoryRecord], query: String = "", load: HistoryPageModel.Load = .loaded) -> HistoryListContent {
        HistoryListContent.make(load: load, records: records, query: query, now: moment("14:30:00"), calendar: calendar())
    }

    @Test func rowsAreGroupedByDayInTheGivenOrder() throws {
        var a = historyRecord("2026-12-15T14:52:00+08:00", raw: "第一句\n第二行", final: "")
        a.id = 3
        var b = historyRecord("2026-12-15T09:05:00+08:00", raw: "早上的话", final: "早上的话。", app: nil)
        b.id = 2
        var c = historyRecord("2026-12-14T18:40:00+08:00", raw: "昨天的话", final: "")
        c.id = 1
        guard case .sections(let sections) = content([a, b, c]) else { throw Failure.shape }
        #expect(sections.map(\.title) == ["今天", "昨天"])
        let today = try #require(sections.first)
        #expect(today.rows.map(\.id) == [3, 2])
        #expect(today.rows[0] == HistoryRow(id: 3, title: "第一句", isPlaceholder: false, app: "聊天", time: "14:52"))
        #expect(today.rows[1].title == "早上的话。" && today.rows[1].app == "" && today.rows[1].time == "09:05")
        #expect(sections[1].rows.map(\.time) == ["18:40"])
    }

    @Test func aRecordWithoutWordsShowsItsState() throws {
        var cancelled = historyRecord("2026-12-15T10:00:00+08:00", raw: "", final: "", status: "cancelled")
        cancelled.id = 1
        var empty = historyRecord("2026-12-15T09:00:00+08:00", raw: "", final: "", status: "empty")
        empty.id = 2
        var error = historyRecord("2026-12-15T08:00:00+08:00", raw: "", final: "", status: "error")
        error.id = 3
        guard case .sections(let sections) = content([cancelled, empty, error]) else { throw Failure.shape }
        let rows = try #require(sections.first).rows
        #expect(rows.map(\.title) == ["已取消", "没识别到内容", "识别出错"])
        #expect(rows.allSatisfy { $0.isPlaceholder })
    }

    @Test func theUndoBarSaysWhichRecordWasDeleted() {
        let c = calendar()
        #expect(UndoBarContent.make(waiting: [], calendar: c) == nil)
        let one = historyRecord("2026-12-15T09:30:00+08:00", raw: "原文", final: "第一行\n第二行")
        #expect(UndoBarContent.make(waiting: [one], calendar: c) == UndoBarContent(title: "已删除 1 条", detail: "第一行", help: "第一行\n第二行"))
        let two = historyRecord("2026-12-15T09:31:00+08:00", raw: "只有原文", final: "")
        let several = UndoBarContent.make(waiting: [one, two], calendar: c)
        #expect(several == UndoBarContent(title: "已删除 2 条", detail: "最近一条：只有原文", help: "最近一条：只有原文"))
        // No words: the time and the state; only the state when the time cannot be read.
        let cancelled = historyRecord("2026-12-15T09:40:00+08:00", raw: "", final: "", status: "cancelled")
        #expect(UndoBarContent.make(waiting: [cancelled], calendar: c)?.detail == "09:40 已取消")
        let unreadable = historyRecord("not a time", raw: "", final: "", status: "cancelled")
        #expect(UndoBarContent.make(waiting: [one, unreadable], calendar: c)?.detail == "最近一条：已取消")
        // Long words are handed over whole: the view truncates.
        let long = String(repeating: "很长的话", count: 100)
        #expect(UndoBarContent.make(waiting: [historyRecord("2026-12-15T09:30:00+08:00", raw: long, final: long)], calendar: c)?.detail == long)
    }

    @Test func twoUnreadableTimeGroupsStillHaveDistinctIds() throws {
        var odd = historyRecord("not a time")
        odd.id = 1
        var late = historyRecord("2026-12-15T10:00:00+08:00")
        late.id = 2
        var odd2 = historyRecord("also not a time")
        odd2.id = 3
        guard case .sections(let sections) = content([odd, late, odd2]) else { throw Failure.shape }
        #expect(sections.map(\.title) == ["时间未知", "今天", "时间未知"])
        #expect(Set(sections.map(\.id)).count == 3)
    }

    @Test func anUnreadableTimeGetsItsOwnHeading() throws {
        var odd = historyRecord("not a time")
        odd.id = 1
        guard case .sections(let sections) = content([odd]) else { throw Failure.shape }
        #expect(sections.map(\.title) == ["时间未知"] && sections[0].rows[0].time == "")
    }

    @Test func theFourWaysTheListCanBeEmpty() {
        #expect(content([], load: .loading) == .loading)
        #expect(content([], load: .failed("unable to open database file")) == .unreadable("读不到历史记录：unable to open database file"))
        #expect(content([]) == .noRecords)
        #expect(content([], query: "开会") == .noMatches("开会"))
        #expect(content([], query: "  开会 ") == .noMatches("开会"), "blanks around the words are not part of what was not found")
        #expect(content([], query: "   ") == .noRecords)
    }

    enum Failure: Error { case shape }

    // MARK: The detail

    private func detail(
        _ record: HistoryRecord, showsRaw: Bool = false, hasAudio: Bool = true, repolishing: Bool = false, failure: String? = nil,
        playback: HistoryDetail.Playback? = nil, playbackError: String? = nil, isRecording: Bool = false
    ) -> HistoryDetail {
        var record = record
        record.id = 1
        return HistoryDetail.make(
            HistoryDetail.Input(
                record: record, showsRaw: showsRaw, hasAudio: hasAudio, isRepolishing: repolishing, repolishFailure: failure,
                playback: playback, playbackError: playbackError, isRecording: isRecording))
    }

    @Test func aPyramidResultOfSeveralLinesHasAConclusion() {
        let record = historyRecord("2026-12-15T10:00:00+08:00", raw: "原文", final: "结论一句话。\n1. 第一点\n2. 第二点")
        let d = detail(record)
        #expect(d.body == .conclusion(first: "结论一句话。", rest: "1. 第一点\n2. 第二点"))
        #expect(d.hasTabs && !d.showsRaw && d.copyText == "结论一句话。\n1. 第一点\n2. 第二点")
        // The original has no conclusion line, and neither do the other modes or a single line.
        #expect(detail(record, showsRaw: true).body == .text("原文"))
        var clean = record
        clean.mode = "clean"
        #expect(detail(clean).body == .text("结论一句话。\n1. 第一点\n2. 第二点"))
        var single = record
        single.finalText = "只有一行。"
        #expect(detail(single).body == .text("只有一行。"))
        var trailing = record
        trailing.finalText = "只有一行。\n\n"
        #expect(detail(trailing).body == .text("只有一行。\n\n"), "a line break at the end is not a second line")
    }

    @Test func withoutAResultOnlyTheOriginalShows() {
        let record = historyRecord("2026-12-15T10:00:00+08:00", raw: "没整理的原文", final: "", status: "pasted")
        let d = detail(record)
        #expect(!d.hasTabs && d.showsRaw && d.body == .text("没整理的原文"))
        #expect(detail(record, showsRaw: false).body == .text("没整理的原文"))
        // Both there but the original is empty: nothing to switch to.
        let odd = historyRecord("2026-12-15T10:00:00+08:00", raw: "", final: "结果")
        #expect(!detail(odd, showsRaw: true).hasTabs && detail(odd, showsRaw: true).body == .text("结果"))
    }

    @Test func theOriginalLabelStandsOnlyOverWords() {
        let plain = historyRecord("2026-12-15T10:00:00+08:00", raw: "没整理的原文", final: "")
        #expect(detail(plain).showsOriginalLabel && !detail(plain).hasTabs)
        let both = historyRecord("2026-12-15T10:00:00+08:00", raw: "原文", final: "结果")
        #expect(!detail(both).showsOriginalLabel, "the tabs say it")
        let none = historyRecord("2026-12-15T10:00:00+08:00", raw: "", final: "", status: "cancelled")
        #expect(detail(none).body == .status("已取消") && !detail(none).showsOriginalLabel, "a state is not an original")
    }

    @Test func playingIsOffWhileTheMicrophoneIsOpen() {
        let record = historyRecord("2026-12-15T10:00:00+08:00")
        #expect(detail(record, isRecording: true).play == .init(title: "播放录音", isEnabled: false, why: "正在录音，说完再播放"))
        #expect(detail(record, hasAudio: false, isRecording: true).play.why == "正在录音，说完再播放")
        #expect(detail(record, isRecording: false).play.isEnabled)
    }

    @Test func aRecordWithNoWordsShowsItsStateAndCannotBeCopied() {
        let d = detail(historyRecord("2026-12-15T10:00:00+08:00", raw: "", final: "", status: "cancelled"))
        #expect(d.body == .status("已取消"))
        #expect(d.copy == HistoryDetail.Control(title: "复制", isEnabled: false, why: "没有可复制的文字"))
        #expect(d.repolish.isEnabled == false && d.repolish.why == "没有原文可整理")
    }

    @Test func theFactsOfTheRecord() {
        var record = historyRecord("2026-12-15T10:00:00+08:00", raw: "原文", final: "终稿", status: "sent")
        record.audioSeconds = 52
        #expect(detail(record).facts == [
            .init(label: "结果", value: "已发送"), .init(label: "发到", value: "聊天"), .init(label: "模式", value: "金字塔整理"),
            .init(label: "时长", value: "0:52"),
        ])
        record.status = "copied"
        record.mode = "raw"
        #expect(detail(record).facts.map(\.label) == ["结果", "当时的 App", "模式", "时长"])
        record.status = "pasted"
        record.error = "整理失败：连不上"
        record.mode = "weird"
        record.audioSeconds = nil
        record.appName = nil
        #expect(detail(record).facts == [
            .init(label: "结果", value: "已粘贴原文"), .init(label: "原因", value: "整理失败：连不上"), .init(label: "模式", value: "weird"),
        ])
    }

    @Test func eachButtonSaysWhetherAndWhy() {
        let record = historyRecord("2026-12-15T10:00:00+08:00", raw: "原文", final: "终稿")
        let ready = detail(record)
        #expect(ready.copy.isEnabled && ready.repolish == .init(title: "重新整理", isEnabled: true, why: nil))
        #expect(ready.play == .init(title: "播放录音", isEnabled: true, why: nil) && !ready.isPlaying)
        #expect(ready.delete.isEnabled && ready.mode == .pyramid)

        let noAudio = detail(record, hasAudio: false)
        #expect(noAudio.play.title == "没有录音" && !noAudio.play.isEnabled && noAudio.play.why != nil)

        let working = detail(record, repolishing: true)
        #expect(working.repolish.title == "正在整理…" && !working.repolish.isEnabled)

        let playing = detail(record, playback: .init(elapsed: 12, duration: 52))
        #expect(playing.play.title == "停止 0:12 / 0:52" && playing.play.isEnabled && playing.isPlaying)

        let processing = detail(historyRecord("2026-12-15T10:00:00+08:00", raw: "原文", final: "", status: "processing"))
        #expect(!processing.delete.isEnabled && processing.delete.why != nil)
        #expect(!processing.repolish.isEnabled && processing.repolish.why != nil)
        #expect(processing.copy.isEnabled, "the original can still be copied")
    }

    @Test func noticesNameTheFailureAndTheOldResult() {
        let record = historyRecord("2026-12-15T10:00:00+08:00", raw: "原文", final: "终稿")
        #expect(detail(record, failure: "连不上大模型").notices == ["没有整理成功：连不上大模型。原来的结果还在"])
        #expect(detail(record, playbackError: "格式不对").notices == ["没法播放：格式不对"])
        #expect(detail(record).notices.isEmpty)
        let noResult = historyRecord("2026-12-15T10:00:00+08:00", raw: "原文", final: "", status: "error")
        #expect(detail(noResult, failure: "超时").notices == ["没有整理成功：超时"], "there is no old result to promise")
    }

    @Test func modeNames() {
        #expect(HistoryDetail.modeName("pyramid") == "金字塔整理")
        #expect(HistoryDetail.modeName("clean") == "仅润色")
        #expect(HistoryDetail.modeName("raw") == "原话直出")
        #expect(HistoryDetail.modeName("x") == "x")
    }
}
