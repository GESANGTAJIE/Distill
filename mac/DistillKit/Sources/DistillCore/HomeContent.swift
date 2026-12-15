import Foundation

/// What the home page got from the history, as the window model found it.
public enum HistoryLoad: Sendable, Equatable {
    /// Not asked yet, or the answer is still on its way: the page shows no words about it, so it does not flash
    /// "还没有记录" first.
    case loading
    case loaded(records: [HistoryRecord], summary: WeekSummary)
    /// The database is closed or the query failed; the text says why.
    case failed(String)
}

/// One of the five recent lines.
public struct RecentRow: Sendable, Equatable, Identifiable {
    public var id: Int64
    public var time: String
    public var firstLine: String
    /// Empty when the app is unknown.
    public var app: String
    public var status: String
}

public enum RecentList: Sendable, Equatable {
    case loading
    case empty
    case rows([RecentRow])
    /// A whole sentence: the history cannot be read, which is not the same as having no records.
    case unreadable(String)
}

/// One notice bar at the top of the page.
public struct HomeProblem: Sendable, Equatable, Identifiable {
    public var id: Int
    public var message: String
    public var buttonTitle: String?
    public var action: Problem.Action?
}

/// Everything the home page shows, worked out so the view has nothing left to decide.
public struct HomeContent: Sendable, Equatable {
    public var triggerLabel: String
    public var subtitle: String
    public var mode: PolishMode
    public var autoSend: Bool
    public var problems: [HomeProblem]
    public var summaryLine: String?
    public var recent: RecentList

    public static let recentCount = 5

    public static func make(
        settings: AppSettings, problems: [Problem], history: HistoryLoad, now: Date = Date(), calendar: Calendar = .current
    ) -> HomeContent {
        let hold = settings.hotkey.mode == .hold
        let subtitle =
            (hold ? "松开就结束。" : "再按一次结束，Esc 取消。")
            + (settings.output.mode == .raw ? "说的话会" : "整理好的话会") + "\(settings.output.autoSend ? "发" : "粘贴")到你正在用的输入框。"
        // The same rule as the menu bar dot: a switched-off notification permission is not worth a bar.
        let shown = problems.filter(\.affectsUse).map {
            HomeProblem(id: $0.id, message: $0.message, buttonTitle: $0.buttonTitle, action: $0.action)
        }
        var summary: String?
        let recent: RecentList
        switch history {
        case .loading:
            recent = .loading
        case .failed(let reason):
            recent = .unreadable("读不到历史记录：\(reason)")
        case .loaded(let records, let week):
            summary = week.line
            let rows = RecordDisplay.withWords(records, limit: recentCount).compactMap { record -> RecentRow? in
                guard let id = record.id, let line = RecordDisplay.firstLine(of: record) else { return nil }
                let status = RecordDisplay.statusLabel(of: record)
                return RecentRow(
                    id: id, time: RecordDisplay.timeLabel(createdAt: record.createdAt, now: now, calendar: calendar),
                    firstLine: line, app: record.appName ?? "", status: status)
            }
            recent = rows.isEmpty ? .empty : .rows(rows)
        }
        return HomeContent(
            triggerLabel: settings.hotkey.trigger.label, subtitle: subtitle, mode: settings.output.mode,
            autoSend: settings.output.autoSend, problems: shown, summaryLine: summary, recent: recent)
    }
}
