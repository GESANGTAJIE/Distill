import CryptoKit
import Foundation

/// Where the speech model stands. `ready` means the files are complete and verified.
public enum SpeechModelStatus: Sendable, Equatable {
    /// A file is absent or has the wrong size.
    case missing
    /// Size and time changed since the last verification; the hash is being computed.
    case checking
    case ready
    /// Complete and the right size, but not the official bytes. It may still load.
    case mismatch
    /// The files are there but the recogniser cannot load them. The reason goes to the log only.
    case unloadable(String)

    /// Recording must not start (N17). "Checking" and "mismatch" still record.
    public var blocksRecording: Bool {
        switch self {
        case .missing, .unloadable: true
        case .checking, .ready, .mismatch: false
        }
    }
}

public struct SpeechModelFile: Sendable, Equatable {
    /// Relative to the models directory, for example `sensevoice/model.int8.onnx`.
    public var path: String
    public var size: Int64
    public var sha256: String

    public init(path: String, size: Int64, sha256: String) {
        self.path = path
        self.size = size
        self.sha256 = sha256
    }

    public var name: String { (path as NSString).lastPathComponent }

    /// A regular file of exactly the listed size. The hash of the bundled copy is checked by a test at build time.
    public func hasRightSize(at url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true else {
            return false
        }
        return values.fileSize.map(Int64.init) == size
    }

    /// The two files that are downloaded (docs/design.md N16).
    public static let standard = [
        SpeechModelFile(
            path: "sensevoice/model.int8.onnx", size: 239_233_841,
            sha256: "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51"),
        SpeechModelFile(
            path: "sensevoice/tokens.txt", size: 315_894,
            sha256: "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc"),
    ]

    /// Shipped inside the app, not downloaded; a test compares the bundled file with this.
    public static let bundledVAD = SpeechModelFile(
        path: "silero_vad.onnx", size: 643_854,
        sha256: "9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6")
}

/// A place to download from. A file's address is `base` plus the file's name.
public struct SpeechModelSource: Sendable, Equatable {
    public var base: URL

    public init(base: URL) { self.base = base }

    public var host: String { base.host ?? "" }
    public func url(for file: SpeechModelFile) -> URL { base.appendingPathComponent(file.name) }

    /// Pinned to one commit of the repository, not to main. Hugging Face first, then its mirror.
    public static let standard = [
        SpeechModelSource(
            base: URL(
                string: "https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/2365baeacb507f821a0c8120fcee3d484dba7a07")!),
        SpeechModelSource(
            base: URL(
                string: "https://hf-mirror.com/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/2365baeacb507f821a0c8120fcee3d484dba7a07")!),
    ]
}

/// The speech model files in one models directory: the quick check, the verification stamp and the full hash check.
public struct SpeechModelFiles: Sendable {
    public enum QuickCheck: Sendable, Equatable {
        /// A file is absent or has the wrong size.
        case missing
        /// Every file has the right size, and size and time match the last verification.
        case trusted
        /// Every file has the right size, but at least one was never verified or has changed since.
        case needsVerification
    }

    private struct Stamp: Codable, Equatable {
        var size: Int64
        var modified: Double
        var sha256: String
    }

    public let directory: URL
    public let manifest: [SpeechModelFile]

    public init(directory: URL, manifest: [SpeechModelFile] = SpeechModelFile.standard) {
        self.directory = directory
        self.manifest = manifest
    }

    public func url(for file: SpeechModelFile) -> URL { directory.appendingPathComponent(file.path) }
    var stampURL: URL { directory.appendingPathComponent(".verified.json") }
    var downloadDirectory: URL { directory.appendingPathComponent(".download", isDirectory: true) }
    func partURL(for file: SpeechModelFile) -> URL { downloadDirectory.appendingPathComponent(file.name + ".part") }
    public var totalSize: Int64 { manifest.reduce(0) { $0 + $1.size } }

    // MARK: Quick check

    private func attributes(_ url: URL) -> (size: Int64, modified: Double)? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
            values.isRegularFile == true, let size = values.fileSize, let date = values.contentModificationDate
        else { return nil }
        return (Int64(size), date.timeIntervalSince1970)
    }

    private func stamps() -> [String: Stamp] {
        guard let data = try? Data(contentsOf: stampURL) else { return [:] }
        return (try? JSONDecoder().decode([String: Stamp].self, from: data)) ?? [:]
    }

    public func quickCheck(_ file: SpeechModelFile) -> QuickCheck {
        guard let found = attributes(url(for: file)), found.size == file.size else { return .missing }
        guard let stamp = stamps()[file.path], stamp.sha256 == file.sha256, stamp.size == found.size,
            abs(stamp.modified - found.modified) < 0.001
        else { return .needsVerification }
        return .trusted
    }

    public func quickCheck() -> QuickCheck {
        let results = manifest.map { quickCheck($0) }
        if results.contains(.missing) { return .missing }
        return results.contains(.needsVerification) ? .needsVerification : .trusted
    }

    /// Size and modification time of every manifest file; a missing file is part of the value. Two equal values mean
    /// nothing in the folder changed, so a broken model does not have to be checked again.
    public struct Fingerprint: Sendable, Equatable {
        struct Entry: Sendable, Equatable {
            var size: Int64
            var modified: Double
        }
        fileprivate var entries: [Entry?]
    }

    public func fingerprint() -> Fingerprint {
        Fingerprint(entries: manifest.map { file in attributes(url(for: file)).map { Fingerprint.Entry(size: $0.size, modified: $0.modified) } })
    }

    // MARK: Full check

    /// SHA-256 of a file, 1 MB at a time, so a 240 MB model is never held in memory. Call it off the main thread.
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Writes the stamp of one file that was just verified (or just installed).
    func recordVerified(_ file: SpeechModelFile) {
        guard let found = attributes(url(for: file)) else { return }
        var all = stamps()
        all[file.path] = Stamp(size: found.size, modified: found.modified, sha256: file.sha256)
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: stampURL, options: .atomic)
    }

    /// Hashes the file if its stamp is not valid and updates the stamp when the hash is right.
    /// True means the file is the official one. Blocking: call it off the main thread.
    func isOfficial(_ file: SpeechModelFile) -> Bool {
        switch quickCheck(file) {
        case .missing: return false
        case .trusted: return true
        case .needsVerification:
            guard let hash = try? Self.sha256(of: url(for: file)), hash == file.sha256 else { return false }
            recordVerified(file)
            return true
        }
    }

    /// The full check, off the main thread: `ready` when every file is the official one, `missing` when a file is
    /// absent or the wrong size, `mismatch` when the size is right and the hash is not.
    public func verify() async -> SpeechModelStatus {
        let files = self
        return await Task.detached(priority: .utility) {
            if files.quickCheck() == .missing { return SpeechModelStatus.missing }
            return files.manifest.allSatisfy { files.isOfficial($0) } ? .ready : .mismatch
        }.value
    }
}
