import Foundation
import Testing
import os

@testable import DistillCore

private let closedPort = "http://127.0.0.1:9"
private let sentinel = "ZXQ-SERVER-BODY-5521"

private func settings(_ url: String, model: String = "qwen2.5:7b", backend: LLMBackend = .ollama) -> AppSettings {
    var s = AppSettings()
    s.llm.baseUrl = url
    s.llm.model = model
    s.llm.backend = backend
    s.llm.timeoutSeconds = 5
    return s
}

/// What the model service check says, and the error kinds it relies on (plan 0007, R2).
@Suite struct LLMHealthTests {
    @Test func aReachableServiceWithTheModelIsAvailable() async throws {
        let server = try await FakeServer.llm { _ in .ollama() }
        defer { server.stop() }
        #expect(await LLMPolisher(candidates: []).check(settings: settings(server.url)) == .available)
        // Ollama's ":latest" suffix is optional, as for organizing.
        #expect(await LLMPolisher(candidates: []).check(settings: settings(server.url, model: "nomic-embed-text")) == .available)
    }

    @Test func aMissingModelIsNamed() async throws {
        let server = try await FakeServer.llm { _ in .ollama() }
        defer { server.stop() }
        let health = await LLMPolisher(candidates: []).check(settings: settings(server.url, model: "my-model"))
        #expect(health == .modelMissing("my-model"))
    }

    @Test func aServiceThatIsNotRunningIsUnreachable() async {
        let started = ContinuousClock.now
        #expect(await LLMPolisher(candidates: []).check(settings: settings(closedPort)) == .unreachable)
        #expect(await LLMPolisher(candidates: []).check(settings: settings(closedPort, model: "")) == .unreachable)
        #expect(started.duration(to: .now) < .seconds(5))
    }

    @Test func aModelThatIsPickedAutomaticallyCountsAsAvailable() async throws {
        let server = try await FakeServer.llm { _ in .ollama() }
        defer { server.stop() }
        #expect(await LLMPolisher(candidates: []).check(settings: settings(server.url, model: "")) == .available)
    }

    @Test func autoSelectionLooksAtTheOtherLocalServicesLikeOrganizingDoes() async throws {
        let other = try await FakeServer.llm { _ in .ollama() }
        defer { other.stop() }
        let polisher = LLMPolisher(candidates: [(.ollama, other.url)])
        #expect(await polisher.check(settings: settings(closedPort, model: "")) == .available)
    }

    @Test func nothingFitsAndNoModelIsConfigured() async throws {
        let server = try await FakeServer.llm(models: ["nomic-embed-text"]) { _ in .ollama() }
        defer { server.stop() }
        let health = await LLMPolisher(candidates: []).check(settings: settings(server.url, model: ""))
        #expect(health == .modelMissing(LLMPolisher.suggestedModel))
    }

    @Test func aSlowServiceIsNotAnAbsentOne() async throws {
        let server = try await FakeServer.start { _ in Reply(steps: [.hang]) }
        defer { server.stop() }
        #expect(await LLMPolisher(candidates: []).check(settings: settings(server.url)) == .unknown)
        #expect(await LLMPolisher(candidates: []).check(settings: settings(server.url, model: "")) == .unknown)
    }

    /// Primes the polisher's cached pick by organizing once with no model configured.
    private func primed(_ server: FakeServer) async throws -> LLMPolisher {
        let polisher = LLMPolisher(candidates: [])
        _ = try await polisher.polish("我看过了这个方案没问题", mode: .pyramid, settings: settings(server.url, model: ""))
        return polisher
    }

    @Test func aCachedPickIsCheckedAgainstItsService() async throws {
        let server = try await FakeServer.llm { _ in .ollama(["我看过了，", "没问题。"]) }
        let polisher = try await primed(server)
        #expect(await polisher.check(settings: settings(server.url, model: "")) == .available)
        server.stop()
        #expect(await polisher.check(settings: settings(server.url, model: "")) == .unreachable)
    }

    @Test func aCachedModelThatWasRemovedIsNotAvailable() async throws {
        let models = OSAllocatedUnfairLock(initialState: ["qwen2.5:7b"])
        let server = try await FakeServer.start { request in
            switch request.path {
            case "/api/tags": .json(["models": models.withLock { $0 }.map { ["name": $0] }])
            default: .ollama(["我看过了，", "没问题。"])
            }
        }
        defer { server.stop() }
        let polisher = try await primed(server)
        models.withLock { $0 = ["nomic-embed-text"] }
        #expect(await polisher.check(settings: settings(server.url, model: "")) == .modelMissing(LLMPolisher.suggestedModel))
        models.withLock { $0 = ["llama3:8b"] }
        #expect(await polisher.check(settings: settings(server.url, model: "")) == .available)
    }

    // MARK: Error kinds

    private func failure(_ polisher: LLMPolisher, _ s: AppSettings) async -> PolishFailure? {
        do {
            _ = try await polisher.polish("我看过了这个方案没问题", mode: .pyramid, settings: s)
            return nil
        } catch {
            return error as? PolishFailure
        }
    }

    @Test func connectionRefusedIsAConnectionFailure() async {
        let failure = await failure(LLMPolisher(candidates: []), settings(closedPort))
        #expect(failure?.kind == .connection)
        // Without a configured model the failure is still "cannot connect", not "no model".
        let auto = await self.failure(LLMPolisher(candidates: []), settings(closedPort, model: ""))
        #expect(auto?.kind == .connection)
    }

    @Test func aServerErrorKeepsItsReplyOutOfTheSummary() async throws {
        let server = try await FakeServer.llm { _ in .json(["error": sentinel], status: 500) }
        defer { server.stop() }
        let failure = try #require(await failure(LLMPolisher(candidates: []), settings(server.url)))
        #expect(failure.kind == .http)
        #expect(failure.reason.contains(sentinel))
        #expect(failure.summary == "Ollama 返回错误（HTTP 500）")
        #expect(!(failure.summary ?? "").contains(sentinel))
    }

    @Test func aModelThatIsNotThereIsNoModel() async throws {
        let server = try await FakeServer.llm { _ in .json(["error": "model not found"], status: 404) }
        defer { server.stop() }
        #expect(await failure(LLMPolisher(candidates: []), settings(server.url))?.kind == .noModel)
    }

    @Test func badOutputIsOther() async throws {
        let server = try await FakeServer.llm { _ in .ollama([""]) }
        defer { server.stop() }
        #expect(await failure(LLMPolisher(candidates: []), settings(server.url))?.kind == .other)
    }

    @Test func theKindsHaveStableNames() {
        #expect(LLMError.Kind.connection.rawValue == "connection")
        #expect(LLMHealth.modelMissing("x").diagnosticName == "modelMissing")
        #expect(LLMHealth.unknown.isProblem == false && LLMHealth.unreachable.isProblem)
    }
}
