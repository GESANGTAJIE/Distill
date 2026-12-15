import Foundation
import Testing

@testable import DistillCore

/// Written time, state and first line of a record (plan 0010, batch A).
@Suite struct RecordDisplayTests {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return c
    }()

    /// 2026-12-15 15:00 at +08:00.
    private var now: Date { Date(timeIntervalSince1970: 1_797_318_000) }

    private func label(_ createdAt: String) -> String {
        RecordDisplay.timeLabel(createdAt: createdAt, now: now, calendar: calendar)
    }

    @Test func timeFormats() {
        #expect(label("2026-12-15T14:52:03+08:00") == "14:52")
        #expect(label("2026-12-14T18:40:00+08:00") == "昨天 18:40")
        #expect(label("2026-12-02T09:00:00+08:00") == "12月2日")
        #expect(label("2026-01-01T09:00:00+08:00") == "1月1日")
        #expect(label("2025-12-14T09:00:00+08:00") == "2025/12/14")
        #expect(label("垃圾") == "")
    }

    @Test func aTimeWrittenInAnotherZoneIsShownInTheLocalOne() {
        // 06:52 UTC is 14:52 at +08:00.
        #expect(label("2026-12-15T06:52:00+00:00") == "14:52")
        // 17:00 UTC on the 14th is 01:00 on the 15th locally, so today.
        #expect(label("2026-12-14T17:00:00+00:00") == "01:00")
    }

    private func record(_ status: String, raw: String = "", final: String = "", error: String? = nil) -> HistoryRecord {
        HistoryRecord(id: 1, createdAt: "2026-12-15T10:00:00+08:00", mode: "pyramid", status: status, rawText: raw, finalText: final, error: error)
    }

    @Test func everyStatusHasItsWords() {
        let failed = Dictation.polishFailedPrefix + "连不上"
        #expect(RecordDisplay.statusLabel(of: record("sent", raw: "a", final: "b")) == "已发送")
        #expect(RecordDisplay.statusLabel(of: record("pasted", raw: "a", final: "b")) == "已粘贴")
        #expect(RecordDisplay.statusLabel(of: record("pasted", raw: "a", final: "a", error: failed)) == "已粘贴原文")
        #expect(RecordDisplay.statusLabel(of: record("copied", raw: "a", final: "b")) == "已复制")
        #expect(RecordDisplay.statusLabel(of: record("copied", raw: "a", final: "a", error: failed)) == "已复制原文")
        #expect(RecordDisplay.statusLabel(of: record("cancelled")) == "已取消")
        #expect(RecordDisplay.statusLabel(of: record("empty", raw: "嗯")) == "没有发送")
        #expect(RecordDisplay.statusLabel(of: record("empty")) == "没识别到内容")
        #expect(RecordDisplay.statusLabel(of: record("error", raw: "a", error: HistoryStore.recoveredMessage)) == "已找回原文")
        #expect(RecordDisplay.statusLabel(of: record("error", raw: "a", error: "别的")) == "出错，有原文")
        #expect(RecordDisplay.statusLabel(of: record("error", error: "别的")) == "识别出错")
        #expect(RecordDisplay.statusLabel(of: record("processing")) == "正在处理")
        #expect(RecordDisplay.statusLabel(of: record("weird")) == "weird")
    }

    @Test func theFailedPolishTestUsesTheConstantDictationWrites() {
        // The marker lives in one place: what Dictation writes starts with it.
        #expect(Dictation.polishFailedPrefix == "整理失败：")
    }

    @Test func firstLineAndTheRecentRule() {
        let polished = record("sent", raw: "原文", final: "结论\n第二行")
        #expect(RecordDisplay.firstLine(of: polished) == "结论")
        #expect(RecordDisplay.firstLine(of: record("empty", raw: "\n\n只有原文")) == "只有原文")
        #expect(RecordDisplay.firstLine(of: record("empty")) == nil)
        var blank = record("empty")
        blank.id = 2
        var words = record("sent", raw: "a")
        words.id = 3
        var noID = record("sent", raw: "a")
        noID.id = nil
        let kept = RecordDisplay.withWords([blank, words, noID, words], limit: 5)
        #expect(kept.map(\.id) == [3, 3])
        #expect(RecordDisplay.withWords([words, words, words], limit: 2).count == 2)
    }
}
