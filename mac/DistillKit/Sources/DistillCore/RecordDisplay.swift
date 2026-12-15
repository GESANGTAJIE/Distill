import Foundation

/// How a history record is written on screen: the words, the time and the state. Shared by the menu and the window.
public enum RecordDisplay {
    /// What the record says: the polished text, or the original when there is none. Empty when it has no words.
    public static func text(of record: HistoryRecord) -> String {
        record.finalText.isEmpty ? record.rawText : record.finalText
    }

    /// The first non-empty line of the words; nil for a record without words.
    public static func firstLine(of record: HistoryRecord) -> String? {
        text(of: record).split(whereSeparator: \.isNewline).first.map(String.init)
    }

    /// The newest records that have words, in the order given. The menu and the home page use this one rule.
    public static func withWords(_ records: [HistoryRecord], limit: Int) -> [HistoryRecord] {
        Array(records.filter { $0.id != nil && firstLine(of: $0) != nil }.prefix(limit))
    }

    /// Today `14:52`, yesterday `昨天 18:40`, earlier this year `12月14日`, before that `2025/12/14`. Empty when the
    /// stored time cannot be read.
    public static func timeLabel(createdAt: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date = parse(createdAt) else { return "" }
        let (y, mo, d, h, mi) = {
            let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            return (c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
        }()
        let clock = String(format: "%02d:%02d", h, mi)
        if calendar.isDate(date, inSameDayAs: now) { return clock }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨天 \(clock)"
        }
        if y == calendar.component(.year, from: now) { return "\(mo)月\(d)日" }
        return String(format: "%04d/%02d/%02d", y, mo, d)
    }

    /// The heading of a day in the history list: `今天`, `昨天`, `12月14日` this year, `2025年12月14日` before. Empty when the
    /// stored time cannot be read.
    public static func dayTitle(createdAt: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date = parse(createdAt) else { return "" }
        if calendar.isDate(date, inSameDayAs: now) { return "今天" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨天"
        }
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        let monthDay = "\(c.month ?? 0)月\(c.day ?? 0)日"
        return c.year == calendar.component(.year, from: now) ? monthDay : "\(c.year ?? 0)年" + monthDay
    }

    /// `14:52`, the hour and minute where the words were spoken (this Mac's clock). Empty when unreadable.
    public static func clock(createdAt: String, calendar: Calendar = .current) -> String {
        guard let date = parse(createdAt) else { return "" }
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// The state of a record in words. `processing`, `cancelled` and the rest each have one; a value nobody knows is
    /// shown as it is.
    public static func statusLabel(of record: HistoryRecord) -> String {
        let hasRaw = !record.rawText.isEmpty
        let polishFailed = record.error?.hasPrefix(Dictation.polishFailedPrefix) == true
        switch record.status {
        case "sent": return "已发送"
        case "pasted": return polishFailed ? "已粘贴原文" : "已粘贴"
        case "copied": return polishFailed ? "已复制原文" : "已复制"
        case "cancelled": return "已取消"
        case "empty": return hasRaw ? "没有发送" : "没识别到内容"
        case "error":
            if record.error == HistoryStore.recoveredMessage { return "已找回原文" }
            return hasRaw ? "出错，有原文" : "识别出错"
        case "processing": return "正在处理"
        default: return record.status
        }
    }

    /// One formatter for all: the history list reads two times per row, and building a formatter each time costs more than
    /// the rest of the list. Only ever read, which is safe from any thread.
    private nonisolated(unsafe) static let timeFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func parse(_ createdAt: String) -> Date? {
        timeFormatter.date(from: createdAt)
    }
}
