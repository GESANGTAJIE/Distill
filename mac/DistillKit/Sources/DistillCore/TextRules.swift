import Foundation

// Everything here works on unicode scalars, never Characters: Python indexes by code point, and Swift
// would merge "\r\n" or a letter plus a combining mark into one Character and change the result.

/// Python's str.isspace(): includes U+001C-U+001F and U+0085, which regex \s in ICU does not.
func isPySpace(_ s: Unicode.Scalar) -> Bool {
    switch s.value {
    case 0x09...0x0D, 0x1C...0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
        return true
    default:
        return false
    }
}

/// Python's str.isalnum(): letters plus anything with a numeric value (digits, ½, ②, 一二三 ...).
func isPyAlnum(_ s: Unicode.Scalar) -> Bool {
    let p = s.properties
    switch p.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
        return true
    default:
        return p.numericType != nil
    }
}

typealias Scalars = [Unicode.Scalar]

extension String {
    var scalarArray: Scalars { Array(unicodeScalars) }

    init(scalars: some Sequence<Unicode.Scalar>) {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        self.init(view)
    }
}

extension Array where Element == Unicode.Scalar {
    /// Python's str.strip() / lstrip() / rstrip().
    func stripped(leading: Bool = true, trailing: Bool = true) -> Scalars {
        var lo = 0
        var hi = count
        if leading { while lo < hi, isPySpace(self[lo]) { lo += 1 } }
        if trailing { while hi > lo, isPySpace(self[hi - 1]) { hi -= 1 } }
        return Array(self[lo..<hi])
    }

    func hasSuffix(_ suffix: Scalars) -> Bool {
        count >= suffix.count && self[(count - suffix.count)...].elementsEqual(suffix)
    }

    /// Index of the first occurrence of `needle` at or after `from`, like Python's str.find().
    func find(_ needle: Scalars, from start: Int = 0) -> Int? {
        if needle.isEmpty { return start <= count ? start : nil }
        guard count >= needle.count, start <= count - needle.count else { return nil }
        for i in start...(count - needle.count) where self[i] == needle[0] {
            if self[i..<(i + needle.count)].elementsEqual(needle) { return i }
        }
        return nil
    }

    /// Python's str.replace() with a non-empty needle: left to right, non-overlapping.
    func replacingAll(_ needle: Scalars, with replacement: Scalars) -> Scalars {
        var out = Scalars()
        var i = 0
        while let hit = find(needle, from: i) {
            out += self[i..<hit]
            out += replacement
            i = hit + needle.count
        }
        out += self[i...]
        return out
    }
}

private let punctuation: Set<Unicode.Scalar> = ["，", "。", "！", "？", "、", "；", "：", ",", ".", "!", "?", ";", ":"]
private let leadingFillers: Set<Unicode.Scalar> = ["嗯", "呃"]
private let allFillers: Set<Unicode.Scalar> = ["嗯", "呃", "额", "啊", "唔"]
private let midFillers: Set<Unicode.Scalar> = ["嗯", "呃", "额"]
private let separators: Set<Unicode.Scalar> = ["，", ",", "、"]

private func isSeparator(_ s: Unicode.Scalar) -> Bool { separators.contains(s) || isPySpace(s) }

/// Length of the match of ^(?:\s*(?:[嗯呃]+SEP*|[嗯呃额啊唔]+SEP+|(?:那个|就是)SEP+))+ in the Python version.
private func leadingFillerLength(_ s: Scalars) -> Int {
    var pos = 0
    while true {
        var i = pos
        while i < s.count, isPySpace(s[i]) { i += 1 }
        guard i < s.count else { return pos }
        var j = i
        if leadingFillers.contains(s[i]) {
            while j < s.count, leadingFillers.contains(s[j]) { j += 1 }
            while j < s.count, isSeparator(s[j]) { j += 1 }
        } else if allFillers.contains(s[i]) {
            while j < s.count, allFillers.contains(s[j]) { j += 1 }
            let sepStart = j
            while j < s.count, isSeparator(s[j]) { j += 1 }
            if j == sepStart { return pos }
        } else if j + 1 < s.count, (s[j] == "那" && s[j + 1] == "个") || (s[j] == "就" && s[j + 1] == "是") {
            j += 2
            let sepStart = j
            while j < s.count, isSeparator(s[j]) { j += 1 }
            if j == sepStart { return pos }
        } else {
            return pos
        }
        pos = j
    }
}

/// (?<=[PUNCT])\s*[嗯呃额]+\s*[，,] removed everywhere. The look-behind reads the original text, so the
/// comma that ended one match can anchor the next.
private func removingMidFillers(_ s: Scalars) -> Scalars {
    var out = Scalars()
    var i = 0
    while i < s.count {
        if i > 0, punctuation.contains(s[i - 1]) {
            var j = i
            while j < s.count, isPySpace(s[j]) { j += 1 }
            let fillerStart = j
            while j < s.count, midFillers.contains(s[j]) { j += 1 }
            if j > fillerStart {
                while j < s.count, isPySpace(s[j]) { j += 1 }
                if j < s.count, s[j] == "，" || s[j] == "," {
                    i = j + 1
                    continue
                }
            }
        }
        out.append(s[i])
        i += 1
    }
    return out
}

/// ([PUNCT])\1+ -> \1
private func collapsingRepeatedPunctuation(_ s: Scalars) -> Scalars {
    var out = Scalars()
    for c in s {
        if punctuation.contains(c), out.last == c { continue }
        out.append(c)
    }
    return out
}

/// Conservative rule-based clean-up (docs/design.md section 7).
public func ruleClean(_ text: String) -> String {
    var s = text.scalarArray.stripped()
    if s.isEmpty { return "" }
    s = Array(s.dropFirst(leadingFillerLength(s)))
    s = removingMidFillers(s)
    s = collapsingRepeatedPunctuation(s)
    return String(scalars: s.stripped())
}

extension Array where Element == Unicode.Scalar {
    /// Like `replacingAll`, but an occurrence of `needle` that lies inside an occurrence of `replacement` already in the
    /// text is left alone (contract N12): the model step and the rule step both apply the dictionary, and "Claude" to
    /// "Claude Code" must not become "Claude Code Code". The same pair applied twice then gives what it gave once,
    /// except for a pair whose left side can form again across the border of the right side ("ab" to "bab"), which no
    /// single pass can settle; such a pair is still replaced in one bounded pass.
    func replacingOnce(_ needle: Scalars, with replacement: Scalars) -> Scalars {
        var covered: [Range<Int>] = []
        if replacement.find(needle) != nil {
            var at = 0
            while let hit = find(replacement, from: at) {
                covered.append(hit..<(hit + replacement.count))
                at = hit + 1
            }
        }
        var out = Scalars()
        var i = 0
        while let hit = find(needle, from: i) {
            let end = hit + needle.count
            out += self[i..<hit]
            out += covered.contains { $0.lowerBound <= hit && end <= $0.upperBound } ? self[hit..<end] : replacement[...]
            i = end
        }
        out += self[i...]
        return out
    }
}

/// Applies the replacements in the order given: a later pair also sees the result of an earlier one.
public func applyReplacements(_ text: String, _ pairs: [Replacement]) -> String {
    var s = text.scalarArray
    for pair in pairs where !pair.from.isEmpty {
        s = s.replacingOnce(pair.from.scalarArray, with: pair.to.scalarArray)
    }
    return String(scalars: s)
}

/// True when there is at least one letter, digit or CJK character; punctuation and blanks do not count.
public func hasWordChars(_ text: String) -> Bool {
    text.unicodeScalars.contains(where: isPyAlnum)
}

/// Number of scalars that are not whitespace.
public func visibleLength(_ text: String) -> Int {
    text.unicodeScalars.reduce(0) { $0 + (isPySpace($1) ? 0 : 1) }
}
