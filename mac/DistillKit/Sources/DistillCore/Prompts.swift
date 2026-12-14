import Foundation

public struct ChatMessage: Codable, Sendable, Equatable {
    public var role: String
    public var content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

public enum PromptError: Error, Equatable {
    /// Raw mode never calls the model.
    case rawMode
}

/// The prompts live in docs/prompt.md; scripts/export_fixtures.py copies them into Resources/prompts.json.
public enum Prompts {
    private struct Example: Decodable {
        let user: String
        let assistant: String
    }

    private struct Section: Decodable {
        let system: String
        let examples: [Example]
    }

    private struct File: Decodable {
        let userPrefix: String
        let pyramid: Section
        let clean: Section
    }

    private static let file: File = {
        guard let url = Bundle.module.url(forResource: "prompts", withExtension: "json") else {
            fatalError("prompts.json is missing from the DistillCore bundle")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try! decoder.decode(File.self, from: Data(contentsOf: url))  // Bundled resource.
    }()

    /// System prompt, few-shot examples, then the text to organise.
    public static func messages(
        text: String, mode: PolishMode, terms: [String] = [], modelName: String = ""
    ) throws -> [ChatMessage] {
        let section: Section
        switch mode {
        case .raw: throw PromptError.rawMode
        case .pyramid: section = file.pyramid
        case .clean: section = file.clean
        }
        var system = section.system
        let terms = terms.filter { !$0.isEmpty }
        if !terms.isEmpty { system += "\n\n【术语表】" + terms.joined(separator: "、") }
        var messages = [ChatMessage(role: "system", content: system)]
        for example in section.examples {
            messages.append(ChatMessage(role: "user", content: example.user))
            messages.append(ChatMessage(role: "assistant", content: example.assistant))
        }
        // Qwen3 would otherwise spend the budget on thinking.
        let suffix = modelName.lowercased().scalarArray.find("qwen3".scalarArray) != nil ? "\n/no_think" : ""
        messages.append(ChatMessage(role: "user", content: file.userPrefix + text + suffix))
        return messages
    }
}
