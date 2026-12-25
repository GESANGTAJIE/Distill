import Foundation

/// A result message on the overlay: wording, button and time on screen, from docs/mac-app/design.md section 3.
public struct Notice: Sendable, Equatable {
    public enum Icon: Sendable, Equatable { case success, copy, warning, cancel }

    public enum Action: Sendable, Equatable {
        case recover
        case checkMicrophone
        case openMicrophoneSettings
        /// The speech model step of the first-run guide.
        case openSpeechModel
        case view(recordID: Int64)
    }

    public var icon: Icon
    public var text: String
    public var action: Action?
    public var seconds: TimeInterval

    // MARK: Delivered

    private static func prefix(_ polished: Bool) -> String { polished ? "整理完成，" : "" }

    private static func delivered(_ verb: String, to app: String?, polished: Bool) -> Notice {
        let target = app.flatMap { $0.isEmpty ? nil : "到 \($0)" } ?? ""
        return Notice(icon: .success, text: prefix(polished) + verb + target, action: nil, seconds: 1.5)
    }

    /// `polished` is true only when the model was used and did not fall back.
    public static func sent(to app: String?, polished: Bool) -> Notice { delivered("已发送", to: app, polished: polished) }
    public static func pasted(to app: String?, polished: Bool) -> Notice { delivered("已粘贴", to: app, polished: polished) }

    public static func pastedInTerminal(polished: Bool) -> Notice {
        Notice(icon: .success, text: prefix(polished) + "已粘贴，终端里不自动发送", action: nil, seconds: 3)
    }

    /// The send key was held back (N23).
    public static func pastedNotSent(polished: Bool) -> Notice {
        Notice(icon: .warning, text: prefix(polished) + "已粘贴，窗口变了，没有发送", action: nil, seconds: 4)
    }

    public static func copied(polished: Bool) -> Notice {
        Notice(icon: .copy, text: prefix(polished) + "已复制，按 ⌘V 粘贴", action: nil, seconds: 3)
    }

    public static let fallbackPasted = Notice(icon: .warning, text: "整理失败，已粘贴原文，没有发送", action: nil, seconds: 4)
    public static let fallbackCopied = Notice(icon: .warning, text: "整理失败，原文已复制，按 ⌘V 粘贴", action: nil, seconds: 4)
    /// The fallback when the model service cannot be reached.
    public static let llmOffPasted = Notice(icon: .warning, text: "大模型没开，已粘贴原文，没有发送", action: nil, seconds: 4)
    public static let llmOffCopied = Notice(icon: .warning, text: "大模型没开，原文已复制，按 ⌘V 粘贴", action: nil, seconds: 4)

    // MARK: Nothing delivered

    public static let noSignal = Notice(icon: .warning, text: "没录到声音，没有发送", action: .checkMicrophone, seconds: 6)
    public static let noText = Notice(icon: .warning, text: "没识别到内容，没有发送", action: nil, seconds: 3)
    /// "没听到声音" was shown during the recording: same words, plus the way to the microphone.
    public static let noTextAfterSilence = Notice(icon: .warning, text: "没识别到内容，没有发送", action: .checkMicrophone, seconds: 6)
    public static let recognitionFailed = Notice(icon: .warning, text: "识别出错，没有发送", action: nil, seconds: 4)
    public static let tooShort = Notice(icon: .warning, text: "太短了，没有录上", action: nil, seconds: 3)
    public static let microphoneDenied = Notice(icon: .warning, text: "没有麦克风权限", action: .openMicrophoneSettings, seconds: 6)
    public static let microphoneStopped = Notice(icon: .warning, text: "麦克风停止工作，没有发送", action: .checkMicrophone, seconds: 6)
    public static let microphoneFailed = Notice(icon: .warning, text: "麦克风打不开，没有录上", action: .checkMicrophone, seconds: 6)

    /// Recording is refused before the microphone opens (N17).
    public static let speechModelMissing = Notice(icon: .warning, text: "语音模型还没装好，没有录音", action: .openSpeechModel, seconds: 6)
    public static let speechModelUnusable = Notice(icon: .warning, text: "语音模型不能用，没有录音", action: .openSpeechModel, seconds: 6)

    /// The "view" button and "in the history" wording only appear when the text really is in the history.
    public static func backgroundSound(recordID: Int64?) -> Notice {
        guard let recordID else { return Notice(icon: .warning, text: "没听清，没有发送", action: nil, seconds: 6) }
        return Notice(icon: .warning, text: "没听清，没有发送。原文在历史里", action: .view(recordID: recordID), seconds: 6)
    }

    public static func clipboardFailed(recordID: Int64?) -> Notice {
        guard let recordID else { return Notice(icon: .warning, text: "出错了，没有发送", action: nil, seconds: 4) }
        return Notice(icon: .warning, text: "出错了，没有发送。文字在历史里", action: .view(recordID: recordID), seconds: 6)
    }

    public static func cancelled(canRecover: Bool) -> Notice {
        Notice(icon: .cancel, text: "已取消", action: canRecover ? .recover : nil, seconds: canRecover ? 6 : 1.5)
    }
}
