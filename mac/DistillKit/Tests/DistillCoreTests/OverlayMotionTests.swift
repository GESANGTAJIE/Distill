import Testing

@testable import DistillCore

@Suite struct OverlayMotionTests {
    private func content(_ graphic: OverlayContent.Graphic, text: String = "x") -> OverlayContent {
        OverlayContent(
            graphic: graphic, text: text, time: nil, action: nil, showsCancel: false, showsFinish: false, finishHelp: "")
    }

    /// Runs `seconds` of 60 fps frames and returns the last one.
    @discardableResult
    private func run(
        _ motion: inout OverlayMotion, _ shown: OverlayContent?, seconds: Double, level: Double = 0, width: Double = 200,
        reduceMotion: Bool = false
    ) -> OverlayMotion.Frame {
        var frame = motion.step(dt: 0, content: shown, level: level, contentWidth: width, reduceMotion: reduceMotion)
        for _ in 0..<Int((seconds * 60).rounded()) {
            frame = motion.step(dt: 1.0 / 60, content: shown, level: level, contentWidth: width, reduceMotion: reduceMotion)
        }
        return frame
    }

    @Test func theWaveformReachesFarAndTheRingIsOneSlotWide() throws {
        var motion = OverlayMotion()
        let wave = run(&motion, content(.waveform), seconds: 0.1)
        #expect(wave.markWidth > 150)
        let ring = run(&motion, content(.ring), seconds: 0.7)
        #expect(ring.markWidth == OverlayMotion.slot)
        #expect(ring.bars.allSatisfy { $0.ringShare == 1 })
    }

    @Test func theCurlTakesSixTenthsOfASecond() throws {
        var motion = OverlayMotion()
        run(&motion, content(.waveform), seconds: 0.1)
        let half = run(&motion, content(.ring), seconds: 0.3)
        #expect(half.markWidth < 150 && half.markWidth > OverlayMotion.slot)
        #expect(run(&motion, content(.ring), seconds: 0.4).markWidth == OverlayMotion.slot)
    }

    @Test func levelsFlowFromRightToLeftEverySeventyMilliseconds() throws {
        var motion = OverlayMotion()
        run(&motion, content(.waveform), seconds: 0.05)
        let early = run(&motion, content(.waveform), seconds: 0.05, level: 1)  // one sample taken
        let bar = { (f: OverlayMotion.Frame, i: Int) in f.bars[i].to.y - f.bars[i].from.y }
        #expect(bar(early, 29) == 22 && bar(early, 28) == 0)
        let later = run(&motion, content(.waveform), seconds: 0.08, level: 0)
        #expect(bar(later, 28) == 22 && bar(later, 29) == 0)
        #expect(try early.bars.element(29).isNewest && !early.bars.element(28).isNewest)
    }

    @Test func aFlatLineHasNoHeight() throws {
        var motion = OverlayMotion()
        let flat = run(&motion, content(.flatLine), seconds: 0.5)
        #expect(flat.bars.allSatisfy { $0.from.y == $0.to.y })
    }

    @Test func ringKeepsSpinningOncePerSecond() throws {
        var motion = OverlayMotion()
        run(&motion, content(.ring), seconds: 1)
        let a = run(&motion, content(.ring), seconds: 0.25)
        let b = run(&motion, content(.ring), seconds: 1)
        let c = run(&motion, content(.ring), seconds: 0.5)
        #expect(try a.bars.element(0).from != b.bars.element(0).from)  // spun a quarter turn more than a full one
        #expect(try abs(b.bars.element(0).from.x - c.bars.element(0).from.x) > 1)  // half a turn on is the other side
        #expect(a.bars.filter(\.isLit).count == 9)  // 30% of the bars
    }

    @Test func doneGrowsTheLitArcThenShowsTheCheck() throws {
        var motion = OverlayMotion()
        run(&motion, content(.ring), seconds: 1)
        let start = run(&motion, content(.done), seconds: 0.1)
        #expect(start.bars.filter(\.isLit).count < 30 && start.check == 0)
        let end = run(&motion, content(.done), seconds: 0.4)
        #expect(end.bars.allSatisfy(\.isLit) && end.check == 1)
    }

    @Test func enteringRisesAndExitingSinksAndFades() throws {
        var motion = OverlayMotion()
        let first = run(&motion, content(.waveform), seconds: 0)
        #expect(first.presence < 0.001 && first.offsetY > 7.99 && !first.isHidden)
        let settled = run(&motion, content(.waveform), seconds: 0.5)
        #expect(settled.presence == 1 && settled.offsetY == 0)
        let leaving = run(&motion, nil, seconds: 0.1)
        #expect(leaving.presence > 0 && leaving.presence < 1 && leaving.content != nil)
        let gone = run(&motion, nil, seconds: 0.2)
        #expect(gone.isHidden && gone.presence == 0 && gone.content == nil)
    }

    @Test func comingBackDuringTheExitStartsFromWhereItIs() throws {
        var motion = OverlayMotion()
        run(&motion, content(.ring), seconds: 0.5)
        let leaving = run(&motion, nil, seconds: 0.1)
        let back = motion.step(dt: 1.0 / 60, content: content(.ring), level: 0, contentWidth: 200, reduceMotion: false)
        #expect(back.presence >= leaving.presence * 0.95)
        #expect(!back.isHidden)
    }

    @Test func widthChasesTheContentAndStartsOnIt() throws {
        var motion = OverlayMotion()
        let first = run(&motion, content(.waveform), seconds: 0, width: 300)
        #expect(first.width == 300)
        let part = run(&motion, content(.waveform), seconds: 0.06, width: 400)
        #expect(part.width > 300 && part.width < 400)
        #expect(run(&motion, content(.waveform), seconds: 0.5, width: 400).width > 399)
    }

    @Test func reducedMotionChangesStatesAtOnce() throws {
        var motion = OverlayMotion()
        run(&motion, content(.waveform), seconds: 0.1, reduceMotion: true)
        let ring = motion.step(dt: 1.0 / 60, content: content(.ring), level: 0, contentWidth: 100, reduceMotion: true)
        #expect(ring.markWidth == OverlayMotion.slot && ring.offsetY == 0 && ring.presence == 1)
        #expect(ring.width == 100 && ring.textOpacity == 1)
        let again = motion.step(dt: 0.5, content: content(.ring), level: 0, contentWidth: 100, reduceMotion: true)
        #expect(again.bars == ring.bars)  // not turning
        let done = motion.step(dt: 1.0 / 60, content: content(.done), level: 0, contentWidth: 100, reduceMotion: true)
        #expect(done.check == 1 && done.bars.allSatisfy(\.isLit))
    }

    @Test func newTextFadesInButACountdownDoesNot() throws {
        var motion = OverlayMotion()
        run(&motion, content(.waveform, text: "发到 聊天"), seconds: 0.5)
        let changed = motion.step(dt: 1.0 / 60, content: content(.ring, text: "识别中"), level: 0, contentWidth: 200, reduceMotion: false)
        #expect(changed.textOpacity < 0.2)
        run(&motion, content(.waveform, text: "还能说 30 秒"), seconds: 0.5)
        let tick = motion.step(dt: 1.0 / 60, content: content(.waveform, text: "还能说 29 秒"), level: 0, contentWidth: 200, reduceMotion: false)
        #expect(tick.textOpacity == 1)
    }

    @Test func cubicBezierMatchesTheCSSCurves() throws {
        #expect(abs(cubicBezier(0.16, 1, 0.3, 1, 0)) < 1e-6)
        #expect(abs(cubicBezier(0.16, 1, 0.3, 1, 1) - 1) < 1e-6)
        #expect(cubicBezier(0.16, 1, 0.3, 1, 0.2) > 0.7)  // settle: fast start
        #expect(cubicBezier(0.55, 0.06, 0.68, 0.19, 0.5) < 0.2)  // exit: slow start
    }
}
