import Foundation

/// A `UserDefaults` that lives in memory only. A real suite leaves a plist in ~/Library/Preferences even after
/// `removePersistentDomain`, so tests and the picture export use this instead. It covers what `SettingsStore` reads
/// and writes: whole values by key.
public final class InMemoryDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    public init() {
        super.init(suiteName: nil)!
    }

    public override func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    public override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    public override func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
    public override func removeObject(forKey key: String) { lock.withLock { values[key] = nil } }
}
