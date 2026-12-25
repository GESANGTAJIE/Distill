import Foundation
import Testing

@testable import DistillCore

private let lowDensityMessage = "识别到的内容太少，可能是背景声，未发送（原文已存入历史）"

private struct FixedTranscriber: Transcriber {
    let name = "fake"
    let text: String

    func transcribe(_ samples: [Float], settings: SpeechSettings) async throws -> RecognizedSpeech { RecognizedSpeech(text: text) }
}

private actor ScriptedPolisher: Polisher {
    enum Behavior {
        case result(String)
        /// A PolishFailure with the fake model name, like the real polisher produces.
        case failure(String)
        case otherError
        case cancel
        /// Waits until the task is cancelled, then fails with an ordinary error.
        case failAfterCancel
    }

    struct Failed: Error, LocalizedError {
        var errorDescription: String? { "连不上" }
    }

    let behavior: Behavior
    private(set) var calls: [[String]] = []

    init(_ behavior: Behavior) { self.behavior = behavior }

    func polish(_ text: String, mode: PolishMode, settings: AppSettings) async throws -> PolishedText {
        calls.append([text, mode.rawValue])
        switch behavior {
        case .result(let result): return PolishedText(text: result, model: "fake-llm")
        case .failure(let reason): throw PolishFailure(reason: reason, model: "fake-llm")
        case .otherError: throw Failed()
        case .cancel: throw CancellationError()
        case .failAfterCancel:
            while !Task.isCancelled { await Task.yield() }
            throw Failed()
        }
    }

    func warmup(settings: AppSettings) async {}
}

@Suite struct PipelineTests {
    // MARK: Python fixtures

    @Test func transcribeMatchesPython() async throws {
        let cases = try Fixtures.object("pipeline")["transcribe"] as! [[String: Any]]
        #expect(cases.count == 40)
        let known = [lowDensityMessage, "没有识别到有效内容", "没有识别到语音内容"]
        for (n, c) in cases.enumerated() {
            let expected = c["expected"] as! [String: Any]
            let error = expected["error"] as? String
            // "Too short" and "no signal" belong to the recording state machine; the fixture has none of them.
            #expect(error == nil || known.contains(error!), "case \(n) is a kind this layer does not decide: \(error ?? "")")
            var settings = AppSettings()
            settings.stt.minCharsPerSecond = (c["min_chars_per_second"] as! NSNumber).doubleValue
            settings.stt.densityCheckMinSeconds = (c["density_check_min_seconds"] as! NSNumber).doubleValue
            let raw = c["raw"] as! String
            let pipeline = Pipeline(transcriber: FixedTranscriber(text: raw), polisher: nil)
            let samples = [Float](repeating: 0.1, count: c["samples"] as! Int)
            let transcript = try await pipeline.transcribe(samples, settings: settings)

            let kind: Transcript.Kind =
                switch error {
                case nil: .text
                case lowDensityMessage: .lowDensity
                default: .noText
                }
            let label = "case \(n): \(show(raw)) \(samples.count) samples"
            #expect(transcript.kind == kind, "\(label)")
            #expect(sameScalars(transcript.raw, expected["raw_text"] as? String), "\(label): \(show(transcript.raw))")
            if error == "没有识别到语音内容" { #expect(transcript.raw.isEmpty, "\(label)") }
            if error == "没有识别到有效内容" { #expect(!transcript.raw.isEmpty, "\(label)") }
            #expect(transcript.audioSeconds == Double(samples.count) / 16000)
        }
    }

    @Test func organizeMatchesPython() async throws {
        let cases = try Fixtures.object("pipeline")["organize"] as! [[String: Any]]
        #expect(cases.count == 39)
        for (n, c) in cases.enumerated() {
            let raw = c["raw"] as! String
            var settings = AppSettings()
            settings.llm.enabled = c["llm_enabled"] as! Bool
            settings.llm.minChars = c["min_chars"] as! Int
            settings.dictionary.replace = (c["replace"] as! [[String: String]]).map { Replacement(from: $0["from"]!, to: $0["to"]!) }
            let mode = PolishMode(rawValue: c["mode"] as! String)!

            var polisher: ScriptedPolisher?
            if let spec = c["polisher"] as? [String: Any] {
                if let result = spec["result"] as? String {
                    polisher = ScriptedPolisher(.result(result))
                } else if let error = spec["error"] as? String {
                    polisher = ScriptedPolisher(.failure(error))
                } else {
                    polisher = ScriptedPolisher(.cancel)
                }
            }
            let pipeline = Pipeline(transcriber: FixedTranscriber(text: ""), polisher: polisher)
            let expected = c["expected"] as! [String: Any]
            let label = "case \(n) [\(c["mode"] as! String)] \(show(raw))"
            if expected["cancelled"] as? Bool == true {
                await #expect(throws: CancellationError.self, "\(label)") { try await pipeline.organize(raw, mode: mode, settings: settings) }
            } else {
                let got = try await pipeline.organize(raw, mode: mode, settings: settings)
                #expect(sameScalars(got.cleaned, expected["cleaned_text"] as? String), "\(label) cleaned \(show(got.cleaned))")
                #expect(sameScalars(got.final, expected["final_text"] as? String), "\(label) final \(show(got.final))")
                #expect(got.usedLLM == expected["used_llm"] as? Bool, "\(label) used_llm")
                #expect(got.fallback == expected["fallback"] as? Bool, "\(label) fallback")
                #expect(sameScalars(got.model, expected["llm_model"] as? String), "\(label) model")
                // The fixture's error carries the "整理失败：" prefix; here the prefix is the caller's business.
                let expectedError = (expected["error"] as? String).map { got.fallback ? String($0.dropFirst("整理失败：".count)) : $0 }
                #expect(sameScalars(got.error, expectedError), "\(label) error \(String(describing: got.error))")
                if got.fallback { #expect((expected["error"] as? String)?.hasPrefix("整理失败：") == true, "\(label) prefix") }
            }
            let expectedCalls = expected["polisher_calls"] as! [[String]]
            let calls = await polisher?.calls ?? []
            #expect(calls == expectedCalls, "\(label) calls \(calls)")
        }
    }

    // MARK: Behaviour not covered by the fixtures

    /// N12: the replacement runs before and after the model; a right side that holds the left must not stack up.
    @Test func aReplacementWhoseRightSideHoldsTheLeftRunsOnceInEffect() async throws {
        var settings = AppSettings()
        settings.dictionary.replace = [Replacement(from: "Claude", to: "Claude Code")]
        let polisher = ScriptedPolisher(.result("我在用 Claude Code 写代码，这样改很方便。"))
        let pipeline = Pipeline(transcriber: FixedTranscriber(text: ""), polisher: polisher)
        let got = try await pipeline.organize("我在用Claude写代码，这样改很方便", mode: .pyramid, settings: settings)
        #expect(got.cleaned == "我在用Claude Code写代码，这样改很方便")
        #expect(got.final == "我在用 Claude Code 写代码，这样改很方便。")
        // And when the model leaves the bare word in, it is replaced once.
        let bare = Pipeline(transcriber: FixedTranscriber(text: ""), polisher: ScriptedPolisher(.result("我在用 Claude 写代码。")))
        #expect(try await bare.organize("我在用Claude写代码，这样改很方便", mode: .pyramid, settings: settings).final == "我在用 Claude Code 写代码。")
    }

    @Test func transcribeReportsTimeAndLength() async throws {
        let pipeline = Pipeline(transcriber: FixedTranscriber(text: "  你好世界  "), polisher: nil)
        let transcript = try await pipeline.transcribe([Float](repeating: 0.1, count: 24000), settings: AppSettings())
        #expect(transcript.kind == .text && transcript.raw == "你好世界")
        #expect(transcript.audioSeconds == 1.5)
        #expect(transcript.milliseconds >= 0)
    }

    @Test func anOrdinaryPolisherErrorFallsBackWithItsDescription() async throws {
        let pipeline = Pipeline(transcriber: FixedTranscriber(text: ""), polisher: ScriptedPolisher(.otherError))
        let got = try await pipeline.organize("这是一段足够长的话用来测试兜底", mode: .pyramid, settings: AppSettings())
        #expect(got.fallback && got.error == "连不上" && got.model == nil)
        #expect(got.final == "这是一段足够长的话用来测试兜底")
    }

    @Test func anotherErrorAfterCancellationIsStillACancellation() async {
        let pipeline = Pipeline(transcriber: FixedTranscriber(text: ""), polisher: ScriptedPolisher(.failAfterCancel))
        let task = Task { try await pipeline.organize("这是一段足够长的话用来测试取消", mode: .pyramid, settings: AppSettings()) }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func aSuspiciousAnswerFromTheRealPolisherFallsBack() async throws {
        let server = try await FakeServer.llm { _ in .ollama([String(repeating: "注意力机制", count: 100)]) }
        defer { server.stop() }
        var settings = AppSettings()
        settings.llm.baseUrl = server.url
        settings.llm.model = "qwen2.5:7b"
        let text = "你帮我解释一下注意力机制是怎么算的"
        let pipeline = Pipeline(transcriber: FixedTranscriber(text: ""), polisher: LLMPolisher())
        let got = try await pipeline.organize(text, mode: .pyramid, settings: settings)
        #expect(got.fallback && got.final == text && got.error?.contains("太多") == true)
        #expect(got.model == "qwen2.5:7b")
    }

    @Test func cancellingARealPolishIsNotAFallbackAndClosesTheConnection() async throws {
        let server = try await FakeServer.llm { _ in .hang }
        defer { server.stop() }
        var settings = AppSettings()
        settings.llm.baseUrl = server.url
        settings.llm.model = "qwen2.5:7b"
        let pipeline = Pipeline(transcriber: FixedTranscriber(text: ""), polisher: LLMPolisher())
        let task = Task { try await pipeline.organize("这是一段足够长的话用来测试取消", mode: .pyramid, settings: settings) }
        #expect(await server.wait { !server.requests.isEmpty })
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await server.wait { server.disconnects == 1 })
    }

    @Test func serviceDownFallsBackToTheCleanedText() async throws {
        var settings = AppSettings()
        settings.llm.baseUrl = "http://127.0.0.1:9"
        settings.llm.model = "qwen2.5:7b"
        let pipeline = Pipeline(transcriber: FixedTranscriber(text: ""), polisher: LLMPolisher())
        let got = try await pipeline.organize("嗯这是一段足够长的话用来测试兜底", mode: .pyramid, settings: settings)
        #expect(got.fallback && !got.usedLLM && got.final == "这是一段足够长的话用来测试兜底")
        #expect(got.error?.contains("连不上 Ollama") == true)
    }

    // MARK: Real Ollama

    /// Needs a running Ollama with a chat model: `DISTILL_LIVE_LLM=1 swift test --filter liveOllama`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DISTILL_LIVE_LLM"] == "1"))
    func liveOllama() async throws {
        let text = "嗯那个我跟你说一下啊，明天下午三点的评审会要改到周四了，因为产品那边的原型还没有出来，然后还有就是你记得把测试报告发给我，最好今天晚上之前"
        let pipeline = Pipeline(transcriber: FixedTranscriber(text: ""), polisher: LLMPolisher())
        let got = try await pipeline.organize(text, mode: .pyramid, settings: AppSettings())
        print("LIVE model=\(got.model ?? "nil") llm_ms=\(got.milliseconds) used_llm=\(got.usedLLM) fallback=\(got.fallback) error=\(got.error ?? "nil")")
        print("LIVE final:\n\(got.final)")
        #expect(got.usedLLM && !got.fallback && !got.final.isEmpty)
    }
}
