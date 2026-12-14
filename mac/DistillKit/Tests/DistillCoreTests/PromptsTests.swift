import Testing
@testable import DistillCore

private struct BuildCase: Decodable {
    let text: String
    let mode: String
    let terms: [String]
    let modelName: String
    let expected: [ChatMessage]
}

private struct MessagesFixture: Decodable {
    let build: [BuildCase]
}

@Suite struct PromptsTests {
    @Test func messagesMatchPython() throws {
        let fixture: MessagesFixture = try Fixtures.load("messages")
        #expect(fixture.build.count > 40)
        for (n, c) in fixture.build.enumerated() {
            let mode = try #require(PolishMode(rawValue: c.mode))
            let got = try Prompts.messages(text: c.text, mode: mode, terms: c.terms, modelName: c.modelName)
            #expect(sameScalars(got, c.expected), "case \(n) [\(c.mode)] terms \(c.terms) model \(show(c.modelName)) text \(show(c.text))")
        }
    }

    @Test func rawModeNeverReachesTheModel() {
        #expect(throws: PromptError.rawMode) {
            try Prompts.messages(text: "你好", mode: .raw)
        }
    }

    @Test func shapeOfTheConversation() throws {
        let pyramid = try Prompts.messages(text: "你好吗", mode: .pyramid)
        #expect(pyramid.map(\.role) == ["system"] + ["user", "assistant", "user", "assistant", "user", "assistant"] + ["user"])
        #expect(pyramid.last?.content == "【原文】你好吗")
        let clean = try Prompts.messages(text: "x", mode: .clean, terms: ["Distill", "Qwen"])
        #expect(clean.count == 6)
        #expect(clean[0].content.hasSuffix("\n\n【术语表】Distill、Qwen"))
    }
}
