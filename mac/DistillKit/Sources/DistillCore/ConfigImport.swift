import Foundation

// Reads the subset of TOML that our config.toml template uses, once, when the app first starts.
// Supported: [tables] (quoted segments too), strings (basic and literal), integers, floats, booleans,
// string arrays (multi-line), comments, CRLF. A line we cannot read is skipped with a warning that names it;
// everything else is still imported.

indirect enum TOMLValue: Equatable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([TOMLValue])
    case table(TOMLTable)

    var isTable: Bool {
        if case .table = self { return true }
        return false
    }
}

struct TOMLTable: Equatable {
    /// Keys in file order; the order of [dictionary.replace] is meaningful.
    var order: [String] = []
    var values: [String: TOMLValue] = [:]

    /// Runs `body` on the table at `path`, creating missing tables. False when a non-table is in the way.
    mutating func modify(_ path: ArraySlice<String>, _ body: (inout TOMLTable) -> Bool) -> Bool {
        guard let head = path.first else { return body(&self) }
        var child: TOMLTable
        switch values[head] {
        case nil:
            child = TOMLTable()
            order.append(head)
        case .table(let existing)?:
            child = existing
        default:
            return false
        }
        let ok = child.modify(path.dropFirst(), body)
        values[head] = .table(child)
        return ok
    }

    mutating func insert(_ key: String, _ value: TOMLValue) -> Bool {
        guard values[key] == nil else { return false }
        order.append(key)
        values[key] = value
        return true
    }
}

private func isBareKeyChar(_ c: Unicode.Scalar) -> Bool {
    switch c {
    case "a"..."z", "A"..."Z", "0"..."9", "_", "-": return true
    default: return false
    }
}

struct TOMLParseError: Error {
    let reason: String
}

struct TOMLParser {
    private let s: [Unicode.Scalar]
    private var i = 0
    private var line = 1
    private var current: [String]? = []
    private(set) var root = TOMLTable()
    private(set) var warnings: [String] = []

    init(_ text: String) {
        s = text.scalarArray
    }

    static func parse(_ text: String) -> (root: TOMLTable, warnings: [String]) {
        var parser = TOMLParser(text)
        parser.run()
        return (parser.root, parser.warnings)
    }

    private mutating func run() {
        while true {
            skipBlanksAndComments()
            guard i < s.count else { return }
            let startLine = line
            do {
                try parseStatement()
            } catch {
                let reason = (error as? TOMLParseError)?.reason ?? "未知错误"
                warnings.append("config.toml 第 \(startLine) 行无法读取（\(reason)），已跳过")
                while i < s.count, s[i] != "\n" { i += 1 }
            }
        }
    }

    // MARK: Characters

    private func peek(_ offset: Int = 0) -> Unicode.Scalar? {
        i + offset < s.count ? s[i + offset] : nil
    }

    private func atNewline() -> Bool {
        peek() == "\n" || (peek() == "\r" && peek(1) == "\n")
    }

    private mutating func consumeNewline() {
        i += peek() == "\r" ? 2 : 1
        line += 1
    }

    private mutating func skipSpaces() {
        while let c = peek(), c == " " || c == "\t" { i += 1 }
    }

    private mutating func skipComment() {
        if peek() == "#" { while i < s.count, !atNewline() { i += 1 } }
    }

    private mutating func skipBlanksAndComments() {
        while true {
            skipSpaces()
            skipComment()
            if atNewline() { consumeNewline() } else { return }
        }
    }

    private mutating func endOfStatement() throws {
        skipSpaces()
        skipComment()
        guard i >= s.count || atNewline() else { throw TOMLParseError(reason: "行尾有多余的内容") }
    }

    // MARK: Statements

    private mutating func parseStatement() throws {
        if peek() == "[" {
            current = nil  // Until the header is understood, keys below it have no place to go.
            i += 1
            if peek() == "[" { throw TOMLParseError(reason: "不支持 [[数组表]]") }
            var path: [String] = []
            while true {
                skipSpaces()
                path.append(try parseKey())
                skipSpaces()
                if peek() == "." { i += 1 } else { break }
            }
            guard peek() == "]" else { throw TOMLParseError(reason: "表头缺少 ]") }
            i += 1
            try endOfStatement()
            guard root.modify(path[...], { _ in true }) else { throw TOMLParseError(reason: "与已有的键重名") }
            current = path
            return
        }
        let key = try parseKey()
        skipSpaces()
        if peek() == "." { throw TOMLParseError(reason: "不支持用点号连接的键") }
        guard peek() == "=" else { throw TOMLParseError(reason: "缺少 =") }
        i += 1
        skipSpaces()
        let value = try parseValue()
        try endOfStatement()
        guard let path = current else { return }
        guard root.modify(path[...], { $0.insert(key, value) }) else { throw TOMLParseError(reason: "键 \(key) 重复") }
    }

    private mutating func parseKey() throws -> String {
        switch peek() {
        case "\"": return try parseBasicString()
        case "'": return try parseLiteralString()
        default:
            var key = ""
            while let c = peek(), isBareKeyChar(c) {
                key.unicodeScalars.append(c)
                i += 1
            }
            guard !key.isEmpty else { throw TOMLParseError(reason: "无法识别的键") }
            return key
        }
    }

    // MARK: Values

    private mutating func parseValue() throws -> TOMLValue {
        switch peek() {
        case nil: throw TOMLParseError(reason: "缺少值")
        case "\"":
            if peek(1) == "\"", peek(2) == "\"" { throw TOMLParseError(reason: "不支持多行字符串") }
            return .string(try parseBasicString())
        case "'":
            if peek(1) == "'", peek(2) == "'" { throw TOMLParseError(reason: "不支持多行字符串") }
            return .string(try parseLiteralString())
        case "[": return try parseArray()
        case "{": throw TOMLParseError(reason: "不支持内联表")
        default: return try parseBareValue()
        }
    }

    private mutating func parseArray() throws -> TOMLValue {
        i += 1
        var items: [TOMLValue] = []
        while true {
            skipBlanksAndComments()
            guard let c = peek() else { throw TOMLParseError(reason: "数组没有结束") }
            if c == "]" { i += 1; return .array(items) }
            items.append(try parseValue())
            skipBlanksAndComments()
            switch peek() {
            case ",": i += 1
            case "]": i += 1; return .array(items)
            case nil: throw TOMLParseError(reason: "数组没有结束")
            default: throw TOMLParseError(reason: "数组元素之间缺少逗号")
            }
        }
    }

    private mutating func parseBareValue() throws -> TOMLValue {
        var token = ""
        while let c = peek(), !isPySpace(c), c != ",", c != "]", c != "#", c != "}" {
            token.unicodeScalars.append(c)
            i += 1
        }
        switch token {
        case "true": return .bool(true)
        case "false": return .bool(false)
        default: break
        }
        let numeric = token.unicodeScalars.allSatisfy { "+-.0123456789eE".unicodeScalars.contains($0) }
        if numeric, let int = Int(token) { return .int(int) }
        if numeric, token.unicodeScalars.contains(where: { $0.properties.numericType != nil }), let d = Double(token) {
            return .double(d)
        }
        throw TOMLParseError(reason: "无法识别的值 \(token)")
    }

    private mutating func parseLiteralString() throws -> String {
        i += 1
        var out = ""
        while true {
            guard let c = peek(), c != "\n", c != "\r" else { throw TOMLParseError(reason: "字符串没有结束") }
            i += 1
            if c == "'" { return out }
            out.unicodeScalars.append(c)
        }
    }

    private mutating func parseBasicString() throws -> String {
        i += 1
        var out = ""
        while true {
            guard let c = peek(), c != "\n", c != "\r" else { throw TOMLParseError(reason: "字符串没有结束") }
            i += 1
            if c == "\"" { return out }
            guard c == "\\" else {
                out.unicodeScalars.append(c)
                continue
            }
            guard let e = peek() else { throw TOMLParseError(reason: "字符串没有结束") }
            i += 1
            switch e {
            case "b": out.unicodeScalars.append("\u{08}")
            case "t": out.unicodeScalars.append("\t")
            case "n": out.unicodeScalars.append("\n")
            case "f": out.unicodeScalars.append("\u{0C}")
            case "r": out.unicodeScalars.append("\r")
            case "\"": out.unicodeScalars.append("\"")
            case "\\": out.unicodeScalars.append("\\")
            case "u": out.unicodeScalars.append(try parseHexScalar(digits: 4))
            case "U": out.unicodeScalars.append(try parseHexScalar(digits: 8))
            default: throw TOMLParseError(reason: "无法识别的转义 \\\(e)")
            }
        }
    }

    private mutating func parseHexScalar(digits: Int) throws -> Unicode.Scalar {
        var value: UInt32 = 0
        for _ in 0..<digits {
            guard let c = peek(), let digit = UInt32(String(c), radix: 16) else {
                throw TOMLParseError(reason: "\\u 转义需要 \(digits) 位十六进制数字")
            }
            value = value * 16 + digit
            i += 1
        }
        guard let scalar = Unicode.Scalar(value) else { throw TOMLParseError(reason: "无效的 Unicode 码点") }
        return scalar
    }
}

// MARK: - Validation

public struct ConfigImportResult: Sendable {
    public var settings: AppSettings
    public var warnings: [String]
}

private enum Kind {
    case bool, int, float, string, stringList
}

private struct Field {
    let section: String
    let key: String
    let kind: Kind
    var allowed: [String]?
    var allowNegative = false
    var allowZero = true

    init(
        _ section: String, _ key: String, _ kind: Kind, allowed: [String]? = nil, allowNegative: Bool = false, allowZero: Bool = true
    ) {
        self.section = section
        self.key = key
        self.kind = kind
        self.allowed = allowed
        self.allowNegative = allowNegative
        self.allowZero = allowZero
    }
}

private func names<T: CaseIterable & RawRepresentable>(_: T.Type) -> [String] where T.RawValue == String {
    T.allCases.map(\.rawValue)
}

// The kinds follow the Python dataclass defaults, including its quirk: audio.max_seconds and
// llm.timeout_seconds default to the integers 300 and 60, so only integers are accepted for them.
private let fields: [Field] = [
    Field("hotkey", "trigger", .string, allowed: names(HotkeyTrigger.self)),
    Field("hotkey", "mode", .string, allowed: names(HotkeyMode.self)),
    Field("hotkey", "tap_threshold_ms", .int),
    Field("audio", "input_device", .string),
    Field("audio", "max_seconds", .int, allowZero: false),
    Field("audio", "min_seconds", .float),
    Field("stt", "language", .string, allowed: names(SpeechLanguage.self)),
    Field("stt", "num_threads", .int, allowZero: false),
    Field("stt", "vad_always", .bool),
    Field("stt", "drop_bgm", .bool),
    Field("stt", "allowed_languages", .stringList),
    Field("stt", "min_relative_level_db", .float, allowNegative: true),
    Field("stt", "min_chars_per_second", .float),
    Field("stt", "density_check_min_seconds", .float),
    Field("llm", "enabled", .bool),
    Field("llm", "backend", .string, allowed: names(LLMBackend.self)),
    Field("llm", "base_url", .string),
    Field("llm", "model", .string),
    Field("llm", "api_key", .string),
    Field("llm", "temperature", .float),
    Field("llm", "num_ctx", .int, allowZero: false),
    Field("llm", "keep_alive", .string),
    Field("llm", "timeout_seconds", .int, allowZero: false),
    Field("llm", "min_chars", .int),
    Field("output", "mode", .string, allowed: names(PolishMode.self)),
    Field("output", "auto_send", .bool),
    Field("output", "send_key", .string, allowed: names(SendKey.self)),
    Field("output", "format", .string, allowed: names(OutputFormat.self)),
    Field("output", "paste_delay_ms", .int),
    Field("output", "restore_clipboard", .bool),
    Field("output", "restore_delay_ms", .int),
    Field("history", "enabled", .bool),
    Field("history", "keep_audio", .bool),
    Field("history", "audio_retention_days", .int),
    Field("ui", "sounds", .bool),
]

private let appFields: [Field] = [
    Field("apps", "mode", .string, allowed: names(PolishMode.self)),
    Field("apps", "auto_send", .bool),
    Field("apps", "send_key", .string, allowed: names(SendKey.self)),
]

/// The value as a plain JSON-compatible object, or the reason it is not acceptable.
private func validated(_ value: TOMLValue, as field: Field) -> (value: Any?, problem: String?) {
    let result: Any
    switch (field.kind, value) {
    case (.bool, .bool(let v)): result = v
    case (.int, .int(let v)): result = v
    case (.float, .int(let v)): result = Double(v)
    case (.float, .double(let v)): result = v
    case (.string, .string(let v)): result = v
    case (.stringList, .array(let items)):
        let strings = items.compactMap { item -> String? in
            if case .string(let v) = item { return v }
            return nil
        }
        guard strings.count == items.count else { return (nil, "需要字符串列表") }
        result = strings
    case (.bool, _): return (nil, "需要 true/false")
    case (.int, _): return (nil, "需要整数")
    case (.float, _): return (nil, "需要数字")
    case (.string, _): return (nil, "需要字符串")
    case (.stringList, _): return (nil, "需要字符串列表")
    }
    if let allowed = field.allowed, let text = result as? String, !allowed.contains(text) {
        return (nil, "取值必须是 " + allowed.sorted().joined(separator: " | "))
    }
    if !field.allowNegative {
        if let n = result as? Int, n < 0 { return (nil, "不能为负数") }
        if let d = result as? Double, d < 0 { return (nil, "不能为负数") }
    }
    if !field.allowZero, result as? Int == 0 { return (nil, "必须大于 0") }
    return (result, nil)
}

public enum ConfigImport {
    /// Never fails: whatever cannot be read becomes a warning and the default stays.
    public static func parse(_ text: String) -> ConfigImportResult {
        let parsed = TOMLParser.parse(text)
        var warnings = parsed.warnings
        var overlay: [String: Any] = [:]
        let root = parsed.root

        for section in ["hotkey", "audio", "stt", "llm", "output", "history", "ui", "dictionary"] {
            if let value = root.values[section], !value.isTable {
                warnings.append("[\(section)] 应该是一个表，已使用默认值")
            }
        }
        if let value = root.values["apps"], !value.isTable { warnings.append("[apps] 应该是一个表，已忽略") }

        for field in fields {
            guard case .table(let table)? = root.values[field.section], let raw = table.values[field.key] else { continue }
            let (value, problem) = validated(raw, as: field)
            if let value {
                var section = overlay[field.section] as? [String: Any] ?? [:]
                section[field.key] = value
                overlay[field.section] = section
            } else if let problem {
                warnings.append("配置项 \(field.section).\(field.key) 非法（\(problem)），已使用默认值")
            }
        }

        if case .table(let dictionary)? = root.values["dictionary"] {
            var section: [String: Any] = [:]
            if let terms = dictionary.values["terms"] {
                let (value, _) = validated(terms, as: Field("dictionary", "terms", .stringList))
                if let value { section["terms"] = value } else { warnings.append("配置项 dictionary.terms 非法（需要字符串列表），已使用默认值") }
            }
            if let replace = dictionary.values["replace"] {
                if case .table(let table) = replace, let pairs = replacementPairs(table) {
                    section["replace"] = pairs
                } else {
                    warnings.append("配置项 dictionary.replace 非法（需要 \"错误\" = \"正确\"），已使用默认值")
                }
            }
            if !section.isEmpty { overlay["dictionary"] = section }
        }

        if case .table(let apps)? = root.values["apps"] {
            var overrides: [String: Any] = [:]
            for bundleID in apps.order {
                guard case .table(let table)? = apps.values[bundleID] else {
                    warnings.append("[apps.\(bundleID)] 应该是一个表，已忽略")
                    continue
                }
                var entry: [String: Any] = [:]
                for field in appFields {
                    guard let raw = table.values[field.key] else { continue }
                    let (value, problem) = validated(raw, as: field)
                    if let value {
                        entry[field.key] = value
                    } else if let problem {
                        warnings.append("配置项 apps.\(bundleID).\(field.key) 非法（\(problem)），已忽略")
                    }
                }
                overrides[bundleID] = entry
            }
            overlay["apps"] = overrides
        }

        do {
            return ConfigImportResult(settings: try AppSettings(overlay: overlay), warnings: warnings)
        } catch {
            warnings.append("导入的设置无法使用，已使用默认值：\(error.localizedDescription)")
            return ConfigImportResult(settings: AppSettings(), warnings: warnings)
        }
    }

    private static func replacementPairs(_ table: TOMLTable) -> [[String: String]]? {
        var pairs: [[String: String]] = []
        for key in table.order {
            guard case .string(let to)? = table.values[key] else { return nil }
            pairs.append(["from": key, "to": to])
        }
        return pairs
    }
}
