import Foundation
import Testing

@testable import DistillCore

@Suite struct HistoryListTests {
    @Test func listIsOrderedByTheMomentNotById() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        // 10:00+08:00 is 02:00 UTC, so 03:00+00:00 is an hour later although it sorts lower as a string.
        let a = try await store.insert(historyRecord("2026-12-14T10:00:00+08:00"))
        let b = try await store.insert(historyRecord("2026-12-14T03:00:00+00:00"))
        // Found again after a restart: the newest id, an old time.
        let recovered = try await store.insert(historyRecord("2026-12-10T09:00:00+08:00"))
        let same = try await store.insert(historyRecord("2026-12-14T10:00:00+08:00"))
        #expect(try await store.list(limit: 10).map(\.id) == [b, same, a, recovered])
        // The menu and the home page keep the order of arrival: the recovered recording is the newest there.
        #expect(try await store.recent(limit: 1).map(\.id) == [same])
    }

    @Test func searchKeepsTheOrderAndTheLimit() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        var ids: [Int64] = []
        for day in 1...6 { ids.append(try await store.insert(historyRecord("2026-12-0\(day)T10:00:00+08:00", raw: "开会 \(day)", final: ""))) }
        try await store.insert(historyRecord("2026-12-07T10:00:00+08:00", raw: "吃饭"))
        #expect(try await store.list(query: "开会", limit: 3).map(\.id) == Array(ids.reversed().prefix(3)))
        #expect(try await store.list(query: "  开会  ", limit: 100).count == 6, "blanks around the words do not count")
        #expect(try await store.list(query: "   ", limit: 100).count == 7, "only blanks is the same as no search")
    }

    @Test func wildcardsInTheQueryAreLiteral() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await store.insert(historyRecord("2026-12-14T10:00:00+08:00", raw: "涨了 100%", final: ""))
        try await store.insert(historyRecord("2026-12-14T10:01:00+08:00", raw: "a_b", final: "axb"))
        try await store.insert(historyRecord("2026-12-14T10:02:00+08:00", raw: "C:\\temp", final: ""))
        try await store.insert(historyRecord("2026-12-14T10:03:00+08:00", raw: "普通的话", final: ""))
        #expect(try await store.list(query: "%", limit: 10).count == 1)
        #expect(try await store.list(query: "100%", limit: 10).count == 1)
        #expect(try await store.list(query: "_", limit: 10).count == 1)
        #expect(try await store.list(query: "a_b", limit: 10).count == 1)
        #expect(try await store.list(query: "\\", limit: 10).count == 1)
        #expect(try await store.list(query: "C:\\t", limit: 10).count == 1)
        #expect(try await store.list(query: "\\%", limit: 10).isEmpty)
        #expect(try await store.list(query: "%%", limit: 10).isEmpty)
    }

    @Test func excludedRecordsAreLeftOutOfEveryList() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try await store.insert(historyRecord("2026-12-14T10:00:00+08:00", raw: "开会"))
        let b = try await store.insert(historyRecord("2026-12-14T11:00:00+08:00", raw: "开会"))
        let c = try await store.insert(historyRecord("2026-12-14T12:00:00+08:00", raw: "开会"))
        #expect(try await store.list(limit: 10, excluding: [b]).map(\.id) == [c, a])
        #expect(try await store.list(query: "开会", limit: 10, excluding: [a, c]).map(\.id) == [b])
        #expect(try await store.recent(limit: 10, excluding: [c]).map(\.id) == [b, a])
        // The limit counts what is shown: an excluded record does not use up a place.
        #expect(try await store.list(limit: 2, excluding: [c]).map(\.id) == [b, a])
    }

    @Test func loadingMoreNeitherRepeatsNorSkips() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try bulkInsert(450, into: dir)
        let all = try await store.list(limit: 1000).map(\.id)
        #expect(all.count == 450)
        let first = try await store.list(limit: 200).map(\.id)
        // A record arrives between two loads, in the middle of what was already listed.
        let arrived = try await store.insert(historyRecord("2026-12-15T11:30:30+00:00", raw: "新来的", final: ""))
        let second = try await store.list(limit: 400).map(\.id)
        let third = try await store.list(limit: 600).map(\.id)
        let everything = try await store.list(limit: 1000).map(\.id)
        #expect(Set(second).count == second.count && Set(third).count == third.count)
        #expect(second == Array(everything.prefix(400)) && third == everything)
        #expect(third.count == 451)
        #expect(everything.firstIndex(of: arrived) == 29 && !first.contains(arrived) && second.contains(arrived))
        #expect(Set(all).isSubset(of: Set(third)))
    }

    // MARK: Ten thousand records

    @Test func tenThousandRecordsOpenAndSearchQuickly() async throws {
        let (store, dir) = try openTemporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try bulkInsert(10_000, into: dir)
        let clock = ContinuousClock()

        var rows: [HistoryRecord] = []
        let open = try await clock.measure { rows = try await store.list(limit: HistoryPageModel.pageSize) }
        #expect(rows.count == 200)
        var hits: [HistoryRecord] = []
        let rare = try await clock.measure { hits = try await store.list(query: "第9876条", limit: 200) }
        #expect(hits.count == 1)
        let common = try await clock.measure { hits = try await store.list(query: "说了一些话", limit: 200) }
        #expect(hits.count == 200)
        let miss = try await clock.measure { hits = try await store.list(query: "不存在的词", limit: 200) }
        #expect(hits.isEmpty)
        let content = clock.measure { _ = HistoryListContent.make(load: .loaded, records: rows, query: "") }
        print("PERF 10k records: open \(open), search rare \(rare), search common \(common), search miss \(miss), build 200 rows \(content)")
        // Goal 0.3 s; a loose limit so a busy machine does not make the test flaky.
        for duration in [open, rare, common, miss] { #expect(duration < .seconds(1)) }
    }
}
