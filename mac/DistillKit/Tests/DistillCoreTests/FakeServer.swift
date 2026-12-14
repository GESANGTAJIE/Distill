import Foundation
import Network
import os

/// A request as the server received it.
struct RecordedRequest: Sendable {
    var method: String
    var path: String
    var authorization: String?
    var body: Data

    var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:] }
}

/// What the server does for one request, step by step.
struct Reply: Sendable {
    enum Step: Sendable {
        case head(status: Int, contentType: String)
        case send(Data)
        case wait(Duration)
        /// Stay silent until the client goes away.
        case hang
    }

    var steps: [Step]

    static func json(_ object: Any, status: Int = 200) -> Reply {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return Reply(steps: [.head(status: status, contentType: "application/json"), .send(data)])
    }

    /// Ollama's NDJSON stream: an empty thinking line, one line per chunk, then the closing line with the token counts.
    static func ollama(_ chunks: [String] = ["你", "好", "世界"], delay: Duration = .zero, prompt: Int = 11, eval: Int = 7) -> Reply {
        func lineData(_ object: [String: Any]) -> Data {
            ((try? JSONSerialization.data(withJSONObject: object)) ?? Data()) + Data("\n".utf8)
        }
        var steps: [Step] = [
            .head(status: 200, contentType: "application/x-ndjson"),
            .send(lineData(["message": ["role": "assistant", "thinking": "hmm", "content": ""]])),
        ]
        for chunk in chunks {
            if delay != .zero { steps.append(.wait(delay)) }
            steps.append(.send(lineData(["message": ["role": "assistant", "content": chunk], "done": false])))
        }
        steps.append(
            .send(lineData(["message": ["role": "assistant", "content": ""], "done": true, "prompt_eval_count": prompt, "eval_count": eval])))
        return Reply(steps: steps)
    }

    static func openAI(_ chunks: [String] = ["你", "好", "世界"], delay: Duration = .zero) -> Reply {
        var steps: [Step] = [.head(status: 200, contentType: "text/event-stream")]
        for chunk in chunks {
            if delay != .zero { steps.append(.wait(delay)) }
            let data = (try? JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": chunk]]]])) ?? Data()
            steps.append(.send(Data("data: ".utf8) + data + Data("\n\n".utf8)))
        }
        steps.append(.send(Data("data: [DONE]\n\n".utf8)))
        return Reply(steps: steps)
    }

    /// Headers, then nothing, until the client disconnects.
    static let hang = Reply(steps: [.head(status: 200, contentType: "application/x-ndjson"), .hang])
    /// No headers at all.
    static let silent = Reply(steps: [.hang])
}

/// A small HTTP server on a random loopback port, for tests that need real streaming, timeouts and disconnects.
final class FakeServer: Sendable {
    typealias Handler = @Sendable (RecordedRequest) -> Reply

    private struct State {
        var requests: [RecordedRequest] = []
        var disconnects = 0
        var connections: [NWConnection] = []
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "FakeServer")
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let handler: Handler

    var url: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }
    var requests: [RecordedRequest] { state.withLock { $0.requests } }
    /// Connections the client closed before the server was done with them.
    var disconnects: Int { state.withLock { $0.disconnects } }

    private init(_ handler: @escaping Handler) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.handler = handler
        listener.newConnectionHandler = { [self] connection in
            state.withLock { $0.connections.append(connection) }
            Task { await serve(connection) }
        }
    }

    /// A server that answers like Ollama and an OpenAI-compatible service: model lists plus `chat` for both chat paths.
    static func llm(models: [String] = ["qwen2.5:7b", "nomic-embed-text"], chat: @escaping Handler) async throws -> FakeServer {
        try await start { request in
            switch (request.method, request.path) {
            case ("GET", "/api/tags"): .json(["models": models.map { ["name": $0] }])
            case ("GET", "/v1/models"): .json(["data": models.map { ["id": $0] }])
            case ("POST", "/api/chat"), ("POST", "/v1/chat/completions"): chat(request)
            default: .json(["error": "nope"], status: 404)
            }
        }
    }

    static func start(_ handler: @escaping Handler) async throws -> FakeServer {
        let server = try FakeServer(handler)
        let resumed = OSAllocatedUnfairLock(initialState: false)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            server.listener.stateUpdateHandler = { newState in
                switch newState {
                case .ready, .failed:
                    guard resumed.withLock({ done in defer { done = true }; return !done }) else { return }
                    if case .failed(let error) = newState { continuation.resume(throwing: error) } else { continuation.resume() }
                default: break
                }
            }
            server.listener.start(queue: server.queue)
        }
        return server
    }

    func stop() {
        listener.cancel()
        state.withLock { $0.connections }.forEach { $0.cancel() }
    }

    /// Polls until `condition` holds or `timeout` passes; returns whether it held.
    func wait(timeout: Duration = .seconds(3), until condition: @Sendable () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    // MARK: Connection

    private struct Flags {
        var peerClosed = false
        var finished = false
    }

    private func serve(_ connection: NWConnection) async {
        connection.start(queue: queue)
        guard let request = await readRequest(connection) else {
            connection.cancel()
            return
        }
        state.withLock { $0.requests.append(request) }
        let flags = OSAllocatedUnfairLock(initialState: Flags())
        // The client sends nothing more, so any completion here means it has gone.
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [self] _, _, isComplete, error in
            guard isComplete || error != nil else { return }
            let premature = flags.withLock { flags in
                flags.peerClosed = true
                return !flags.finished
            }
            if premature { state.withLock { $0.disconnects += 1 } }
        }
        for step in handler(request).steps {
            if flags.withLock({ $0.peerClosed }) { break }
            switch step {
            case .head(let status, let contentType):
                let head = "HTTP/1.1 \(status) Status\r\nContent-Type: \(contentType)\r\nConnection: close\r\n\r\n"
                await send(Data(head.utf8), on: connection)
            case .send(let data):
                await send(data, on: connection)
            case .wait(let duration):
                try? await Task.sleep(for: duration)
            case .hang:
                while !flags.withLock({ $0.peerClosed }) { try? await Task.sleep(for: .milliseconds(20)) }
            }
        }
        flags.withLock { $0.finished = true }
        connection.cancel()
    }

    private func send(_ data: Data, on connection: NWConnection) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            connection.send(content: data, completion: .contentProcessed { _ in continuation.resume() })
        }
    }

    private func readRequest(_ connection: NWConnection) async -> RecordedRequest? {
        var buffer = Data()
        let separator = Data("\r\n\r\n".utf8)
        while true {
            if let end = buffer.range(of: separator) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                let lines = head.components(separatedBy: "\r\n")
                let first = lines[0].split(separator: " ")
                guard first.count >= 2 else { return nil }
                var length = 0
                var authorization: String?
                for line in lines.dropFirst() {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let name = line[..<colon].lowercased()
                    let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    if name == "content-length" { length = Int(value) ?? 0 }
                    if name == "authorization" { authorization = value }
                }
                let body = buffer[end.upperBound...]
                if body.count >= length {
                    return RecordedRequest(method: String(first[0]), path: String(first[1]), authorization: authorization, body: Data(body.prefix(length)))
                }
            }
            let chunk: Data? = await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, error in
                    continuation.resume(returning: error == nil ? data : nil)
                }
            }
            guard let chunk, !chunk.isEmpty else { return nil }
            buffer.append(chunk)
        }
    }
}
