import Foundation
import Observation
import os

private let log = Logger(subsystem: "app.distill", category: "model-list")

/// Asks a model service which models it has.
public protocol ModelLister: Sendable {
    func models(for settings: LLMSettings) async throws -> [String]
}

/// The real one: the same client the polisher uses.
public struct ServiceModelLister: ModelLister {
    public init() {}

    public func models(for settings: LLMSettings) async throws -> [String] {
        try await LLMClient(settings: settings, model: "").listModels(timeout: 3)
    }
}

public enum ModelListFailure: Equatable, Sendable {
    /// Nothing answers at the address.
    case unreachable
    /// Something is there but did not answer in time.
    case slow
    /// It answered with something unusable; the text says what.
    case other(String)
}

public enum ModelListState: Equatable, Sendable {
    case loading
    case loaded([String])
    case failed(ModelListFailure)
}

/// The models of the configured service, for the settings page. `load()` reads once and then keeps reading every
/// `interval` until `stop()`, so a service that comes up, goes down or lacks the model is noticed without the health
/// check. Every answer that is no longer wanted is dropped: an older read, a read for a service that is not the
/// configured one any more, a read after the page was left.
@MainActor @Observable
public final class ModelList {
    public private(set) var state = ModelListState.loading

    @ObservationIgnored private let lister: any ModelLister
    @ObservationIgnored private let settings: @MainActor () -> LLMSettings
    @ObservationIgnored private let interval: Duration
    /// The read that is under way.
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The loop that waits and reads again; there is never more than one.
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    public init(lister: any ModelLister, settings: @escaping @MainActor () -> LLMSettings, interval: Duration = .seconds(10)) {
        self.lister = lister
        self.settings = settings
        self.interval = interval
    }

    /// Nothing is being read and nothing is waiting to read.
    public var isIdle: Bool { task == nil && loop == nil }

    /// Starts over: reads the list of the service that is configured now, then reads it again every `interval`. The
    /// returned task ends when this first read ends. A list that is on screen stays there while it is read again.
    @discardableResult
    public func load() -> Task<Void, Never> {
        stop()
        let mine = generation
        if case .loaded = state {} else { state = .loading }
        let first = read(mine)
        task = first
        loop = Task { [interval] in
            await first.value
            while !Task.isCancelled, mine == generation {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, mine == generation else { return }
                let again = read(mine)
                task = again
                await again.value
            }
        }
        return first
    }

    /// The page was left: nothing is read, nothing waits, and nothing that is still on its way will be written.
    public func stop() {
        task?.cancel()
        loop?.cancel()
        task = nil
        loop = nil
        generation += 1
    }

    private func read(_ mine: Int) -> Task<Void, Never> {
        let asked = settings()
        return Task {
            let result: ModelListState
            do {
                result = .loaded(try await lister.models(for: asked))
            } catch let error as LLMError {
                result = .failed(error.kind == .connection ? .unreachable : error.kind == .timeout ? .slow : .other(error.message))
            } catch {
                result = .failed(.other(error.localizedDescription))
            }
            // The answer comes back after a wait: look again at what is wanted now.
            guard !Task.isCancelled, mine == generation else { return }
            task = nil
            let now = settings()
            guard now.backend == asked.backend, now.baseUrl == asked.baseUrl, now.apiKey == asked.apiKey else {
                log.info("the model service changed while its list was read, reading again")
                load()
                return
            }
            if case .failed = result, state != result { log.info("could not read the model list") }
            state = result
        }
    }
}

/// A line under a setting and the button that helps.
public struct SettingsNote: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case run(Problem.Action)
        case retry
    }

    public var text: String
    /// True when something is wrong, so the line is drawn as a warning.
    public var isProblem: Bool
    public var buttonTitle: String?
    public var action: Action?

    public init(_ text: String, isProblem: Bool = false, buttonTitle: String? = nil, action: Action? = nil) {
        self.text = text
        self.isProblem = isProblem
        self.buttonTitle = buttonTitle
        self.action = action
    }
}

public enum ModelServiceNote {
    /// What the line under "整理用的大模型" says. The remedies are the problem list's own (`menuProblems`), not a copy.
    public static func make(llm: LLMSettings, state: ModelListState, ollama: OllamaInstall) -> SettingsNote {
        func problem(_ health: LLMHealth) -> SettingsNote {
            let found = menuProblems(ProblemInputs(llm: health, backend: llm.backend, baseURL: llm.baseUrl, ollama: ollama)).first { $0.kind == .llm }
            guard let found else { return SettingsNote("") }
            return SettingsNote(found.message, isProblem: true, buttonTitle: found.buttonTitle, action: found.action.map { .run($0) })
        }
        switch state {
        case .loading:
            return SettingsNote("正在读取模型列表…")
        case .failed(.unreachable):
            return problem(.unreachable)
        case .failed(.slow):
            return SettingsNote("大模型没有回应", isProblem: true, buttonTitle: "重试", action: .retry)
        case .failed(.other(let reason)):
            return SettingsNote(reason, isProblem: true, buttonTitle: "重试", action: .retry)
        case .loaded(let listed):
            if !llm.model.isEmpty {
                if !hasModel(listed, llm.model) { return problem(.modelMissing(llm.model)) }
            } else if pickModel(listed) == nil {
                return problem(.modelMissing(LLMPolisher.suggestedModel))
            }
            return SettingsNote(llm.backend == .ollama ? "通过 Ollama 运行" : "通过本机的大模型服务运行")
        }
    }
}
