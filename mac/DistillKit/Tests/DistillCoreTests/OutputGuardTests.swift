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

    /// Where the app differs from the frozen Python prototype on purpose (docs/prompt.md 7.1): it keeps what may be the
    /// user's own. The key is the format and the input, the value what the app gives.
    private static let differences: [String: String] = [
        "plain|__a__ b": "__a__ b", "plain|___a___": "___a___", "plain|**a** __b__ ** __": "a __b__ ** __",
        "plain|**": "**", "plain|****": "****", "plain|__": "__", "plain|e\u{301}**": "e\u{301}**",
        "plain|#标题": "#标题", "plain|#a#": "#a#",
        "plain|\"a\" \"b\"": "\"a\" \"b\"", "markdown|\"a\" \"b\"": "\"a\" \"b\"",
        "plain|“a”“b”": "“a”“b”", "markdown|“a”“b”": "“a”“b”",
        "plain|润色:\nx": "润色:\nx", "markdown|润色:\nx": "润色:\nx",
    ]

    @Test func cleanOutputMatchesPythonExceptWhereItMeansToDiffer() {
        #expect(fixture.cleanOutput.count > 300)
        var used = Set<String>()
        for (n, c) in fixture.cleanOutput.enumerated() {
            // Python treats every format other than "plain" like Markdown.
            let format: OutputFormat = c.format == "plain" ? .plain : .markdown
            let key = "\(c.format)|\(c.input)"
            let expected = Self.differences[key] ?? c.expected
            if Self.differences[key] != nil {
                used.insert(key)
                #expect(!sameScalars(expected, c.expected), "case \(n) is listed as a difference but is none")
            }
            #expect(
                sameScalars(cleanOutput(c.input, format: format, source: ""), expected),
                "case \(n) [\(c.format)]: \(show(c.input)) expected \(show(expected))")
        }
        #expect(used.count == Self.differences.count, "listed but not in the fixture: \(Set(Self.differences.keys).subtracting(used))")
    }

    // MARK: The user's own words stay

    private func plain(_ text: String, source: String = "") -> String { cleanOutput(text, format: .plain, source: source) }

    @Test func aTitleIsNotTakenForAPreamble() {
        for title in ["整理流程如下：", "整理桌面：", "润色建议：", "以下三点要注意：", "下面说预算：", "这是我的想法：", "输出规格：", "Where it is used:", "Here are three reasons:"] {
            #expect(plain(title + "\n1. 第一步") == title + "\n1. 第一步", "\(title)")
        }
    }

    @Test func theModelsOwnPreambleStillGoes() {
        for line in [
            "以下是整理后的内容：", "好的，以下是整理后的内容：", "整理如下：", "润色后的文本如下：", "下面是优化后的版本：", "这是整理结果:", "以下为您整理好的内容：",
            "Here is the result:", "Here's the cleaned text:", "Sure! Here is the polished version of your text:", "Here are the results:".replacingOccurrences(of: "results", with: "revised result"),
        ] {
            #expect(plain(line + "\n正文") == "正文", "\(line)")
        }
    }

    @Test func whatTheUserSaidIsKeptEvenWhenItLooksLikeAPreamble() {
        #expect(plain("以下是整理后的内容：\n正文", source: "以下是，整理后的内容，正文") == "以下是整理后的内容：\n正文")
        #expect(plain("Here is the result:\nok", source: "here is the result it is ok") == "Here is the result:\nok")
    }

    @Test func aWordLabelGoesOnlyWhenTheUserDidNotSayIt() {
        #expect(plain("输出：1080p", source: "输出一零八零p") == "输出：1080p")
        #expect(plain("输出：明天开会", source: "明天开会") == "明天开会")
        #expect(plain("【整理后】输出：1080p", source: "输出1080p") == "输出：1080p")
    }

    @Test func quotesOfTwoPhrasesAreNotAPair() {
        #expect(plain("“苹果”和“香蕉”") == "“苹果”和“香蕉”")
        #expect(plain("「甲」和「乙」") == "「甲」和「乙」")
        #expect(plain("\"a\" and \"b\"") == "\"a\" and \"b\"")
        #expect(plain("“他说“好”就走了”") == "他说“好”就走了")
        #expect(plain("“明天开会”") == "明天开会")
    }

    @Test func namesOperatorsAndTagsAreNotMarkdown() {
        #expect(plain("把 __init__ 和 __main__ 改掉") == "把 __init__ 和 __main__ 改掉")
        #expect(plain("__init__、__main__") == "__init__、__main__")
        #expect(plain("2 ** 3 等于 8，**kwargs 也行") == "2 ** 3 等于 8，**kwargs 也行")
        #expect(plain("#设计 #品牌") == "#设计 #品牌")
        #expect(plain("**重点**和__强调__") == "重点和强调")
        #expect(plain("## 标题\n#\n# 小节\n正文") == "标题\n\n小节\n正文")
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
