import Testing

@testable import DistillCore

/// Plan 0013: things that change while a dictation is under way are looked at again, and the user hears about it.
@MainActor @Suite struct DictationSecondLookTests {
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
