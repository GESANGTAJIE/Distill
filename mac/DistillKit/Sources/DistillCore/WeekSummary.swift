import Foundation

/// What was said this week (Monday to now): the time of the records that have words, and the characters of their
/// polished text (`final_text` only, an unpolished original is not counted as polished).
public struct WeekSummary: Sendable, Equatable {
    public var seconds: Double
    public var characters: Int
    public var count: Int

    public init(seconds: Double, characters: Int, count: Int) {
        self.seconds = seconds
        self.characters = characters
        self.count = count
    }

    /// `这周说了 42 分钟，整理出 8,316 字`; nil when nothing was said, so the line is left out. With no polished
    /// words at all (every record is raw text) it only says how long.
    public var line: String? {
        guard count > 0 else { return nil }
        let spoken = "这周说了 \(Self.duration(seconds))"
        return characters > 0 ? "\(spoken)，整理出 \(Self.grouped(characters)) 字" : spoken
    }

    /// Under a minute is `不到 1 分钟`; from an hour on it is `1 小时 12 分钟` (`2 小时` when the minutes are zero).
    static func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "不到 1 分钟" }
        if minutes < 60 { return "\(minutes) 分钟" }
        return minutes % 60 == 0 ? "\(minutes / 60) 小时" : "\(minutes / 60) 小时 \(minutes % 60) 分钟"
    }

    static func grouped(_ n: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: n)) ?? String(n)
    }

    /// Monday 00:00 of the week `date` is in, in `calendar`'s time zone.
    public static func weekStart(of date: Date, calendar: Calendar = .current) -> Date {
        var calendar = calendar
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
    }
}
