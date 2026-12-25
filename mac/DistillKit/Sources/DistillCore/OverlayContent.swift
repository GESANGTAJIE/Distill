import Foundation

/// What the overlay draws for one moment. Rows follow docs/mac-app/design.md section 3.
public struct OverlayContent: Sendable, Equatable {
    public enum Graphic: Sendable, Equatable {
        /// Moving bars, the newest one orange.
        case waveform
        /// The bars lying flat: opening the microphone, or hearing nothing.
        case flatLine
        /// The bars curled into a ring that keeps spinning.
        case ring
        /// The ring closed around a check mark.
        case done
        case copy, warning, cancel
    }

    public enum ActionKind: Sendable, Equatable {
        case recover, checkMicrophone, openMicrophoneSettings, openSpeechModel, switchMicrophone
        /// Opens the main window on this record of the history.
        case view(recordID: Int64)
    }

    public struct ActionButton: Sendable, Equatable {
        public var kind: ActionKind
        public var title: String
    }

    public var graphic: Graphic
    /// Empty while the overlay is quiet.
    public var text: String
    public var time: String?
    public var action: ActionButton?
    public var showsCancel: Bool
    public var showsFinish: Bool
    public var cancelHelp = "取消（Esc）"
    public var finishHelp: String
    /// Long organizing: only the ring and the seconds, until the pointer comes over.
    public var isQuiet = false
}

/// Everything the content depends on. Plain values, so the table can be tested without a state machine.
public struct OverlayInput: Sendable, Equatable {
    public var phase: DictationPhase
    public var target: AppInfo?
    public var notice: Notice?
    public var hint: String?
    public var isSilent: Bool
    public var isFaint: Bool
    public var isReopening: Bool
    public var showsMicrophoneName: Bool
    public var phaseStartedAt: TimeInterval
    public var now: TimeInterval
    /// The recorder's time since it opened.
    public var elapsed: TimeInterval
    public var deviceName: String
    public var maxSeconds: Double
    public var triggerLabel: String
    public var isHovering: Bool
    /// The model service state while organizing is known to fail; `.unknown` shows nothing.
    public var llmHealth: LLMHealth

    public init(
        phase: DictationPhase, target: AppInfo? = nil, notice: Notice? = nil, hint: String? = nil, isSilent: Bool = false,
        isFaint: Bool = false, isReopening: Bool = false, showsMicrophoneName: Bool = false, phaseStartedAt: TimeInterval = 0,
        now: TimeInterval = 0, elapsed: TimeInterval = 0, deviceName: String = "", maxSeconds: Double = 300, triggerLabel: String = "右⌥",
        isHovering: Bool = false, llmHealth: LLMHealth = .unknown
    ) {
        self.phase = phase
        self.target = target
        self.notice = notice
        self.hint = hint
        self.isSilent = isSilent
        self.isFaint = isFaint
        self.isReopening = isReopening
        self.showsMicrophoneName = showsMicrophoneName
        self.phaseStartedAt = phaseStartedAt
        self.now = now
        self.elapsed = elapsed
        self.deviceName = deviceName
        self.maxSeconds = maxSeconds
        self.triggerLabel = triggerLabel
        self.isHovering = isHovering
        self.llmHealth = llmHealth
    }

    @MainActor
    public init(
        _ dictation: Dictation, now: TimeInterval, elapsed: TimeInterval, deviceName: String, maxSeconds: Double,
        triggerLabel: String, isHovering: Bool
    ) {
        self.init(
            phase: dictation.phase, target: dictation.target, notice: dictation.notice, hint: dictation.hint,
            isSilent: dictation.isSilent, isFaint: dictation.isFaint, isReopening: dictation.isReopening,
            showsMicrophoneName: dictation.showsMicrophoneName,
            phaseStartedAt: dictation.phaseStartedAt, now: now, elapsed: elapsed, deviceName: deviceName,
            maxSeconds: maxSeconds, triggerLabel: triggerLabel, isHovering: isHovering,
            llmHealth: dictation.organizingWillFail ? dictation.llmHealth : .unknown)
    }
}

extension OverlayContent {
    public static let quietAfterSeconds: TimeInterval = 6
    /// The countdown starts this many seconds before the limit.
    public static let countdownSeconds: TimeInterval = 30

    public static func clock(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds))
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }

    /// nil: nothing to show, the overlay is hidden.
    public static func make(_ input: OverlayInput) -> OverlayContent? {
        let content: OverlayContent
        switch input.phase {
        case .idle:
            guard let notice = input.notice else { return nil }
            return result(of: notice)
        case .starting:
            content = OverlayContent(
                graphic: .flatLine, text: "正在打开麦克风", time: nil, action: nil, showsCancel: true, showsFinish: false,
                finishHelp: "")
        case .recording:
            content = recording(input)
        case .transcribing:
            content = OverlayContent(
                graphic: .ring, text: "识别中", time: nil, action: nil, showsCancel: true, showsFinish: false, finishHelp: "")
        case .organizing:
            content = organizing(input)
        }
        var shown = content
        // A hint shows over the usual text for its three seconds.
        if let hint = input.hint { shown.text = hint }
        return shown
    }

    private static func result(of notice: Notice) -> OverlayContent {
        let graphic: Graphic =
            switch notice.icon {
            case .success: .done
            case .copy: .copy
            case .warning: .warning
            case .cancel: .cancel
            }
        let action: ActionButton? =
            switch notice.action {
            case .recover: ActionButton(kind: .recover, title: "恢复")
            case .checkMicrophone: ActionButton(kind: .checkMicrophone, title: "查麦克风")
            case .openMicrophoneSettings: ActionButton(kind: .openMicrophoneSettings, title: "去打开")
            case .openSpeechModel: ActionButton(kind: .openSpeechModel, title: "去下载")
            case .view(let recordID): ActionButton(kind: .view(recordID: recordID), title: "查看")
            case nil: nil
            }
        return OverlayContent(
            graphic: graphic, text: notice.text, time: nil, action: action, showsCancel: false, showsFinish: false,
            finishHelp: "")
    }

    private static func recording(_ input: OverlayInput) -> OverlayContent {
        let remaining = input.maxSeconds - input.elapsed
        var content = OverlayContent(
            graphic: .waveform, text: "", time: clock(input.elapsed), action: nil, showsCancel: true, showsFinish: true,
            finishHelp: "结束（\(input.triggerLabel)）")
        let app = input.target.map(\.name).flatMap { $0.isEmpty ? nil : $0 }
        if input.isReopening {
            content.graphic = .flatLine
            content.text = "麦克风没反应，正在重开 · \(input.deviceName)"
            content.action = ActionButton(kind: .switchMicrophone, title: "换麦克风")
        } else if input.isSilent {
            content.graphic = .flatLine
            content.text = "没听到声音 · \(input.deviceName)"
            content.action = ActionButton(kind: .switchMicrophone, title: "换麦克风")
        } else if remaining <= countdownSeconds {
            content.text = "还能说 \(max(0, Int(remaining.rounded(.up)))) 秒"
        } else if input.isFaint {
            content.text = "声音偏小，靠近一点说 · \(input.deviceName)"
            content.action = ActionButton(kind: .switchMicrophone, title: "换麦克风")
        } else {
            let base: String =
                switch input.llmHealth {
                case .unreachable: "大模型没开，说完只粘贴原文"
                case .modelMissing: "找不到模型，说完只粘贴原文"
                case .unknown, .available: app.map { "发到 \($0)" } ?? "正在录音"
                }
            content.text = input.showsMicrophoneName ? "\(base) · \(input.deviceName)" : base
        }
        return content
    }

    private static func organizing(_ input: OverlayInput) -> OverlayContent {
        let waited = max(0, input.now - input.phaseStartedAt)
        let quiet = waited > quietAfterSeconds && !input.isHovering
        return OverlayContent(
            graphic: .ring, text: quiet ? "" : "整理中", time: "\(Int(waited)) 秒", action: nil, showsCancel: !quiet,
            showsFinish: false, finishHelp: "", isQuiet: quiet)
    }
}
