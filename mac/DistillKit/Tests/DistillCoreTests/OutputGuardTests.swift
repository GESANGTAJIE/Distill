import Testing
@testable import DistillCore

private struct CleanCase: Decodable {
    let input: String
    let format: String
    let expected: String
}

private struct RatioCase: Decodable {
    let input: String
    let expected: Double
}

private struct SuspiciousCase: Decodable {
    let source: String
    let output: String
    let expected: String?
}

private struct TokensCase: Decodable {
    let input: String
    let expected: Int
}

private struct OutputFixture: Decodable {
    let cleanOutput: [CleanCase]
    let cjkRatio: [RatioCase]
    let suspicious: [SuspiciousCase]
    let maxTokens: [TokensCase]
}

@Suite struct OutputGuardTests {
    private let fixture: OutputFixture

    init() throws {
        fixture = try Fixtures.load("output")
    }

    @Test func cleanOutputMatchesPython() {
        #expect(fixture.cleanOutput.count > 300)
        for (n, c) in fixture.cleanOutput.enumerated() {
            // Python treats every format other than "plain" like Markdown.
            let format: OutputFormat = c.format == "plain" ? .plain : .markdown
            #expect(
                sameScalars(cleanOutput(c.input, format: format), c.expected),
                "case \(n) [\(c.format)]: \(show(c.input)) expected \(show(c.expected))")
        }
    }

    @Test func cjkRatioMatchesPython() {
        for (n, c) in fixture.cjkRatio.enumerated() {
            #expect(cjkRatio(c.input) == c.expected, "case \(n): \(show(c.input))")
        }
    }

    @Test func suspiciousMatchesPython() {
        #expect(fixture.suspicious.count > 50)
        for (n, c) in fixture.suspicious.enumerated() {
            #expect(
                sameScalars(suspiciousReason(source: c.source, output: c.output), c.expected),
                "case \(n): source \(show(c.source)) output \(show(c.output))")
        }
    }

    @Test func maxTokensMatchesPython() {
        for (n, c) in fixture.maxTokens.enumerated() {
            #expect(maxTokens(for: c.input) == c.expected, "case \(n): \(c.input.count) characters")
        }
    }

    @Test func rulesTriggerExactlyAtTheirThresholds() {
        #expect(suspiciousReason(source: "你好吗", output: String(repeating: "好", count: 46)) == nil)
        #expect(suspiciousReason(source: "你好吗", output: String(repeating: "好", count: 47)) != nil)
        let thirty = String(repeating: "字", count: 30)
        #expect(suspiciousReason(source: thirty, output: "字") == nil)
        #expect(suspiciousReason(source: thirty + "字", output: "字") != nil)
    }
}
