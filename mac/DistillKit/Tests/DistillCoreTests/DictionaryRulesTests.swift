import Testing

@testable import DistillCore

@Suite struct DictionaryRulesTests {
    // MARK: Tidying

    @Test func tidyTrimsMarksAndFoldsBlanks() {
        #expect(DictionaryRules.tidy("  通义千问。 ") == "通义千问")
        #expect(DictionaryRules.tidy("通义千问，、。") == "通义千问")
        #expect(DictionaryRules.tidy("Claude\n\n Code\t") == "Claude Code")
        #expect(DictionaryRules.tidy("a\u{3000}\u{3000}b") == "a b")
        #expect(DictionaryRules.tidy("。。 ") == "")
        #expect(DictionaryRules.tidy("") == "")
        // Only the three dictated marks, and only at the end.
        #expect(DictionaryRules.tidy("。你好") == "。你好")
        #expect(DictionaryRules.tidy("你好！") == "你好！")
    }

    // MARK: Terms

    @Test func aTermIsAddedTidied() {
        #expect(DictionaryRules.checkTerm(" Gemini。", existing: ["Claude"]) == .add("Gemini"))
    }

    @Test func anEmptyTermIsNotAnError() {
        #expect(DictionaryRules.checkTerm("", existing: []) == .empty)
        #expect(DictionaryRules.checkTerm(" 。 \n", existing: []) == .empty)
    }

    @Test func aTermThatIsThereAlreadyIsRefusedWhateverTheCase() {
        #expect(DictionaryRules.checkTerm("claude", existing: ["Distill", "Claude"]) == .refuse("已经有「Claude」了"))
        #expect(DictionaryRules.checkTerm("CLAUDE。", existing: ["Claude"]) == .refuse("已经有「Claude」了"))
    }

    @Test func aTermIsAtMostThirtyCharacters() {
        let thirty = String(repeating: "字", count: 30)
        #expect(DictionaryRules.checkTerm(thirty, existing: []) == .add(thirty))
        #expect(DictionaryRules.checkTerm(thirty + "字", existing: []) == .refuse("一个词最多 30 个字"))
    }

    @Test func thereAreAtMostTwoHundredTermsButAnImportedListIsKept() {
        let full = (0..<200).map { "词\($0)" }
        #expect(DictionaryRules.checkTerm("新词", existing: full) == .refuse("最多 200 个词。再多会拖慢整理"))
        #expect(DictionaryRules.checkTerm("新词", existing: Array(full.dropLast())) == .add("新词"))
        // A list that came in longer than the limit is not touched; only adding is refused.
        let longer = (0..<250).map { "词\($0)" }
        #expect(DictionaryRules.checkTerm("新词", existing: longer) == .refuse("最多 200 个词。再多会拖慢整理"))
        // The repeat is the more useful thing to say.
        #expect(DictionaryRules.checkTerm("词3", existing: full) == .refuse("已经有「词3」了"))
    }

    @Test func anImportedTermLongerThanThirtyDoesNotBlockOthers() {
        let imported = String(repeating: "x", count: 40)
        #expect(DictionaryRules.checkTerm("短", existing: [imported]) == .add("短"))
    }

    // MARK: Replacements

    private let known = [Replacement(from: "克劳德", to: "Claude")]

    @Test func aPlainPairIsAdded() {
        #expect(DictionaryRules.checkPair(from: " 欧拉玛。", to: "Ollama ", existing: known) == .add(Replacement(from: "欧拉玛", to: "Ollama")))
    }

    @Test func anEmptySideIsNotAnError() {
        #expect(DictionaryRules.checkPair(from: "", to: "x", existing: []) == .empty)
        #expect(DictionaryRules.checkPair(from: "x", to: " 。", existing: []) == .empty)
    }

    @Test func twoEqualSidesAreRefused() {
        #expect(DictionaryRules.checkPair(from: "Claude", to: "Claude。", existing: []) == .refuse("两边一样，不用替换"))
        // The replacement is case sensitive, so these are two different sides.
        #expect(DictionaryRules.checkPair(from: "claude", to: "Claude", existing: []) == .add(Replacement(from: "claude", to: "Claude")))
    }

    @Test func aLeftSideThatHasAPairIsRefusedCaseSensitively() {
        #expect(DictionaryRules.checkPair(from: "克劳德", to: "Claude Code", existing: known) == .refuse("「克劳德」已经有一条替换了，先删掉原来的"))
        let latin = [Replacement(from: "claude", to: "Claude")]
        #expect(DictionaryRules.checkPair(from: "Claude", to: "Claude Code", existing: latin) == .add(Replacement(from: "Claude", to: "Claude Code")))
    }

    @Test func aSingleCharacterLeftSideIsRemindedOnce() {
        let pair = Replacement(from: "他", to: "她")
        #expect(DictionaryRules.checkPair(from: "他", to: "她", existing: []) == .warn(pair, ["只有一个字，所有话里的「他」都会被换掉"]))
    }

    @Test func aRightSideThatHoldsAnEarlierLeftSideIsRemindedOnce() {
        let earlier = [Replacement(from: "BB", to: "CC"), Replacement(from: "xx", to: "yy")]
        let pair = Replacement(from: "AA", to: "aBBb")
        #expect(DictionaryRules.checkPair(from: "AA", to: "aBBb", existing: earlier) == .warn(pair, ["前面有一条会把「BB」换成「CC」，结果可能再被换一次"]))
        // Not the other way round: a left side inside an earlier right side is not what is warned about.
        #expect(DictionaryRules.checkPair(from: "CC", to: "DD", existing: earlier) == .add(Replacement(from: "CC", to: "DD")))
    }

    @Test func bothRemindersCanComeTogetherAndARefusalBeatsThem() {
        let earlier = [Replacement(from: "B", to: "C")]
        #expect(
            DictionaryRules.checkPair(from: "他", to: "B", existing: earlier)
                == .warn(
                    Replacement(from: "他", to: "B"),
                    ["只有一个字，所有话里的「他」都会被换掉", "前面有一条会把「B」换成「C」，结果可能再被换一次"]))
        #expect(DictionaryRules.checkPair(from: "B", to: "B", existing: earlier) == .refuse("两边一样，不用替换"))
    }

    // MARK: The boxes

    @Test func aTermDraftEmptiesItselfOnSuccessAndKeepsAMessageUntilEdited() {
        var draft = TermDraft()
        #expect(!draft.canSubmit)
        draft.text = "Claude"
        #expect(draft.canSubmit)
        #expect(draft.submit(existing: ["claude"]) == nil)
        #expect(draft.notice == .refusal("已经有「claude」了"))
        #expect(draft.text == "Claude")
        draft.text = "Claude Code"
        #expect(draft.notice == nil)
        #expect(draft.submit(existing: ["claude"]) == "Claude Code")
        #expect(draft.text.isEmpty && draft.notice == nil)
    }

    @Test func aBlankTermDraftAddsNothingAndSaysNothing() {
        var draft = TermDraft()
        draft.text = "   "
        #expect(!draft.canSubmit)
        #expect(draft.submit(existing: []) == nil)
        #expect(draft.notice == nil)
    }

    @Test func aReplacementDraftMovesOnWhenReturnIsPressedInTheLeftBoxWithTheRightEmpty() {
        var draft = ReplacementDraft()
        draft.from = "欧拉玛"
        #expect(draft.submit(existing: [], pressedIn: .from) == .moveToRight)
        #expect(draft.from == "欧拉玛" && draft.notice == nil)
        // The button never moves on: with the right side empty it is not even enabled.
        #expect(!draft.canSubmit)
        #expect(draft.submit(existing: []) == .nothing)
        draft.to = "Ollama"
        #expect(draft.submit(existing: [], pressedIn: .from) == .added(Replacement(from: "欧拉玛", to: "Ollama")))
        #expect(draft.from.isEmpty && draft.to.isEmpty)
    }

    @Test func aBlankLeftBoxWithReturnAddsNothing() {
        var draft = ReplacementDraft()
        #expect(draft.submit(existing: [], pressedIn: .from) == .nothing)
        draft.from = "  "
        draft.to = "x"
        #expect(draft.submit(existing: [], pressedIn: .from) == .nothing)
        #expect(draft.submit(existing: [], pressedIn: .to) == .nothing)
        #expect(draft.notice == nil)
    }

    @Test func aReminderIsSaidOnceTheButtonChangesAndTheSecondPressAdds() {
        var draft = ReplacementDraft()
        draft.from = "他"
        draft.to = "她"
        #expect(draft.buttonTitle == "添加")
        #expect(draft.submit(existing: []) == .said)
        #expect(draft.notice == .reminders(["只有一个字，所有话里的「他」都会被换掉"]))
        #expect(draft.buttonTitle == "仍要添加")
        #expect(draft.submit(existing: []) == .added(Replacement(from: "他", to: "她")))
        #expect(draft.buttonTitle == "添加" && draft.notice == nil)
    }

    @Test func editingEitherBoxTakesTheReminderBack() {
        var draft = ReplacementDraft()
        draft.from = "他"
        draft.to = "她"
        _ = draft.submit(existing: [])
        draft.to = "她们"
        #expect(draft.notice == nil && draft.buttonTitle == "添加")
        // It is said again, once more, before it is added.
        #expect(draft.submit(existing: []) == .said)
        draft.from = "他们"
        #expect(draft.notice == nil && draft.buttonTitle == "添加")
        #expect(draft.submit(existing: []) == .added(Replacement(from: "他们", to: "她们")))
    }

    @Test func aRefusalStaysUntilAnEdit() {
        var draft = ReplacementDraft()
        draft.from = "a"
        draft.to = "a"
        #expect(draft.submit(existing: []) == .said)
        #expect(draft.notice == .refusal("两边一样，不用替换"))
        draft.to = "b"
        #expect(draft.notice == nil)
    }

    @Test func aNewPairGoesLast() {
        var settings = AppSettings()
        let before = settings.dictionary.replace
        var draft = ReplacementDraft()
        draft.from = "欧拉玛"
        draft.to = "Ollama"
        if case .added(let pair) = draft.submit(existing: settings.dictionary.replace) { settings.dictionary.replace.append(pair) }
        #expect(settings.dictionary.replace == before + [Replacement(from: "欧拉玛", to: "Ollama")])
    }
}
