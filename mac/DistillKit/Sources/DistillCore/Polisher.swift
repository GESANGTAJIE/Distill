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
    public let kind: LLMError.Kind
    /// `reason` without anything the server sent; nil when the failure was not an LLMError.
    public let summary: String?

    public init(reason: String, model: String? = nil, kind: LLMError.Kind = .other, summary: String? = nil) {
        self.reason = reason
        self.model = model
        self.kind = kind
        self.summary = summary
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

private func contains(_ low: Scalars, _ needle: Scalars) -> Bool { low.find(needle) != nil }

/// False for the models that obviously cannot organize text: embedding, vision, speech and coding models.
public func canPolish(_ model: String) -> Bool {
    let low = model.lowercased().scalarArray
    return !excludedModelWords.contains { contains(low, $0) }
}

/// The model to use when none is configured: prefers Qwen, then Llama, and 7B/8B sizes; skips the ones `canPolish`
/// refuses. Nil when nothing fits.
public func pickModel(_ models: [String]) -> String? {
    let candidates = models.map { (name: $0, low: $0.lowercased().scalarArray) }.filter { canPolish($0.name) }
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
    /// When the last warm-up started, and for which service and model.
    private var lastWarmup: (at: ContinuousClock.Instant, target: String)?

    public init(
        candidates: [(backend: LLMBackend, baseURL: String)] = LLMPolisher.defaultCandidates,
        probeTimeout: TimeInterval = 0.6,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.candidates = candidates
        self.probeTimeout = probeTimeout
        self.now = now
    }

    /// Named in the "pull" command when nothing fits and no model is configured.
    public static let suggestedModel = "qwen3:8b"
    public static let noModelMessage = "没有找到可用的本地模型。请先启动 Ollama 并拉取千问模型（如 ollama pull \(suggestedModel)），然后在设置里选择模型"

    /// The configured service first, then the usual local ones. `unreachable` is true when the configured service
    /// could not be reached, so a "nothing found" result can be told apart from "nothing to connect to".
    private func discover(_ llm: LLMSettings, listTimeout: TimeInterval) async -> (found: Pick?, failure: LLMError.Kind?) {
        var failure: LLMError.Kind?
        do {
            if let model = pickModel(try await LLMClient(settings: llm, model: "").listModels(timeout: listTimeout)) {
                return (
                    Pick(configuredBackend: llm.backend, configuredURL: llm.baseUrl, backend: llm.backend, baseURL: llm.baseUrl, model: model),
                    nil
                )
            }
        } catch let error as LLMError {
            // The message may quote the server's reply, so it is not logged.
            log.info("configured model service is not usable")
            failure = error.kind
        } catch {
            log.info("configured model service is not usable")
        }
        for candidate in candidates {
            var probe = llm
            probe.backend = candidate.backend
            probe.baseUrl = candidate.baseURL
            do {
                let models = try await LLMClient(settings: probe, model: "").listModels(timeout: probeTimeout)
                if let model = pickModel(models) {
                    return (
                        Pick(
                            configuredBackend: llm.backend, configuredURL: llm.baseUrl,
                            backend: candidate.backend, baseURL: candidate.baseURL, model: model), nil
                    )
                }
            } catch is LLMError {
                continue
            } catch {
                continue
            }
        }
        return (nil, failure)
    }

    /// The client and model for this call.
    private func resolve(_ settings: AppSettings) async throws -> (client: LLMClient, model: String) {
        let llm = settings.llm
        if !llm.model.isEmpty { return (LLMClient(settings: llm, model: llm.model), llm.model) }
        if let pick, pick.configuredBackend == llm.backend, pick.configuredURL == llm.baseUrl {
            return (client(llm, pick), pick.model)
        }
        let (found, failure) = await discover(llm, listTimeout: 3)
        let unreachable = failure == .connection || failure == .timeout
        guard let found else { throw LLMError(Self.noModelMessage, kind: unreachable ? .connection : .noModel) }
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
            let output = cleanOutput(result.text, format: settings.output.format, source: text)
            // Marks without a single word are as good as nothing.
            if let reason = suspiciousReason(source: text, output: hasWordChars(output) ? output : "") { throw LLMError(reason) }
            return PolishedText(text: output, model: name)
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            // A failed call may mean the service or model went away: pick again next time.
            pick = nil
            let failure = error as? LLMError
            throw PolishFailure(
                reason: error.localizedDescription, model: model, kind: failure?.kind ?? .other, summary: failure?.summary)
        }
    }

    public func warmup(settings: AppSettings) async {
        let current = now()
        // A model or service the last warm-up did not touch is warmed at once: its first sentence must not wait for loading.
        let llm = settings.llm
        let target = "\(llm.backend.rawValue)|\(llm.baseUrl)|\(llm.model)"
        if let lastWarmup, lastWarmup.target == target, lastWarmup.at.duration(to: current) < Self.warmupInterval { return }
        lastWarmup = (current, target)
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

extension LLMPolisher: LLMHealthChecker {
    /// Whether organizing would work right now: the same model choice as `resolve`, so a model that is picked
    /// automatically counts as available. Never throws.
    public func check(settings: AppSettings) async -> LLMHealth {
        let llm = settings.llm
        let timeout = isLocalURL(llm.baseUrl) ? LLMHealth.localTimeout : 3
        if llm.model.isEmpty {
            if let cached = pick, cached.configuredBackend == llm.backend, cached.configuredURL == llm.baseUrl {
                // The pick may be stale: ask the service it came from.
                var own = llm
                own.backend = cached.backend
                own.baseUrl = cached.baseURL
                let ownTimeout = isLocalURL(own.baseUrl) ? LLMHealth.localTimeout : 3
                do {
                    let models = try await LLMClient(settings: own, model: "").listModels(timeout: ownTimeout)
                    if hasModel(models, cached.model) { return .available }
                } catch let error as LLMError where error.kind == .timeout {
                    return .unknown
                } catch {}
                pick = nil
            }
            let (found, failure) = await discover(llm, listTimeout: timeout)
            if found != nil { return .available }
            switch failure {
            case .connection: return .unreachable
            // Slow is not absent: no answer, the caller keeps what it knew.
            case .timeout: return .unknown
            default: return .modelMissing(Self.suggestedModel)
            }
        }
        do {
            let models = try await LLMClient(settings: llm, model: "").listModels(timeout: timeout)
            return hasModel(models, llm.model) ? .available : .modelMissing(llm.model)
        } catch {
            log.info("model service check failed")
            return (error as? LLMError)?.kind == .timeout ? .unknown : .unreachable
        }
    }
}
