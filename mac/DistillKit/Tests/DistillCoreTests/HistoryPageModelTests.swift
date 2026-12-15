import Foundation
import Testing

@testable import DistillCore

@MainActor @Suite struct HistoryPageModelTests {
    private final class Copied { var texts: [String] = [] }
    private final class Microphone { var open = false }

    @MainActor private struct Rig {
        let store: HistoryStore
        let directory: URL
        let timers = ManualTimers()
        let pending: PendingDeletions
        let polisher = FakePolisher()
        let repolisher: Repolisher
        let player = FakePlayer()
        let copied = Copied()
        let microphone = Microphone()
        let model: HistoryPageModel

        init(searchDelay: Duration = .milliseconds(10)) throws {
            let (store, directory) = try openTemporaryStore()
            self.store = store
            self.directory = directory
            pending = PendingDeletions(store: store, schedule: timers.schedule)
            repolisher = Repolisher(
                store: store, pipeline: Pipeline(transcriber: FakeTranscriber(), polisher: polisher), settings: { AppSettings() })
            let copied = copied
            let microphone = microphone
            model = HistoryPageModel(
                services: HistoryServices(store: store, pending: pending, repolisher: repolisher), failure: nil, player: player,
                isRecording: { microphone.open }, copy: { copied.texts.append($0) }, searchDelay: searchDelay)
            let model = model
            pending.onChange = { model.reload() }
            repolisher.onChange = { model.reload() }
        }

        func cleanUp() { try? FileManager.default.removeItem(at: directory) }

        /// Records a minute apart on one day; the first inserted is the oldest. Returns the ids oldest first.
        @discardableResult
        func fill(_ count: Int, raw: (Int) -> String = { "第\($0)句话" }) async throws -> [Int64] {
            var ids: [Int64] = []
            for n in 0..<count {
                let minute = String(format: "%02d", n)
                ids.append(try await store.insert(historyRecord("2026-12-14T10:\(minute):00+08:00", raw: raw(n), final: "整理\(n)")))
            }
            return ids
        }

        func load() async {
            model.reload()
            await model.settled()
        }
    }

    // MARK: Loading and choosing

    @Test func opensOnTheNewestByMoment() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let ids = try await rig.fill(3)
        // The newest id with the oldest time.
        let recovered = try await rig.store.insert(historyRecord("2026-12-01T10:00:00+08:00"))
        #expect(rig.model.list == .loading && rig.model.detail == nil)
        await rig.load()
        #expect(rig.model.load == .loaded)
        #expect(rig.model.records.map(\.id) == [ids[2], ids[1], ids[0], recovered])
        #expect(rig.model.selectedID == ids[2] && rig.model.detail?.id == ids[2])
    }

    @Test func aDatabaseThatCannotBeOpenedSaysSo() async throws {
        let model = HistoryPageModel(services: nil, failure: "unable to open database file", player: FakePlayer(), copy: { _ in })
        model.reload()
        #expect(model.list == .unreadable("读不到历史记录：unable to open database file"))
        #expect(model.detail == nil && model.isIdle)
    }

    @Test func loadMoreAddsTheNextPageWithoutRepeating() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        try bulkInsert(450, into: rig.directory)
        await rig.load()
        #expect(rig.model.records.count == 200 && rig.model.canLoadMore)
        let selected = rig.model.selectedID
        rig.model.loadMore()
        #expect(!rig.model.canLoadMore, "not while the first load-more is still being read")
        await rig.model.settled()
        #expect(rig.model.records.count == 400 && rig.model.canLoadMore)
        // A record arrives between the two loads.
        try await rig.store.insert(historyRecord("2026-12-15T11:30:30+00:00", raw: "新来的"))
        rig.model.loadMore()
        await rig.model.settled()
        let ids = rig.model.records.map(\.id)
        #expect(ids.count == 451 && Set(ids).count == 451)
        #expect(!rig.model.canLoadMore, "everything is listed: 451 is fewer than the 600 asked for")
        #expect(rig.model.selectedID == selected, "loading more keeps the chosen record")
        rig.model.loadMore()
        await rig.model.settled()
        #expect(rig.model.records.count == 451)
    }

    @Test func aNewSearchStartsFromTheFirstPageAgain() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        try bulkInsert(450, into: rig.directory)
        await rig.load()
        rig.model.loadMore()
        await rig.model.settled()
        #expect(rig.model.records.count == 400)
        rig.model.setQuery("条原文")
        await rig.model.settled()
        #expect(rig.model.records.count == 200)
        rig.model.clearQuery()
        await rig.model.settled()
        #expect(rig.model.records.count == 200)
    }

    // MARK: Search

    @Test func searchWaitsForTheTypingToStop() async throws {
        let rig = try Rig(searchDelay: .milliseconds(150))
        defer { rig.cleanUp() }
        try await rig.fill(5) { $0 == 3 ? "我们开会" : "吃饭\($0)" }
        await rig.load()
        rig.model.setQuery("开")
        rig.model.setQuery("开会")
        #expect(rig.model.records.count == 5, "nothing is searched while the words are still changing")
        await rig.model.settled()
        #expect(rig.model.records.count == 1 && rig.model.records[0].rawText == "我们开会")
        #expect(rig.model.list != .noRecords)
    }

    @Test func theLastSearchWinsWhateverArrivesFirst() async throws {
        let rig = try Rig(searchDelay: .zero)
        defer { rig.cleanUp() }
        try bulkInsert(2_000, into: rig.directory)
        try await rig.fill(3) { "独特的话\($0)" }
        for _ in 0..<10 {
            rig.model.reload()  // a slow read of everything, started before the search
            rig.model.setQuery("独特")
            await rig.model.settled()
            #expect(rig.model.records.count == 3, "the older, bigger answer did not replace the search")
            rig.model.clearQuery()
            rig.model.setQuery("独特的话1")
            await rig.model.settled()
            #expect(rig.model.records.count == 1)
            rig.model.clearQuery()
            await rig.model.settled()
        }
    }

    @Test func noMatchesIsSaidWithTheWords() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        try await rig.fill(2)
        await rig.load()
        rig.model.setQuery("%")
        await rig.model.settled()
        #expect(rig.model.list == .noMatches("%"))
    }

    @Test func searchingDoesNotChangeTheChosenRecord() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let ids = try await rig.fill(4) { $0 == 0 ? "吃饭" : "开会\($0)" }
        await rig.load()
        rig.model.select(ids[0])
        rig.model.setQuery("开会")
        await rig.model.settled()
        #expect(!rig.model.records.contains { $0.id == ids[0] })
        #expect(rig.model.selectedID == ids[0] && rig.model.detail?.id == ids[0], "the one on the right stays")
        rig.model.setQuery("没有这个词")
        await rig.model.settled()
        #expect(rig.model.selectedID == ids[0] && rig.model.list == .noMatches("没有这个词"))
    }

    @Test func closingTheWindowMidSearchLeavesNothingRunning() async throws {
        let rig = try Rig(searchDelay: .seconds(30))
        defer { rig.cleanUp() }
        try await rig.fill(3)
        await rig.load()
        rig.model.setQuery("第")
        #expect(!rig.model.isIdle, "a search is waiting")
        rig.model.windowClosed()
        #expect(rig.model.isIdle && rig.model.query == "" && rig.model.records.isEmpty && rig.model.selectedID == nil)
        // A read that was under way finishes into nothing.
        rig.model.reload()
        rig.model.windowClosed()
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.model.isIdle && rig.model.records.isEmpty && rig.model.load == .loading)
    }

    // MARK: Opening one record

    @Test func openingARecordBeyondTheLoadedPageShowsIt() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        try bulkInsert(450, into: rig.directory)
        let oldest = try #require(try await rig.store.list(limit: 1000).last?.id)
        await rig.load()
        rig.model.setQuery("条原文")
        await rig.model.settled()
        #expect(!rig.model.records.contains { $0.id == oldest })
        rig.model.open(recordID: oldest)
        await rig.model.settled()
        #expect(rig.model.query == "" && rig.model.selectedID == oldest)
        #expect(rig.model.detail?.id == oldest, "read by its id although it is not one of the 200")
    }

    @Test func openingARecordThatIsGoneChoosesTheNewest() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let ids = try await rig.fill(2)
        await rig.load()
        rig.model.open(recordID: 9999)
        await rig.model.settled()
        #expect(rig.model.selectedID == ids[1])
    }

    @Test func movingUpAndDownStopsAtTheEnds() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let ids = try await rig.fill(3)
        await rig.load()
        rig.model.move(by: -1)
        #expect(rig.model.selectedID == ids[2])
        rig.model.move(by: 1)
        rig.model.move(by: 1)
        rig.model.move(by: 1)
        #expect(rig.model.selectedID == ids[0])
        rig.model.move(by: -1)
        #expect(rig.model.selectedID == ids[1] && rig.model.selected?.id == ids[1])
    }

    // MARK: Deleting

    @Test func deletingChoosesTheNextAndUndoBringsItBack() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let ids = try await rig.fill(4)  // listed: 3, 2, 1, 0
        await rig.load()
        rig.model.select(ids[2])
        rig.model.deleteSelected()
        #expect(rig.model.selectedID == ids[1], "the one below takes its place")
        await rig.model.settled()
        #expect(rig.model.records.map(\.id) == [ids[3], ids[1], ids[0]] && rig.model.undoBar?.title == "已删除 1 条")
        #expect(rig.pending.hidden == [ids[2]])
        // At the end of the list the one above.
        rig.model.select(ids[0])
        rig.model.deleteSelected()
        #expect(rig.model.selectedID == ids[1])
        await rig.model.settled()
        #expect(rig.model.undoBar?.title == "已删除 2 条")
        rig.model.undoDelete()
        await rig.model.settled()
        #expect(rig.model.records.map(\.id) == [ids[3], ids[2], ids[1], ids[0]] && rig.model.undoBar == nil)
        #expect(rig.model.selectedID == ids[0], "the last one brought back is chosen")
        #expect(rig.timers.live.isEmpty)
        #expect(try await rig.store.record(id: ids[2]) != nil)
    }

    @Test func theUndoBarNamesTheRecordDeletedLast() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let ids = try await rig.fill(3) { "第\($0)句话\n第二行" }  // listed: 2, 1, 0
        await rig.load()
        #expect(rig.model.undoBar == nil)
        rig.model.deleteSelected()  // 2
        await rig.model.settled()
        #expect(rig.model.undoBar == UndoBarContent(title: "已删除 1 条", detail: "整理2", help: "整理2"))
        rig.model.deleteSelected()  // the one that moved into place: 1
        await rig.model.settled()
        #expect(rig.model.undoBar?.title == "已删除 2 条" && rig.model.undoBar?.detail == "最近一条：整理1")
        // The time is up: gone.
        try #require(rig.timers.live.first).fire()
        await rig.pending.idle()
        await rig.model.settled()
        #expect(rig.model.undoBar == nil && rig.model.selectedID == ids[0])
        // Undo: gone as well. And closing the window clears it.
        rig.model.deleteSelected()
        await rig.model.settled()
        #expect(rig.model.undoBar?.detail == "整理0")
        rig.model.undoDelete()
        await rig.model.settled()
        #expect(rig.model.undoBar == nil)
        rig.model.deleteSelected()
        await rig.model.settled()
        #expect(rig.model.undoBar != nil)
        rig.model.windowClosed()
        #expect(rig.model.undoBar == nil)
    }

    @Test func deletingTheLastRecordLeavesNothingChosen() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let ids = try await rig.fill(1)
        await rig.load()
        rig.model.deleteSelected()
        await rig.model.settled()
        #expect(rig.model.selectedID == nil && rig.model.detail == nil && rig.model.list == .noRecords)
        rig.model.undoDelete()
        await rig.model.settled()
        #expect(rig.model.selectedID == ids[0] && rig.model.detail?.id == ids[0])
    }

    @Test func theTimeIsUpAndTheRecordIsReallyGone() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let ids = try await rig.fill(3)
        await rig.load()
        rig.model.deleteSelected()
        rig.model.deleteSelected()
        #expect(rig.timers.timers.count == 2 && rig.timers.live.count == 1, "the second delete restarted the six seconds")
        await rig.model.settled()
        #expect(rig.model.undoBar?.title == "已删除 2 条")
        try #require(rig.timers.live.first).fire()
        await rig.pending.idle()
        await rig.model.settled()
        #expect(try await rig.store.record(id: ids[2]) == nil)
        #expect(try await rig.store.record(id: ids[1]) == nil)
        #expect(rig.model.undoBar == nil && rig.model.records.map(\.id) == [ids[0]])
    }

    @Test func aRecordBeingProcessedCannotBeDeletedOrOrganised() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let id = try await rig.store.insert(historyRecord("2026-12-14T10:00:00+08:00", raw: "还在处理的话说了很长很长的一段", final: "", status: "processing"))
        await rig.load()
        rig.model.deleteSelected()
        rig.model.repolish(as: .clean)
        await rig.model.settled()
        #expect(rig.pending.hidden.isEmpty && rig.repolisher.running.isEmpty && rig.polisher.polishes == 0)
        #expect(try await rig.store.record(id: id) != nil)
    }

    @Test func aDeletionThatFailedIsExplained() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.model.noteDeletionFailure([:])
        #expect(rig.model.deletionNotice == nil)
        rig.model.noteDeletionFailure([4: "录音文件删不掉：权限不够"])
        #expect(rig.model.deletionNotice == "没有删掉：录音文件删不掉：权限不够")
        rig.model.noteDeletionFailure([4: "甲", 7: "乙"])
        #expect(rig.model.deletionNotice == "没有删掉：甲（共 2 条）")
    }

    // MARK: Organising again

    @Test func organisingAgainShowsProgressThenTheNewResult() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let gate = Gate()
        rig.polisher.set { $0.gate = gate }
        let ids = try await rig.fill(1) { _ in "我觉得这个方案整体没有问题可以按计划推进" }
        await rig.load()
        rig.model.repolish(as: .clean)
        #expect(rig.model.detail?.repolish.title == "正在整理…")
        rig.model.repolish(as: .clean)  // a second press does nothing
        #expect(await gate.waitUntilEntered())
        await gate.release()
        await rig.pending.idle()
        for _ in 0..<200 where rig.repolisher.running.contains(ids[0]) { try await Task.sleep(for: .milliseconds(5)) }
        await rig.model.settled()
        #expect(rig.polisher.polishes == 1)
        let detail = try #require(rig.model.detail)
        #expect(detail.body == .text("方案没有问题，按计划推进。") && detail.mode == .clean && detail.repolish.isEnabled)
    }

    @Test func aFailureShowsAboveTheButtonsUntilAnotherRecordIsChosen() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.polisher.set { $0.failure = "连不上大模型" }
        let ids = try await rig.fill(2) { _ in "我觉得这个方案整体没有问题可以按计划推进" }
        await rig.load()
        rig.model.repolish(as: .pyramid)
        for _ in 0..<200 where rig.repolisher.failures.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        await rig.model.settled()
        #expect(rig.model.detail?.notices == ["没有整理成功：连不上大模型。原来的结果还在"])
        #expect(rig.model.detail?.body == .text("整理1"), "the old result is still there")
        rig.model.select(ids[0])
        #expect(rig.model.detail?.notices.isEmpty == true)
        rig.model.select(ids[1])
        #expect(rig.model.detail?.notices.isEmpty == true, "and it does not come back")
    }

    @Test func aFailureThatArrivesWhileAnotherRecordIsShownWaitsForItsRecord() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let gate = Gate()
        rig.polisher.set {
            $0.gate = gate
            $0.failure = "连不上大模型"
        }
        let ids = try await rig.fill(2) { _ in "我觉得这个方案整体没有问题可以按计划推进" }
        await rig.load()
        let started = try #require(rig.model.selectedID)
        rig.model.repolish(as: .pyramid)
        #expect(await gate.waitUntilEntered())
        let other = try #require(ids.first { $0 != started })
        rig.model.select(other)
        await gate.release()
        for _ in 0..<200 where rig.repolisher.failures.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(rig.model.detail?.notices.isEmpty == true, "not shown on the other record")
        rig.model.select(started)
        #expect(rig.model.detail?.notices == ["没有整理成功：连不上大模型。原来的结果还在"], "but still there when it comes back")
    }

    @Test func theResultGoesToTheRecordItWasStartedOn() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let gate = Gate()
        rig.polisher.set { $0.gate = gate }
        let ids = try await rig.fill(2) { _ in "我觉得这个方案整体没有问题可以按计划推进" }
        await rig.load()
        let started = try #require(rig.model.selectedID)
        rig.model.repolish(as: .clean)
        #expect(await gate.waitUntilEntered())
        let other = ids.first { $0 != started }!
        rig.model.select(other)  // looks at another one while it works
        await gate.release()
        for _ in 0..<200 where !rig.repolisher.running.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        await rig.model.settled()
        #expect(try await rig.store.record(id: started)?.mode == "clean")
        #expect(try await rig.store.record(id: other)?.mode == "pyramid")
        #expect(rig.model.selectedID == other && rig.model.detail?.mode == .pyramid)
    }

    // MARK: Copy and raw text

    @Test func copyPutsTheWordsOnShowOnTheClipboard() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        try await rig.fill(1) { _ in "原来的话" }
        await rig.load()
        rig.model.copySelected()
        rig.model.showRaw(true)
        rig.model.copySelected()
        #expect(rig.copied.texts == ["整理0", "原来的话"])
        rig.model.select(nil)
        rig.model.copySelected()
        #expect(rig.copied.texts.count == 2)
    }

    @Test func choosingAnotherRecordShowsThePolishedTextAgain() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let ids = try await rig.fill(2)
        await rig.load()
        rig.model.showRaw(true)
        #expect(rig.model.detail?.showsRaw == true)
        rig.model.select(ids[0])
        #expect(rig.model.detail?.showsRaw == false)
    }

    // MARK: Playing

    private func withRecording(_ rig: Rig, _ count: Int = 2) async throws -> [Int64] {
        var ids: [Int64] = []
        for n in 0..<count {
            let file = rig.store.audioDirectory.appendingPathComponent("r\(n).wav")
            try FileManager.default.createDirectory(at: rig.store.audioDirectory, withIntermediateDirectories: true)
            try Data("RIFF".utf8).write(to: file)
            ids.append(try await rig.store.insert(historyRecord("2026-12-14T10:0\(n):00+08:00", audioPath: file.path)))
        }
        return ids
    }

    @Test func playingShowsTheClockAndEndsByItself() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        _ = try await withRecording(rig, 1)
        await rig.load()
        #expect(rig.model.detail?.play.title == "播放录音")
        rig.model.togglePlayback()
        #expect(rig.player.isPlaying && rig.player.played.count == 1)
        #expect(rig.model.detail?.play.title == "停止 0:00 / 0:52" && rig.model.isIdle == false)
        rig.player.elapsed = 12
        rig.model.tick()
        #expect(rig.model.detail?.play.title == "停止 0:12 / 0:52")
        rig.player.isPlaying = false  // the recording ended
        rig.model.tick()
        #expect(rig.model.playing == nil && rig.model.detail?.play.title == "播放录音" && rig.model.isIdle)
    }

    @Test func pressingPlayAgainStops() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        _ = try await withRecording(rig, 1)
        await rig.load()
        rig.model.togglePlayback()
        rig.model.togglePlayback()
        #expect(!rig.player.isPlaying && rig.model.playing == nil && rig.model.isIdle)
    }

    @Test func playingStopsWhenAnotherRecordIsChosenOrThisOneDeleted() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let ids = try await withRecording(rig, 3)
        await rig.load()
        rig.model.togglePlayback()
        #expect(rig.player.isPlaying, "premise: it plays")
        rig.model.select(ids[0])
        #expect(!rig.player.isPlaying && rig.model.playing == nil, "another record: stopped")

        rig.model.togglePlayback()
        #expect(rig.player.isPlaying)
        rig.model.deleteSelected()
        #expect(!rig.player.isPlaying && rig.model.playing == nil, "deleted: stopped")

        rig.model.togglePlayback()
        #expect(rig.player.isPlaying)
        rig.model.move(by: -1)
        #expect(!rig.player.isPlaying, "the arrow keys too")
    }

    @Test func playingStopsWhenRecordingStartsOrTheWindowCloses() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        _ = try await withRecording(rig, 1)
        await rig.load()
        rig.model.togglePlayback()
        #expect(rig.player.isPlaying)
        rig.model.stopPlayback()  // what the app does when a dictation begins
        #expect(!rig.player.isPlaying && rig.model.isIdle)
        rig.model.togglePlayback()
        rig.model.windowClosed()
        #expect(!rig.player.isPlaying && rig.model.isIdle)
    }

    @Test func playingIsRefusedWhileTheMicrophoneIsOpen() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        _ = try await withRecording(rig, 1)
        await rig.load()
        rig.microphone.open = true
        #expect(rig.model.detail?.play == .init(title: "播放录音", isEnabled: false, why: "正在录音，说完再播放"))
        rig.model.togglePlayback()
        #expect(rig.player.played.isEmpty && rig.model.playing == nil)
        rig.microphone.open = false
        #expect(rig.model.detail?.play.isEnabled == true)
        rig.model.togglePlayback()
        #expect(rig.player.isPlaying)
    }

    @Test func aReadThatFailsDoesNotMoveTheSelection() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let ids = try await rig.fill(3)
        await rig.load()
        rig.model.select(ids[0])
        rig.model.setQuery("第2句话")  // the list now holds only the third record
        try await Task.sleep(for: .milliseconds(100))
        await rig.model.settled()
        #expect(rig.model.records.map(\.id) == [ids[2]] && rig.model.selectedID == ids[0], "premise: chosen outside the list")
        // A column that cannot be computed for the chosen row: reading that one row fails, the filtered list does not.
        _ = try runSQLite(
            rig.directory.appendingPathComponent("history.db").path,
            "ALTER TABLE records ADD COLUMN boom INTEGER GENERATED ALWAYS AS (CASE WHEN id = \(ids[0]) THEN abs(-9223372036854775807 - 1) ELSE 0 END) VIRTUAL;")
        rig.model.reload()
        await rig.model.settled()
        #expect(rig.model.load == .loaded, "premise: the list itself reads fine")
        #expect(rig.model.selectedID == ids[0], "a failed read is not 'gone'")
    }

    @Test func aRecordingThatIsGoneCannotBePlayed() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        try await rig.fill(1)
        await rig.load()
        rig.model.togglePlayback()
        #expect(rig.player.played.isEmpty && rig.model.playing == nil)
        #expect(rig.model.detail?.play.title == "没有录音" && rig.model.detail?.play.isEnabled == false)
    }

    @Test func aFailureToPlayIsExplainedInTheDetail() async throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let ids = try await withRecording(rig, 2)
        await rig.load()
        rig.player.failure = FakePlayer.Failure()
        rig.model.togglePlayback()
        #expect(rig.model.playing == nil && rig.model.detail?.notices == ["没法播放：格式不对"])
        rig.model.select(ids[0])
        #expect(rig.model.detail?.notices.isEmpty == true)
    }
}
