import Foundation
import Testing

@testable import DistillCore

/// The microphone test of the settings page: its own recorder, ten seconds at most, and always let go.
@MainActor
@Suite struct MicTestTests {
    @MainActor private final class Fixture {
        var recorders: [FakeRecorder] = []
        var recording = false
        var setting = ""
        var level: Float = 0.3
        var held = false
        /// Long enough that a slow machine cannot end a test before the test has looked; the time-up tests shorten it.
        var limit: Duration = .seconds(30)
        lazy var test = MicTest(
            makeRecorder: { [unowned self] in
                let recorder = FakeRecorder()
                recorder.level = level
                recorder.holdStart = held
                recorders.append(recorder)
                return recorder
            }, isRecording: { [unowned self] in recording }, deviceSetting: { [unowned self] in setting }, limit: limit,
            tick: .milliseconds(10))

        /// Opened and not closed again.
        var open: [FakeRecorder] { recorders.filter { $0.startCalls > 0 && $0.cancelCalls + $0.stopCalls == 0 } }

        func wait(_ what: String = "", until condition: () -> Bool) async -> Bool {
            for _ in 0..<400 {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return condition()
        }
    }

    @Test func itListensOnARecorderOfItsOwnAndReportsWhatItHeard() async {
        let f = Fixture()
        f.test.start()
        #expect(f.test.state == .opening)
        #expect(await f.wait { f.test.state == .listening(device: "内置麦克风", heard: false) || f.test.state == .listening(device: "内置麦克风", heard: true) })
        #expect(await f.wait { f.test.state == .listening(device: "内置麦克风", heard: true) })
        #expect(f.test.level >= SilenceDetector.threshold)
        #expect(f.recorders.count == 1 && f.open.count == 1)
        f.test.toggle()
        #expect(f.test.state == .finished(device: "内置麦克风", heard: true))
        #expect(f.open.isEmpty && f.test.isIdle && f.test.level == 0)
    }

    @Test func aMicrophoneThatHearsNothingSaysSoWhenTheTimeIsUp() async {
        let f = Fixture()
        f.level = 0.005
        f.limit = .milliseconds(300)
        f.test.start()
        #expect(await f.wait { if case .finished = f.test.state { true } else { false } })
        #expect(f.test.state == .finished(device: "内置麦克风", heard: false))
        #expect(f.open.isEmpty, "the time is up, the microphone is let go")
        let content = MicTestContent.make(state: f.test.state, isRecording: false)
        #expect(content.text == "没听到声音。换一个麦克风，或检查它有没有静音" && !content.showsMeter && content.buttonTitle == "试一下")
    }

    @Test func theLimitIsTenSeconds() {
        #expect(MicTest.limit == .seconds(10))
    }

    @Test func aMicrophoneThatHearsEndsAfterTheLimitToo() async {
        let f = Fixture()
        f.limit = .milliseconds(300)
        f.test.start()
        #expect(await f.wait { if case .finished = f.test.state { true } else { false } })
        #expect(f.test.state == .finished(device: "内置麦克风", heard: true) && f.open.isEmpty)
    }

    @Test func leavingThePageClosingTheWindowOrQuittingLetsGoAtOnce() async {
        let f = Fixture()
        f.test.start()
        #expect(await f.wait { f.test.state.isRunning && f.test.level > 0 })
        f.test.cancel()  // what the page change, the window close and the quit all call
        #expect(f.test.state == .idle && f.open.isEmpty && f.test.isIdle)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(f.test.state == .idle, "nothing wakes up afterwards")
    }

    @Test func cancelWhileTheMicrophoneIsStillOpeningLeavesNothingOpen() async {
        let f = Fixture()
        f.held = true
        f.test.start()
        #expect(f.test.state == .opening)
        #expect(await f.wait { f.recorders.first?.pendingStarts == 1 })
        f.test.cancel()
        f.recorders.first?.releaseStart()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(f.test.state == .idle && f.open.isEmpty)
    }

    @Test func aDictationThatStartsStopsTheTestWithoutWaiting() async {
        let f = Fixture()
        f.test.start()
        #expect(await f.wait { f.test.state.isRunning && f.test.level > 0 })
        f.test.cancel()  // what the app calls the moment the phase changes
        #expect(f.open.isEmpty)
        // Even without that call, the test notices by itself within a few ticks.
        f.test.start()
        #expect(await f.wait { f.test.state.isRunning && f.test.level > 0 })
        f.recording = true
        #expect(await f.wait { f.test.state == .idle })
        #expect(f.open.isEmpty)
    }

    @Test func itIsRefusedWhileADictationHasTheMicrophone() {
        let f = Fixture()
        f.recording = true
        f.test.start()
        f.test.toggle()
        #expect(f.test.state == .idle && f.recorders.isEmpty)
        let content = MicTestContent.make(state: .idle, isRecording: true)
        #expect(content.text == "正在录音，说完再试" && !content.buttonEnabled && !content.showsMeter)
    }

    @Test func anotherMicrophoneChosenWhileListeningStartsAgainOnTheNewOne() async {
        let f = Fixture()
        f.test.start()
        #expect(await f.wait { f.test.state.isRunning && f.test.level > 0 })
        f.setting = "USB Mic"
        #expect(await f.wait { f.recorders.count == 2 })
        #expect(f.recorders[0].cancelCalls == 1, "the old one is let go")
        #expect(await f.wait { f.open.count == 1 && f.open.first === f.recorders[1] })
        f.test.cancel()
        #expect(f.open.isEmpty)
    }

    @Test func noPermissionIsSaidAndOffersTheSettings() async {
        let g = Fixture()
        g.test = MicTest(
            makeRecorder: {
                let recorder = FakeRecorder()
                recorder.startError = MicrophoneError.permissionDenied
                g.recorders.append(recorder)
                return recorder
            }, isRecording: { false }, deviceSetting: { "" })
        g.test.start()
        #expect(await g.wait { g.test.state == .failed(.permission) })
        let content = MicTestContent.make(state: g.test.state, isRecording: false)
        #expect(content.text == "没有麦克风权限" && content.settingsButton == "打开设置" && content.isProblem)
        #expect(g.open.isEmpty && g.test.isIdle)
    }

    @Test func aMicrophoneThatCannotOpenIsSaidAndLeftClosed() async {
        let g = Fixture()
        g.test = MicTest(
            makeRecorder: {
                let recorder = FakeRecorder()
                recorder.startError = MicrophoneError.unavailable
                g.recorders.append(recorder)
                return recorder
            }, isRecording: { false }, deviceSetting: { "" })
        g.test.start()
        #expect(await g.wait { g.test.state == .failed(.unavailable) })
        #expect(g.open.isEmpty)
        #expect(MicTestContent.make(state: .failed(.unavailable), isRecording: false).text == "麦克风打不开，换一个麦克风再试")
    }

    @Test func aMicrophoneThatStopsDeliveringEndsTheTest() async {
        let f = Fixture()
        f.test.start()
        #expect(await f.wait { f.test.state.isRunning && f.test.level > 0 })
        f.recorders[0].health = .stopped
        #expect(await f.wait { f.test.state == .failed(.unavailable) })
        #expect(f.open.isEmpty)
    }

    @Test func pressingTwiceNeverOpensTwoMicrophones() async {
        let f = Fixture()
        f.test.start()
        f.test.start()
        #expect(f.recorders.count == 1)
        f.test.cancel()
        #expect(f.open.isEmpty)
    }

    @Test func theWordsFollowTheState() {
        func content(_ state: MicTestState) -> MicTestContent { .make(state: state, isRecording: false) }
        #expect(content(.idle).text == nil && !content(.idle).showsMeter && content(.idle).buttonTitle == "试一下")
        #expect(content(.opening).showsMeter && content(.opening).buttonTitle == "停止")
        #expect(content(.listening(device: "A", heard: false)).text == "正在听，用的是 A")
        #expect(content(.listening(device: "A", heard: true)).text == "听到了，用的是 A")
        #expect(content(.finished(device: "A", heard: true)).text == "听到了，用的是 A" && !content(.finished(device: "A", heard: true)).showsMeter)
    }
}
