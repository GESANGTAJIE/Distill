import Testing

@testable import DistillCore

/// Plan 0013: things that change while a dictation is under way are looked at again, and the user hears about it.
@MainActor @Suite struct DictationSecondLookTests {
    // MARK: The window changed during the delivery (N23)

    @Test func aHeldBackSendKeyIsSaidAndStoredAsPasted() async {
        let env = Env()
        env.settings.output.autoSend = true
        env.delivery.status = .pastedNotSent
        await env.startRecording()
        await env.finishAndWait()
        #expect(env.dictation.notice?.text == "整理完成，已粘贴，窗口变了，没有发送")
        #expect(env.dictation.notice?.icon == .warning)
        #expect(env.fakeHistory.record?.status == "pasted")
        #expect(env.diagnostics.records.first?.outcome == .pasted && env.diagnostics.records.first?.delivery == "pastedNotSent")
    }

    @Test func leavingDuringTheDeliveryIsSeenByItAndReported() async {
        let env = Env()
        let gate = Gate()
        env.delivery.gate = gate
        env.delivery.status = .copied
        await env.startRecording()
        env.send(.triggerDown)
        #expect(await gate.waitUntilEntered())
        env.dictation.userLeft(.lock)
        await gate.release()
        await env.dictation.drain()
        #expect(env.delivery.stillHere == false)
        #expect(env.feedback.notifications.map(\.title) == ["锁屏前说的话已复制"])
        #expect(env.diagnostics.records.first?.away == "lock")
    }

    @Test func stayingIsSeenToo() async {
        let env = Env()
        await env.startRecording()
        await env.finishAndWait()
        #expect(env.delivery.stillHere == true && env.diagnostics.records.first?.away == nil)
    }

    // MARK: The microphone went away (N22)

    @Test func anotherMicrophoneThanBeforeIsNamed() async {
        let env = Env()
        await env.startRecording()
        env.dictation.tick()
        #expect(env.dictation.hint == nil)
        env.recorder.deviceName = "MacBook Pro麦克风"
        env.dictation.tick()
        #expect(env.dictation.hint == "麦克风已换成 MacBook Pro麦克风")
        env.clock.advance(3)
        env.dictation.tick()
        #expect(env.dictation.hint == nil)  // said once
    }

    @Test func aMicrophoneTheUserPickedIsNotReportedAsAChange() async {
        let env = Env()
        await env.startRecording()
        env.recorder.deviceName = "Blue Yeti USB"
        await env.dictation.switchMicrophone(to: "yeti")
        env.dictation.tick()
        #expect(env.dictation.hint == nil && env.dictation.showsMicrophoneName)
    }
}
