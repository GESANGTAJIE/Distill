import Foundation

// Post-processing of model output and the checks that decide whether it can be trusted
// (docs/prompt.md sections 7.1 and 8). Scalar-based for the same reason as TextRules.swift.

private let thinkOpen = "<think>".scalarArray
private let thinkClose = "</think>".scalarArray
private let noThink = "/no_think".scalarArray
private let fence = "```".scalarArray
private let bracketLabels = ["【原文】", "【整理后】"]
/// Also ordinary words ("输出：1080p"), so they only go when the user did not say them.
private let wordLabels = ["整理后：", "润色后：", "输出："]
private let quotePairs: [(Unicode.Scalar, Unicode.Scalar)] = [("“", "”"), ("\"", "\""), ("「", "」"), ("'", "'")]

/// The model introducing its own output, without the colon: only words that can belong to such a line, so a title
/// like "整理流程如下" does not match.
private let chinesePreamble =
    "^(?:(?:好的?|没问题|当然(?:可以)?)[，,。！!、\\s]*)?(?:以下|下面|这是|(?:整理|润色)(?=后|过|好|完|如下|结果))"
    + "(?:您|你|为|给|经过|整理|润色|优化|修改|处理|过|后|好|完|的|之|版本|文本|文字|文稿|内容|结果|输出|如下|是)*$"
private let englishPreamble =
    "^(?:(?:sure|certainly|of course|ok|okay)[,.!\\s]*)?here(?:['’]s| is| are)?"
    + "(?:\\s.{0,40}\\b(?:result|text|version|content|transcript|output|cleaned|organized|polished|revised|edited|rewritten)\\b.{0,20})?\\s*$"

private func matches(_ text: String, _ pattern: String) -> Bool {
    text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
}

/// Letters and digits only, so punctuation and case do not hide that the user said the same thing.
private func said(_ words: Scalars, in source: String) -> Bool {
    func bare(_ s: Scalars) -> Scalars { String(scalars: s.filter(isPyAlnum)).lowercased().scalarArray }
    let wanted = bare(words)
    return !wanted.isEmpty && bare(source.scalarArray).find(wanted) != nil
}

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

/// Drops `mark` around text within one line. A mark without a partner, or next to a blank, is the user's own ("2 ** 3").
private func unwrapping(_ s: Scalars, _ mark: Scalars, keep: (ArraySlice<Unicode.Scalar>) -> Bool = { _ in false }) -> Scalars {
    var out = Scalars()
    var i = 0
    while let open = s.find(mark, from: i) {
        let start = open + mark.count
        guard let close = s.find(mark, from: start) else { break }
        let inner = s[start..<close]
        let end = close + mark.count
        guard let first = inner.first, let last = inner.last, !isPySpace(first), !isPySpace(last), !inner.contains("\n") else {
            out += s[i..<start]
            i = start
            continue
        }
        out += s[i..<open]
        out += keep(inner) ? s[open..<end] : inner
        i = end
    }
    return out + s[i...]
}

/// The first and the last scalar are one pair around everything, not the ends of two ("“苹果”和“香蕉”").
private func isOnePair(_ s: Scalars, _ left: Unicode.Scalar, _ right: Unicode.Scalar) -> Bool {
    guard s.count >= 2, s.first == left, s.last == right else { return false }
    let inside = s[1..<(s.count - 1)]
    if left == right { return !inside.contains(left) }
    var depth = 1
    for c in inside {
        if c == left { depth += 1 } else if c == right { depth -= 1 }
        if depth == 0 { return false }
    }
    return true
}

/// The `#` of a heading, for one line. "#设计" is a tag, not a heading.
private func strippingHeadingMarker(_ line: ArraySlice<Unicode.Scalar>) -> ArraySlice<Unicode.Scalar> {
    var i = line.startIndex
    func skipBlanks() { while i < line.endIndex, line[i] == " " || line[i] == "\t" { i += 1 } }
    skipBlanks()
    guard i < line.endIndex, line[i] == "#" else { return line }
    let start = i
    while i < line.endIndex, line[i] == "#" { i += 1 }
    guard i - start > 1 || i == line.endIndex || isPySpace(line[i]) else { return line }
    skipBlanks()
    return line[i...]
}

/// Removes thinking blocks, code fences, labels, preambles, quotes and (for plain text) Markdown marks.
/// `source` is what the model was given: words that are in it are the user's, not the model's.
public func cleanOutput(_ text: String, format: OutputFormat, source: String) -> String {
    var s = strippingThink(text.scalarArray).replacingAll(noThink, with: []).stripped()
    if let body = fencedContent(s) { s = body.stripped() }

    let labels = (bracketLabels + wordLabels.filter { !said($0.scalarArray, in: source) }).map(\.scalarArray)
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
        if let last = trimmed.last, last == "：" || last == ":" {
            let words = Array(trimmed.dropLast()).stripped()
            let line = String(scalars: words)
            if matches(line, chinesePreamble) || matches(line, englishPreamble), !said(words, in: source) {
                s = Array(s[(nl + 1)...]).stripped()
            }
        }
    }

    for (left, right) in quotePairs where isOnePair(s, left, right) {
        s = Array(s[1..<(s.count - 1)]).stripped()
        break
    }

    if format == .plain {
        s = unwrapping(s, "**".scalarArray)
        // "__init__" is a name, not bold.
        s = unwrapping(s, "__".scalarArray, keep: { $0.allSatisfy { $0 == "_" || ($0.isASCII && isPyAlnum($0)) } })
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
