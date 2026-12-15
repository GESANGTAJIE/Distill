import Foundation

/// One line of the history list.
public struct HistoryRow: Sendable, Equatable, Identifiable {
    public var id: Int64
    /// The first line of the words, or the state in words when the record has none.
    public var title: String
    /// The title is the state, not words: drawn in the secondary colour.
    public var isPlaceholder: Bool
    /// Empty when the app is unknown.
    public var app: String
    public var time: String
}

/// The rows of one day under its heading.
public struct HistorySection: Sendable, Equatable, Identifiable {
    public var title: String
    public var rows: [HistoryRow]
    /// The first row's id: always unique, where a heading may repeat (two unreadable-time groups).
    public var id: Int64 { rows.first?.id ?? 0 }
}

/// What the left panel of the history page shows, worked out so the view has nothing left to decide.
public enum HistoryListContent: Sendable, Equatable {
    /// Not asked yet: no words about it, so "还没有记录" does not flash first.
    case loading
    /// The database cannot be read; not the same as having no records.
    case unreadable(String)
    case noRecords
    case noMatches(String)
    case sections([HistorySection])

    public static func make(
        load: HistoryPageModel.Load, records: [HistoryRecord], query: String, now: Date = Date(), calendar: Calendar = .current
    ) -> HistoryListContent {
        switch load {
        case .loading: return .loading
        case .failed(let reason): return .unreadable("读不到历史记录：\(reason)")
        case .loaded: break
        }
        let rows: [(day: String, row: HistoryRow)] = records.compactMap { record in
            guard let id = record.id else { return nil }
            let words = RecordDisplay.firstLine(of: record)
            let row = HistoryRow(
                id: id, title: words ?? RecordDisplay.statusLabel(of: record), isPlaceholder: words == nil,
                app: record.appName ?? "", time: RecordDisplay.clock(createdAt: record.createdAt, calendar: calendar))
            let day = RecordDisplay.dayTitle(createdAt: record.createdAt, now: now, calendar: calendar)
            return (day.isEmpty ? "时间未知" : day, row)
        }
        if rows.isEmpty {
            let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return words.isEmpty ? .noRecords : .noMatches(words)
        }
        var sections: [HistorySection] = []
        for (day, row) in rows {
            if sections.last?.title == day { sections[sections.count - 1].rows.append(row) } else { sections.append(HistorySection(title: day, rows: [row])) }
        }
        return .sections(sections)
    }
}

/// What the right panel shows for the chosen record: the words, the facts and what each button may do.
public struct HistoryDetail: Sendable, Equatable {
    public enum Body: Sendable, Equatable {
        case text(String)
        /// A pyramid result of several lines: the first is the conclusion (bold, orange bar on its left).
        case conclusion(first: String, rest: String)
        /// The record has no words at all; the state is shown instead, in the secondary colour.
        case status(String)
    }

    public struct Fact: Sendable, Equatable {
        public var label: String
        public var value: String
    }

    /// A button: its words, whether it can be pressed, and why not.
    public struct Control: Sendable, Equatable {
        public var title: String
        public var isEnabled: Bool
        public var why: String?
    }

    public struct Playback: Sendable, Equatable {
        public var elapsed: TimeInterval
        public var duration: TimeInterval
    }

    /// What the page knows about the chosen record besides the record itself.
    public struct Input: Sendable, Equatable {
        public var record: HistoryRecord
        public var showsRaw = false
        public var hasAudio = false
        public var isRepolishing = false
        public var repolishFailure: String?
        public var playback: Playback?
        public var playbackError: String?
        /// The microphone is open: playing now would put the speaker's sound into the recording.
        public var isRecording = false

        public init(
            record: HistoryRecord, showsRaw: Bool = false, hasAudio: Bool = false, isRepolishing: Bool = false,
            repolishFailure: String? = nil, playback: Playback? = nil, playbackError: String? = nil, isRecording: Bool = false
        ) {
            self.isRecording = isRecording
            self.record = record
            self.showsRaw = showsRaw
            self.hasAudio = hasAudio
            self.isRepolishing = isRepolishing
            self.repolishFailure = repolishFailure
            self.playback = playback
            self.playbackError = playbackError
        }
    }

    public var id: Int64
    /// The polished result and the original can be switched; false when only one of them exists.
    public var hasTabs: Bool
    /// A plain "原文" label stands where the tabs would be: only when the one thing shown really is the original.
    public var showsOriginalLabel: Bool
    /// The original is on show: asked for, or the only thing there is.
    public var showsRaw: Bool
    public var body: Body
    /// What "copy" puts on the clipboard: the words on show.
    public var copyText: String
    public var facts: [Fact]
    public var copy: Control
    public var repolish: Control
    public var play: Control
    public var isPlaying: Bool
    public var delete: Control
    /// The mode of the record, checked in the re-polish menu.
    public var mode: PolishMode?
    /// Sentences above the buttons: why the last re-polish or the playback did not work.
    public var notices: [String]

    public static func modeName(_ raw: String) -> String {
        switch PolishMode(rawValue: raw) {
        case .pyramid: "金字塔整理"
        case .clean: "仅润色"
        case .raw: "原话直出"
        case nil: raw
        }
    }

    public static func make(_ input: Input) -> HistoryDetail {
        let record = input.record
        let hasFinal = !record.finalText.isEmpty
        let hasTabs = hasFinal && !record.rawText.isEmpty
        let showsRaw = (input.showsRaw && hasTabs) || !hasFinal
        let words = showsRaw ? record.rawText : record.finalText
        let body: Body
        if words.isEmpty {
            body = .status(RecordDisplay.statusLabel(of: record))
        } else if !showsRaw, record.mode == PolishMode.pyramid.rawValue, let split = conclusion(words) {
            body = .conclusion(first: split.first, rest: split.rest)
        } else {
            body = .text(words)
        }

        var facts = [Fact(label: "结果", value: RecordDisplay.statusLabel(of: record))]
        if let reason = record.error, !reason.isEmpty { facts.append(Fact(label: "原因", value: reason)) }
        if let app = record.appName, !app.isEmpty {
            facts.append(Fact(label: ["sent", "pasted"].contains(record.status) ? "发到" : "当时的 App", value: app))
        }
        facts.append(Fact(label: "模式", value: modeName(record.mode)))
        if let seconds = record.audioSeconds { facts.append(Fact(label: "时长", value: OverlayContent.clock(seconds))) }

        let processing = record.status == "processing"
        var repolish = Control(title: "重新整理", isEnabled: true, why: nil)
        if input.isRepolishing {
            repolish = Control(title: "正在整理…", isEnabled: false, why: "正在整理")
        } else if processing {
            repolish = Control(title: "重新整理", isEnabled: false, why: "还在处理，处理完才能重新整理")
        } else if record.rawText.isEmpty {
            repolish = Control(title: "重新整理", isEnabled: false, why: "没有原文可整理")
        }

        var play = Control(title: "播放录音", isEnabled: true, why: nil)
        if let playing = input.playback {
            play.title = "停止 \(OverlayContent.clock(playing.elapsed)) / \(OverlayContent.clock(playing.duration))"
        } else if input.isRecording {
            play = Control(title: "播放录音", isEnabled: false, why: "正在录音，说完再播放")
        } else if !input.hasAudio {
            play = Control(title: "没有录音", isEnabled: false, why: "录音没有保存，或已过期清理")
        }

        var notices: [String] = []
        if let failure = input.repolishFailure {
            notices.append("没有整理成功：\(failure)" + (hasFinal ? "。原来的结果还在" : ""))
        }
        if let failure = input.playbackError { notices.append("没法播放：\(failure)") }

        return HistoryDetail(
            id: record.id ?? 0, hasTabs: hasTabs, showsOriginalLabel: !hasTabs && !words.isEmpty, showsRaw: showsRaw, body: body, copyText: words,
            facts: facts,
            copy: words.isEmpty ? Control(title: "复制", isEnabled: false, why: "没有可复制的文字") : Control(title: "复制", isEnabled: true, why: nil),
            repolish: repolish, play: play, isPlaying: input.playback != nil,
            delete: processing
                ? Control(title: "删除", isEnabled: false, why: "还在处理，处理完才能删除")
                : Control(title: "删除", isEnabled: true, why: nil),
            mode: PolishMode(rawValue: record.mode), notices: notices)
    }

    /// The first line and the rest, when there is a rest; nil for a single line.
    static func conclusion(_ text: String) -> (first: String, rest: String)? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > 1 else { return nil }
        let rest = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .newlines)
        guard !rest.isEmpty else { return nil }
        return (String(lines[0]), rest)
    }
}

/// The bar under the list after a delete: how many are waiting, and which one was deleted last, so a second press of
/// delete on the record that moved into place cannot go unnoticed.
public struct UndoBarContent: Sendable, Equatable {
    public var title: String
    /// One line: the first line of the words, or the time and the state when there are none.
    public var detail: String
    /// The whole of it, for the tooltip.
    public var help: String

    /// `waiting` is in the order they were deleted; nil when nothing waits.
    public static func make(waiting: [HistoryRecord], calendar: Calendar = .current) -> UndoBarContent? {
        guard let last = waiting.last else { return nil }
        let prefix = waiting.count > 1 ? "最近一条：" : ""
        let words = RecordDisplay.text(of: last)
        let first: String
        let whole: String
        if let line = RecordDisplay.firstLine(of: last) {
            (first, whole) = (line, words)
        } else {
            let clock = RecordDisplay.clock(createdAt: last.createdAt, calendar: calendar)
            let state = RecordDisplay.statusLabel(of: last)
            first = clock.isEmpty ? state : "\(clock) \(state)"
            whole = first
        }
        return UndoBarContent(title: "已删除 \(waiting.count) 条", detail: prefix + first, help: prefix + whole)
    }
}
