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
        for (n, c) in fixture.replacements.enumerated() {
            #expect(
                sameScalars(applyReplacements(c.input, c.pairs), c.expected),
                "case \(n) [\(c.name)]: \(show(c.input)) expected \(show(c.expected))")
        }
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
