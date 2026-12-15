import Foundation
import Testing
import os

@testable import DistillCore

private let closedPort = "http://127.0.0.1:9"

private func appSettings(_ url: String, backend: LLMBackend = .ollama, model: String = "qwen2.5:7b") -> AppSettings {
    var s = AppSettings()
    s.llm.backend = backend
    s.llm.baseUrl = url
    s.llm.model = model
    s.llm.timeoutSeconds = 5
    s.dictionary.terms = ["Distill"]
    return s
}

/// Runs `polish` and returns the failure, so tests can look at its reason and model.
private func failure(of polisher: LLMPolisher, _ text: String = "你好吗", settings: AppSettings) async -> PolishFailure? {
    do {
        _ = try await polisher.polish(text, mode: .pyramid, settings: settings)
        return nil
    } catch let failure as PolishFailure {
        return failure
    } catch {
        Issue.record("unexpected error \(error)")
        return nil
    }
}

private struct PickCase: Decodable {
    let models: [String]
    let expected: String?
}

private struct HasCase: Decodable {
    let models: [String]
    let name: String
    let expected: Bool
}

@Suite struct PolisherTests {
    // MARK: Python fixtures

    @Test func pickModelMatchesPython() throws {
        let cases: [PickCase] = try decode(try Fixtures.object("pipeline")["pick_model"] as Any)
        #expect(cases.count >= 20)
        for (n, c) in cases.enumerated() {
            #expect(sameScalars(pickModel(c.models), c.expected), "case \(n): \(c.models) -> \(String(describing: pickModel(c.models)))")
        }
    }

    @Test func hasModelMatchesPython() throws {
        let cases: [HasCase] = try decode(try Fixtures.object("pipeline")["has_model"] as Any)
        #expect(cases.count >= 15)
        for (n, c) in cases.enumerated() {
            #expect(hasModel(c.models, c.name) == c.expected, "case \(n): \(c.models) \(show(c.name))")
        }
    }

    // MARK: Polishing

    @Test func polishCleansTheOutputAndSendsTermsAndText() async throws {
        let server = try await FakeServer.llm { _ in .ollama(["<think>x</think>", "我看过了，", "没问题。"]) }
        defer { server.stop() }
        let polished = try await LLMPolisher().polish("我看过了这个方案没问题", mode: .pyramid, settings: appSettings(server.url))
        #expect(polished == PolishedText(text: "我看过了，没问题。", model: "qwen2.5:7b"))
        let body = try #require(server.requests.first).json
        let messages = body["messages"] as! [[String: String]]
        #expect(messages[0]["content"]!.hasSuffix("【术语表】Distill"))
        #expect(messages.last?["content"] == "【原文】我看过了这个方案没问题")
        #expect((body["options"] as! [String: Any])["num_predict"] as? Int == 256)
    }

    @Test func qwen3GetsTheNoThinkSuffix() async throws {
        let server = try await FakeServer.llm { _ in .ollama(["好"]) }
        defer { server.stop() }
        _ = try await LLMPolisher().polish("好的好的好", mode: .clean, settings: appSettings(server.url, model: "qwen3:8b"))
        let messages = try #require(server.requests.first).json["messages"] as! [[String: String]]
        #expect(messages.last?["content"]?.hasSuffix("\n/no_think") == true)
    }

    @Test func suspiciousOutputIsAFailureThatKeepsTheModelName() async throws {
        let server = try await FakeServer.llm { _ in .ollama([String(repeating: "好", count: 200)]) }
        defer { server.stop() }
        let result = await failure(of: LLMPolisher(), settings: appSettings(server.url))
        #expect(result?.reason.contains("太多") == true)
        #expect(result?.model == "qwen2.5:7b")
    }

    @Test func incompleteOutputIsAFailure() async throws {
        let cut = #"{"message":{"content":"我看过了，没问"},"done":false}"# + "\n"
        let limit = #"{"message":{"content":"我看过了，没问"},"done":true,"done_reason":"length"}"# + "\n"
        let sse = "data: " + #"{"choices":[{"delta":{"content":"我看过了，没问"}}]}"# + "\n\n"
        let sseLimit = "data: " + #"{"choices":[{"delta":{},"finish_reason":"length"}]}"# + "\n\ndata: [DONE]\n\n"
        let cases: [(LLMBackend, String)] = [(.ollama, cut), (.ollama, limit), (.openai, sse), (.openai, sseLimit)]
        for (backend, body) in cases {
            let server = try await FakeServer.llm { _ in
                Reply(steps: [.head(status: 200, contentType: "text/plain"), .send(Data(body.utf8))])
            }
            defer { server.stop() }
            let result = await failure(of: LLMPolisher(), settings: appSettings(server.url, backend: backend))
            #expect(result?.reason == "大模型的输出不完整", "\(backend)")
            #expect(result?.model == "qwen2.5:7b")
        }
    }

    @Test func emptyOutputIsAFailure() async throws {
        let server = try await FakeServer.llm { _ in .ollama([""]) }
        defer { server.stop() }
        #expect(await failure(of: LLMPolisher(), settings: appSettings(server.url))?.reason.contains("为空") == true)
    }

    @Test func serviceErrorsKeepTheirMessage() async {
        let result = await failure(of: LLMPolisher(), settings: appSettings(closedPort))
        #expect(result?.reason.contains("连不上 Ollama") == true)
    }

    @Test func rawModeNeverCallsTheModel() async throws {
        let server = try await FakeServer.llm { _ in .ollama() }
        defer { server.stop() }
        let polished = try await LLMPolisher().polish("原话", mode: .raw, settings: appSettings(server.url))
        #expect(polished.text == "原话")
        #expect(server.requests.isEmpty)
    }

    // MARK: Warm-up

    @Test func warmupNeverThrows() async {
        await LLMPolisher().warmup(settings: appSettings(closedPort))
    }

    @Test func warmupSendsOneTinyRequestAndIsThrottled() async throws {
        let server = try await FakeServer.llm { _ in .ollama() }
        defer { server.stop() }
        let clock = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let polisher = LLMPolisher(now: { clock.withLock { $0 } })
        let settings = appSettings(server.url)
        await polisher.warmup(settings: settings)
        clock.withLock { $0 += .seconds(119) }
        await polisher.warmup(settings: settings)
        #expect(server.requests.count == 1)
        let body = try #require(server.requests.first).json
        #expect((body["options"] as! [String: Any])["num_predict"] as? Int == 1)
        let messages = body["messages"] as! [[String: String]]
        #expect(messages.last?["content"] == "【原文】你好" && messages.count == 8)
        clock.withLock { $0 += .seconds(2) }
        await polisher.warmup(settings: settings)
        #expect(server.requests.count == 2)
    }

    @Test func aChangedModelOrAddressIsWarmedAtOnceNotTwoMinutesLater() async throws {
        let server = try await FakeServer.llm { _ in .ollama() }
        defer { server.stop() }
        let clock = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let polisher = LLMPolisher(now: { clock.withLock { $0 } })
        await polisher.warmup(settings: appSettings(server.url, model: "qwen2.5:7b"))
        clock.withLock { $0 += .seconds(10) }
        // The same model: still throttled.
        await polisher.warmup(settings: appSettings(server.url, model: "qwen2.5:7b"))
        #expect(server.requests.count == 1)
        // Another model: its first sentence must not wait for loading, so it is warmed now.
        await polisher.warmup(settings: appSettings(server.url, model: "llama3.1:8b"))
        #expect(server.requests.count == 2)
        #expect(try #require(server.requests.last).json["model"] as? String == "llama3.1:8b")
        // Back to the first one within the two minutes: it is the current one again, so it is warmed again.
        await polisher.warmup(settings: appSettings(server.url, model: "qwen2.5:7b"))
        #expect(server.requests.count == 3)
        // Another service address.
        let other = try await FakeServer.llm { _ in .ollama() }
        defer { other.stop() }
        await polisher.warmup(settings: appSettings(other.url, model: "qwen2.5:7b"))
        #expect(other.requests.count == 1)
    }

    // MARK: Picking the model

    @Test func aConfiguredModelIsUsedWithoutAnyProbing() async throws {
        let server = try await FakeServer.llm { _ in .ollama() }
        defer { server.stop() }
        _ = try await LLMPolisher(candidates: []).polish("你好吗", mode: .pyramid, settings: appSettings(server.url, model: "my-model"))
        #expect(server.requests.map(\.method) == ["POST"])
        #expect(try #require(server.requests.first).json["model"] as? String == "my-model")
    }

    @Test func anEmptyModelIsPickedFromTheConfiguredServiceOnceAndRemembered() async throws {
        let server = try await FakeServer.llm(models: ["nomic-embed-text", "llama3.1:8b", "qwen2.5:7b"]) { _ in .ollama() }
        defer { server.stop() }
        let polisher = LLMPolisher(candidates: [])
        let settings = appSettings(server.url, model: "")
        let first = try await polisher.polish("你好吗", mode: .pyramid, settings: settings)
        let second = try await polisher.polish("你好吗", mode: .pyramid, settings: settings)
        #expect(first.model == "qwen2.5:7b" && second.model == "qwen2.5:7b")
        #expect(server.requests.filter { $0.path == "/api/tags" }.count == 1)
        #expect(server.requests.filter { $0.path == "/api/chat" }.count == 2)
    }

    @Test func fallsBackToOtherLocalServicesWhenTheConfiguredOneHasNoSuitableModel() async throws {
        let embeddingsOnly = try await FakeServer.llm(models: ["nomic-embed-text"]) { _ in .ollama() }
        let other = try await FakeServer.llm { _ in .openAI() }
        defer {
            embeddingsOnly.stop()
            other.stop()
        }
        let polisher = LLMPolisher(candidates: [(.openai, other.url)])
        let polished = try await polisher.polish("你好吗", mode: .pyramid, settings: appSettings(embeddingsOnly.url, model: ""))
        #expect(polished.model == "qwen2.5:7b")
        #expect(other.requests.last?.path == "/v1/chat/completions")
        #expect(embeddingsOnly.requests.filter { $0.path == "/api/chat" }.isEmpty)
    }

    @Test func fallsBackToOtherLocalServicesWhenTheConfiguredOneIsDown() async throws {
        let other = try await FakeServer.llm { _ in .ollama() }
        defer { other.stop() }
        let polisher = LLMPolisher(candidates: [(.ollama, closedPort), (.ollama, other.url)])
        let polished = try await polisher.polish("你好吗", mode: .pyramid, settings: appSettings(closedPort, model: ""))
        #expect(polished.model == "qwen2.5:7b")
        #expect(other.requests.last?.path == "/api/chat")
    }

    @Test func nothingFoundIsAFailureWithAClearMessage() async {
        let polisher = LLMPolisher(candidates: [(.ollama, closedPort)])
        let result = await failure(of: polisher, settings: appSettings(closedPort, model: ""))
        #expect(result?.reason.contains("没有找到可用的本地模型") == true)
        #expect(result?.model == nil)
    }

    @Test func aFailedCallForgetsTheModelSoTheNextCallPicksAgain() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let server = try await FakeServer.llm { _ in
            calls.withLock { $0 += 1; return $0 } == 1 ? .json(["error": "boom"], status: 500) : .ollama()
        }
        defer { server.stop() }
        let polisher = LLMPolisher(candidates: [])
        let settings = appSettings(server.url, model: "")
        #expect(await failure(of: polisher, settings: settings) != nil)
        _ = try await polisher.polish("你好吗", mode: .pyramid, settings: settings)
        #expect(server.requests.filter { $0.path == "/api/tags" }.count == 2)
    }

    @Test func cancellationDoesNotMakeItForgetTheModel() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let server = try await FakeServer.llm { _ in calls.withLock { $0 += 1; return $0 } == 1 ? .hang : .ollama() }
        defer { server.stop() }
        let polisher = LLMPolisher(candidates: [])
        let settings = appSettings(server.url, model: "")
        let task = Task { try await polisher.polish("你好吗", mode: .pyramid, settings: settings) }
        #expect(await server.wait { server.requests.contains { $0.path == "/api/chat" } })
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        _ = try await polisher.polish("你好吗", mode: .pyramid, settings: settings)
        #expect(server.requests.filter { $0.path == "/api/tags" }.count == 1)
    }

    @Test func changingTheBackendOrAddressPicksAgain() async throws {
        let first = try await FakeServer.llm(models: ["qwen2.5:7b"]) { _ in .ollama() }
        let second = try await FakeServer.llm(models: ["llama3.1:8b"]) { _ in .ollama() }
        defer {
            first.stop()
            second.stop()
        }
        let polisher = LLMPolisher(candidates: [])
        #expect(try await polisher.polish("你好吗", mode: .pyramid, settings: appSettings(first.url, model: "")).model == "qwen2.5:7b")
        #expect(try await polisher.polish("你好吗", mode: .pyramid, settings: appSettings(second.url, model: "")).model == "llama3.1:8b")
        #expect(second.requests.filter { $0.path == "/api/tags" }.count == 1)
    }
}

private func decode<T: Decodable>(_ value: Any) throws -> T {
    try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: value))
}
