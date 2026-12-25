import Testing

@testable import DistillCore

/// One test per row of the table in docs/mac-app/design.md section 3.
@Suite struct OverlayContentTests {
    private let chat = AppInfo(name: "聊天", bundleID: "com.example.chat", pid: 1)

    private func make(_ phase: DictationPhase, configure: (inout OverlayInput) -> Void = { _ in }) -> OverlayContent? {
        var input = OverlayInput(phase: phase, target: chat, deviceName: "MacBook 麦克风")
        configure(&input)
        return OverlayContent.make(input)
    }

    private func shown(_ phase: DictationPhase, configure: (inout OverlayInput) -> Void = { _ in }) throws -> OverlayContent {
        let content = make(phase, configure: configure)
        return try #require(content)
    }

    // MARK: Hidden

    @Test func idleWithNothingToSayIsHidden() {
        #expect(make(.idle) == nil)
        #expect(make(.idle) { $0.hint = "x" } == nil)  // a hint belongs to a running phase
    }

    // MARK: Opening and recording

    @Test func openingTheMicrophone() throws {
        let c = try shown(.starting)
        #expect(c.graphic == .flatLine)
        #expect(c.text == "正在打开麦克风")
        #expect(c.time == nil)
        #expect(c.showsCancel && !c.showsFinish && c.action == nil)
    }

    @Test func recordingNamesTheAppAndForTwoSecondsTheMicrophone() throws {
        let first = try shown(.recording) {
            $0.showsMicrophoneName = true
            $0.elapsed = 1
        }
        #expect(first.graphic == .waveform)
        #expect(first.text == "发到 聊天 · MacBook 麦克风")
        let later = try shown(.recording) { $0.elapsed = 7 }
        #expect(later.text == "发到 聊天")
        #expect(later.time == "0:07")
        #expect(later.showsCancel && later.showsFinish && later.action == nil)
    }

    @Test func recordingWithoutATargetSaysSo() throws {
        let plain = try shown(.recording) { $0.target = nil }
        #expect(plain.text == "正在录音")
        let named = try shown(.recording) {
            $0.target = AppInfo(name: "", bundleID: "x", pid: 2)
            $0.showsMicrophoneName = true
        }
        #expect(named.text == "正在录音 · MacBook 麦克风")
    }

    @Test func theClockCountsMinutes() throws {
        #expect(try shown(.recording) { $0.elapsed = 65.9 }.time == "1:05")
        #expect(try shown(.recording) { $0.elapsed = 0 }.time == "0:00")
        #expect(OverlayContent.clock(600) == "10:00")
    }

    @Test func silenceShowsAFlatLineAndTheSwitchButton() throws {
        let c = try shown(.recording) {
            $0.isSilent = true
            $0.elapsed = 4
        }
        #expect(c.graphic == .flatLine)
        #expect(c.text == "没听到声音 · MacBook 麦克风")
        #expect(c.time == "0:04")
        #expect(c.action == OverlayContent.ActionButton(kind: .switchMicrophone, title: "换麦克风"))
        #expect(c.showsCancel && c.showsFinish)
    }

    @Test func aFaintVoiceKeepsTheWaveformAndYieldsToWorseProblems() throws {
        let c = try shown(.recording) { $0.isFaint = true; $0.llmHealth = .unreachable }
        #expect(c.graphic == .waveform && c.text == "声音偏小，靠近一点说 · MacBook 麦克风")
        #expect(c.action == OverlayContent.ActionButton(kind: .switchMicrophone, title: "换麦克风"))
        #expect(try shown(.recording) { $0.isFaint = true; $0.isSilent = true }.text == "没听到声音 · MacBook 麦克风")
        #expect(try shown(.recording) { $0.isFaint = true; $0.elapsed = 280 }.text == "还能说 20 秒")
    }

    @Test func noDataOutranksSilenceAndTheCountdown() throws {
        let c = try shown(.recording) {
            $0.isReopening = true
            $0.isSilent = true
            $0.elapsed = 280
        }
        #expect(c.graphic == .flatLine)
        #expect(c.text == "麦克风没反应，正在重开 · MacBook 麦克风")
        #expect(c.time == "4:40")
        #expect(c.action == OverlayContent.ActionButton(kind: .switchMicrophone, title: "换麦克风"))
        #expect(c.showsCancel && c.showsFinish)
    }

    @Test func thirtySecondsBeforeTheLimitTheCountdownStarts() throws {
        let before = try shown(.recording) { $0.elapsed = 269.9 }
        #expect(before.text == "发到 聊天")
        let at = try shown(.recording) { $0.elapsed = 270 }
        #expect(at.text == "还能说 30 秒")
        #expect(at.graphic == .waveform)
        let late = try shown(.recording) { $0.elapsed = 271.5 }
        #expect(late.text == "还能说 29 秒")
        #expect(late.time == "4:31")
        let over = try shown(.recording) { $0.elapsed = 301 }
        #expect(over.text == "还能说 0 秒")
    }

    @Test func aHintReplacesTheTextOnly() throws {
        let c = try shown(.recording) {
            $0.hint = "没换成，还在用 MacBook 麦克风"
            $0.elapsed = 9
        }
        #expect(c.text == "没换成，还在用 MacBook 麦克风")
        #expect(c.graphic == .waveform)
        #expect(c.time == "0:09")
        #expect(c.showsFinish)
    }

    @Test func tooltipsNameTheShortcuts() throws {
        let c = try shown(.recording) { $0.triggerLabel = "F13" }
        #expect(c.cancelHelp == "取消（Esc）")
        #expect(c.finishHelp == "结束（F13）")
    }

    // MARK: Processing

    @Test func transcribing() throws {
        let c = try shown(.transcribing)
        #expect(c.graphic == .ring)
        #expect(c.text == "识别中")
        #expect(c.time == nil)
        #expect(c.showsCancel && !c.showsFinish)
    }

    @Test func organizingCountsSeconds() throws {
        let c = try shown(.organizing) {
            $0.phaseStartedAt = 100
            $0.now = 105.4
        }
        #expect(c.graphic == .ring)
        #expect(c.text == "整理中")
        #expect(c.time == "5 秒")
        #expect(c.showsCancel && !c.isQuiet)
    }

    @Test func organizingForLongGoesQuietUntilHovered() throws {
        let quiet = try shown(.organizing) {
            $0.phaseStartedAt = 100
            $0.now = 112
        }
        #expect(quiet.isQuiet && quiet.text.isEmpty && !quiet.showsCancel)
        #expect(quiet.time == "12 秒" && quiet.graphic == .ring)
        let hovered = try shown(.organizing) {
            $0.phaseStartedAt = 100
            $0.now = 112
            $0.isHovering = true
        }
        #expect(!hovered.isQuiet && hovered.text == "整理中" && hovered.showsCancel)
        // Exactly 6 seconds is not yet "over 6 seconds".
        let edge = try shown(.organizing) {
            $0.phaseStartedAt = 100
            $0.now = 106
        }
        #expect(!edge.isQuiet)
    }

    @Test func aHintWhileOrganizingKeepsTheRing() throws {
        let c = try shown(.organizing) {
            $0.hint = "上一段还在整理"
            $0.phaseStartedAt = 0
            $0.now = 3
        }
        #expect(c.text == "上一段还在整理")
        #expect(c.graphic == .ring)
        #expect(c.time == "3 秒")
        #expect(c.showsCancel)
    }

    // MARK: Results

    private func idle(_ notice: Notice) throws -> OverlayContent { try shown(.idle) { $0.notice = notice } }

    @Test func deliveredShowsTheClosedRing() throws {
        let sent = try idle(.sent(to: "聊天", polished: true))
        #expect(sent.graphic == .done)
        #expect(sent.text == "整理完成，已发送到 聊天")
        #expect(sent.time == nil && sent.action == nil && !sent.showsCancel && !sent.showsFinish)
        #expect(try idle(.pasted(to: "备忘录", polished: true)).text == "整理完成，已粘贴到 备忘录")
        #expect(try idle(.pastedInTerminal(polished: true)).text == "整理完成，已粘贴，终端里不自动发送")
        #expect(try idle(.sent(to: "聊天", polished: false)).text == "已发送到 聊天")  // raw mode: only the second half
    }

    @Test func copiedShowsTheCopyIcon() throws {
        let c = try idle(.copied(polished: true))
        #expect(c.graphic == .copy)
        #expect(c.text == "整理完成，已复制，按 ⌘V 粘贴")
    }

    @Test func failuresShowTheWarning() throws {
        let cases: [(Notice, String)] = [
            (.fallbackPasted, "整理失败，已粘贴原文，没有发送"),
            (.fallbackCopied, "整理失败，原文已复制，按 ⌘V 粘贴"),
            (.noText, "没识别到内容，没有发送"),
            (.recognitionFailed, "识别出错，没有发送"),
            (.tooShort, "太短了，没有录上"),
        ]
        for (notice, text) in cases {
            let c = try idle(notice)
            #expect(c.graphic == .warning && c.text == text)
            #expect(c.action == nil, "no record to show: \(text)")
        }
    }

    @Test func viewButtonOpensTheRecord() throws {
        for (notice, text) in [
            (Notice.backgroundSound(recordID: 5), "没听清，没有发送。原文在历史里"),
            (.clipboardFailed(recordID: 5), "出错了，没有发送。文字在历史里"),
        ] {
            let c = try idle(notice)
            #expect(c.graphic == .warning && c.text == text)
            #expect(c.action == OverlayContent.ActionButton(kind: .view(recordID: 5), title: "查看"))
        }
        // Without a record in the history there is nothing to open, and the text does not promise one.
        #expect(try idle(.backgroundSound(recordID: nil)).action == nil)
        #expect(try idle(.clipboardFailed(recordID: nil)).action == nil)
    }

    @Test func buttonsOnNotices() throws {
        let noSignal = try idle(.noSignal)
        #expect(noSignal.text == "没录到声音，没有发送")
        #expect(noSignal.action == OverlayContent.ActionButton(kind: .checkMicrophone, title: "查麦克风"))
        let afterSilence = try idle(.noTextAfterSilence)
        #expect(afterSilence.text == "没识别到内容，没有发送")
        #expect(afterSilence.action == OverlayContent.ActionButton(kind: .checkMicrophone, title: "查麦克风"))
        #expect(try idle(.microphoneFailed).action?.kind == .checkMicrophone)
        #expect(try idle(.microphoneFailed).text == "麦克风打不开，没有录上")
        let denied = try idle(.microphoneDenied)
        #expect(denied.text == "没有麦克风权限")
        #expect(denied.action == OverlayContent.ActionButton(kind: .openMicrophoneSettings, title: "去打开"))
        let missing = try idle(.speechModelMissing)
        #expect(missing.graphic == .warning && missing.text == "语音模型还没装好，没有录音")
        #expect(missing.action == OverlayContent.ActionButton(kind: .openSpeechModel, title: "去下载"))
        #expect(try idle(.speechModelUnusable).text == "语音模型不能用，没有录音")
    }

    @Test func cancelled() throws {
        let plain = try idle(.cancelled(canRecover: false))
        #expect(plain.graphic == .cancel && plain.text == "已取消" && plain.action == nil)
        let recoverable = try idle(.cancelled(canRecover: true))
        #expect(recoverable.action == OverlayContent.ActionButton(kind: .recover, title: "恢复"))
    }
}
