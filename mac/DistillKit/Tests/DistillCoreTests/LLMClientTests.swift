import Foundation
import Testing

@testable import DistillCore

private let hello = [ChatMessage(role: "user", content: "hi")]

private func llmSettings(_ url: String, backend: LLMBackend = .ollama, timeout: Double = 5, apiKey: String = "") -> LLMSettings {
    var s = LLMSettings()
    s.backend = backend
    s.baseUrl = url
    s.timeoutSeconds = timeout
    s.apiKey = apiKey
    return s
}

private func ollama(_ url: String, timeout: Double = 5) -> LLMClient {
    LLMClient(settings: llmSettings(url, timeout: timeout), model: "qwen2.5:7b")
}

private func openAI(_ url: String, timeout: Double = 5, apiKey: String = "") -> LLMClient {
    LLMClient(settings: llmSettings(url, backend: .openai, timeout: timeout, apiKey: apiKey), model: "m")
}

/// The Chinese message of an LLMError, "cancelled" for CancellationError, nil for success.
private func outcome(_ operation: () async throws -> Void) async -> String? {
    do {
        try await operation()
        return nil
    } catch let error as LLMError {
        return error.message
    } catch is CancellationError {
        return "cancelled"
    } catch {
        return "unexpected: \(error)"
    }
}

private func ndjson(_ objects: [String]) -> Reply {
    Reply(steps: [.head(status: 200, contentType: "application/x-ndjson")] + objects.map { .send(Data(($0 + "\n").utf8)) })
}

private let closedPort = "http://127.0.0.1:9"

@Suite struct LLMClientTests {
    // MARK: Python fixtures

    @Test func requestsMatchPython() throws {
        let cases = try Fixtures.object("messages")["requests"] as! [[String: Any]]
        #expect(cases.count == 50)
        for (n, c) in cases.enumerated() {
            var s = LLMSettings()
            s.backend = LLMBackend(rawValue: c["backend"] as! String)!
            s.baseUrl = c["base_url"] as! String
            s.apiKey = c["api_key"] as! String
            s.keepAlive = c["keep_alive"] as! String
            s.numCtx = c["num_ctx"] as! Int
            s.temperature = (c["temperature"] as! NSNumber).doubleValue
            let client = LLMClient(settings: s, model: c["model"] as! String)
            let expected = c["requests"] as! [[String: Any]]
            for (i, e) in expected.enumerated() {
                let body = e["body"] as! [String: Any]
                let messages = (body["messages"] as! [[String: String]]).map { ChatMessage(role: $0["role"]!, content: $0["content"]!) }
                // Python sends the retry without think; the first request always has it.
                let request = try client.chatRequest(messages: messages, maxTokens: c["max_tokens"] as! Int, think: i == 0)
                let label = "case \(n) request \(i) [\(s.backend.rawValue) \(s.baseUrl)]"
                #expect(request.url?.absoluteString == e["url"] as? String, "\(label) url")
                let sent = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as! [String: Any]
                #expect(NSDictionary(dictionary: sent).isEqual(to: body), "\(label) body\n got: \(sent)\n expected: \(body)")
                let headers = e["headers"] as! [String: String]
                #expect(request.value(forHTTPHeaderField: "Authorization") == headers["Authorization"], "\(label) auth")
            }
        }
    }

    @Test func isLocalURLMatchesPython() throws {
        let cases = try Fixtures.object("pipeline")["is_local_url"] as! [[String: Any]]
        #expect(cases.count >= 30)
        for c in cases {
            let url = c["url"] as! String
            #expect(isLocalURL(url) == c["expected"] as? Bool, "\(show(url))")
        }
    }

    // MARK: Ollama

    @Test func ollamaStream() async throws {
        let server = try await FakeServer.llm { _ in .ollama() }
        defer { server.stop() }
        var settings = llmSettings(server.url)
        settings.temperature = 0.3
        let result = try await LLMClient(settings: settings, model: "qwen2.5:7b").chat(hello, maxTokens: 99)
        #expect(result.text == "你好世界")
        #expect(result.promptTokens == 11 && result.completionTokens == 7)
        #expect(result.model == "qwen2.5:7b")
        let request = try #require(server.requests.first)
        #expect(request.path == "/api/chat")
        let body = request.json
        #expect(body["stream"] as? Bool == true && body["think"] as? Bool == false)
        #expect(body["keep_alive"] as? String == "30m")
        let options = NSDictionary(dictionary: body["options"] as! [String: Any])
        #expect(options.isEqual(to: ["temperature": 0.3, "top_p": 0.9, "num_ctx": 8192, "num_predict": 99]))
    }

    @Test func listModels() async throws {
        let server = try await FakeServer.llm { _ in .ollama() }
        defer { server.stop() }
        #expect(try await ollama(server.url).listModels() == ["qwen2.5:7b", "nomic-embed-text"])
        #expect(try await openAI(server.url).listModels() == ["qwen2.5:7b", "nomic-embed-text"])
        #expect(try await openAI(server.url + "/v1").listModels() == ["qwen2.5:7b", "nomic-embed-text"])
    }

    @Test func connectErrors() async {
        #expect(await outcome { _ = try await ollama(closedPort, timeout: 2).chat(hello, maxTokens: 5) }?.contains("连不上 Ollama") == true)
        #expect(await outcome { _ = try await ollama(closedPort).listModels() }?.contains("连不上 Ollama") == true)
        #expect(await outcome { _ = try await openAI(closedPort, timeout: 2).chat(hello, maxTokens: 5) }?.contains("连不上大模型服务") == true)
    }

    /// The service was there and had begun to answer: "start it first" would send the user the wrong way.
    @Test func aConnectionLostHalfWayIsNotCalledAServiceThatIsOff() async throws {
        let server = try await FakeServer.llm { _ in
            // Promises more than it sends, then closes.
            Reply(steps: [
                .send(Data("HTTP/1.1 200 OK\r\nContent-Type: application/x-ndjson\r\nContent-Length: 9999\r\n\r\n".utf8)),
                .send(Data((#"{"message":{"role":"assistant","content":"你"},"done":false}"# + "\n").utf8)),
                .wait(.milliseconds(50)),
            ])
        }
        defer { server.stop() }
        for client in [ollama(server.url), openAI(server.url)] {
            await #expect(throws: LLMError("和大模型的连接中途断了")) { _ = try await client.chat(hello, maxTokens: 5) }
        }
    }

    @Test func httpErrorWithJSONBody() async throws {
        let server = try await FakeServer.llm { _ in .json(["error": "out of memory"], status: 500) }
        defer { server.stop() }
        let message = await outcome { _ = try await ollama(server.url).chat(hello, maxTokens: 5) }
        #expect(message == "Ollama 返回错误（HTTP 500）：out of memory")
    }

    @Test func modelNotFoundIs404() async throws {
        let server = try await FakeServer.llm { _ in .json(["error": "model 'x' not found"], status: 404) }
        defer { server.stop() }
        let message = await outcome { _ = try await ollama(server.url).chat(hello, maxTokens: 5) }
        #expect(message == "Ollama 里找不到模型 qwen2.5:7b，请在设置里换一个模型")
    }

    @Test func inlineErrors() async throws {
        let broke = try await FakeServer.llm { _ in ndjson([#"{"error":"something broke"}"#]) }
        defer { broke.stop() }
        #expect(await outcome { _ = try await ollama(broke.url).chat(hello, maxTokens: 5) } == "Ollama 返回错误：something broke")
        let missing = try await FakeServer.llm { _ in ndjson([#"{"error":"model not found, try pulling it first"}"#]) }
        defer { missing.stop() }
        let message = await outcome { _ = try await ollama(missing.url).chat(hello, maxTokens: 5) }
        #expect(message?.contains("找不到模型") == true)
    }

    @Test func thinkRejectedWithBadRequestRetriesWithoutIt() async throws {
        let server = try await FakeServer.llm { request in
            request.json["think"] != nil ? .json(["error": "\"qwen\" does not support think"], status: 400) : .ollama()
        }
        defer { server.stop() }
        let result = try await ollama(server.url).chat(hello, maxTokens: 5)
        #expect(result.text == "你好世界")
        let requests = server.requests
        #expect(requests.count == 2)
        #expect(requests[0].json["think"] != nil && requests[1].json["think"] == nil)
    }

    @Test func otherBadRequestsAreNotRetried() async throws {
        let server = try await FakeServer.llm { _ in .json(["error": "bad request"], status: 400) }
        defer { server.stop() }
        let message = await outcome { _ = try await ollama(server.url).chat(hello, maxTokens: 5) }
        #expect(message == "Ollama 返回错误（HTTP 400）：bad request")
        #expect(server.requests.count == 1)
    }

    @Test func thinkRejectedTwiceReportsTheSecondError() async throws {
        let server = try await FakeServer.llm { request in
            request.json["think"] != nil ? .json(["error": "no think"], status: 400) : .json(["error": "model not found"], status: 404)
        }
        defer { server.stop() }
        let message = await outcome { _ = try await ollama(server.url).chat(hello, maxTokens: 5) }
        #expect(message?.contains("找不到模型") == true)
        #expect(server.requests.count == 2)
    }

    @Test func errorTextIsClippedAndReadFromEitherShape() {
        #expect(LLMClient.errorText(Data(#"{"error":{"message":"bad key"}}"#.utf8)) == "bad key")
        #expect(LLMClient.errorText(Data(#"{"error":"plain"}"#.utf8)) == "plain")
        #expect(LLMClient.errorText(Data("  not json \n".utf8)) == "not json")
        #expect(LLMClient.errorText(Data(String(repeating: "错", count: 400).utf8)).unicodeScalars.count == 300)
    }

    // MARK: Cancellation and time limits

    @Test func cancelMidStreamClosesTheConnection() async throws {
        let server = try await FakeServer.llm { _ in .ollama(Array(repeating: "a", count: 50), delay: .milliseconds(100)) }
        defer { server.stop() }
        let client = ollama(server.url)
        let task = Task { try await client.chat(hello, maxTokens: 5) }
        #expect(await server.wait { !server.requests.isEmpty })
        try await Task.sleep(for: .milliseconds(300))
        let start = ContinuousClock.now
        task.cancel()
        #expect(await outcome { _ = try await task.value } == "cancelled")
        #expect(start.duration(to: .now) < .seconds(2))
        #expect(await server.wait { server.disconnects == 1 }, "the server did not see the connection close")
    }

    @Test func cancelWhileWaitingForTheFirstByte() async throws {
        let server = try await FakeServer.start { _ in .silent }
        defer { server.stop() }
        let client = ollama(server.url, timeout: 30)
        let task = Task { try await client.chat(hello, maxTokens: 5) }
        #expect(await server.wait { !server.requests.isEmpty })
        task.cancel()
        #expect(await outcome { _ = try await task.value } == "cancelled")
        #expect(await server.wait { server.disconnects == 1 }, "the server did not see the connection close")
    }

    @Test func cancelBeforeStartSendsNothing() async throws {
        let server = try await FakeServer.llm { _ in .ollama() }
        defer { server.stop() }
        let client = ollama(server.url)
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await client.chat(hello, maxTokens: 5)
        }
        task.cancel()
        #expect(await outcome { _ = try await task.value } == "cancelled")
        #expect(server.requests.isEmpty)
    }

    @Test func cancelDuringListModels() async throws {
        let server = try await FakeServer.start { _ in .silent }
        defer { server.stop() }
        let client = ollama(server.url)
        let task = Task { try await client.listModels(timeout: 30) }
        #expect(await server.wait { !server.requests.isEmpty })
        task.cancel()
        #expect(await outcome { _ = try await task.value } == "cancelled")
    }

    @Test func totalTimeoutApplies() async throws {
        let server = try await FakeServer.llm { _ in .ollama(Array(repeating: "a", count: 50), delay: .milliseconds(100)) }
        defer { server.stop() }
        let start = ContinuousClock.now
        let message = await outcome { _ = try await ollama(server.url, timeout: 0.5).chat(hello, maxTokens: 5) }
        #expect(message == "大模型超时")
        #expect(start.duration(to: .now) < .seconds(3))
    }

    @Test func silentServerTimesOut() async throws {
        let server = try await FakeServer.llm { _ in .hang }
        defer { server.stop() }
        #expect(await outcome { _ = try await ollama(server.url, timeout: 1).chat(hello, maxTokens: 5) } == "大模型超时")
        #expect(await server.wait { server.disconnects == 1 })
    }

    // MARK: Bytes and lines

    @Test func scalarSplitAcrossTwoChunks() async throws {
        let line = Data((#"{"message":{"content":"好世界"},"done":false}"# + "\n").utf8)
        let cut = try #require(line.firstRange(of: Data("好".utf8))).lowerBound + 1  // inside the 3 bytes of 好
        let done = Data(#"{"done":true}"#.utf8) + Data("\n".utf8)
        let server = try await FakeServer.llm { _ in
            Reply(steps: [
                .head(status: 200, contentType: "application/x-ndjson"), .send(Data(line[..<cut])),
                .wait(.milliseconds(150)), .send(Data(line[cut...])), .send(done),
            ])
        }
        defer { server.stop() }
        let result = try await ollama(server.url).chat(hello, maxTokens: 5)
        #expect(sameScalars(result.text, "好世界"))
    }

    @Test func lineSeparatorsInsideTheTextDoNotSplitLines() async throws {
        // JSON allows these raw in a string; AsyncBytes.lines would cut the line at both.
        let text = "甲\u{2028}乙\u{85}丙"
        let server = try await FakeServer.llm { _ in
            ndjson([#"{"message":{"content":"\#(text)"},"done":false}"#, #"{"message":{"content":"丁"},"done":false}"#, #"{"done":true}"#])
        }
        defer { server.stop() }
        let result = try await ollama(server.url).chat(hello, maxTokens: 5)
        #expect(sameScalars(result.text, text + "丁"), "\(show(result.text))")
    }

    @Test func openAIStreamWithLineSeparators() async throws {
        let text = "甲\u{2028}乙\u{85}丙"
        let server = try await FakeServer.llm { _ in
            Reply(steps: [
                .head(status: 200, contentType: "text/event-stream"),
                .send(Data("data: {\"choices\":[{\"delta\":{\"content\":\"\(text)\"}}]}\n\ndata: [DONE]\n\n".utf8)),
            ])
        }
        defer { server.stop() }
        #expect(sameScalars(try await openAI(server.url).chat(hello, maxTokens: 5).text, text))
    }

    // MARK: OpenAI-compatible

    // MARK: Complete or cut off

    private func sse(_ lines: [String]) -> Reply {
        Reply(steps: [.head(status: 200, contentType: "text/event-stream")] + lines.map { .send(Data(("data: " + $0 + "\n\n").utf8)) })
    }

    @Test func ollamaCompleteFlag() async throws {
        let cases: [(String, [String], Bool)] = [
            ("done", [#"{"message":{"content":"好"},"done":true,"done_reason":"stop"}"#], true),
            ("done without a reason", [#"{"message":{"content":"好"},"done":true}"#], true),
            ("length limit", [#"{"message":{"content":"好"},"done":true,"done_reason":"length"}"#], false),
            ("no end marker", [#"{"message":{"content":"好"},"done":false}"#], false),
        ]
        for (label, lines, expected) in cases {
            let server = try await FakeServer.llm { _ in ndjson(lines) }
            defer { server.stop() }
            let result = try await ollama(server.url).chat(hello, maxTokens: 9)
            #expect(result.complete == expected, "\(label)")
            #expect(result.text == "好", "\(label)")
        }
    }

    @Test func openAICompleteFlag() async throws {
        let chunk = #"{"choices":[{"delta":{"content":"好"}}]}"#
        let stop = #"{"choices":[{"delta":{},"finish_reason":"stop"}]}"#
        let length = #"{"choices":[{"delta":{},"finish_reason":"length"}]}"#
        let cases: [(String, [String], Bool)] = [
            ("DONE only", [chunk, "[DONE]"], true),
            ("finish_reason only", [chunk, stop], true),
            ("both", [chunk, stop, "[DONE]"], true),
            ("length limit", [chunk, length, "[DONE]"], false),
            ("no end marker", [chunk], false),
        ]
        for (label, lines, expected) in cases {
            let server = try await FakeServer.llm { _ in sse(lines) }
            defer { server.stop() }
            let result = try await openAI(server.url).chat(hello, maxTokens: 9)
            #expect(result.complete == expected, "\(label)")
        }
    }

    @Test func openAIStream() async throws {
        let server = try await FakeServer.llm { _ in .openAI() }
        defer { server.stop() }
        var settings = llmSettings(server.url, backend: .openai, apiKey: "sk-x")
        settings.temperature = 0.1
        let result = try await LLMClient(settings: settings, model: "m").chat(hello, maxTokens: 5)
        #expect(result.text == "你好世界")
        let request = try #require(server.requests.first)
        #expect(request.path == "/v1/chat/completions")
        #expect(request.authorization == "Bearer sk-x")
        let body = request.json
        #expect(body["stream"] as? Bool == true && body["max_tokens"] as? Int == 5 && body["temperature"] as? Double == 0.1)
    }

    @Test func openAIBaseURLWithV1IsNotDuplicated() async throws {
        let server = try await FakeServer.llm { _ in .openAI() }
        defer { server.stop() }
        #expect(try await openAI(server.url + "/v1").chat(hello, maxTokens: 5).text == "你好世界")
        #expect(server.requests.first?.path == "/v1/chat/completions")
    }

    @Test func openAISendsNoAuthorizationWithoutAKey() async throws {
        let server = try await FakeServer.llm { _ in .openAI() }
        defer { server.stop() }
        _ = try await openAI(server.url).chat(hello, maxTokens: 5)
        #expect(server.requests.first?.authorization == nil)
    }

    @Test func openAIErrors() async throws {
        let unauthorized = try await FakeServer.llm { _ in .json(["error": ["message": "bad key"]], status: 401) }
        defer { unauthorized.stop() }
        #expect(await outcome { _ = try await openAI(unauthorized.url).chat(hello, maxTokens: 5) } == "大模型服务返回错误（HTTP 401）：bad key")
        let missing = try await FakeServer.llm { _ in .json(["error": "no such model"], status: 404) }
        defer { missing.stop() }
        let message = await outcome { _ = try await openAI(missing.url).chat(hello, maxTokens: 5) }
        #expect(message == "服务里找不到模型 m，请在设置里检查模型名或换一个模型")
        let inline = try await FakeServer.llm { _ in
            Reply(steps: [.head(status: 200, contentType: "text/event-stream"), .send(Data("data: {\"error\":{\"message\":\"boom\"}}\n\n".utf8))])
        }
        defer { inline.stop() }
        #expect(await outcome { _ = try await openAI(inline.url).chat(hello, maxTokens: 5) } == "大模型返回错误：boom")
    }

    @Test func openAICancel() async throws {
        let server = try await FakeServer.llm { _ in .openAI(Array(repeating: "a", count: 50), delay: .milliseconds(100)) }
        defer { server.stop() }
        let client = openAI(server.url)
        let task = Task { try await client.chat(hello, maxTokens: 5) }
        #expect(await server.wait { !server.requests.isEmpty })
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        #expect(await outcome { _ = try await task.value } == "cancelled")
        #expect(await server.wait { server.disconnects == 1 })
    }

    // MARK: Proxy

    @Test func localAddressesBypassTheSystemProxyAndRemoteOnesDoNot() {
        // The real requests in this file prove it end to end on a Mac with a system proxy on.
        let local = ollama("http://127.0.0.1:11434").makeSession()
        #expect(local.configuration.connectionProxyDictionary?.isEmpty == true)
        let remote = openAI("https://api.example.com/v1").makeSession()
        #expect(remote.configuration.connectionProxyDictionary == nil)
        #expect(local.configuration.urlCache?.diskCapacity == 0, "ephemeral: nothing is cached on disk")
    }
}
