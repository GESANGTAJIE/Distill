import Foundation
import os

private let log = Logger(subsystem: "app.distill", category: "llm")

/// A failure of the model service. The message is Chinese and can be shown to the user as is.
public struct LLMError: Error, LocalizedError, Equatable, Sendable {
    public enum Kind: String, Sendable, Equatable, Codable {
        /// The service cannot be reached.
        case connection
        case timeout
        /// The service answered with an error status or an error body.
        case http
        /// The service is there, the model is not.
        case noModel
        /// Bad output and everything else.
        case other
    }

    public let message: String
    public let kind: Kind
    /// A description without anything the server sent back, so it can go into the diagnostics.
    public let summary: String

    public init(_ message: String, kind: Kind = .other, summary: String? = nil) {
        self.message = message
        self.kind = kind
        self.summary = summary ?? message
    }

    public var errorDescription: String? { message }
}

public struct ChatResult: Sendable, Equatable {
    public var text: String
    public var model: String
    public var promptTokens: Int?
    public var completionTokens: Int?
    public var elapsedMs: Int
    /// The service said it was finished and did not stop at the length limit. False for a cut-off stream.
    public var complete: Bool
}

extension ContinuousClock.Instant {
    /// Whole milliseconds from this instant until now.
    func millisecondsUntilNow() -> Int {
        let parts = duration(to: .now).components
        return Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
    }
}

private let localHosts: Set<String> = ["127.0.0.1", "localhost", "::1", "0.0.0.0"]

/// True for a loopback address. Mirrors Python's urlparse(...).hostname, including its quirks
/// (leading blanks are ignored, trailing ones are not), so both versions agree on every input.
public func isLocalURL(_ url: String) -> Bool {
    var s = url.scalarArray
    if s.find("://".scalarArray) == nil { s = "http://".scalarArray + s }
    while let first = s.first, first.value <= 0x20 { s.removeFirst() }
    s.removeAll { $0 == "\t" || $0 == "\r" || $0 == "\n" }
    guard let colon = s.firstIndex(of: ":"), colon > 0 else { return false }
    let scheme = s[..<colon]
    guard scheme.first?.properties.isAlphabetic == true, scheme.first?.isASCII == true,
        scheme.allSatisfy({ $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || "+-.".unicodeScalars.contains($0)) })
    else { return false }
    let rest = s[(colon + 1)...]
    guard rest.starts(with: "//".scalarArray) else { return false }
    var netloc = Array(rest.dropFirst(2).prefix { $0 != "/" && $0 != "?" && $0 != "#" })
    if let at = netloc.lastIndex(of: "@") { netloc = Array(netloc[(at + 1)...]) }
    let host: Scalars
    if netloc.contains("[") || netloc.contains("]") {
        guard let open = netloc.firstIndex(of: "["), let close = netloc.firstIndex(of: "]"), open < close else { return false }
        host = Array(netloc[(open + 1)..<close])
    } else {
        host = Array(netloc.prefix { $0 != ":" })
    }
    return localHosts.contains(String(scalars: host).lowercased())
}

/// Ollama and OpenAI-compatible chat, streamed. One value per (settings, model); every call opens its own session.
public struct LLMClient: Sendable {
    public let settings: LLMSettings
    public let model: String

    private static let topP = 0.9

    public init(settings: LLMSettings, model: String) {
        self.settings = settings
        self.model = model
    }

    private var baseURL: String {
        var s = settings.baseUrl
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    private var isOllama: Bool { settings.backend == .ollama }

    private func openAIURL(_ path: String) -> String {
        (baseURL.hasSuffix("/v1") ? baseURL : baseURL + "/v1") + "/" + path
    }

    private var connectError: LLMError {
        isOllama
            ? LLMError("连不上 Ollama（\(baseURL)），请先启动 Ollama", kind: .connection)
            : LLMError("连不上大模型服务（\(baseURL)），请先启动 LM Studio / llama.cpp / mlx_lm.server", kind: .connection)
    }

    // MARK: Requests

    /// Local servers must not go through the system proxy: it breaks streaming responses.
    /// Ephemeral keeps cookies and caches out of it.
    func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        if isLocalURL(settings.baseUrl) { configuration.connectionProxyDictionary = [:] }
        return URLSession(configuration: configuration)
    }

    private func makeRequest(url: String, method: String, body: Data?, timeout: TimeInterval) throws -> URLRequest {
        guard let url = URL(string: url) else { throw LLMError("大模型服务地址无效：\(url)") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if !settings.apiKey.isEmpty, !isOllama { request.setValue("Bearer \(settings.apiKey)", forHTTPHeaderField: "Authorization") }
        return request
    }

    /// The chat request. `think: false` is Ollama-only and is dropped on retry when a model rejects it.
    func chatRequest(messages: [ChatMessage], maxTokens: Int, think: Bool = true) throws -> URLRequest {
        let wire = messages.map { ["role": $0.role, "content": $0.content] }
        var body: [String: Any] = ["model": model, "messages": wire, "stream": true]
        let url: String
        if isOllama {
            url = baseURL + "/api/chat"
            body["keep_alive"] = settings.keepAlive
            body["options"] =
                [
                    "temperature": settings.temperature, "top_p": Self.topP,
                    "num_ctx": settings.numCtx, "num_predict": maxTokens,
                ] as [String: Any]
            if think { body["think"] = false }
        } else {
            url = openAIURL("chat/completions")
            body["temperature"] = settings.temperature
            body["top_p"] = Self.topP
            body["max_tokens"] = maxTokens
        }
        let data = try JSONSerialization.data(withJSONObject: body)
        return try makeRequest(url: url, method: "POST", body: data, timeout: settings.timeoutSeconds)
    }

    // MARK: Models

    public func listModels(timeout: TimeInterval = 3) async throws -> [String] {
        let json = try await getJSON(isOllama ? baseURL + "/api/tags" : openAIURL("models"), timeout: timeout)
        if isOllama {
            return (json["models"] as? [[String: Any]] ?? []).compactMap { entry in
                [entry["name"], entry["model"]].lazy.compactMap { $0 as? String }.first { !$0.isEmpty }
            }
        }
        return (json["data"] as? [[String: Any]] ?? []).compactMap { ($0["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    }

    private func getJSON(_ url: String, timeout: TimeInterval) async throws -> [String: Any] {
        try Task.checkCancellation()
        let request = try makeRequest(url: url, method: "GET", body: nil, timeout: timeout)
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw translate(error, timeoutIsConnect: true)
        }
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw LLMError(
                "大模型服务返回错误（HTTP \(http.statusCode)）：\(Self.errorText(data))", kind: .http,
                summary: "大模型服务返回错误（HTTP \(http.statusCode)）")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMError("大模型服务返回了无法解析的内容", kind: .http)
        }
        return object
    }

    // MARK: Chat

    public func chat(_ messages: [ChatMessage], maxTokens: Int) async throws -> ChatResult {
        let start = ContinuousClock.now
        let deadline = start + .seconds(settings.timeoutSeconds)
        do {
            let result = try await chatOnce(messages, maxTokens: maxTokens, think: true, deadline: deadline)
            return finished(result, since: start)
        } catch let failure as HTTPFailure {
            if isOllama, failure.status == 400, failure.text.lowercased().contains("think") {
                log.info("model rejected the think option, retrying without it")
                do {
                    let result = try await chatOnce(messages, maxTokens: maxTokens, think: false, deadline: deadline)
                    return finished(result, since: start)
                } catch let second as HTTPFailure {
                    throw describe(second)
                }
            }
            throw describe(failure)
        }
    }

    private func finished(_ result: ChatResult, since start: ContinuousClock.Instant) -> ChatResult {
        var result = result
        result.elapsedMs = start.millisecondsUntilNow()
        log.info("chat finished: \(result.text.count) characters, \(result.elapsedMs) ms")
        return result
    }

    private func chatOnce(_ messages: [ChatMessage], maxTokens: Int, think: Bool, deadline: ContinuousClock.Instant) async throws -> ChatResult {
        let request = try chatRequest(messages: messages, maxTokens: maxTokens, think: think)
        var parts: [String] = []
        var promptTokens: Int?
        var completionTokens: Int?
        var finished = false
        var hitLimit = false
        try await streamLines(request, deadline: deadline) { line in
            // Returns true when the stream is complete.
            if isOllama {
                guard let object = Self.parse(line) else { return false }
                if Self.truthy(object["error"]) {
                    let text = Self.string(object["error"])
                    if text.lowercased().contains("not found") { throw HTTPFailure(status: 404, text: text) }
                    throw LLMError("Ollama 返回错误：\(text)", kind: .http, summary: "Ollama 返回错误")
                }
                if let content = (object["message"] as? [String: Any])?["content"] as? String, !content.isEmpty {
                    parts.append(content)
                }
                if Self.truthy(object["done"]) {
                    finished = true
                    hitLimit = object["done_reason"] as? String == "length"
                    promptTokens = object["prompt_eval_count"] as? Int
                    completionTokens = object["eval_count"] as? Int
                    return true
                }
                return false
            }
            guard line.hasPrefix("data:") else { return false }
            let data = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if data == "[DONE]" {
                finished = true
                return true
            }
            guard let object = Self.parse(data) else { return false }
            if Self.truthy(object["error"]) {
                let error = object["error"]
                throw LLMError(
                    "大模型返回错误：\(Self.string((error as? [String: Any])?["message"] ?? error))", kind: .http,
                    summary: "大模型返回错误")
            }
            if let usage = object["usage"] as? [String: Any] {
                promptTokens = usage["prompt_tokens"] as? Int ?? promptTokens
                completionTokens = usage["completion_tokens"] as? Int ?? completionTokens
            }
            let delta = ((object["choices"] as? [[String: Any]])?.first?["delta"]) as? [String: Any]
            if let content = delta?["content"] as? String, !content.isEmpty { parts.append(content) }
            if let reason = ((object["choices"] as? [[String: Any]])?.first?["finish_reason"]) as? String, !reason.isEmpty {
                finished = true
                if reason == "length" { hitLimit = true }
            }
            return false
        }
        return ChatResult(text: parts.joined(), model: model, promptTokens: promptTokens, completionTokens: completionTokens, elapsedMs: 0,
            complete: finished && !hitLimit)
    }

    // MARK: Streaming

    private struct HTTPFailure: Error {
        let status: Int
        let text: String
    }

    private func describe(_ failure: HTTPFailure) -> LLMError {
        if isOllama {
            if failure.status == 404 || failure.text.lowercased().contains("not found") {
                return LLMError("Ollama 里找不到模型 \(model)，请在设置里换一个模型", kind: .noModel)
            }
            return LLMError(
                "Ollama 返回错误（HTTP \(failure.status)）：\(failure.text)", kind: .http,
                summary: "Ollama 返回错误（HTTP \(failure.status)）")
        }
        if failure.status == 404 {
            return LLMError("服务里找不到模型 \(model)，请在设置里检查模型名或换一个模型", kind: .noModel)
        }
        return LLMError(
            "大模型服务返回错误（HTTP \(failure.status)）：\(failure.text)", kind: .http,
            summary: "大模型服务返回错误（HTTP \(failure.status)）")
    }

    /// Reads the response body and hands one line at a time to `onLine` until it returns true.
    /// Lines are split on the byte 0x0A only: AsyncBytes.lines would also split on U+2028 and U+0085,
    /// which can appear inside the model's text.
    private func streamLines(
        _ request: URLRequest, deadline: ContinuousClock.Instant, onLine: (String) throws -> Bool
    ) async throws {
        try Task.checkCancellation()
        let session = makeSession()
        // Also closes the connection when we stop early; the server then sees the disconnect.
        defer { session.invalidateAndCancel() }
        var answering = false
        do {
            let (bytes, response) = try await session.bytes(for: request)
            answering = true
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                var body = Data()
                for try await byte in bytes {
                    body.append(byte)
                    if body.count >= 65536 { break }
                }
                throw HTTPFailure(status: http.statusCode, text: Self.errorText(body))
            }
            func handle(_ line: [UInt8]) throws -> Bool {
                try Task.checkCancellation()
                if ContinuousClock.now > deadline { throw LLMError("大模型超时", kind: .timeout) }
                let blanks: Set<UInt8> = [0x20, 0x09, 0x0D, 0x0B, 0x0C]
                var trimmed = line[...]
                while let first = trimmed.first, blanks.contains(first) { trimmed.removeFirst() }
                while let last = trimmed.last, blanks.contains(last) { trimmed.removeLast() }
                if trimmed.isEmpty { return false }
                return try onLine(String(decoding: trimmed, as: UTF8.self))
            }
            var line: [UInt8] = []
            for try await byte in bytes {
                if byte != 0x0A {
                    line.append(byte)
                    continue
                }
                if try handle(line) { return }
                line.removeAll(keepingCapacity: true)
            }
            _ = try handle(line)
        } catch let failure as HTTPFailure {
            throw failure
        } catch {
            throw translate(error, timeoutIsConnect: false, answering: answering)
        }
    }

    /// Cancellation always stays cancellation, whatever shape the system gave it. `answering`: the service had begun to
    /// answer, so it was there and "start it first" would be wrong.
    private func translate(_ error: Error, timeoutIsConnect: Bool, answering: Bool = false) -> Error {
        if error is CancellationError || Task.isCancelled { return CancellationError() }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled: return CancellationError()
            case .timedOut where !timeoutIsConnect: return LLMError("大模型超时", kind: .timeout)
            // Same text as a refused connection, but the kind says the service was slow, not absent.
            case .timedOut: return LLMError(connectError.message, kind: .timeout)
            default: return answering ? LLMError("和大模型的连接中途断了") : connectError
            }
        }
        return error
    }

    // MARK: JSON helpers

    private static func parse(_ line: String) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
    }

    /// Python truthiness of a decoded JSON value.
    private static func truthy(_ value: Any?) -> Bool {
        switch value {
        case nil, is NSNull: false
        case let s as String: !s.isEmpty
        case let n as NSNumber: n.doubleValue != 0
        case let a as [Any]: !a.isEmpty
        case let d as [String: Any]: !d.isEmpty
        default: true
        }
    }

    private static func string(_ value: Any?) -> String {
        if let s = value as? String { return s }
        return value.map { "\($0)" } ?? ""
    }

    /// The error message of a failed response, at most 300 characters.
    static func errorText(_ body: Data) -> String {
        let raw = String(scalars: String(decoding: body, as: UTF8.self).scalarArray.stripped())
        func clip(_ s: String) -> String { String(scalars: s.unicodeScalars.prefix(300)) }
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return clip(raw) }
        let error = object["error"]
        if let dict = error as? [String: Any] {
            let message = dict["message"]
            return clip(truthy(message) ? string(message) : string(dict))
        }
        return truthy(error) ? clip(string(error)) : clip(raw)
    }
}
