import Foundation
import Observation
import os

private let log = Logger(subsystem: "app.distill", category: "repolish")

/// Organises the original of a history record again, in the chosen mode (N11). Owned by the app: closing the window
/// does not interrupt it, and the result is written to the record by its id, so switching to another record, deleting
/// this one or closing the window never puts it on the wrong record.
@MainActor @Observable
public final class Repolisher {
    /// Records being organised now; each one at most once.
    public private(set) var running: Set<Int64> = []
    /// Why the last try on a record failed. The old result is still in the record.
    public private(set) var failures: [Int64: String] = [:]

    /// Called when a try is over, whatever came out, so the lists read the history again.
    @ObservationIgnored public var onChange: @MainActor () -> Void = {}

    @ObservationIgnored private let store: HistoryStore
    @ObservationIgnored private let pipeline: Pipeline
    @ObservationIgnored private let settings: @MainActor () -> AppSettings

    public init(store: HistoryStore, pipeline: Pipeline, settings: @escaping @MainActor () -> AppSettings) {
        self.store = store
        self.pipeline = pipeline
        self.settings = settings
    }

    private enum Outcome {
        case done
        case failed(String)
        /// The record is gone or still processing: nothing to say.
        case dropped
    }

    /// Starts the work; nil when this record is already being organised. The task ends when the result is written.
    @discardableResult
    public func start(id: Int64, mode: PolishMode) -> Task<Void, Never>? {
        guard !running.contains(id) else { return nil }
        running.insert(id)
        failures[id] = nil
        return Task {
            let outcome = await perform(id: id, mode: mode)
            running.remove(id)
            if case .failed(let reason) = outcome { failures[id] = reason }
            onChange()
        }
    }

    /// Forgets what the failure notice of one record said: the user has seen it and left that record.
    public func clearFailure(of id: Int64) {
        failures[id] = nil
    }

    private func perform(id: Int64, mode: PolishMode) async -> Outcome {
        do {
            guard let record = try await store.record(id: id) else { return .dropped }
            guard record.status != "processing" else { return .dropped }
            guard !record.rawText.isEmpty else { return .failed("这条没有原文") }
            let current = settings()
            if mode != .raw, !current.llm.enabled { return .failed("大模型整理没有打开") }
            let organized = try await pipeline.organize(record.rawText, mode: mode, settings: current)
            if organized.cleaned.isEmpty { return .failed(organized.error ?? "没有识别到有效内容") }
            if organized.fallback {
                log.warning("re-polish fell back: \(organized.errorKind?.rawValue ?? "other", privacy: .public)")
                return .failed(organized.error ?? "大模型没有给出可用的结果")
            }
            let wrote = try await store.replacePolish(
                id: id, mode: mode.rawValue, finalText: organized.final, llmModel: organized.model,
                llmMs: organized.usedLLM ? organized.milliseconds : nil)
            log.info("re-polish \(mode.rawValue, privacy: .public) \(organized.milliseconds) ms model \(organized.model ?? "-", privacy: .public): \(wrote ? "done" : "dropped", privacy: .public)")
            return wrote ? .done : .dropped
        } catch is CancellationError {
            return .dropped
        } catch {
            log.error("re-polish failed: \(error.localizedDescription, privacy: .public)")
            return .failed(error.localizedDescription)
        }
    }
}
