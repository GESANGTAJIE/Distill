import Foundation
import Observation
import os

private let log = Logger(subsystem: "app.distill", category: "model-download")

public enum SpeechModelDownloadFailure: Error, Sendable, Equatable {
    /// Every address failed to connect, timed out or answered with an error.
    case unreachable
    case insufficientSpace(missingBytes: Int64)
    /// Every address that answered delivered a file that is not the official one. Nothing was installed.
    case mismatch
    /// The models folder cannot be written. The reason is in Chinese, for the screen.
    case writeFailed(String)

    var kind: String {
        switch self {
        case .unreachable: "unreachable"
        case .insufficientSpace: "insufficientSpace"
        case .mismatch: "mismatch"
        case .writeFailed: "writeFailed"
        }
    }
}

public enum SpeechModelDownloadState: Sendable, Equatable {
    case idle
    /// `source` is the host the bytes come from now.
    case downloading(received: Int64, total: Int64, source: String)
    case paused(received: Int64, total: Int64)
    case verifying
    case installed
    case failed(SpeechModelDownloadFailure)

    /// A download is under way or can be resumed: the menu says "正在下载".
    public var isInProgress: Bool {
        switch self {
        case .downloading, .paused, .verifying: true
        case .idle, .installed, .failed: false
        }
    }
}

/// The last failure, for the diagnostics. It holds an address and a number, never anything the user said.
public struct SpeechModelDownloadFailureInfo: Sendable, Equatable {
    public var kind: String
    public var host: String?
    public var httpStatus: Int?

    public var text: String {
        "语音模型下载失败：\(kind)，来源 \(host ?? "无")，HTTP \(httpStatus.map(String.init) ?? "无")"
    }
}

/// Downloads the speech model into `models/.download/`, checks every file against the manifest and moves it into place.
/// It is the only code besides `LLMClient` that talks to the network, and it only does so after `start()` (N16).
@MainActor @Observable
public final class SpeechModelDownloader {
    public private(set) var state = SpeechModelDownloadState.idle
    public private(set) var lastFailure: SpeechModelDownloadFailureInfo?

    @ObservationIgnored private let files: SpeechModelFiles
    @ObservationIgnored private let sources: [SpeechModelSource]
    @ObservationIgnored private let idleTimeout: TimeInterval
    @ObservationIgnored private let spaceMargin: Int64
    @ObservationIgnored private let availableSpace: @Sendable (URL) -> Int64?
    @ObservationIgnored private let configure: @Sendable (URLSessionConfiguration) -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var restartAfterPause = false
    /// The address that worked last; the next file starts there.
    @ObservationIgnored private var preferred = 0
    /// Bytes of the files already in place, and the latest size of the file being downloaded.
    @ObservationIgnored private var completedBytes: Int64 = 0
    @ObservationIgnored private var partBytes: Int64 = 0
    @ObservationIgnored private var transferID = 0
    @ObservationIgnored private var lastHost: String?
    @ObservationIgnored private var lastStatus: Int?
    /// How many times the progress was published; the tests check that it is throttled.
    @ObservationIgnored private(set) var progressUpdates = 0

    /// Nothing is requested before `start()`. `idleTimeout` is the longest wait between two pieces of data.
    public init(
        files: SpeechModelFiles, sources: [SpeechModelSource] = SpeechModelSource.standard, idleTimeout: TimeInterval = 15,
        spaceMargin: Int64 = 200_000_000,
        availableSpace: @escaping @Sendable (URL) -> Int64? = {
            try? $0.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        },
        configure: @escaping @Sendable (URLSessionConfiguration) -> Void = { _ in }
    ) {
        self.files = files
        self.sources = sources
        self.idleTimeout = idleTimeout
        self.spaceMargin = spaceMargin
        self.availableSpace = availableSpace
        self.configure = configure
    }

    // MARK: Controls

    /// Starts, or resumes after a pause, a failure or a restart of the app. `replacingExisting` downloads files that
    /// are already in place and official (the model cannot be loaded): they stay until the new ones are verified.
    public func start(replacingExisting: Bool = false) {
        if let task {
            if task.isCancelled { restartAfterPause = true }
            return
        }
        completedBytes = 0
        partBytes = 0
        state = .downloading(received: 0, total: files.totalSize, source: sources.first?.host ?? "")
        task = Task { [weak self] in
            await self?.run(replacing: replacingExisting)
        }
    }

    /// Cancels the request and keeps what was downloaded; `start()` continues from there.
    public func pause() {
        guard let task, !task.isCancelled, case .downloading = state else { return }
        task.cancel()
        state = .paused(received: min(files.totalSize, completedBytes + partBytes), total: files.totalSize)
    }

    // MARK: The run

    private func run(replacing: Bool) async {
        do {
            try await install(replacing: replacing)
            lastFailure = nil
            state = .installed
        } catch is CancellationError {
            // Paused: the state was set by `pause()`.
        } catch let failure as SpeechModelDownloadFailure {
            log.error("download failed: \(failure.kind, privacy: .public) host \(self.lastHost ?? "-", privacy: .public) status \(self.lastStatus ?? 0, privacy: .public)")
            lastFailure = SpeechModelDownloadFailureInfo(kind: failure.kind, host: lastHost, httpStatus: lastStatus)
            state = .failed(failure)
        } catch {
            state = .failed(.writeFailed(Self.describe(error)))
        }
        task = nil
        if restartAfterPause {
            restartAfterPause = false
            start(replacingExisting: replacing)
        }
    }

    private func install(replacing: Bool) async throws {
        lastHost = nil
        lastStatus = nil
        let files = files
        do {
            try FileManager.default.createDirectory(at: files.downloadDirectory, withIntermediateDirectories: true)
        } catch {
            throw SpeechModelDownloadFailure.writeFailed(Self.describe(error))
        }
        var pending: [SpeechModelFile] = []
        for file in files.manifest {
            if !replacing, await Task.detached(priority: .utility, operation: { files.isOfficial(file) }).value {
                completedBytes += file.size
            } else {
                pending.append(file)
            }
        }
        let remaining = pending.reduce(Int64(0)) { $0 + max(0, $1.size - fileSize(files.partURL(for: $1))) }
        let needed = remaining + spaceMargin
        if !pending.isEmpty, let available = availableSpace(files.directory), available < needed {
            throw SpeechModelDownloadFailure.insufficientSpace(missingBytes: needed - available)
        }
        for file in pending {
            try await fetch(file)
            completedBytes += file.size
            partBytes = 0
        }
    }

    private func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    private enum Attempt {
        case installed
        /// Connection, timeout or HTTP error: the part stays, the next try resumes it.
        /// `receivedData` is true when this attempt added bytes to the part (a drop mid-transfer, worth resuming).
        case failed(receivedData: Bool)
        /// The finished file is not the official one; the part is gone.
        case mismatch
    }

    /// One file: the preferred address first, then the next. An address gets a second try only when the first one
    /// received data (a drop mid-transfer, resumed with Range); no data (connection, timeout, HTTP error) moves on at once.
    private func fetch(_ file: SpeechModelFile) async throws {
        var sawMismatch = false
        for offset in 0..<sources.count {
            let index = (preferred + offset) % sources.count
            for _ in 0..<2 {
                try Task.checkCancellation()
                switch try await attempt(file, from: sources[index]) {
                case .installed:
                    preferred = index
                    return
                case .mismatch:
                    sawMismatch = true
                case .failed(let receivedData):
                    if receivedData { continue }
                }
                break
            }
        }
        throw sawMismatch ? SpeechModelDownloadFailure.mismatch : .unreachable
    }

    private func attempt(_ file: SpeechModelFile, from source: SpeechModelSource) async throws -> Attempt {
        let part = files.partURL(for: file)
        var existing = fileSize(part)
        if existing > file.size {
            try? FileManager.default.removeItem(at: part)
            existing = 0
        }
        partBytes = existing
        transferID += 1
        let id = transferID
        state = .downloading(received: completedBytes + existing, total: files.totalSize, source: source.host)
        lastHost = source.host

        var request = URLRequest(url: source.url(for: file), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: idleTimeout)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if existing > 0 { request.setValue("bytes=\(existing)-", forHTTPHeaderField: "Range") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = idleTimeout
        configure(configuration)

        let outcome = await Transfer(part: part) { [weak self] bytes in
            Task { @MainActor in self?.publish(bytes, id: id, host: source.host) }
        }.run(request, configuration: configuration)
        try Task.checkCancellation()

        lastStatus = outcome.status
        let host = source.host
        if let writeError = outcome.writeError { throw SpeechModelDownloadFailure.writeFailed(Self.describe(writeError)) }
        let complete = outcome.status == 416 || ((outcome.status == 200 || outcome.status == 206) && outcome.error == nil)
        guard complete else {
            let error = outcome.error as NSError?
            log.error("attempt failed: host \(host, privacy: .public) status \(outcome.status ?? 0, privacy: .public) error \(error?.domain ?? "-", privacy: .public) \(error?.code ?? 0, privacy: .public)")
            let size = fileSize(part)
            partBytes = size
            return .failed(receivedData: outcome.status == 200 ? size > 0 : size > existing)
        }
        let size = fileSize(part)
        partBytes = size
        log.info("received: host \(host, privacy: .public) status \(outcome.status ?? 0, privacy: .public) bytes \(size, privacy: .public)")
        state = .verifying
        let hash = size == file.size ? await Task.detached(priority: .utility, operation: { try? SpeechModelFiles.sha256(of: part) }).value : nil
        guard hash == file.sha256 else {
            log.error("file rejected: host \(host, privacy: .public) bytes \(size, privacy: .public) of \(file.size, privacy: .public) expected \(file.sha256.prefix(12), privacy: .public) got \((hash ?? "-").prefix(12), privacy: .public)")
            try? FileManager.default.removeItem(at: part)
            partBytes = 0
            return .mismatch
        }
        let destination = files.url(for: file)
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw SpeechModelDownloadFailure.writeFailed(Self.describe(error))
        }
        // An atomic replace: until this line the old file, if any, was never touched.
        guard rename(part.path, destination.path) == 0 else {
            throw SpeechModelDownloadFailure.writeFailed(Self.describe(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)))
        }
        files.recordVerified(file)
        return .installed
    }

    private func publish(_ bytes: Int64, id: Int, host: String) {
        guard id == transferID, case .downloading = state else { return }
        partBytes = bytes
        progressUpdates += 1
        state = .downloading(received: min(files.totalSize, completedBytes + bytes), total: files.totalSize, source: host)
    }

    /// A write error in plain Chinese.
    static func describe(_ error: any Error) -> String {
        let ns = error as NSError
        let posix: Int32? =
            if ns.domain == NSPOSIXErrorDomain { Int32(ns.code) }
            else if let under = ns.userInfo[NSUnderlyingErrorKey] as? NSError, under.domain == NSPOSIXErrorDomain { Int32(under.code) }
            else { nil }
        if posix == ENOSPC || ns.code == NSFileWriteOutOfSpaceError { return "磁盘已满" }
        if let posix, [EACCES, EPERM, EROFS].contains(posix) { return "没有写入权限" }
        if ns.domain == NSCocoaErrorDomain, [NSFileWriteNoPermissionError, NSFileWriteVolumeReadOnlyError].contains(ns.code) {
            return "没有写入权限"
        }
        return "系统错误（\(ns.domain) \(ns.code)）"
    }
}

/// One request that writes what arrives straight into the `.part` file. The delegate's callbacks come one at a time
/// on the session's own queue, so the fields below need no lock; only `task` and `cancelled` are shared with `cancel`.
private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Outcome: Sendable {
        var status: Int?
        var error: (any Error)?
        var writeError: (any Error)?
    }

    private struct Shared {
        var task: URLSessionDataTask?
        var cancelled = false
    }

    private let part: URL
    private let onProgress: @Sendable (Int64) -> Void
    private let shared = OSAllocatedUnfairLock(initialState: Shared())
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var handle: FileHandle?
    private var status: Int?
    private var writeError: (any Error)?
    private var size: Int64 = 0
    private var lastEmit: TimeInterval = 0

    /// `onProgress` gets the size of the part file, at most ten times a second.
    init(part: URL, onProgress: @escaping @Sendable (Int64) -> Void) {
        self.part = part
        self.onProgress = onProgress
    }

    func run(_ request: URLRequest, configuration: URLSessionConfiguration) async -> Outcome {
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (next: CheckedContinuation<Outcome, Never>) in
                continuation = next
                let stop = shared.withLock { state in
                    state.task = task
                    return state.cancelled
                }
                if stop { task.cancel() }
                task.resume()
            }
        } onCancel: {
            let task = shared.withLock { state in
                state.cancelled = true
                return state.task
            }
            task?.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        status = (response as? HTTPURLResponse)?.statusCode
        guard status == 200 || status == 206 else { return completionHandler(.cancel) }
        do {
            if !FileManager.default.fileExists(atPath: part.path) { FileManager.default.createFile(atPath: part.path, contents: nil) }
            let handle = try FileHandle(forWritingTo: part)
            self.handle = handle
            if status == 200 {
                // No resume support (or nothing to resume): start the file again.
                try handle.truncate(atOffset: 0)
                size = 0
            } else {
                size = Int64(try handle.seekToEnd())
            }
            completionHandler(.allow)
        } catch {
            writeError = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let handle, writeError == nil else { return }
        do {
            try handle.write(contentsOf: data)
            size += Int64(data.count)
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastEmit >= 0.1 {
                lastEmit = now
                onProgress(size)
            }
        } catch {
            writeError = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        try? handle?.close()
        handle = nil
        continuation?.resume(returning: Outcome(status: status, error: error, writeError: writeError))
        continuation = nil
    }
}
