import Foundation
import Testing

@testable import DistillCore

/// A lister the test answers by hand: every call waits for its own reply.
private final class HandLister: ModelLister, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [(settings: LLMSettings, continuation: CheckedContinuation<[String], any Error>)] = []

    func models(for settings: LLMSettings) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock { waiting.append((settings, continuation)) }
        }
    }

    var calls: Int { lock.withLock { waiting.count } }
    func settings(ofCall index: Int) -> LLMSettings? { lock.withLock { waiting.indices.contains(index) ? waiting[index].settings : nil } }
    /// A call that has not arrived yet is not answered (and does not crash the run).
    func answer(call index: Int, _ result: Result<[String], any Error>) {
        lock.withLock { if waiting.indices.contains(index) { waiting[index].continuation.resume(with: result) } }
    }
}

@MainActor
@Suite struct ModelListTests {
    private func waitFor(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    private final class Box { var llm = LLMSettings() }

    @Test func aSlowAnswerForAnOlderReadNeverOverwritesANewerOne() async {
        let lister = HandLister()
        let box = Box()
        let list = ModelList(lister: lister, settings: { box.llm })
        list.load()
        #expect(await waitFor { lister.calls == 1 })
        list.load()  // the retry button, while the first read is still on its way
        #expect(await waitFor { lister.calls == 2 })
        lister.answer(call: 1, .success(["new:7b"]))
        #expect(await waitFor { list.state == .loaded(["new:7b"]) })
        lister.answer(call: 0, .success(["old:7b"]))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(list.state == .loaded(["new:7b"]))
        list.stop()
        #expect(list.isIdle)
    }

    @Test func anAnswerForAServiceThatIsNotTheConfiguredOneIsDroppedAndTheRightOneIsRead() async {
        let lister = HandLister()
        let box = Box()
        let list = ModelList(lister: lister, settings: { box.llm })
        list.load()
        #expect(await waitFor { lister.calls == 1 })
        box.llm.baseUrl = "http://127.0.0.1:1234"
        lister.answer(call: 0, .success(["from-the-old-service"]))
        #expect(await waitFor { lister.calls == 2 })
        #expect(lister.settings(ofCall: 1)?.baseUrl == "http://127.0.0.1:1234")
        #expect(list.state == .loading, "the old answer was not taken")
        lister.answer(call: 1, .success(["from-the-new-one"]))
        #expect(await waitFor { list.state == .loaded(["from-the-new-one"]) })
    }

    @Test func nothingIsWrittenAfterThePageWasLeft() async {
        let lister = HandLister()
        let box = Box()
        let list = ModelList(lister: lister, settings: { box.llm })
        list.load()
        #expect(await waitFor { lister.calls == 1 })
        list.stop()
        #expect(list.isIdle)
        lister.answer(call: 0, .success(["late"]))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(list.state == .loading && list.isIdle)
    }

    @Test func failuresAreToldApart() async {
        let lister = HandLister()
        let list = ModelList(lister: lister, settings: { LLMSettings() })
        for (index, (error, expected)) in [
            (LLMError("连不上", kind: .connection), ModelListState.failed(.unreachable)),
            (LLMError("慢", kind: .timeout), .failed(.slow)),
            (LLMError("大模型服务返回错误（HTTP 500）", kind: .http), .failed(.other("大模型服务返回错误（HTTP 500）"))),
        ].enumerated() {
            list.load()
            #expect(await waitFor { lister.calls == index + 1 })
            lister.answer(call: index, .failure(error))
            #expect(await waitFor { list.state == expected })
        }
    }

    @Test func aListThatIsOnScreenStaysWhileItIsReadAgain() async {
        let lister = HandLister()
        let list = ModelList(lister: lister, settings: { LLMSettings() })
        list.load()
        #expect(await waitFor { lister.calls == 1 })
        lister.answer(call: 0, .success(["a"]))
        #expect(await waitFor { list.state == .loaded(["a"]) })
        list.load()
        #expect(list.state == .loaded(["a"]))
        #expect(await waitFor { lister.calls == 2 })
        lister.answer(call: 1, .failure(LLMError("连不上", kind: .connection)))
        #expect(await waitFor { list.state == .failed(.unreachable) })
        list.load()
        #expect(list.state == .loading, "after a failure the retry shows that it is reading")
        #expect(await waitFor { lister.calls == 3 })
        lister.answer(call: 2, .success(["b"]))
        #expect(await waitFor { list.state == .loaded(["b"]) })
    }

    // MARK: Reading again by itself

    /// Answers each call from a script (the last answer repeats) and counts the calls.
    private final class ScriptLister: ModelLister, @unchecked Sendable {
        private let lock = NSLock()
        private var script: [Result<[String], any Error>]
        private var count = 0
        init(_ script: [Result<[String], any Error>]) { self.script = script }
        var calls: Int { lock.withLock { count } }
        func set(_ next: Result<[String], any Error>) { lock.withLock { script = [next] } }
        func models(for settings: LLMSettings) async throws -> [String] {
            let answer = lock.withLock { () -> Result<[String], any Error> in
                count += 1
                return script.count > 1 ? script.removeFirst() : script[0]
            }
            return try answer.get()
        }
    }

    private let down = Result<[String], any Error>.failure(LLMError("连不上", kind: .connection))

    @Test func aServiceThatComesUpWithoutTheModelIsSeenWithoutAnyoneAsking() async {
        let lister = ScriptLister([down, .success(["other:7b"])])
        var llm = LLMSettings()
        llm.model = "qwen2.5:7b"
        let list = ModelList(lister: lister, settings: { llm }, interval: .milliseconds(20))
        list.load()
        #expect(await waitFor { list.state == .failed(.unreachable) })
        #expect(await waitFor { list.state == .loaded(["other:7b"]) })
        let note = ModelServiceNote.make(llm: llm, state: list.state, ollama: .app)
        #expect(note.isProblem && note.text.contains("qwen2.5:7b"))
        list.stop()
    }

    @Test func aReadByTheTimerNeverShowsThatItIsReading() async {
        let lister = ScriptLister([.success(["a"]), .success(["a"]), down, down, .success(["b"])])
        let list = ModelList(lister: lister, settings: { LLMSettings() }, interval: .milliseconds(15))
        var seen: [ModelListState] = []
        list.load()
        for _ in 0..<300 where lister.calls < 6 {
            seen.append(list.state)
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(lister.calls >= 6)
        let afterFirst = seen.drop { $0 == .loading }
        #expect(!afterFirst.isEmpty && !afterFirst.contains(.loading), "only the first read shows it")
        list.stop()
    }

    @Test func aServiceThatStopsWhileThePageIsOpenIsSeen() async {
        let lister = ScriptLister([.success(["a"]), down])
        let list = ModelList(lister: lister, settings: { LLMSettings() }, interval: .milliseconds(20))
        list.load()
        #expect(await waitFor { list.state == .loaded(["a"]) })
        #expect(await waitFor { list.state == .failed(.unreachable) })
        list.stop()
    }

    @Test func afterStopNothingIsReadAnyMore() async {
        let lister = ScriptLister([.success(["a"])])
        let list = ModelList(lister: lister, settings: { LLMSettings() }, interval: .milliseconds(10))
        list.load()
        #expect(await waitFor { lister.calls >= 3 })
        list.stop()
        #expect(list.isIdle)
        let calls = lister.calls
        try? await Task.sleep(for: .milliseconds(100))
        #expect(lister.calls == calls)
        list.stop()
        #expect(list.isIdle)
    }

    @Test func loadingTwiceLeavesOneLoop() async {
        let lister = ScriptLister([.success(["a"])])
        let list = ModelList(lister: lister, settings: { LLMSettings() }, interval: .milliseconds(50))
        list.load()
        list.load()
        await list.load().value
        let before = lister.calls
        try? await Task.sleep(for: .milliseconds(500))
        // One loop: about ten more reads in 500 ms. Three loops would make about thirty.
        #expect(lister.calls - before <= 14, "reads in 500 ms: \(lister.calls - before)")
        list.stop()
    }

    @Test func theNextWaitStartsOnlyWhenTheReadHasEnded() async {
        let lister = HandLister()
        let list = ModelList(lister: lister, settings: { LLMSettings() }, interval: .milliseconds(5))
        list.load()
        #expect(await waitFor { lister.calls == 1 })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(lister.calls == 1, "a read that has not ended is not followed by another")
        lister.answer(call: 0, .success(["a"]))
        #expect(await waitFor { lister.calls == 2 })
        list.stop()
        lister.answer(call: 1, .success(["late"]))
    }

    // MARK: Against a real service

    private func settings(_ url: String, backend: LLMBackend = .ollama) -> LLMSettings {
        var llm = LLMSettings()
        llm.baseUrl = url
        llm.backend = backend
        return llm
    }

    @Test func itReadsTheModelsOfAnOllamaAndAnOpenAIServiceThroughTheRealClient() async throws {
        let server = try await FakeServer.llm(models: ["qwen2.5:7b", "nomic-embed-text"]) { _ in .ollama() }
        defer { server.stop() }
        for backend in [LLMBackend.ollama, .openai] {
            let list = ModelList(lister: ServiceModelLister(), settings: { self.settings(server.url, backend: backend) })
            await list.load().value
            #expect(list.state == .loaded(["qwen2.5:7b", "nomic-embed-text"]))
        }
    }

    @Test func aServiceThatIsNotThereIsUnreachable() async {
        let list = ModelList(lister: ServiceModelLister(), settings: { self.settings("http://127.0.0.1:9") })
        await list.load().value
        #expect(list.state == .failed(.unreachable))
    }

    @Test func aServiceThatDoesNotAnswerIsSlowNotAbsent() async throws {
        let server = try await FakeServer.start { _ in Reply(steps: [.hang]) }
        defer { server.stop() }
        let list = ModelList(lister: ServiceModelLister(), settings: { self.settings(server.url) })
        await list.load().value
        #expect(list.state == .failed(.slow))
    }
}

@Suite struct ModelServiceNoteTests {
    private func note(_ state: ModelListState, model: String = "", backend: LLMBackend = .ollama, ollama: OllamaInstall = .none) -> SettingsNote {
        var llm = LLMSettings()
        llm.model = model
        llm.backend = backend
        return ModelServiceNote.make(llm: llm, state: state, ollama: ollama)
    }

    @Test func aWorkingServiceSaysHowItRuns() {
        #expect(note(.loaded(["qwen2.5:7b"])) == SettingsNote("通过 Ollama 运行"))
        #expect(note(.loaded(["qwen2.5:7b"]), model: "qwen2.5:7b").isProblem == false)
        #expect(note(.loading).text == "正在读取模型列表…")
    }

    @Test func anUnreachableServiceOffersTheProblemListsOwnRemedy() {
        #expect(note(.failed(.unreachable), ollama: .homebrew) == SettingsNote(
            "大模型没开，整理会退回原文", isProblem: true, buttonTitle: "复制启动命令", action: .run(.copy("brew services start ollama"))))
        #expect(note(.failed(.unreachable), ollama: .app).buttonTitle == "打开 Ollama")
        #expect(note(.failed(.unreachable)).action == nil && note(.failed(.unreachable)).text.contains("连不上"))
    }

    @Test func aSlowServiceCanBeTriedAgain() {
        #expect(note(.failed(.slow)) == SettingsNote("大模型没有回应", isProblem: true, buttonTitle: "重试", action: .retry))
        #expect(note(.failed(.other("出错了"))).action == .retry)
    }

    @Test func aModelThatIsGoneIsSaidWithTheDownloadCommand() {
        let found = note(.loaded(["qwen2.5:7b"]), model: "gone:7b")
        #expect(found.text == "找不到模型 gone:7b" && found.buttonTitle == "复制下载命令" && found.action == .run(.copy("ollama pull gone:7b")))
        #expect(note(.loaded(["llama3:latest"]), model: "llama3").isProblem == false, ":latest is the same model")
    }

    @Test func nothingUsableWithAutomaticChoiceSuggestsTheUsualModel() {
        let found = note(.loaded(["nomic-embed-text"]))
        #expect(found.text == "找不到模型 qwen2.5:7b" && found.isProblem)
    }
}
