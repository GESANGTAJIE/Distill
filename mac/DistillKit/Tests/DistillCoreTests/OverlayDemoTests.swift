import Testing

@testable import DistillCore

/// The demo plays everything the overlay can show (plan 0007, R6).
@Suite struct OverlayDemoTests {
    private let contents = OverlayDemo.states.compactMap { OverlayContent.make($0.input) }

    @Test func everyStateShowsSomethingAndHasAUniqueSlug() {
        #expect(contents.count == OverlayDemo.states.count)
        let slugs = OverlayDemo.states.map(\.slug)
        #expect(Set(slugs).count == slugs.count)
        #expect(slugs.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0 == "-") } })
    }

    /// Every row of the table in docs/mac-app/design.md section 3 that the code can produce.
    @Test func everyOverlayRowIsThere() {
        let texts = contents.map(\.text)
        let rows = [
            "正在打开麦克风", "发到 聊天 · MacBook Pro 麦克风", "发到 聊天", "大模型没开，说完只粘贴原文", "找不到模型，说完只粘贴原文",
            "没听到声音 · MacBook Pro 麦克风", "麦克风没反应，正在重开 · MacBook Pro 麦克风", "还能说 28 秒", "识别中", "整理中",
            "没换成，还在用 MacBook Pro 麦克风", "麦克风已换成 MacBook Pro 麦克风", "上一段还在整理",
            "声音偏小，靠近一点说 · MacBook Pro 麦克风", "Wireless Mic Rx 没接上，在用 MacBook Pro 麦克风", "", /* the quiet organizing row */
        ]
        for row in rows { #expect(texts.contains(row), "row: \(row)") }
        let slugs = OverlayDemo.states.map(\.slug)
        #expect(slugs.firstIndex(of: "recording-model-missing") == slugs.firstIndex(of: "recording-model-off").map { $0 + 1 })
        #expect(contents.contains { $0.isQuiet })
        #expect(OverlayDemo.states.contains { $0.input.phase == .organizing && $0.input.isHovering })
        #expect(contents.contains { $0.graphic == .waveform } && contents.contains { $0.graphic == .flatLine })
        #expect(contents.contains { $0.graphic == .ring } && contents.contains { $0.graphic == .done })
        #expect(contents.contains { $0.graphic == .copy } && contents.contains { $0.graphic == .warning })
        #expect(contents.contains { $0.graphic == .cancel })
    }

    @Test func everyNoticeIsThere() {
        let shown = OverlayDemo.states.compactMap(\.input.notice)
        let all: [Notice] = [
            .sent(to: "聊天", polished: true), .sent(to: "聊天", polished: false), .pasted(to: "备忘录", polished: true),
            .pastedInTerminal(polished: true), .pastedNotSent(polished: true), .copied(polished: true), .fallbackPasted, .fallbackCopied, .llmOffPasted,
            .llmOffCopied, .noSignal, .noText, .noTextAfterSilence, .recognitionFailed, .tooShort, .microphoneDenied, .microphoneFailed,
            .microphoneStopped, .speechModelMissing, .speechModelUnusable, .backgroundSound(recordID: 1), .clipboardFailed(recordID: 1), .cancelled(canRecover: false),
            .cancelled(canRecover: true),
        ]
        for notice in all { #expect(shown.contains(notice), "\(notice.text)") }
        // The buttons that belong to the rows.
        let titles = Set(contents.compactMap(\.action?.title))
        #expect(titles == ["换麦克风", "查麦克风", "去打开", "恢复", "查看", "去下载"])
    }

    @Test func theSampleDataIsNotRealUserData() {
        let apps = Set(OverlayDemo.states.compactMap(\.input.target?.bundleID))
        #expect(apps == ["com.example.chat"])
    }
}
