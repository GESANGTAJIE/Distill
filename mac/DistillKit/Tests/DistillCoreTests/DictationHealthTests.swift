import Foundation
import Testing

@testable import DistillCore

/// The model service check and what it changes on screen (plan 0007, R2).
@MainActor @Suite struct DictationHealthTests {
    private func overlayText(_ e: Env, elapsed: TimeInterval = 7) -> String? {
        let input = OverlayInput(
            e.dictation, now: e.clock.time, elapsed: elapsed, deviceName: "内置麦克风", maxSeconds: 300, triggerLabel: "右⌥",
            isHovering: false)
        return OverlayContent.make(input)?.text
    }

    @Test func aCheckThatNeverReturnsDoesNotDelayRecordingOrProcessing() async {
        let e = Env()
        let gate = Gate()
        e.health.set { $0.gate = gate }
        await e.startRecording()
        #expect(await gate.waitUntilEntered())
        #expect(e.dictation.phase == .recording)
        #expect(e.dictation.llmHealth == .unknown)
        await e.finishAndWait()
        #expect(e.delivery.calls.count == 1)
        await gate.release()
    }

    @Test func theLastKnownStateStaysUntilTheNewAnswerArrives() async {
        let e = Env()
        e.health.set { $0.result = .unreachable }
        e.dictation.refreshLLMHealth()
        await e.pump()
        #expect(e.dictation.llmHealth == .unreachable)
        let gate = Gate()
        e.health.set {
            $0.gate = gate
            $0.result = .available
        }
        await e.startRecording()
        #expect(await gate.waitUntilEntered())
        #expect(e.dictation.llmHealth == .unreachable)
        await gate.release()
        await e.pump()
        #expect(e.dictation.llmHealth == .available)
    }

    @Test func aSlowOldAnswerCannotOverwriteANewerOne() async {
        let e = Env()
        let gate = Gate()
        e.health.set {
            $0.gate = gate
            $0.result = .unreachable
        }
        e.dictation.refreshLLMHealth()
        #expect(await gate.waitUntilEntered())
        e.health.set {
            $0.gate = nil
            $0.result = .available
        }
        e.dictation.refreshLLMHealth()
        await e.pump()
        #expect(e.dictation.llmHealth == .available)
        await gate.release()
        await e.pump()
        #expect(e.dictation.llmHealth == .available)
    }

    @Test func rawModeSkipsTheCheckAndReportsNoProblem() async {
        let e = Env()
        e.settings.output.mode = .raw
        e.health.set { $0.result = .unreachable }
        e.dictation.refreshLLMHealth()
        await e.startRecording()
        await e.pump()
        #expect(e.health.checks == 0)
        #expect(e.dictation.llmHealth == .unknown && !e.dictation.organizingWillFail)
    }

    @Test func aPerAppRawOverrideIsHonouredAtRecordingStart() async {
        let e = Env()
        e.settings.apps["com.example.chat"] = AppOverride(mode: .raw)
        await e.startRecording()
        #expect(e.health.checks == 0)
    }

    @Test func aKnownProblemChangesTheRecordingTextButNotTheOtherRows() async {
        let e = Env()
        e.health.set { $0.result = .unreachable }
        e.dictation.refreshLLMHealth()
        await e.pump()
        await e.startRecording()
        e.clock.advance(3)
        e.dictation.tick()
        #expect(overlayText(e) == "大模型没开，说完只粘贴原文")
        #expect(overlayText(e, elapsed: 280) == "还能说 20 秒")
        e.settings.output.mode = .raw
        #expect(overlayText(e) == "发到 Chat")
    }

    @Test func theMicrophoneNameSuffixStillShowsForTwoSeconds() async {
        let e = Env()
        e.health.set { $0.result = .unreachable }
        e.dictation.refreshLLMHealth()
        await e.pump()
        await e.startRecording()
        #expect(overlayText(e, elapsed: 1) == "大模型没开，说完只粘贴原文 · 内置麦克风")
    }

    // MARK: Fallback wording

    private func fallback(kind: LLMError.Kind, status: DeliveryStatus) async -> Env {
        let e = Env()
        e.polisher.set {
            $0.failure = "出错了"
            $0.failureKind = kind
        }
        e.delivery.status = status
        await e.startRecording()
        await e.finishAndWait()
        return e
    }

    @Test func unreachableFallbackSaysTheModelIsOff() async {
        let pasted = await fallback(kind: .connection, status: .pasted)
        #expect(pasted.dictation.notice == .llmOffPasted)
        #expect(pasted.feedback.notifications.first?.title == "大模型没开，已粘贴原文，没有发送")
        #expect(pasted.dictation.llmHealth == .unreachable)
        let copied = await fallback(kind: .connection, status: .copied)
        #expect(copied.dictation.notice == .llmOffCopied)
        #expect(copied.feedback.notifications.first?.title == "大模型没开，原文已复制，按 ⌘V 粘贴")
    }

    @Test func everyOtherFailureKeepsTheOldWording() async {
        for kind in [LLMError.Kind.timeout, .http, .noModel, .other] {
            let pasted = await fallback(kind: kind, status: .pasted)
            #expect(pasted.dictation.notice == .fallbackPasted, "\(kind)")
            let copied = await fallback(kind: kind, status: .copied)
            #expect(copied.dictation.notice == .fallbackCopied, "\(kind)")
        }
    }

    @Test func aSuccessfulPolishMarksTheServiceAvailable() async {
        let e = Env()
        e.health.set { $0.result = .unreachable }
        e.dictation.refreshLLMHealth()
        await e.pump()
        e.health.set { $0.gate = Gate() }  // later checks never answer
        await e.startRecording()
        await e.finishAndWait()
        #expect(e.dictation.llmHealth == .available)
    }

    // MARK: Recovery, timeouts, raw at recording start

    @Test func aKnownProblemIsRecheckedByItselfUntilItIsGone() async {
        let e = Env(recheckInterval: .milliseconds(20))
        e.health.set { $0.result = .unreachable }
        e.dictation.refreshLLMHealth()
        await e.pump()
        #expect(e.dictation.llmHealth == .unreachable)
        e.health.set { $0.result = .available }
        for _ in 0..<200 where e.dictation.llmHealth != .available { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(e.dictation.llmHealth == .available)
        // Fine again: no more checks.
        try? await Task.sleep(for: .milliseconds(100))
        let checks = e.health.checks
        try? await Task.sleep(for: .milliseconds(150))
        #expect(e.health.checks == checks)
    }

    @Test func nothingIsRecheckedWhileFineOrUnknown() async {
        let e = Env(recheckInterval: .milliseconds(20))
        e.dictation.refreshLLMHealth()
        await e.pump()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(e.health.checks == 1)
    }

    @Test func noRecheckWhileADictationIsRunning() async {
        let e = Env(recheckInterval: .milliseconds(20))
        e.health.set { $0.result = .unreachable }
        e.dictation.refreshLLMHealth()
        await e.pump()
        await e.startRecording()
        let before = e.health.checks
        try? await Task.sleep(for: .milliseconds(150))
        #expect(e.health.checks == before)
    }

    @Test func noAnswerKeepsTheKnownState() async {
        let e = Env()
        e.health.set { $0.result = .modelMissing("m") }
        e.dictation.refreshLLMHealth()
        await e.pump()
        e.health.set { $0.result = .unknown }
        e.dictation.refreshLLMHealth()
        await e.pump()
        #expect(e.dictation.llmHealth == .modelMissing("m"))
    }

    @Test func aMissingModelHasItsOwnRecordingText() async {
        let e = Env()
        e.health.set { $0.result = .modelMissing("qwen2.5:7b") }
        e.dictation.refreshLLMHealth()
        await e.pump()
        await e.startRecording()
        e.clock.advance(3)
        e.dictation.tick()
        #expect(overlayText(e) == "找不到模型，说完只粘贴原文")
    }

    @Test func aRawTargetAtRecordingStartLeavesTheKnownStateAlone() async {
        let e = Env()
        e.health.set { $0.result = .unreachable }
        e.dictation.refreshLLMHealth()
        await e.pump()
        e.settings.apps["com.example.chat"] = AppOverride(mode: .raw)
        let checks = e.health.checks
        await e.startRecording()
        #expect(e.health.checks == checks && e.dictation.llmHealth == .unreachable)
        // The menu or launch with a raw default mode does reset it.
        e.settings.output.mode = .raw
        e.dictation.refreshLLMHealth()
        #expect(e.dictation.llmHealth == .unknown)
    }

    @Test func theRecheckAsksTheMenuQuestionNotTheLastTargets() async {
        let e = Env(recheckInterval: .milliseconds(20))
        e.settings.apps["com.example.chat"] = AppOverride(mode: .raw)
        e.health.set { $0.result = .unreachable }
        e.dictation.refreshLLMHealth()
        await e.pump()
        await e.startRecording()  // target is the raw app; the known state stays
        e.send(.escape)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(e.dictation.llmHealth == .unreachable)
    }
}
