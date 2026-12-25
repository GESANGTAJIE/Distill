import Foundation
import Testing

@testable import DistillCore

/// Quiet voices: how they are drawn (N25), made louder (N26), pointed out (N27), and a missing microphone (N28).
@Suite struct QuietVoiceTests {
    private func tone(_ amplitude: Float, seconds: Double) -> [Float] {
        (0..<Int(seconds * 16000)).map { amplitude * Float(sin(Double($0) * 0.2)) }
    }
    private func loudness(_ samples: some Sequence<Float>) -> Double { decibels(rms(Array(samples))) }

    // MARK: On screen (N25)

    @Test func theDrawnLevelFollowsDecibels() {
        #expect(shownLevel(1) == 1 && shownLevel(2) == 1 && shownLevel(0) == 0)
        #expect(shownLevel(8 * 0.001) < 0.01, "-60 dBFS is flat")
        // The reported recording spoke at about -44 dBFS: 5 % of the height before, over a third now.
        let quiet = Float(8 * pow(10, -44.0 / 20))
        #expect(quiet < 0.06 && abs(shownLevel(quiet) - 0.38) < 0.02)
        // Every 6 dB is the same step.
        #expect(abs((shownLevel(0.4) - shownLevel(0.2)) - (shownLevel(0.1) - shownLevel(0.05))) < 1e-6)
    }

    // MARK: Before recognition (N26)

    @Test func aQuietRecordingIsMadeLouder() {
        let quiet = tone(0.01, seconds: 2)  // -43 dBFS
        let (samples, gain) = preparedForRecognition(quiet, sampleRate: 16000)
        #expect(samples.count == quiet.count && abs(gain - 17) < 0.2)
        #expect(abs(loudness(samples) + 26) < 0.2)
    }

    @Test func aLoudRecordingKeepsItsLevel() {
        let loud = tone(0.3, seconds: 2)
        let (samples, gain) = preparedForRecognition(loud, sampleRate: 16000)
        #expect(gain == 0)
        #expect(zip(samples, loud).allSatisfy { abs($0 - $1) < 0.0001 }, "only noise far below hearing is added")
    }

    @Test func itIsNeverMadeMoreThan24DbLouder() {
        #expect(preparedForRecognition(tone(0.001, seconds: 2), sampleRate: 16000).gainDb == 24)
    }

    /// One word in a long recording: the usual level is the room's, but the word must not be distorted.
    @Test func aFewLoudWordsLimitTheGain() {
        let room = tone(0.001, seconds: 20)
        let (samples, gain) = preparedForRecognition(room + tone(0.1, seconds: 0.5) + room, sampleRate: 16000)
        #expect(abs(gain - 9) < 0.2)
        #expect(peak(samples) < 0.5)
    }

    @Test func theSameRecordingAlwaysGivesTheSameSamples() {
        let audio = tone(0.01, seconds: 1)
        #expect(preparedForRecognition(audio, sampleRate: 16000).samples == preparedForRecognition(audio, sampleRate: 16000).samples)
        #expect(Set(preparedForRecognition([Float](repeating: 0, count: 16000), sampleRate: 16000).samples).count > 1000)
        #expect(preparedForRecognition([], sampleRate: 16000).samples.isEmpty)
        #expect(preparedForRecognition([0.1], sampleRate: 16000).samples == [0.1])
    }

    @Test func speechOnlyCountsNearSpeechInTheUntouchedRecording() {
        func ranges(_ loud: [Range<Int>], _ heard: [Range<Int>]) -> [Range<Int>] { speechRanges(loud: loud, heard: heard, margin: 10) }
        #expect(ranges([95..<128], [100..<120]) == [95..<128], "a little longer than what was heard")
        #expect(ranges([0..<400], [100..<120, 200..<220]) == [90..<230], "noise taken for speech all the way")
        #expect(ranges([0..<50, 95..<105], [100..<120]) == [95..<105], "nothing was heard at the first one")
        #expect(ranges([0..<50], []).isEmpty, "nobody spoke")
        #expect(ranges([200..<230], [100..<120, 205..<220]) == [100..<120, 200..<230], "what only the untouched one has is kept")
        #expect(ranges([], [100..<120]) == [100..<120])
    }

    // MARK: Pointing it out (N27)

    private func feed(_ d: inout SilenceDetector, _ level: Float, from start: Double, seconds: Double) {
        for i in 0..<Int((seconds * 10).rounded()) { d.update(level: level, at: start + Double(i) / 10) }
    }

    @Test func aFaintVoiceIsNoticedAfterThreeSecondsOfSound() {
        var d = SilenceDetector()
        feed(&d, 0.03, from: 0.6, seconds: 2.9)
        #expect(!d.isFaint)
        feed(&d, 0, from: 3.5, seconds: 5)
        #expect(!d.isFaint, "pauses do not count as sound")
        feed(&d, 0.03, from: 8.5, seconds: 0.1)
        #expect(d.isFaint && !d.isSilent)
    }

    /// A normal voice into the built-in microphone with a low system input volume: about -43 dBFS, still recognised well.
    @Test func aSoftVoiceThatIsRecognisedWellIsNotPointedOut() {
        var d = SilenceDetector()
        feed(&d, Float(8 * pow(10, -43.0 / 20)), from: 0.6, seconds: 20)
        #expect(!d.isFaint)
    }

    @Test func speakingUpClearsItAndANormalVoiceNeverSetsIt() {
        var d = SilenceDetector()
        feed(&d, 0.03, from: 0.6, seconds: 4)
        #expect(d.isFaint)
        feed(&d, 0.3, from: 4.6, seconds: 0.5)
        #expect(!d.isFaint)
        // Mostly soft sounds with some clear ones is how normal speech looks.
        var normal = SilenceDetector()
        for i in 0..<100 { normal.update(level: i % 5 == 0 ? 0.3 : 0.03, at: 0.6 + Double(i) / 10); #expect(!normal.isFaint) }
        d.restart(at: 10)
        #expect(!d.isFaint)
    }
}

@MainActor @Suite struct QuietVoiceDictationTests {
    private func speakFaintly(_ e: Env, from start: Double = 0.6) {
        e.recorder.level = 0.03
        for i in 0..<40 {
            e.recorder.elapsed = start + Double(i) / 10
            e.dictation.tick()
        }
    }

    private func overlay(_ e: Env) throws -> OverlayContent {
        try #require(OverlayContent.make(OverlayInput(e.dictation, now: e.clock.time, elapsed: e.recorder.elapsed,
            deviceName: e.recorder.deviceName, maxSeconds: 300, triggerLabel: "右⌥", isHovering: false)))
    }

    @Test func aFaintVoiceShowsOnTheOverlayWhileRecording() async throws {
        let e = Env()
        await e.startRecording()
        speakFaintly(e)
        let shown = try overlay(e)
        #expect(shown.text == "声音偏小，靠近一点说 · 内置麦克风" && shown.graphic == .waveform)
        #expect(shown.action?.kind == .switchMicrophone && shown.showsFinish)
        await e.finishAndWait()
        #expect(!e.dictation.isFaint)
        await e.startRecording()
        #expect(!e.dictation.isFaint, "every recording is judged on its own")
    }

    @Test func anotherMicrophoneGetsItsOwnChance() async {
        let e = Env()
        await e.startRecording()
        speakFaintly(e)
        await e.dictation.switchMicrophone(to: "usb")
        #expect(!e.dictation.isFaint)
        speakFaintly(e, from: 5.3)
        #expect(e.dictation.isFaint)
        e.recorder.deviceName = "MacBook Pro麦克风"  // the watchdog changed it (N22)
        e.dictation.tick()
        #expect(!e.dictation.isFaint)
    }

    @Test func theMissingMicrophoneIsNamedAtTheStart() async throws {
        let e = Env()
        e.recorder.stats.missingDevice = "Wireless Mic Rx"
        await e.startRecording()
        #expect(try overlay(e).text == "Wireless Mic Rx 没接上，在用 内置麦克风")
        e.clock.advance(3.1)
        e.dictation.tick()
        #expect(e.dictation.hint == nil)
        await e.finishAndWait()
        let record = try #require(e.diagnostics.records.first)
        #expect(record.input?.missingDevice == "Wireless Mic Rx")
        #expect(record.readableLine.contains("选的 Wireless Mic Rx 没接上"))
    }

    @Test func theGainGoesIntoTheDiagnostics() async throws {
        let e = Env()
        var counts = SegmentCounts()
        counts.gainDb = 17.3
        e.transcriber.set { [counts] in $0.segments = counts }
        await e.startRecording()
        await e.finishAndWait()
        let record = try #require(e.diagnostics.records.first)
        #expect(record.readableLine.contains("识别前放大 17.3 dB"))
        let old = #"{"droppedBgm":0,"droppedLanguage":0,"droppedQuiet":0,"droppedSeconds":0,"foreignSeconds":0,"rescued":0,"total":1}"#
        #expect(try JSONDecoder().decode(SegmentCounts.self, from: Data(old.utf8)).gainDb == nil)
    }
}
