import Foundation
import Testing

@testable import DistillCore

@MainActor @Suite struct RepolishTests {
    private let longRaw = "我觉得这个方案整体没有问题可以按计划推进"

    @MainActor private struct Rig {
        let store: HistoryStore
        let directory: URL
        let polisher = FakePolisher()
        let repolisher: Repolisher
        let settings: SettingsBox

        init(settings box: SettingsBox) throws {
            let (store, directory) = try openTemporaryStore()
            self.store = store
            self.directory = directory
            settings = box
            repolisher = Repolisher(
                store: store, pipeline: Pipeline(transcriber: FakeTranscriber(), polisher: polisher), settings: { box.value })
        }

        func insert(_ record: HistoryRecord) async throws -> Int64 { try await store.insert(record) }
    }

    private func rig() throws -> Rig { try Rig(settings: SettingsBox()) }

    @Test func successReplacesOnlyTheResult() async throws {
        let rig = try rig()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        var original = historyRecord("2026-12-14T10:00:00+08:00", raw: longRaw, final: "旧结果", status: "pasted", mode: "clean")
        original.error = "整理失败：当时的原因"
        original.llmModel = "old-model"
        original.llmMs = 1
        original.sttMs = 77
        let id = try await rig.insert(original)
        var changes = 0
        rig.repolisher.onChange = { changes += 1 }

        let task = try #require(rig.repolisher.start(id: id, mode: .pyramid))
        #expect(rig.repolisher.running == [id])
        await task.value

        var expected = original
        expected.id = id
        expected.mode = "pyramid"
        expected.finalText = "方案没有问题，按计划推进。"
        expected.llmModel = "fake-llm"
        expected.llmMs = try #require(try await rig.store.record(id: id)?.llmMs)
        // Everything else, the original included, is as it was: the status and the error describe that delivery.
        #expect(try await rig.store.record(id: id) == expected)
        #expect(rig.repolisher.running.isEmpty && rig.repolisher.failures.isEmpty && changes == 1)
    }

    @Test func rawModeAndShortTextNeedNoModel() async throws {
        let rig = try rig()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let long = try await rig.insert(historyRecord("2026-12-14T10:00:00+08:00", raw: longRaw, final: "旧"))
        let short = try await rig.insert(historyRecord("2026-12-14T10:01:00+08:00", raw: "好的", final: "旧"))
        await rig.repolisher.start(id: long, mode: .raw)?.value
        await rig.repolisher.start(id: short, mode: .pyramid)?.value
        #expect(rig.polisher.polishes == 0)
        let a = try #require(try await rig.store.record(id: long))
        #expect(a.mode == "raw" && a.finalText == longRaw && a.llmModel == nil && a.llmMs == nil)
        #expect(try await rig.store.record(id: short)?.finalText == "好的")
        #expect(rig.repolisher.failures.isEmpty)
    }

    @Test func aFailureKeepsTheOldResultAndSaysWhy() async throws {
        let rig = try rig()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        rig.polisher.set { $0.failure = "连不上大模型" }
        let original = historyRecord("2026-12-14T10:00:00+08:00", raw: longRaw, final: "旧结果", mode: "clean")
        let id = try await rig.insert(original)
        await rig.repolisher.start(id: id, mode: .pyramid)?.value
        #expect(rig.repolisher.failures[id] == "连不上大模型")
        #expect(rig.repolisher.running.isEmpty)
        var expected = original
        expected.id = id
        #expect(try await rig.store.record(id: id) == expected)
        // Trying again clears the old failure while it runs, and a success leaves none.
        rig.polisher.set { $0.failure = nil }
        let again = try #require(rig.repolisher.start(id: id, mode: .pyramid))
        #expect(rig.repolisher.failures[id] == nil)
        await again.value
        #expect(rig.repolisher.failures.isEmpty)
        #expect(try await rig.store.record(id: id)?.mode == "pyramid")
    }

    @Test func theModelSwitchedOffIsAFailureExceptForRawMode() async throws {
        let rig = try rig()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        rig.settings.value.llm.enabled = false
        let id = try await rig.insert(historyRecord("2026-12-14T10:00:00+08:00", raw: longRaw, final: "旧结果"))
        await rig.repolisher.start(id: id, mode: .clean)?.value
        #expect(rig.repolisher.failures[id] == "大模型整理没有打开" && rig.polisher.polishes == 0)
        #expect(try await rig.store.record(id: id)?.finalText == "旧结果")
        await rig.repolisher.start(id: id, mode: .raw)?.value
        #expect(rig.repolisher.failures[id] == nil)
        #expect(try await rig.store.record(id: id)?.mode == "raw")
    }

    @Test func nothingToOrganiseIsAFailure() async throws {
        let rig = try rig()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let empty = try await rig.insert(historyRecord("2026-12-14T10:00:00+08:00", raw: "", final: "", status: "error"))
        let marks = try await rig.insert(historyRecord("2026-12-14T10:01:00+08:00", raw: "，。", final: "", status: "error"))
        await rig.repolisher.start(id: empty, mode: .pyramid)?.value
        await rig.repolisher.start(id: marks, mode: .pyramid)?.value
        #expect(rig.repolisher.failures[empty] == "这条没有原文")
        #expect(rig.repolisher.failures[marks] == "没有识别到有效内容")
        #expect(rig.polisher.polishes == 0)
    }

    @Test func aProcessingRecordIsLeftAlone() async throws {
        let rig = try rig()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let id = try await rig.insert(historyRecord("2026-12-14T10:00:00+08:00", raw: longRaw, final: "", status: "processing"))
        await rig.repolisher.start(id: id, mode: .pyramid)?.value
        #expect(rig.polisher.polishes == 0 && rig.repolisher.failures.isEmpty)
        #expect(try await rig.store.record(id: id)?.finalText == "")
        // Even when it starts processing while the model works, nothing is written to it.
        #expect(try await rig.store.replacePolish(id: id, mode: "raw", finalText: "x", llmModel: nil, llmMs: nil) == false)
    }

    @Test func aRecordDeletedMeanwhileDropsTheResult() async throws {
        let rig = try rig()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let gate = Gate()
        rig.polisher.set { $0.gate = gate }
        let id = try await rig.insert(historyRecord("2026-12-14T10:00:00+08:00", raw: longRaw, final: "旧"))
        let other = try await rig.insert(historyRecord("2026-12-14T10:01:00+08:00", raw: longRaw, final: "别的"))
        let task = try #require(rig.repolisher.start(id: id, mode: .pyramid))
        #expect(await gate.waitUntilEntered())
        _ = await rig.store.delete([id])
        await gate.release()
        await task.value
        #expect(try await rig.store.record(id: id) == nil, "the deleted record did not come back")
        #expect(rig.repolisher.failures.isEmpty && rig.repolisher.running.isEmpty)
        #expect(try await rig.store.record(id: other)?.finalText == "别的", "no other record got the result")
    }

    @Test func theSameRecordRunsOnceAndDifferentRecordsTogether() async throws {
        let rig = try rig()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let gate = Gate()
        rig.polisher.set { $0.gate = gate }
        let a = try await rig.insert(historyRecord("2026-12-14T10:00:00+08:00", raw: longRaw, final: "旧"))
        let b = try await rig.insert(historyRecord("2026-12-14T10:01:00+08:00", raw: longRaw, final: "旧"))
        let first = try #require(rig.repolisher.start(id: a, mode: .pyramid))
        #expect(rig.repolisher.start(id: a, mode: .clean) == nil, "pressed twice: the second press does nothing")
        #expect(rig.repolisher.start(id: a, mode: .pyramid) == nil)
        let second = try #require(rig.repolisher.start(id: b, mode: .clean))
        #expect(await gate.waitUntilEntered(2))
        #expect(rig.repolisher.running == [a, b])
        await gate.release()
        await first.value
        await second.value
        #expect(rig.polisher.polishes == 2)
        #expect(try await rig.store.record(id: a)?.mode == "pyramid")
        #expect(try await rig.store.record(id: b)?.mode == "clean")
        #expect(rig.repolisher.running.isEmpty)
    }

    @Test func failuresAreForgottenOnRequest() async throws {
        let rig = try rig()
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        rig.polisher.set { $0.failure = "超时" }
        let id = try await rig.insert(historyRecord("2026-12-14T10:00:00+08:00", raw: longRaw, final: "旧"))
        await rig.repolisher.start(id: id, mode: .pyramid)?.value
        #expect(rig.repolisher.failures[id] == "超时")
        let other = try await rig.insert(historyRecord("2026-12-14T11:00:00+08:00", raw: longRaw, final: "旧"))
        await rig.repolisher.start(id: other, mode: .pyramid)?.value
        rig.repolisher.clearFailure(of: id)
        #expect(rig.repolisher.failures == [other: "超时"], "only the one left is forgotten")
    }
}
