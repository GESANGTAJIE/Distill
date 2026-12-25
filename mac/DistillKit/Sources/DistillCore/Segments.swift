import Foundation

/// A decoded speech segment. `lang` / `event` have `<| |>` stripped and are lowercased.
public struct Segment: Sendable, Equatable {
    public var text: String
    public var lang: String
    public var event: String
    public var rms: Double
    public var seconds: Double

    public init(text: String, lang: String = "", event: String = "", rms: Double = 0, seconds: Double = 0) {
        self.text = text
        self.lang = lang
        self.event = event
        self.rms = rms
        self.seconds = seconds
    }
}

/// Where someone speaks, in samples. Speech is found in the louder copy (`loud`), which brings back the soft beginnings
/// and ends of sentences (N26). But made louder, room noise passes for speech too, so it only counts where the
/// untouched recording has speech (`heard`), and reaches at most `margin` beyond it. What only the untouched recording
/// has is kept: nothing that was said may get lost here.
public func speechRanges(loud: [Range<Int>], heard: [Range<Int>], margin: Int) -> [Range<Int>] {
    let kept = loud.compactMap { range -> Range<Int>? in
        let inside = heard.filter { $0.overlaps(range) }
        guard let first = inside.first, let last = inside.last else { return nil }
        return range.clamped(to: (first.lowerBound - margin)..<(last.upperBound + margin))
    }
    let missed = heard.filter { h in !loud.contains { $0.overlaps(h) } }
    return (kept + missed).sorted { $0.lowerBound < $1.lowerBound }
}

/// "<|zh|>" -> "zh"; nil / empty -> "".
public func normTag(_ tag: String?) -> String {
    (tag ?? "")
        .replacingOccurrences(of: "<|", with: "")
        .replacingOccurrences(of: "|>", with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
}

public enum SegmentDropReason: String, Sendable { case quiet, bgm, language }

/// Port of `select_segments` in stt/sensevoice.py: quiet -> bgm -> language, first hit drops. One entry per segment;
/// nil keeps it.
public func dropReasons(
    _ segs: [Segment],
    language: String = "auto",
    dropBgm: Bool = false,
    allowedLanguages: [String] = [],
    minRelativeLevelDb: Double = 0
) -> [SegmentDropReason?] {
    let allowed = Set(allowedLanguages.map(normTag).filter { !$0.isEmpty })
    let loudest = segs.map(\.rms).max() ?? 0
    let checkQuiet = minRelativeLevelDb < 0 && segs.count >= 2 && loudest > 0
    return segs.map { g in
        if checkQuiet && 20.0 * log10(max(g.rms, 1e-9) / loudest) < minRelativeLevelDb { return .quiet }
        if dropBgm && g.event == "bgm" { return .bgm }
        if language == "auto" && !allowed.isEmpty && !g.lang.isEmpty && g.lang != "unknown" && g.lang != "nospeech",
            !g.lang.split(separator: "/").contains(where: { allowed.contains(String($0)) })
        {
            return .language
        }
        return nil
    }
}

/// What the filter did to one recording. Numbers only: this goes into the diagnostics.
public struct SegmentCounts: Codable, Sendable, Equatable {
    public var total = 0
    /// Dropped for their language at first, then kept after a second look as Chinese (N20).
    public var rescued = 0
    public var droppedLanguage = 0
    public var droppedQuiet = 0
    public var droppedBgm = 0
    /// Speech that stayed dropped for its language because it is too long to be a misjudged piece.
    public var foreignSeconds = 0.0
    public var droppedSeconds = 0.0
    /// How much louder the recording was made before recognition (N26); nil when it was never recognised.
    public var gainDb: Double?

    public init() {}
}

/// A language is only misjudged on short pieces: the longest of 70 real cases was 1.8 s.
public let misjudgedLanguageSeconds = 2.0
/// More foreign speech than this is worth telling the user about.
public let foreignSecondsWorthTelling = 2.0

/// Only punctuation and hesitation sounds. Breathing is often recognised as one of these.
func isOnlyFiller(_ text: String) -> Bool {
    let words = text.unicodeScalars.filter(isPyAlnum)
    return words.allSatisfy { allFillers.contains($0) || $0 == "哦" || $0 == "噢" }
}

/// Filters the pieces, then lets `asChinese` look again at the short ones dropped for their language (N20). It gets
/// their indices and returns the text it heard, or nil when it could not try. Order is kept.
public func filterSegments(
    _ segs: [Segment], language: String, dropBgm: Bool, allowedLanguages: [String], minRelativeLevelDb: Double,
    asChinese: ([Int]) -> [Int: String]?
) -> (kept: [Segment], counts: SegmentCounts) {
    var segs = segs
    var reasons = dropReasons(
        segs, language: language, dropBgm: dropBgm, allowedLanguages: allowedLanguages, minRelativeLevelDb: minRelativeLevelDb)
    var counts = SegmentCounts()
    counts.total = segs.count
    let short = segs.indices.filter { reasons[$0] == .language && segs[$0].seconds <= misjudgedLanguageSeconds }
    if !short.isEmpty, allowedLanguages.map(normTag).contains("zh"), let heard = asChinese(short) {
        for i in short {
            guard let text = heard[i], !isOnlyFiller(text) else { continue }
            segs[i].text = text
            segs[i].lang = "zh"
            reasons[i] = nil
            counts.rescued += 1
        }
    }
    for (g, reason) in zip(segs, reasons) {
        guard let reason else { continue }
        counts.droppedSeconds += g.seconds
        switch reason {
        case .quiet: counts.droppedQuiet += 1
        case .bgm: counts.droppedBgm += 1
        case .language:
            counts.droppedLanguage += 1
            if g.seconds > misjudgedLanguageSeconds { counts.foreignSeconds += g.seconds }
        }
    }
    counts.droppedSeconds = (counts.droppedSeconds * 100).rounded() / 100
    counts.foreignSeconds = (counts.foreignSeconds * 100).rounded() / 100
    return (zip(segs, reasons).filter { $1 == nil }.map(\.0), counts)
}

private func isLatinOrDigit(_ c: Character) -> Bool {
    guard c.isASCII else { return false }
    return c.isLetter || c.isNumber
}

/// Port of `join_segments`: no space between Chinese segments, one space where Latin letters/digits meet.
public func joinSegments(_ texts: [String]) -> String {
    var out = ""
    for raw in texts {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { continue }
        if let last = out.last, let first = t.first, isLatinOrDigit(last), isLatinOrDigit(first) {
            out += " "
        }
        out += t
    }
    return out
}
