import Foundation
import os

private let log = Logger(subsystem: "app.distill", category: "polisher")

public struct PolishedText: Sendable, Equatable {
    public var text: String
    /// The model that produced the text.
    public var model: String

    public init(text: String, model: String) {
        self.text = text
        self.model = model
    }
}

/// Why polishing failed, plus the model that was used if one had been chosen by then.
/// Cancellation is never wrapped: it travels as CancellationError.
public struct PolishFailure: Error, LocalizedError, Sendable, Equatable {
    public let reason: String
    public let model: String?

    public init(reason: String, model: String? = nil) {
        self.reason = reason
        self.model = model
    }

    public var errorDescription: String? { reason }
}

public protocol Polisher: Sendable {
    /// Throws CancellationError or PolishFailure. Settings are passed in by value, so a change made while
    /// a call is running does not affect it.
    func polish(_ text: String, mode: PolishMode, settings: AppSettings) async throws -> PolishedText
    /// Loads the model and fills its prompt cache. Never throws.
    func warmup(settings: AppSettings) async
}

private let excludedModelWords = ["embed", "embedding", "vl", "vision", "llava", "whisper", "coder"].map(\.scalarArray)
private let modelFamilies = ["qwen3", "qwen2.5", "qwen", "llama3", "llama"].map(\.scalarArray)
private let sizeMarkers = ["7b", "8b"].map(\.scalarArray)

/// The model to use when none is configured: prefers Qwen, then Llama, and 7B/8B sizes; skips embedding,
/// vision, speech and coding models. Nil when nothing fits.
public func pickModel(_ models: [String]) -> String? {
    func contains(_ low: Scalars, _ needle: Scalars) -> Bool { low.find(needle) != nil }
    let candidates = models.map { (name: $0, low: $0.lowercased().scalarArray) }
        .filter { c in !excludedModelWords.contains { contains(c.low, $0) } }
    func key(_ low: Scalars) -> (Int, Int) {
        let family = modelFamilies.firstIndex { contains(low, $0) } ?? modelFamilies.count
        return (family, sizeMarkers.contains { contains(low, $0) } ? 0 : 1)
    }
    // min(by:) keeps the first of equal keys, like Python's stable sort.
    return candidates.min { key($0.low) < key($1.low) }?.name
}

/// Whether `name` is in `models`; Ollama's ":latest" suffix is optional. Compared scalar by scalar.
public func hasModel(_ models: [String], _ name: String) -> Bool {
    func has(_ candidate: String) -> Bool { models.contains { $0.unicodeScalars.elementsEqual(candidate.unicodeScalars) } }
    if name.isEmpty { return false }
    if has(name) { return true }
    if name.hasSuffix(":latest") { return has(String(name.dropLast(":latest".count))) }
    return has(name + ":latest")
}

/// Polishes through a local model service. With no model name in the settings, the first call that needs
/// one picks it: the configured backend first, then the usual local services.
public actor LLMPolisher: Polisher {
    public static let warmupInterval = Duration.seconds(120)

    public static let defaultCandidates: [(backend: LLMBackend, baseURL: String)] = [
        (.ollama, "http://127.0.0.1:11434"),
        (.openai, "http://127.0.0.1:1234"),
        (.openai, "http://127.0.0.1:8080"),
    ]

    private struct Pick {
        var configuredBackend: LLMBackend
        var configuredURL: String
        var backend: LLMBackend
        var baseURL: String
        var model: String
    }

    private let candidates: [(backend: LLMBackend, baseURL: String)]
    private let probeTimeout: TimeInterval
    private let now: @Sendable () -> ContinuousClock.Instant
    private var pick: Pick?
    private var lastWarmup: ContinuousClock.Instant?

    public init(
        candidates: [(backend: LLMBackend, baseURL: String)] = LLMPolisher.defaultCandidates,
        probeTimeout: TimeInterval = 0.6,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.candidates = candidates
        self.probeTimeout = probeTimeout
        self.now = now
    }

    public static let noModelMessage = "没有找到可用的本地模型。请先启动 Ollama 并拉取千问模型（如 ollama pull qwen2.5:7b），然后在设置里选择模型"

    /// The client and model for this call.
    private func resolve(_ settings: AppSettings) async throws -> (client: LLMClient, model: String) {
        let llm = settings.llm
        if !llm.model.isEmpty { return (LLMClient(settings: llm, model: llm.model), llm.model) }
        if let pick, pick.configuredBackend == llm.backend, pick.configuredURL == llm.baseUrl {
            return (client(llm, pick), pick.model)
        }
        var found: Pick?
        do {
            if let model = pickModel(try await LLMClient(settings: llm, model: "").listModels()) {
                found = Pick(configuredBackend: llm.backend, configuredURL: llm.baseUrl, backend: llm.backend, baseURL: llm.baseUrl, model: model)
            }
        } catch is LLMError {
            // The message may quote the server's reply, so it is not logged.
            log.info("configured model service is not usable")
        }
        if found == nil {
            for candidate in candidates {
                var probe = llm
                probe.backend = candidate.backend
                probe.baseUrl = candidate.baseURL
                do {
                    let models = try await LLMClient(settings: probe, model: "").listModels(timeout: probeTimeout)
                    if let model = pickModel(models) {
                        found = Pick(
                            configuredBackend: llm.backend, configuredURL: llm.baseUrl,
                            backend: candidate.backend, baseURL: candidate.baseURL, model: model)
                        break
                    }
                } catch is LLMError {
                    continue
                }
            }
        }
        guard let found else { throw LLMError(Self.noModelMessage) }
        pick = found
        return (client(llm, found), found.model)
    }

    private func client(_ llm: LLMSettings, _ pick: Pick) -> LLMClient {
        var settings = llm
        settings.backend = pick.backend
        settings.baseUrl = pick.baseURL
        return LLMClient(settings: settings, model: pick.model)
    }

    public func polish(_ text: String, mode: PolishMode, settings: AppSettings) async throws -> PolishedText {
        if mode == .raw { return PolishedText(text: text, model: settings.llm.model) }
        var model: String?
        do {
            let (client, name) = try await resolve(settings)
            model = name
            let messages = try Prompts.messages(text: text, mode: mode, terms: settings.dictionary.terms, modelName: name)
            let result = try await client.chat(messages, maxTokens: maxTokens(for: text))
            if !result.complete { throw LLMError("大模型的输出不完整") }
            let output = cleanOutput(result.text, format: settings.output.format)
            if let reason = suspiciousReason(source: text, output: output) { throw LLMError(reason) }
            return PolishedText(text: output, model: name)
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            // A failed call may mean the service or model went away: pick again next time.
            pick = nil
            throw PolishFailure(reason: error.localizedDescription, model: model)
        }
    }

    public func warmup(settings: AppSettings) async {
        let current = now()
        if let lastWarmup, lastWarmup.duration(to: current) < Self.warmupInterval { return }
        lastWarmup = current
        do {
            let (client, name) = try await resolve(settings)
            let messages = try Prompts.messages(text: "你好", mode: .pyramid, terms: settings.dictionary.terms, modelName: name)
            _ = try await client.chat(messages, maxTokens: 1)
        } catch {
            if error is CancellationError || Task.isCancelled { return }
            pick = nil
            log.info("warmup failed (ignored)")
        }
    }
}
