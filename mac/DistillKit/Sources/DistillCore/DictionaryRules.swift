import Foundation

/// What may go into the dictionary, and what to tell the user when it may not. Pure functions: the page only shows.
public enum DictionaryRules {
    public static let maxTermLength = 30
    public static let maxTerms = 200

    /// Trailing marks that speech recognition adds when a word is dictated into the box.
    private static let dictatedMarks: Set<Unicode.Scalar> = ["。", "，", "、"]

    /// Blanks and dictated marks at both ends go; blanks and line breaks inside become one space.
    public static func tidy(_ input: String) -> String {
        var s = input.scalarArray.stripped()
        while let last = s.last, dictatedMarks.contains(last) { s = Array(s.dropLast()).stripped(leading: false) }
        var out = Scalars()
        for c in s {
            if isPySpace(c) {
                if out.last != " " { out.append(" ") }
            } else {
                out.append(c)
            }
        }
        return String(scalars: out)
    }

    private static func characters(_ text: String) -> Int { text.count }

    public enum TermCheck: Equatable, Sendable {
        case add(String)
        /// Nothing to add (the box is empty after tidying); no message.
        case empty
        case refuse(String)
    }

    public static func checkTerm(_ input: String, existing: [String]) -> TermCheck {
        let term = tidy(input)
        if term.isEmpty { return .empty }
        if let same = existing.first(where: { $0.lowercased() == term.lowercased() }) { return .refuse("已经有「\(same)」了") }
        if characters(term) > maxTermLength { return .refuse("一个词最多 \(maxTermLength) 个字") }
        if existing.count >= maxTerms { return .refuse("最多 \(maxTerms) 个词。再多会拖慢整理") }
        return .add(term)
    }

    public enum PairCheck: Equatable, Sendable {
        case add(Replacement)
        case empty
        case refuse(String)
        /// Allowed, but said once first; the button then reads "仍要添加".
        case warn(Replacement, [String])
    }

    public static func checkPair(from: String, to: String, existing: [Replacement]) -> PairCheck {
        let pair = Replacement(from: tidy(from), to: tidy(to))
        if pair.from.isEmpty || pair.to.isEmpty { return .empty }
        if pair.from == pair.to { return .refuse("两边一样，不用替换") }
        if existing.contains(where: { $0.from == pair.from }) { return .refuse("「\(pair.from)」已经有一条替换了，先删掉原来的") }
        var reminders: [String] = []
        if characters(pair.from) == 1 { reminders.append("只有一个字，所有话里的「\(pair.from)」都会被换掉") }
        if let earlier = existing.first(where: { !$0.from.isEmpty && pair.to.contains($0.from) }) {
            reminders.append("前面有一条会把「\(earlier.from)」换成「\(earlier.to)」，结果可能再被换一次")
        }
        return reminders.isEmpty ? .add(pair) : .warn(pair, reminders)
    }
}

/// What sits under the input boxes.
public enum EntryNotice: Equatable, Sendable {
    case refusal(String)
    case reminders([String])
}

/// The box for a new term: what was typed, what the page says about it, and what pressing Add does.
public struct TermDraft: Equatable, Sendable {
    public var text = "" {
        didSet { if text != oldValue { notice = nil } }
    }
    public private(set) var notice: EntryNotice?

    public init() {}

    public var canSubmit: Bool { !DictionaryRules.tidy(text).isEmpty }

    /// The term to add, or nil with `notice` set (or nothing to say). The box is emptied when there is a term.
    public mutating func submit(existing: [String]) -> String? {
        switch DictionaryRules.checkTerm(text, existing: existing) {
        case .add(let term):
            text = ""
            return term
        case .empty:
            return nil
        case .refuse(let sentence):
            notice = .refusal(sentence)
            return nil
        }
    }
}

/// The two boxes for a new replacement.
public struct ReplacementDraft: Equatable, Sendable {
    public enum Box: Sendable { case from, to }
    public enum Outcome: Equatable, Sendable {
        case nothing
        /// Return in the left box while the right one is still empty: go on to the right one.
        case moveToRight
        case added(Replacement)
        /// A refusal or a reminder is on show.
        case said
    }

    public var from = "" {
        didSet { if from != oldValue { forget() } }
    }
    public var to = "" {
        didSet { if to != oldValue { forget() } }
    }
    public private(set) var notice: EntryNotice?
    /// The pair the user was reminded about: pressing Add again for the same pair adds it.
    private var reminded: Replacement?

    public init() {}

    private mutating func forget() {
        notice = nil
        reminded = nil
    }

    public var canSubmit: Bool { !DictionaryRules.tidy(from).isEmpty && !DictionaryRules.tidy(to).isEmpty }
    public var buttonTitle: String { reminded == nil ? "添加" : "仍要添加" }

    /// `pressedIn` is the box that had the cursor when Return was pressed; nil for the button.
    public mutating func submit(existing: [Replacement], pressedIn box: Box? = nil) -> Outcome {
        if box == .from, !DictionaryRules.tidy(from).isEmpty, DictionaryRules.tidy(to).isEmpty { return .moveToRight }
        switch DictionaryRules.checkPair(from: from, to: to, existing: existing) {
        case .empty:
            return .nothing
        case .refuse(let sentence):
            notice = .refusal(sentence)
            return .said
        case .warn(let pair, let reminders):
            if reminded == pair { return added(pair) }
            notice = .reminders(reminders)
            reminded = pair
            return .said
        case .add(let pair):
            return added(pair)
        }
    }

    private mutating func added(_ pair: Replacement) -> Outcome {
        from = ""
        to = ""
        return .added(pair)
    }
}
