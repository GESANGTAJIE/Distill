import Foundation
import Testing

@testable import DistillCore

@Suite struct HomeContentTests {
    private func record(_ id: Int64, _ text: String, app: String? = "聊天", status: String = "sent") -> HistoryRecord {
        HistoryRecord(
            id: id, createdAt: HistoryStore.createdAt(), mode: "pyramid", status: status, rawText: text, finalText: text,
            appName: app)
    }

    private func make(
        _ settings: AppSettings = AppSettings(), problems: [Problem] = [], history: HistoryLoad
    ) -> HomeContent {
        HomeContent.make(settings: settings, problems: problems, history: history)
    }

    private let summary = WeekSummary(seconds: 42 * 60 + 5, characters: 8316, count: 9)

    @Test func theFourRecentStatesStayApart() throws {
        #expect(make(history: .loading).recent == .loading)
        #expect(make(history: .loaded(records: [], summary: WeekSummary(seconds: 0, characters: 0, count: 0))).recent == .empty)
        #expect(make(history: .failed("历史库打不开")).recent == .unreadable("读不到历史记录：历史库打不开"))
        let rows = make(history: .loaded(records: [record(1, "你好")], summary: summary)).recent
        guard case .rows(let list) = rows else {
            Issue.record("没有行")
            return
        }
        #expect(try list.count == 1 && list.element(0).firstLine == "你好" && list.element(0).app == "聊天" && list.element(0).status == "已发送")
    }

    @Test func onlyFiveRecordsWithWordsAreShown() throws {
        let many = (1...9).map { record(Int64($0), "话\($0)") }
        let blank = HistoryRecord(id: 100, createdAt: HistoryStore.createdAt(), mode: "raw", status: "empty")
        guard case .rows(let list) = make(history: .loaded(records: [blank] + many, summary: summary)).recent else {
            Issue.record("没有行"); return
        }
        #expect(list.map(\.id) == [1, 2, 3, 4, 5])
    }

    @Test func aMissingAppNameLeavesOnlyTheStatus() throws {
        guard case .rows(let list) = make(history: .loaded(records: [record(1, "a", app: nil)], summary: summary)).recent else {
            Issue.record("没有行"); return
        }
        #expect(try list.element(0).app == "" && list.element(0).status == "已发送")
    }

    @Test func theSummaryLineFollowsTheLoadedWeek() throws {
        #expect(make(history: .loaded(records: [], summary: summary)).summaryLine == "这周说了 42 分钟，整理出 8,316 字")
        #expect(make(history: .loaded(records: [], summary: WeekSummary(seconds: 0, characters: 0, count: 0))).summaryLine == nil)
        #expect(make(history: .loading).summaryLine == nil)
        #expect(make(history: .failed("x")).summaryLine == nil)
    }

    @Test func summaryDurations() throws {
        #expect(WeekSummary(seconds: 20, characters: 5, count: 1).line == "这周说了 不到 1 分钟，整理出 5 字")
        #expect(WeekSummary(seconds: 59.9, characters: 5, count: 1).line?.contains("不到 1 分钟") == true)
        #expect(WeekSummary(seconds: 60, characters: 5, count: 1).line?.contains("1 分钟") == true)
        #expect(WeekSummary(seconds: 72 * 60, characters: 1234567, count: 1).line == "这周说了 1 小时 12 分钟，整理出 1,234,567 字")
        #expect(WeekSummary(seconds: 120 * 60, characters: 5, count: 1).line?.contains("2 小时，") == true)
        // Nothing polished: only the time.
        #expect(WeekSummary(seconds: 600, characters: 0, count: 2).line == "这周说了 10 分钟")
    }

    @Test func theSubtitleFollowsTheModeAndTheSendSetting() throws {
        var s = AppSettings()
        s.hotkey.mode = .hold
        s.output.autoSend = false
        s.output.mode = .pyramid
        #expect(make(s, history: .loading).subtitle == "松开就结束。整理好的话会粘贴到你正在用的输入框。")
        s.hotkey.mode = .toggle
        s.output.autoSend = true
        #expect(make(s, history: .loading).subtitle == "再按一次结束，Esc 取消。整理好的话会发到你正在用的输入框。")
        #expect(make(s, history: .loading).triggerLabel == s.hotkey.trigger.label)
    }

    @Test func rawModeDoesNotPromiseOrganizedWords() {
        var s = AppSettings()
        s.output.mode = .raw
        s.output.autoSend = true
        #expect(make(s, history: .loading).subtitle == "再按一次结束，Esc 取消。说的话会发到你正在用的输入框。")
        s.output.autoSend = false
        #expect(make(s, history: .loading).subtitle == "再按一次结束，Esc 取消。说的话会粘贴到你正在用的输入框。")
    }

    @Test func problemsFollowTheMenuBarDotRule() throws {
        let list = [
            Problem(kind: .microphone, message: "没有麦克风权限，不能录音", buttonTitle: "打开设置", action: .openMicrophoneSettings),
            Problem(kind: .notifications, message: "没有通知权限", buttonTitle: "打开设置", action: .openNotificationSettings),
        ]
        let shown = make(problems: list, history: .loading).problems
        #expect(shown.map(\.message) == ["没有麦克风权限，不能录音"])
        #expect(shown.first?.buttonTitle == "打开设置" && shown.first?.action == .openMicrophoneSettings)
    }
}

@Suite struct WindowPlacementTests {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func aFrameOnAScreenIsReachable() throws {
        #expect(WindowPlacement.isReachable(CGRect(x: 100, y: 100, width: 960, height: 640), screens: [screen]))
        // Partly off the left edge but the title bar is still there to grab.
        #expect(WindowPlacement.isReachable(CGRect(x: -800, y: 100, width: 960, height: 640), screens: [screen]))
    }

    @Test func aFrameOnAnUnpluggedScreenIsNot() throws {
        #expect(!WindowPlacement.isReachable(CGRect(x: 2000, y: 100, width: 960, height: 640), screens: [screen]))
        #expect(!WindowPlacement.isReachable(CGRect(x: 100, y: 100, width: 960, height: 640), screens: []))
        // Title bar above the visible area.
        #expect(!WindowPlacement.isReachable(CGRect(x: 100, y: 880, width: 960, height: 640), screens: [screen]))
        // Only a sliver of the title bar left.
        #expect(!WindowPlacement.isReachable(CGRect(x: -900, y: 100, width: 960, height: 640), screens: [screen]))
    }
}

@Suite struct WindowMinimumSizeTests {
    private let minimum = CGSize(width: 820, height: 560)

    @Test func tooNarrowGrowsWiderOnly() {
        let r = WindowPlacement.enforcingMinimum(CGRect(x: 100, y: 100, width: 445, height: 640), minimum: minimum)
        #expect(r == CGRect(x: 100, y: 100, width: 820, height: 640))
    }

    @Test func tooLowGrowsDownwardAndKeepsTheTop() {
        let before = CGRect(x: 100, y: 300, width: 900, height: 400)
        let r = WindowPlacement.enforcingMinimum(before, minimum: minimum)
        #expect(r.size == CGSize(width: 900, height: 560) && r.minX == 100 && r.maxY == before.maxY)
    }

    @Test func bothTooSmallKeepTheTopLeft() {
        let before = CGRect(x: 50, y: 400, width: 300, height: 200)
        let r = WindowPlacement.enforcingMinimum(before, minimum: minimum)
        #expect(r.size == minimum && r.minX == 50 && r.maxY == before.maxY)
    }

    @Test func exactAndLargerStayAsTheyAre() {
        let exact = CGRect(x: 10, y: 20, width: 820, height: 560)
        let large = CGRect(x: 10, y: 20, width: 1200, height: 800)
        #expect(WindowPlacement.enforcingMinimum(exact, minimum: minimum) == exact)
        #expect(WindowPlacement.enforcingMinimum(large, minimum: minimum) == large)
    }
}
