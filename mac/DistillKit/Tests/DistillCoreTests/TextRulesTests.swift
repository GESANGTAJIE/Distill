import Testing
@testable import DistillCore

private struct StringCase: Decodable {
    let input: String
    let expected: String
}

private struct BoolCase: Decodable {
    let input: String
    let expected: Bool
}

private struct IntCase: Decodable {
    let input: String
    let expected: Int
}

private struct ReplacementCase: Decodable {
    let name: String
    let input: String
    let pairs: [Replacement]
    let expected: String
}

private struct TextFixture: Decodable {
    let ruleClean: [StringCase]
    let replacements: [ReplacementCase]
    let hasWordChars: [BoolCase]
    let visibleLen: [IntCase]
}

@Suite struct TextRulesTests {
    private let fixture: TextFixture

    init() throws {
        fixture = try Fixtures.load("text")
    }

    @Test func ruleCleanMatchesPython() {
        #expect(fixture.ruleClean.count > 100)
        for (n, c) in fixture.ruleClean.enumerated() {
            #expect(sameScalars(ruleClean(c.input), c.expected), "case \(n): \(show(c.input)) expected \(show(c.expected))")
        }
    }

    @Test func replacementsMatchPython() {
        #expect(fixture.replacements.count > 100)
        var holdsLeft = 0
        var ownExpectation = 0
        for (n, c) in fixture.replacements.enumerated() {
            // N12 (native app only): where the right side holds the left, the Python expectation no longer applies.
            let rightHoldsLeft = c.pairs.contains { !$0.from.isEmpty && $0.to.contains($0.from) }
            let expected = rightHoldsLeft ? (Self.n12Expectation[c.input] ?? c.expected) : c.expected
            holdsLeft += rightHoldsLeft ? 1 : 0
            ownExpectation += expected == c.expected ? 0 : 1
            #expect(
                sameScalars(applyReplacements(c.input, c.pairs), expected),
                "case \(n) [\(c.name)]: \(show(c.input)) expected \(show(expected))")
        }
        // 16 cases (all of "grow": a to aa) have a right side that holds the left; 3 of them come out differently.
        #expect(holdsLeft == 16 && ownExpectation == 3)
    }

    /// The text the rule of contract N12 gives for the fixture cases that differ from Python ("a" to "aa").
    private static let n12Expectation = ["aaa": "aaa", "aaaa": "aaaa", "aabb": "aabb"]

    // N12: an occurrence of the left side inside an occurrence of the right side already there is left alone.
    @Test func aLeftSideInsideTheRightSideIsLeftAlone() {
        let pair = [Replacement(from: "Claude", to: "Claude Code")]
        #expect(applyReplacements("Claude", pair) == "Claude Code")
        #expect(applyReplacements("Claude Code", pair) == "Claude Code")
        #expect(applyReplacements("Claude Code 和 Claude", pair) == "Claude Code 和 Claude Code")
        // The left side several times in the right side.
        #expect(applyReplacements("ab ab", [Replacement(from: "ab", to: "abab")]) == "abab abab")
        #expect(applyReplacements("abab", [Replacement(from: "ab", to: "abab")]) == "abab")
        #expect(applyReplacements("a", [Replacement(from: "a", to: "aaa")]) == "aaa")
    }

    // Applying a pair twice equals applying it once, for every small text over a small alphabet, for every pair whose
    // right side holds the left (N12's case) and whose left side cannot form again across the border of the right side
    // ("ab" to "bab" turns "aab" into "abab", which has a new "ab" in front). Pairs that shrink ("aa" to "a") are not
    // idempotent by nature either.
    @Test func applyingAPairTwiceEqualsApplyingItOnce() {
        func words(_ maxLength: Int) -> [String] {
            var all = [""]
            var layer = [""]
            for _ in 0..<maxLength {
                layer = layer.flatMap { [$0 + "a", $0 + "b"] }
                all += layer
            }
            return all
        }
        func formsAgain(_ from: String, _ to: String) -> Bool {
            let padding = words(from.count - 1)
            for before in padding {
                for after in padding {
                    let text = Array((before + to + after).unicodeScalars)
                    var at = 0
                    while let hit = text.find(Array(from.unicodeScalars), from: at) {
                        if hit < before.unicodeScalars.count || hit + from.unicodeScalars.count > before.unicodeScalars.count + to.unicodeScalars.count {
                            return true
                        }
                        at = hit + 1
                    }
                }
            }
            return false
        }
        var pairs = 0
        var checked = 0
        for from in words(3).dropFirst() {
            for to in words(4) where to.contains(from) && !formsAgain(from, to) {
                pairs += 1
                for text in words(8) {
                    let pair = [Replacement(from: from, to: to)]
                    let once = applyReplacements(text, pair)
                    checked += 1
                    if applyReplacements(once, pair) != once {
                        Issue.record("\(from) -> \(to) on \(text): once \(once), twice \(applyReplacements(once, pair))")
                        return
                    }
                }
            }
        }
        // 80 pairs, among them several occurrences of the left in the right ("a" to "aaa", "ab" to "abab").
        #expect(pairs == 80 && checked > 40_000)
    }

    @Test func aPairThatFormsAgainStaysBounded() {
        let pair = [Replacement(from: "ab", to: "baba")]
        let once = applyReplacements("aaaaab", pair)
        #expect(once.unicodeScalars.count <= "aaaaab".unicodeScalars.count * 4)
    }

    @Test func hasWordCharsMatchesPython() {
        for (n, c) in fixture.hasWordChars.enumerated() {
            #expect(hasWordChars(c.input) == c.expected, "case \(n): \(show(c.input))")
        }
    }

    @Test func visibleLengthMatchesPython() {
        for (n, c) in fixture.visibleLen.enumerated() {
            #expect(visibleLength(c.input) == c.expected, "case \(n): \(show(c.input))")
        }
    }

    // Behaviours that a Character-based implementation would get wrong, spelled out.
    @Test func crlfAndCombiningMarksAreSeparateScalars() {
        #expect(visibleLength("a\r\nb") == 2)
        #expect(applyReplacements("e\u{301}", [Replacement(from: "e", to: "E")]) == "E\u{301}")
        #expect(applyReplacements("a\r\nb", [Replacement(from: "\n", to: "X")]) == "a\rXb")
    }

    @Test func replacementsRunInGivenOrder() {
        let forward = [Replacement(from: "a", to: "b"), Replacement(from: "b", to: "c")]
        #expect(applyReplacements("a", forward) == "c")
        #expect(applyReplacements("a", forward.reversed()) == "b")
    }
}
