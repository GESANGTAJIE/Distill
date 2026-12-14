import Foundation
@testable import DistillCore

/// Reads the files written by scripts/export_fixtures.py.
enum Fixtures {
    struct Missing: Error { let name: String }

    static func data(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures") else {
            throw Missing(name: name)
        }
        return try Data(contentsOf: url)
    }

    static func load<T: Decodable>(_ name: String, as type: T.Type = T.self) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data(name))
    }

    /// For files whose shape is not fixed (settings); callers cast with `as!` because a wrong shape is a test bug.
    static func object(_ name: String) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: data(name)) as! [String: Any]
    }
}

/// Failure messages show the scalars: combining marks and ZWJ are invisible otherwise.
func show(_ s: String) -> String {
    s.debugDescription + " [" + s.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ") + "]"
}

/// Swift's String == treats canonically equivalent strings ("é" as one scalar or as e + U+0301) as equal;
/// Python does not. Every comparison against a Python-made expectation goes through these.
func sameScalars(_ a: String?, _ b: String?) -> Bool {
    switch (a, b) {
    case let (a?, b?): a.unicodeScalars.elementsEqual(b.unicodeScalars)
    case (nil, nil): true
    default: false
    }
}

func sameScalars(_ a: [ChatMessage], _ b: [ChatMessage]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { sameScalars($0.role, $1.role) && sameScalars($0.content, $1.content) }
}

/// The stored JSON is UTF-8 and keeps every scalar as it is, so equal bytes mean equal scalars.
func sameScalars(_ a: AppSettings, _ b: AppSettings) throws -> Bool {
    try a.jsonData() == b.jsonData()
}
