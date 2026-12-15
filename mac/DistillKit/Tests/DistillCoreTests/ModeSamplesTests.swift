import Testing

@testable import DistillCore

@Suite struct ModeSamplesTests {
    @Test func theRawSampleIsWhatTheRulesReallyGive() {
        #expect(ModeSamples.text(for: .raw) == ruleClean(ModeSamples.heard))
    }

    @Test func theOtherTwoPassTheOutputCheck() {
        for mode in [PolishMode.pyramid, .clean] {
            #expect(suspiciousReason(source: ruleClean(ModeSamples.heard), output: ModeSamples.text(for: mode)) == nil, "\(mode)")
        }
    }

    @Test func thePyramidSampleHasItsConclusionApart() {
        guard case .conclusion(let first, let rest) = ModeSamples.body(for: .pyramid) else {
            Issue.record("no conclusion")
            return
        }
        #expect(first == "新版首页改版基本完成，下周收尾并测试。")
        #expect(rest.hasPrefix("1. 设计稿") && rest.components(separatedBy: "\n").count == 3)
        #expect(ModeSamples.body(for: .clean) == .text(ModeSamples.text(for: .clean)))
        #expect(ModeSamples.body(for: .raw) == .text(ModeSamples.text(for: .raw)))
    }

    @Test func everyModeHasAHint() {
        for mode in PolishMode.allCases { #expect(!ModeSamples.hint(for: mode).isEmpty) }
    }
}
