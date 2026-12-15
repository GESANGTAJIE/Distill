import Foundation
import Testing

@testable import DistillCore

/// N14: old recordings go at launch and, in an app that stays open, once a day when a dictation ends.
@MainActor
@Suite struct AudioPrunerTests {
    @MainActor private final class Fixture {
        var days = 7
        var time = Date(timeIntervalSince1970: 1_800_000_000)
        var runs: [Int] = []
        lazy var pruner = AudioPruner(days: { [unowned self] in days }, now: { [unowned self] in time }, run: { [unowned self] in runs.append($0) })

        func later(hours: Double) { time = time.addingTimeInterval(hours * 3600) }
    }

    @Test func itCleansUpAtLaunch() {
        let f = Fixture()
        f.pruner.launch()
        #expect(f.runs == [7])
    }

    @Test func anAppLeftOpenCleansUpWhenADictationEndsMoreThanADayAfterTheLastCleanUp() {
        let f = Fixture()
        f.pruner.launch()
        f.later(hours: 23.9)
        f.pruner.dictationEnded()
        #expect(f.runs == [7])
        f.later(hours: 0.2)
        f.pruner.dictationEnded()
        #expect(f.runs == [7, 7])
        // The day starts again from that clean-up.
        f.later(hours: 5)
        f.pruner.dictationEnded()
        #expect(f.runs == [7, 7])
    }

    @Test func aChangedRetentionStartsTheTwentyFourHoursAgainFromTheChange() {
        let f = Fixture()
        f.pruner.launch()
        f.later(hours: 30)  // it would be due now
        f.days = 1
        f.pruner.retentionMayHaveChanged()
        f.later(hours: 23)
        f.pruner.dictationEnded()
        #expect(f.runs == [7], "not yet: a day from the change")
        f.later(hours: 2)
        f.pruner.dictationEnded()
        #expect(f.runs == [7, 1])
    }

    @Test func aChangeNoticedOnlyWhenTheDictationEndsStillWaitsADay() {
        let f = Fixture()
        f.pruner.launch()
        f.later(hours: 30)
        f.days = 1
        f.pruner.dictationEnded()
        #expect(f.runs == [7])
    }

    @Test func zeroDaysNeverDeletesInTheBackground() {
        let f = Fixture()
        f.days = 0
        f.pruner.launch()
        f.later(hours: 100)
        f.pruner.dictationEnded()
        // Launch asks (the store returns at once for 0 days); a dictation never does.
        #expect(f.runs == [0])
    }

    @Test func aSettingTurnedOffAndBackOnDoesNotPruneAtOnce() {
        let f = Fixture()
        f.pruner.launch()
        f.later(hours: 30)
        f.days = 0
        f.pruner.retentionMayHaveChanged()
        f.days = 7
        f.pruner.retentionMayHaveChanged()
        f.pruner.dictationEnded()
        #expect(f.runs == [7])
    }
}
