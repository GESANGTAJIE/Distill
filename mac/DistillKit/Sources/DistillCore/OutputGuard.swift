import Foundation

// Post-processing of model output and the checks that decide whether it can be trusted
// (docs/prompt.md sections 7 and 8). Scalar-based for the same reason as TextRules.swift.

private let thinkOpen = "<think>".scalarArray
private let thinkClose = "</think>".scalarArray
private let noThink = "/no_think".scalarArray
private let fence = "```".scalarArray
private let labels = ["【原文】", "【整理后】", "整理后：", "润色后：", "输出："].map(\.scalarArray)
private let preambleWords = ["以下", "整理", "润色", "Here", "here"].map(\.scalarArray)
private let quotePairs: [(Unicode.Scalar, Unicode.Scalar)] = [("“", "”"), ("\"", "\""), ("「", "」"), ("'", "'")]

private func strippingThink(_ input: Scalars) -> Scalars {
    var s = Scalars()
    var i = 0
    while let open = input.find(thinkOpen, from: i),
        let close = input.find(thinkClose, from: open + thinkOpen.count)
    {
        s += input[i..<open]
        i = close + thinkClose.count
    }
    s += input[i...]
    if let close = s.find(thinkClose) { s = Array(s[(close + thinkClose.count)...]) }
    if let open = s.find(thinkOpen) { s = Array(s[..<open]) }
    return s
}

/// ^```[^\n]*\n(.*?)\n?```$ with DOTALL: the content of a whole-text code fence, or nil.
private func fencedContent(_ s: Scalars) -> Scalars? {
    guard s.starts(with: fence), s.hasSuffix(fence), let newline = s.firstIndex(of: "\n") else { return nil }
    let start = newline + 1
    let end = s.count - fence.count
    guard start <= end else { return nil }
    var body = Array(s[start..<end])
    if body.last == "\n" { body.removeLast() }
    return body
}

/// (?m)^[ \t]*#+[ \t]*  ->  ""  for one line.
private func strippingHeadingMarker(_ line: ArraySlice<Unicode.Scalar>) -> ArraySlice<Unicode.Scalar> {
    var i = line.startIndex
    func skipBlanks() { while i < line.endIndex, line[i] == " " || line[i] == "\t" { i += 1 } }
    skipBlanks()
    guard i < line.endIndex, line[i] == "#" else { return line }
    while i < line.endIndex, line[i] == "#" { i += 1 }
    skipBlanks()
    return line[i...]
}

/// Removes thinking blocks, code fences, labels, preambles, quotes and (for plain text) Markdown marks.
public func cleanOutput(_ text: String, format: OutputFormat = .plain) -> String {
    var s = strippingThink(text.scalarArray).replacingAll(noThink, with: []).stripped()
    if let body = fencedContent(s) { s = body.stripped() }

    var changed = true
    while changed {
        changed = false
        for label in labels where s.starts(with: label) {
            s = Array(s.dropFirst(label.count)).stripped(trailing: false)
            changed = true
        }
    }

    if let nl = s.firstIndex(of: "\n") {
        let first = Array(s[..<nl])
        let trimmed = first.stripped(leading: false)
        if let last = trimmed.last, last == "：" || last == ":", preambleWords.contains(where: { first.find($0) != nil }) {
            s = Array(s[(nl + 1)...]).stripped()
        }
    }

    for (left, right) in quotePairs where s.count >= 2 && s.first == left && s.last == right {
        s = Array(s[1..<(s.count - 1)]).stripped()
        break
    }

    if format == .plain {
        s = s.replacingAll(Array("**".unicodeScalars), with: []).replacingAll(Array("__".unicodeScalars), with: [])
    }
    var joined = Scalars()
    for (index, line) in s.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
        if index > 0 { joined.append("\n") }
        joined += Array(format == .plain ? strippingHeadingMarker(line) : line).stripped(leading: false)
    }
    // \n{3,} -> \n\n
    var collapsed = Scalars()
    var newlines = 0
    for c in joined {
        newlines = c == "\n" ? newlines + 1 : 0
        if newlines <= 2 { collapsed.append(c) }
    }
    return String(scalars: collapsed.stripped())
}

private func isCJK(_ s: Unicode.Scalar) -> Bool {
    switch s.value {
    case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3040...0x30FF, 0xAC00...0xD7AF, 0xF900...0xFAFF: return true
    default: return false
    }
}

/// Share of CJK characters among CJK plus ASCII letters; 0 when there are none of either.
public func cjkRatio(_ text: String) -> Double {
    var cjk = 0
    var latin = 0
    for c in text.unicodeScalars {
        if isCJK(c) {
            cjk += 1
        } else if (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") {
            latin += 1
        }
    }
    let total = cjk + latin
    return total == 0 ? 0 : Double(cjk) / Double(total)
}

/// Why the model output should not be used, or nil when it looks fine.
public func suspiciousReason(source: String, output: String) -> String? {
    let vs = visibleLength(source)
    let vo = visibleLength(output)
    if vo == 0 { return "大模型返回为空" }
    if vo > 2 * vs + 40 { return "输出比原文长太多，疑似在回答而不是整理" }
    if vs > 30, Double(vo) < 0.2 * Double(vs) { return "输出比原文短太多，可能丢失了内容" }
    let cs = cjkRatio(source)
    let co = cjkRatio(output)
    if cs >= 0.3, co < 0.1 { return "输出语言与原文不一致" }
    if cs < 0.05, vs >= 10, co > 0.3 { return "输出语言与原文不一致" }
    return nil
}

/// Generation limit for one polish call, proportional to the input length.
public func maxTokens(for text: String) -> Int {
    min(2048, max(256, 2 * visibleLength(text)))
}
