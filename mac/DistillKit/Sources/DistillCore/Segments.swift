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

/// "<|zh|>" -> "zh"; nil / empty -> "".
public func normTag(_ tag: String?) -> String {
    (tag ?? "")
        .replacingOccurrences(of: "<|", with: "")
        .replacingOccurrences(of: "|>", with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
}

/// Port of `select_segments` in stt/sensevoice.py: quiet -> bgm -> language, first hit drops.
public func selectSegments(
    _ segs: [Segment],
    language: String = "auto",
    dropBgm: Bool = false,
    allowedLanguages: [String] = [],
    minRelativeLevelDb: Double = 0
) -> (kept: [Segment], dropped: [(segment: Segment, reason: String)]) {
    let allowed = Set(allowedLanguages.map(normTag).filter { !$0.isEmpty })
    let loudest = segs.map(\.rms).max() ?? 0
    let checkQuiet = minRelativeLevelDb < 0 && segs.count >= 2 && loudest > 0
    var kept: [Segment] = []
    var dropped: [(Segment, String)] = []
    for g in segs {
        var reason = ""
        if checkQuiet && 20.0 * log10(max(g.rms, 1e-9) / loudest) < minRelativeLevelDb {
            reason = "quiet"
        } else if dropBgm && g.event == "bgm" {
            reason = "bgm"
        } else if language == "auto" && !allowed.isEmpty && !g.lang.isEmpty
            && g.lang != "unknown" && g.lang != "nospeech"
        {
            if !g.lang.split(separator: "/").contains(where: { allowed.contains(String($0)) }) {
                reason = "language"
            }
        }
        if reason.isEmpty { kept.append(g) } else { dropped.append((g, reason)) }
    }
    return (kept, dropped)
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
