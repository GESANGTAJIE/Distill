import Foundation

/// The same spoken paragraph in the three modes, for the modes page (taken from `weekly` in
/// docs/mac-app/prototype-data.js). The texts do not follow the prompt: a test keeps "原话直出" equal to what the rules
/// really give, and the other two passing the output check.
public enum ModeSamples {
    public static let heard =
        "呃跟大家同步一下这周的进展啊，就是那个新版本的首页改版基本上做完了，然后呢，设计稿那边还有两个页面没出，大概下周二能给到，还有就是那个性能问题，我们查了一下主要是图片太大了，已经在压缩了，然后下周的话我打算先把剩下两个页面做完，再做一轮测试，嗯，大概就是这些"

    public static func hint(for mode: PolishMode) -> String {
        switch mode {
        case .pyramid: "先说结论，再分点支撑。只有一件事时不分点。"
        case .clean: "去口头禅、改错字、加标点，顺序不变。"
        case .raw: "只删开头的语气词，不经过大模型，最快。"
        }
    }

    public static func text(for mode: PolishMode) -> String {
        switch mode {
        case .pyramid:
            "新版首页改版基本完成，下周收尾并测试。\n1. 设计稿：还有两个页面没出，大概下周二给到。\n2. 性能：主要是图片太大，已经在压缩。\n3. 下周：先做完剩下两个页面，再做一轮测试。"
        case .clean:
            "跟大家同步一下这周的进展。新版本的首页改版基本上做完了，设计稿那边还有两个页面没出，大概下周二能给到。性能问题我们查了一下，主要是图片太大了，已经在压缩了。下周我打算先把剩下两个页面做完，再做一轮测试。"
        case .raw:
            "跟大家同步一下这周的进展啊，就是那个新版本的首页改版基本上做完了，然后呢，设计稿那边还有两个页面没出，大概下周二能给到，还有就是那个性能问题，我们查了一下主要是图片太大了，已经在压缩了，然后下周的话我打算先把剩下两个页面做完，再做一轮测试，大概就是这些"
        }
    }

    /// What the page shows for a mode: the conclusion line apart from the rest, as in the history.
    public static func body(for mode: PolishMode) -> HistoryDetail.Body {
        let words = text(for: mode)
        if mode == .pyramid, let split = HistoryDetail.conclusion(words) { return .conclusion(first: split.first, rest: split.rest) }
        return .text(words)
    }
}
