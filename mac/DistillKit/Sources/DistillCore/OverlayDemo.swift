import Foundation

/// One moment of the overlay, with sample data, for the demo and its exported pictures.
public struct OverlayDemoState: Sendable, Equatable {
    /// Short English name for the picture's file name.
    public var slug: String
    public var input: OverlayInput
}

/// Every state the overlay can show, in the order of the table in docs/mac-app/design.md section 3. Sample data only.
public enum OverlayDemo {
    private static let chat = AppInfo(name: "聊天", bundleID: "com.example.chat", pid: 1)
    private static let microphone = "MacBook Pro 麦克风"

    private static func running(_ phase: DictationPhase, _ change: (inout OverlayInput) -> Void = { _ in }) -> OverlayInput {
        var input = OverlayInput(phase: phase, target: chat, now: 100, elapsed: 7, deviceName: microphone, triggerLabel: "右⌥")
        change(&input)
        return input
    }

    private static func notice(_ notice: Notice) -> OverlayInput {
        OverlayInput(phase: .idle, target: chat, notice: notice, deviceName: microphone)
    }

    public static let states: [OverlayDemoState] =
        [
            ("opening-microphone", running(.starting)),
            ("recording-microphone-name", running(.recording) { $0.showsMicrophoneName = true; $0.elapsed = 1 }),
            ("recording", running(.recording)),
            ("recording-model-off", running(.recording) { $0.llmHealth = .unreachable }),
            ("recording-model-missing", running(.recording) { $0.llmHealth = .modelMissing("qwen2.5:7b") }),
            ("no-sound-heard", running(.recording) { $0.isSilent = true }),
            ("voice-too-quiet", running(.recording) { $0.isFaint = true }),
            ("microphone-not-responding", running(.recording) { $0.isReopening = true }),
            ("recording-countdown", running(.recording) { $0.elapsed = 272; $0.maxSeconds = 300 }),
            ("recognizing", running(.transcribing)),
            ("organizing", running(.organizing) { $0.phaseStartedAt = 97 }),
            ("organizing-quiet", running(.organizing) { $0.phaseStartedAt = 88 }),
            ("organizing-quiet-hovered", running(.organizing) { $0.phaseStartedAt = 88; $0.isHovering = true }),
            ("hint-switch-failed", running(.recording) { $0.hint = "没换成，还在用 \(microphone)" }),
            ("hint-microphone-changed", running(.recording) { $0.hint = "麦克风已换成 \(microphone)" }),
            ("hint-microphone-missing", running(.recording) { $0.hint = "Wireless Mic Rx 没接上，在用 \(microphone)" }),
            ("hint-still-organizing", running(.organizing) { $0.phaseStartedAt = 97; $0.hint = "上一段还在整理" }),
            ("sent", notice(.sent(to: "聊天", polished: true))),
            ("sent-raw", notice(.sent(to: "聊天", polished: false))),
            ("pasted", notice(.pasted(to: "备忘录", polished: true))),
            ("pasted-terminal", notice(.pastedInTerminal(polished: true))),
            ("pasted-not-sent", notice(.pastedNotSent(polished: true))),
            ("copied", notice(.copied(polished: true))),
            ("organizing-failed-pasted", notice(.fallbackPasted)),
            ("organizing-failed-copied", notice(.fallbackCopied)),
            ("model-off-pasted", notice(.llmOffPasted)),
            ("model-off-copied", notice(.llmOffCopied)),
            ("no-signal", notice(.noSignal)),
            ("no-text", notice(.noText)),
            ("no-text-after-silence", notice(.noTextAfterSilence)),
            ("recognition-failed", notice(.recognitionFailed)),
            ("background-sound", notice(.backgroundSound(recordID: 1))),
            ("too-short", notice(.tooShort)),
            ("microphone-denied", notice(.microphoneDenied)),
            ("speech-model-missing", notice(.speechModelMissing)),
            ("speech-model-unusable", notice(.speechModelUnusable)),
            ("microphone-failed", notice(.microphoneFailed)),
            ("microphone-stopped", notice(.microphoneStopped)),
            ("clipboard-failed", notice(.clipboardFailed(recordID: 1))),
            ("cancelled", notice(.cancelled(canRecover: false))),
            ("cancelled-recoverable", notice(.cancelled(canRecover: true))),
        ].map { OverlayDemoState(slug: $0.0, input: $0.1) }
}
