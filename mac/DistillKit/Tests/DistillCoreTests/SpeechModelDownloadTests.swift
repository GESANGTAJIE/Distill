import Foundation
import Observation
import Testing
import os

@testable import DistillCore

/// A pretend Hugging Face. Requests never leave the process: the downloader's session is configured to use this.
final class FakeHub: URLProtocol, @unchecked Sendable {
    enum Reply: Sendable {
        case data(status: Int, chunks: [Data])
        /// Sends the chunks, then breaks the connection.
        case cutOff(chunks: [Data], code: URLError.Code)
        case fail(URLError.Code)
        /// Sends the chunks and then waits until the request is cancelled.
        case hang(chunks: [Data])
    }

    struct Seen: Sendable, Equatable {
        var host: String
        var name: String
        var range: String?
        var timeout: TimeInterval
        var cookie: String?
        var encoding: String?
    }

    struct State {
        var handler: (@Sendable (Seen) -> Reply)?
        var seen: [Seen] = []
    }

    static let state = OSAllocatedUnfairLock(initialState: State())
    static var seen: [Seen] { state.withLock { $0.seen } }
    static func reset(_ handler: (@Sendable (Seen) -> Reply)?) { state.withLock { $0 = State(handler: handler) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let seen = Seen(
            host: url.host ?? "", name: url.lastPathComponent, range: request.value(forHTTPHeaderField: "Range"),
            timeout: request.timeoutInterval, cookie: request.value(forHTTPHeaderField: "Cookie"),
            encoding: request.value(forHTTPHeaderField: "Accept-Encoding"))
        let handler = Self.state.withLock { state in
            state.seen.append(seen)
            return state.handler
        }
        func respond(_ status: Int) {
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/octet-stream"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        switch handler?(seen) ?? .fail(.cannotConnectToHost) {
        case .data(let status, let chunks):
            respond(status)
            for chunk in chunks { client?.urlProtocol(self, didLoad: chunk) }
            client?.urlProtocolDidFinishLoading(self)
        case .cutOff(let chunks, let code):
            respond(200)
            for chunk in chunks { client?.urlProtocol(self, didLoad: chunk) }
            // A moment later, so the first bytes are on disk before the connection breaks.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { [self] in
                client?.urlProtocol(self, didFailWithError: URLError(code))
            }
        case .fail(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .hang(let chunks):
            respond(200)
            for chunk in chunks { client?.urlProtocol(self, didLoad: chunk) }
        }
    }

    override func stopLoading() {}

    /// A server for `data` at `huggingface.co` and `hf-mirror.com`; `supportsRange: false` always answers 200 and the whole file.
    static func serve(_ files: [String: Data], supportsRange: Bool = true) -> @Sendable (Seen) -> Reply {
        { seen in
            guard let data = files[seen.name] else { return .data(status: 404, chunks: []) }
            func chunks(_ d: Data) -> [Data] { stride(from: 0, to: d.count, by: 4).map { d.subdata(in: $0..<min($0 + 4, d.count)) } }
            if supportsRange, let range = seen.range, let start = Int(range.dropFirst(6).dropLast()) {
                if start >= data.count { return .data(status: 416, chunks: []) }
                return .data(status: 206, chunks: chunks(data.subdata(in: start..<data.count)))
            }
            return .data(status: 200, chunks: chunks(data))
        }
    }
}

private let hugging = SpeechModelSource(base: URL(string: "https://huggingface.co/x/resolve/abc")!)
private let mirror = SpeechModelSource(base: URL(string: "https://hf-mirror.com/x/resolve/abc")!)

@MainActor private func makeDownloader(
    _ models: FakeModels, idleTimeout: TimeInterval = 0.5, space: Int64 = .max
) -> SpeechModelDownloader {
    SpeechModelDownloader(
        files: models.files, sources: [hugging, mirror], idleTimeout: idleTimeout, availableSpace: { _ in space },
        configure: { $0.protocolClasses = [FakeHub.self] })
}

@MainActor private func wait(
    _ downloader: SpeechModelDownloader, seconds: Double = 10, until done: (SpeechModelDownloadState) -> Bool
) async -> SpeechModelDownloadState {
    for _ in 0..<Int(seconds * 200) {
        if done(downloader.state) { break }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return downloader.state
}

private func isEnd(_ state: SpeechModelDownloadState) -> Bool {
    switch state {
    case .installed, .failed: true
    default: false
    }
}

/// Every test uses the one `FakeHub`, so they run one after another.
@MainActor @Suite(.serialized) struct SpeechModelDownloadTests {
    private func served(_ models: FakeModels, supportsRange: Bool = true) -> @Sendable (FakeHub.Seen) -> FakeHub.Reply {
        FakeHub.serve(["model.int8.onnx": models.model, "tokens.txt": models.tokens], supportsRange: supportsRange)
    }

    private func part(_ models: FakeModels, _ name: String) -> URL {
        models.directory.appendingPathComponent(".download/\(name).part")
    }

    private func read(_ models: FakeModels, _ file: SpeechModelFile) -> Data? {
        try? Data(contentsOf: models.directory.appendingPathComponent(file.path))
    }

    @Test func nothingIsRequestedBeforeStart() async throws {
        let models = FakeModels()
        defer { models.remove() }
        FakeHub.reset(served(models))
        let downloader = makeDownloader(models)
        #expect(downloader.state == .idle && downloader.lastFailure == nil)
        try await Task.sleep(for: .milliseconds(150))
        #expect(FakeHub.seen.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: models.directory.path))
    }

    @Test func bothFilesAreDownloadedVerifiedAndInstalled() async throws {
        let models = FakeModels()
        defer { models.remove() }
        FakeHub.reset(served(models))
        let downloader = makeDownloader(models, idleTimeout: 7)
        downloader.start()
        #expect(await wait(downloader, until: isEnd) == .installed)
        #expect(read(models, models.manifest[0]) == models.model && read(models, models.manifest[1]) == models.tokens)
        #expect(models.files.quickCheck() == .trusted)
        #expect(!FileManager.default.fileExists(atPath: part(models, "model.int8.onnx").path))
        // The request carries nothing of the user, asks for the bytes as they are, and waits the injected time.
        let seen = FakeHub.seen
        #expect(seen.map(\.name) == ["model.int8.onnx", "tokens.txt"] && seen.allSatisfy { $0.host == "huggingface.co" })
        #expect(seen.allSatisfy { $0.range == nil && $0.cookie == nil && $0.encoding == "identity" && $0.timeout == 7 })
        #expect(downloader.lastFailure == nil)
    }

    @Test func aPartialFileIsResumedWithARangeRequest() async throws {
        let models = FakeModels()
        defer { models.remove() }
        try FileManager.default.createDirectory(at: part(models, "x").deletingLastPathComponent(), withIntermediateDirectories: true)
        try models.model.prefix(6).write(to: part(models, "model.int8.onnx"))
        FakeHub.reset(served(models))
        let downloader = makeDownloader(models)
        downloader.start()
        #expect(await wait(downloader, until: isEnd) == .installed)
        #expect(FakeHub.seen.first?.range == "bytes=6-" && FakeHub.seen.last?.range == nil)
        #expect(read(models, models.manifest[0]) == models.model)
    }

    @Test func aServerWithoutRangeSupportRestartsTheFile() async throws {
        let models = FakeModels()
        defer { models.remove() }
        try FileManager.default.createDirectory(at: part(models, "x").deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("garbage".utf8).write(to: part(models, "model.int8.onnx"))
        FakeHub.reset(served(models, supportsRange: false))
        let downloader = makeDownloader(models)
        downloader.start()
        #expect(await wait(downloader, until: isEnd) == .installed)
        #expect(FakeHub.seen.first?.range == "bytes=7-")
        #expect(read(models, models.manifest[0]) == models.model)
    }

    @Test func a416MeansTheFileWasAlreadyComplete() async throws {
        let models = FakeModels()
        defer { models.remove() }
        try FileManager.default.createDirectory(at: part(models, "x").deletingLastPathComponent(), withIntermediateDirectories: true)
        try models.model.write(to: part(models, "model.int8.onnx"))
        FakeHub.reset(served(models))
        let downloader = makeDownloader(models)
        downloader.start()
        #expect(await wait(downloader, until: isEnd) == .installed)
        #expect(read(models, models.manifest[0]) == models.model)
        #expect(FakeHub.seen.filter { $0.name == "model.int8.onnx" }.count == 1)
    }

    @Test func aWrongFileFromTheFirstSourceIsDroppedAndTheSecondSourceIsUsedFirstForTheNextFile() async throws {
        let models = FakeModels()
        defer { models.remove() }
        let right = served(models)
        FakeHub.reset { seen in
            if seen.host == "huggingface.co", seen.name == "model.int8.onnx" {
                return .data(status: 200, chunks: [Data(repeating: 0x41, count: models.model.count)])
            }
            return right(seen)
        }
        let downloader = makeDownloader(models)
        downloader.start()
        #expect(await wait(downloader, until: isEnd) == .installed)
        #expect(read(models, models.manifest[0]) == models.model)
        // The wrong file is not tried a second time on the same source, and the working source goes first from now on.
        #expect(FakeHub.seen.map(\.host) == ["huggingface.co", "hf-mirror.com", "hf-mirror.com"])
    }

    @Test func ifEverySourceDeliversAWrongFileNothingIsInstalledAndTheOldFileStays() async throws {
        let models = FakeModels()
        defer { models.remove() }
        try models.place(models.manifest[0], Data("old file".utf8))
        FakeHub.reset { _ in .data(status: 200, chunks: [Data(repeating: 0x41, count: models.model.count)]) }
        let downloader = makeDownloader(models)
        downloader.start()
        #expect(await wait(downloader, until: isEnd) == .failed(.mismatch))
        #expect(read(models, models.manifest[0]) == Data("old file".utf8))
        #expect(read(models, models.manifest[1]) == nil)
        #expect(!FileManager.default.fileExists(atPath: part(models, "model.int8.onnx").path))
        #expect(downloader.lastFailure?.kind == "mismatch")
    }

    @Test func aSourceThatDeliversNothingIsTriedOnceThenTheNextOneIsUsed() async throws {
        for failure in [FakeHub.Reply.fail(.cannotConnectToHost), .fail(.timedOut), .data(status: 503, chunks: [])] {
            let models = FakeModels()
            defer { models.remove() }
            let right = served(models)
            FakeHub.reset { seen in seen.host == "huggingface.co" ? failure : right(seen) }
            let downloader = makeDownloader(models)
            downloader.start()
            #expect(await wait(downloader, until: isEnd) == .installed)
            #expect(Array(FakeHub.seen.map(\.host).prefix(2)) == ["huggingface.co", "hf-mirror.com"])
            #expect(read(models, models.manifest[0]) == models.model)
        }
    }

    @Test func aSourceThatDropsMidTransferIsAskedAgainWithRangeAndFinishesThere() async throws {
        let models = FakeModels()
        defer { models.remove() }
        let right = served(models)
        FakeHub.reset { seen in
            seen.range == nil && seen.name == "model.int8.onnx"
                ? .cutOff(chunks: [Data(models.model.prefix(6))], code: .networkConnectionLost) : right(seen)
        }
        let downloader = makeDownloader(models)
        downloader.start()
        #expect(await wait(downloader, until: isEnd) == .installed)
        let model = FakeHub.seen.filter { $0.name == "model.int8.onnx" }
        #expect(model.map(\.host) == ["huggingface.co", "huggingface.co"])
        #expect(model.map(\.range) == [nil, "bytes=6-"])
        #expect(read(models, models.manifest[0]) == models.model)
    }

    @Test func aSourceThatGoesSilentIsGivenUpAfterTheIdleTimeout() async throws {
        let models = FakeModels()
        defer { models.remove() }
        let right = served(models)
        FakeHub.reset { seen in seen.host == "huggingface.co" ? .hang(chunks: []) : right(seen) }
        let downloader = makeDownloader(models, idleTimeout: 0.3)
        downloader.start()
        #expect(await wait(downloader, until: isEnd) == .installed)
        #expect(Array(FakeHub.seen.map(\.host).prefix(2)) == ["huggingface.co", "hf-mirror.com"])
    }

    @Test func whenNoSourceWorksTheDownloadFailsAndKeepsWhatWasDownloaded() async throws {
        let models = FakeModels()
        defer { models.remove() }
        FakeHub.reset { seen in
            seen.range == nil ? .cutOff(chunks: [Data(models.model.prefix(6))], code: .networkConnectionLost) : .data(status: 503, chunks: [])
        }
        let downloader = makeDownloader(models)
        downloader.start()
        #expect(await wait(downloader, until: isEnd) == .failed(.unreachable))
        #expect(try Data(contentsOf: part(models, "model.int8.onnx")) == Data(models.model.prefix(6)))
        #expect(read(models, models.manifest[0]) == nil)
        let failure = try #require(downloader.lastFailure)
        #expect(failure.kind == "unreachable" && failure.host == "hf-mirror.com" && failure.httpStatus == 503)
    }

    @Test func notEnoughSpaceFailsBeforeAnyRequestAndSaysHowMuchIsMissing() async throws {
        let models = FakeModels()
        defer { models.remove() }
        FakeHub.reset(served(models))
        let downloader = makeDownloader(models, space: 1000)
        downloader.start()
        let state = await wait(downloader, until: isEnd)
        let needed = models.files.totalSize + 200_000_000
        #expect(state == .failed(.insufficientSpace(missingBytes: needed - 1000)))
        #expect(FakeHub.seen.isEmpty)
    }

    @Test func theSpaceCheckCountsOnlyWhatIsStillToDownload() async throws {
        let models = FakeModels()
        defer { models.remove() }
        try models.placeBoth()
        _ = await models.files.verify()
        FakeHub.reset(served(models))
        // Everything is in place: nothing to download, so even no free space at all is fine.
        let downloader = makeDownloader(models, space: 0)
        downloader.start()
        #expect(await wait(downloader, until: isEnd) == .installed)
        #expect(FakeHub.seen.isEmpty)
    }

    @Test func goodFilesAreNotRequestedAgainEvenWithoutAStamp() async throws {
        let models = FakeModels()
        defer { models.remove() }
        try models.placeBoth()
        FakeHub.reset(served(models))
        let downloader = makeDownloader(models)
        downloader.start()
        #expect(await wait(downloader, until: isEnd) == .installed)
        #expect(FakeHub.seen.isEmpty)
        #expect(models.files.quickCheck() == .trusted)
    }

    @Test func replacingExistingDownloadsEvenGoodFilesAndKeepsTheOldOnesUntilTheyAreVerified() async throws {
        let models = FakeModels()
        defer { models.remove() }
        try models.placeBoth()
        FakeHub.reset { _ in .data(status: 200, chunks: [Data(repeating: 0x41, count: models.model.count)]) }
        let downloader = makeDownloader(models)
        downloader.start(replacingExisting: true)
        #expect(await wait(downloader, until: isEnd) == .failed(.mismatch))
        #expect(!FakeHub.seen.isEmpty)
        #expect(read(models, models.manifest[0]) == models.model)
        FakeHub.reset(served(models))
        downloader.start(replacingExisting: true)
        #expect(await wait(downloader, until: { isEnd($0) && $0 == .installed }) == .installed)
        #expect(FakeHub.seen.count == 2)
    }

    @Test func pausingKeepsThePartAndStartingAgainResumesIt() async throws {
        let models = FakeModels()
        defer { models.remove() }
        FakeHub.reset { _ in .hang(chunks: [Data(models.model.prefix(6))]) }
        let downloader = makeDownloader(models)
        downloader.start()
        let partURL = part(models, "model.int8.onnx")
        for _ in 0..<1000 where ((try? Data(contentsOf: partURL).count) ?? 0) < 6 { try await Task.sleep(for: .milliseconds(5)) }
        downloader.pause()
        guard case .paused(let received, let total) = downloader.state else {
            Issue.record("expected paused, got \(downloader.state)")
            return
        }
        #expect(received <= total && total == models.files.totalSize)
        try await Task.sleep(for: .milliseconds(100))
        #expect(try Data(contentsOf: partURL) == Data(models.model.prefix(6)))
        #expect(read(models, models.manifest[0]) == nil)

        FakeHub.reset(served(models))
        downloader.start()
        #expect(await wait(downloader, until: isEnd) == .installed)
        #expect(FakeHub.seen.first?.range == "bytes=6-")
        #expect(read(models, models.manifest[0]) == models.model)
    }

    @Test func otherFilesInTheModelFolderAreNotTouched() async throws {
        let models = FakeModels()
        defer { models.remove() }
        let readme = models.directory.appendingPathComponent("sensevoice/README.md")
        let wavs = models.directory.appendingPathComponent("sensevoice/test_wavs/zh.wav")
        try FileManager.default.createDirectory(at: wavs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("readme".utf8).write(to: readme)
        try Data("wav".utf8).write(to: wavs)
        FakeHub.reset(served(models))
        let downloader = makeDownloader(models)
        downloader.start()
        #expect(await wait(downloader, until: isEnd) == .installed)
        #expect(try Data(contentsOf: readme) == Data("readme".utf8) && (try Data(contentsOf: wavs)) == Data("wav".utf8))
    }

    @Test func progressIsPublishedAtMostTenTimesASecond() async throws {
        let big = Data((0..<20_000).map { UInt8(truncatingIfNeeded: $0) })
        let models = FakeModels(model: big)
        defer { models.remove() }
        FakeHub.reset { seen in
            seen.name == "model.int8.onnx"
                ? .data(status: 200, chunks: stride(from: 0, to: big.count, by: 10).map { big.subdata(in: $0..<$0 + 10) })
                : .data(status: 200, chunks: [models.tokens])
        }
        let downloader = makeDownloader(models)
        downloader.start()
        #expect(await wait(downloader, until: isEnd) == .installed)
        // 2000 pieces arrived; the stub is fast, so only a handful of updates can have got through.
        #expect(downloader.progressUpdates <= 20)
    }

    @Test func aModelFolderThatCannotBeCreatedIsAWriteFailure() async throws {
        let models = FakeModels()
        try Data("a file where the folder should be".utf8).write(to: models.directory)
        defer { models.remove() }
        FakeHub.reset(served(models))
        let downloader = makeDownloader(models)
        downloader.start()
        guard case .failed(.writeFailed(let reason)) = await wait(downloader, until: isEnd) else {
            Issue.record("expected a write failure, got \(downloader.state)")
            return
        }
        #expect(!reason.isEmpty)
        #expect(FakeHub.seen.isEmpty)
    }

    @Test func writeErrorsAreExplainedInChinese() {
        #expect(SpeechModelDownloader.describe(POSIXError(.ENOSPC)) == "磁盘已满")
        #expect(SpeechModelDownloader.describe(POSIXError(.EACCES)) == "没有写入权限")
        #expect(SpeechModelDownloader.describe(CocoaError(.fileWriteOutOfSpace)) == "磁盘已满")
        #expect(SpeechModelDownloader.describe(CocoaError(.fileWriteNoPermission)) == "没有写入权限")
    }
}
