import Foundation
import os

@testable import DistillCore

/// A clock the test moves by hand.
@MainActor final class TestClock {
    var time: TimeInterval = 100
    func advance(_ seconds: TimeInterval) { time += seconds }
}

@MainActor final class SettingsBox {
    var value = AppSettings()
}

/// Order of events across all fakes.
final class EventLog: Sendable {
    private let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
    func add(_ line: String) { lines.withLock { $0.append(line) } }
    var all: [String] { lines.withLock { $0 } }
}

/// Holds whoever calls `pass()` until `release()`. Lets a test freeze a fake at an exact point.
actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var entered = 0

    func pass() async {
        entered += 1
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }

    /// True once `count` callers are waiting; false after three seconds.
    func waitUntilEntered(_ count: Int = 1) async -> Bool {
        for _ in 0..<3000 {
            if entered >= count { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return entered >= count
    }
}

@MainActor final class FakeRecorder: MicRecorder {
    var elapsed: TimeInterval = 0
    var level: Float = 0.3
    var peak: Float = 0.3
    var deviceName = "内置麦克风"
    var health = InputHealth.receiving
    var stats = InputStats(
        deviceName: "内置麦克风", transport: "builtIn", isSystemDefault: true, sampleRate: 16000, firstBufferDelay: 0.1,
        bufferCount: 0, reopenCount: 0)
    var recording = Recording(samples: [Float](repeating: 0.1, count: 32000), sampleRate: 16000)
    var startError: (any Error)?
    var switchFails = false
    /// When true, `start()` waits until `releaseStart` (one call per pending start, oldest first).
    var holdStart = false
    private var pending: [CheckedContinuation<Void, any Error>] = []
    private(set) var startCalls = 0
    private(set) var stopCalls = 0
    private(set) var cancelCalls = 0
    private(set) var switchedTo: [String] = []

    func start() async throws {
        startCalls += 1
        if holdStart {
            try await withCheckedThrowingContinuation { pending.append($0) }
        }
        if let startError { throw startError }
    }

    func releaseStart(throwing error: (any Error)? = nil) {
        guard !pending.isEmpty else { return }
        let next = pending.removeFirst()
        if let error { next.resume(throwing: error) } else { next.resume() }
    }

    var pendingStarts: Int { pending.count }

    func stop() -> Recording {
        stopCalls += 1
        return recording
    }

    func cancel() { cancelCalls += 1 }

    /// What `takeNewSamples()` hands out next; a test fills it before the tick it wants to look at.
    var untaken: [Recording] = []
    private(set) var takeCalls = 0

    func takeNewSamples() -> [Recording] {
        takeCalls += 1
        defer { untaken = [] }
        return untaken
    }

    func switchInput(to deviceID: String) async throws {
        switchedTo.append(deviceID)
        if switchFails { throw MicrophoneError.unavailable }
    }
}

@MainActor final class FakeDelivery: TextDelivery {
    struct Call: Equatable {
        var text: String
        var target: AppInfo?
        var autoSend: Bool
        var sendKey: SendKey
    }

    let log: EventLog
    var app: AppInfo? = AppInfo(name: "Chat", bundleID: "com.example.chat", pid: 42)
    var status = DeliveryStatus.sent
    var gate: Gate?
    private(set) var calls: [Call] = []
    /// Texts handed to `copy` (N19: the user left, so nothing is pasted).
    private(set) var copies: [String] = []

    init(log: EventLog) { self.log = log }

    func copy(_ text: String) -> DeliveryStatus {
        log.add("copy")
        copies.append(text)
        return .copied
    }

    func frontmostApp() -> AppInfo? { app }

    /// What `stillHere` said once the gate had opened.
    private(set) var stillHere: Bool?

    func deliver(
        _ text: String, to target: AppInfo?, autoSend: Bool, sendKey: SendKey, stillHere: @escaping @MainActor () -> Bool
    ) async -> DeliveryStatus {
        log.add("deliver")
        calls.append(Call(text: text, target: target, autoSend: autoSend, sendKey: sendKey))
        if let gate { await gate.pass() }
        self.stillHere = stillHere()
        return status
    }
}

@MainActor final class FakeFeedback: DictationFeedback {
    private(set) var sounds: [FeedbackSound] = []
    private(set) var notifications: [(title: String, body: String)] = []

    func play(_ sound: FeedbackSound) { sounds.append(sound) }
    func notify(title: String, body: String) { notifications.append((title, body)) }
}

final class FakeHistory: HistorySink {
    struct State {
        var records: [Int64: HistoryRecord] = [:]
        var next: Int64 = 1
        var failInserts = 0
        var failUpdates = false
        var failAudio = false
        var audio: [Int] = []
    }

    struct Failure: Error {}

    let log: EventLog
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(log: EventLog) { self.log = log }

    var records: [Int64: HistoryRecord] { state.withLock { $0.records } }
    var record: HistoryRecord? { state.withLock { $0.records[1] } }
    var audioSaved: [Int] { state.withLock { $0.audio } }
    func failNextInserts(_ n: Int) { state.withLock { $0.failInserts = n } }
    func failUpdates() { state.withLock { $0.failUpdates = true } }
    func failAudio() { state.withLock { $0.failAudio = true } }

    func saveAudio(_ samples: [Float], sampleRate: Int, at date: Date) async throws -> String {
        log.add("saveAudio")
        return try state.withLock { s in
            if s.failAudio { throw Failure() }
            s.audio.append(samples.count)
            return "/tmp/fake-\(s.audio.count).wav"
        }
    }

    func insert(_ record: HistoryRecord) async throws -> Int64 {
        log.add("insert:\(record.status)")
        return try state.withLock { s in
            if s.failInserts > 0 {
                s.failInserts -= 1
                throw Failure()
            }
            var r = record
            r.id = s.next
            s.next += 1
            s.records[r.id!] = r
            return r.id!
        }
    }

    func update(_ record: HistoryRecord) async throws {
        log.add("update:\(record.status)")
        try state.withLock { s in
            if s.failUpdates { throw Failure() }
            if let id = record.id { s.records[id] = record }
        }
    }
}

final class FakeTranscriber: Transcriber {
    struct State {
        var text = "我觉得这个方案整体没有问题可以按计划推进"
        var error: (any Error)?
        var gate: Gate?
        var throwWhenCancelled = false
        var received: [Int] = []
        var segments: SegmentCounts?
    }

    let name = "fake-stt"
    private let state = OSAllocatedUnfairLock(initialState: State())

    func set(_ change: (inout State) -> Void) { state.withLockUnchecked { change(&$0) } }
    var received: [Int] { state.withLock { $0.received } }

    func transcribe(_ samples: [Float], settings: SpeechSettings) async throws -> RecognizedSpeech {
        state.withLock { $0.received.append(samples.count) }
        if let gate = state.withLock({ $0.gate }) { await gate.pass() }
        if state.withLock({ $0.throwWhenCancelled }), Task.isCancelled { throw CancellationError() }
        if let error = state.withLock({ $0.error }) { throw error }
        return state.withLock { RecognizedSpeech(text: $0.text, segments: $0.segments) }
    }
}

final class FakePolisher: Polisher {
    struct State {
        var text = "方案没有问题，按计划推进。"
        var failure: String?
        var failureKind = LLMError.Kind.other
        var failureSummary: String?
        var gate: Gate?
        var beforeReturning: (@Sendable () async -> Void)?
        var warmups = 0
        var polishes = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func set(_ change: (inout State) -> Void) { state.withLockUnchecked { change(&$0) } }
    var warmups: Int { state.withLock { $0.warmups } }
    var polishes: Int { state.withLock { $0.polishes } }

    func polish(_ text: String, mode: PolishMode, settings: AppSettings) async throws -> PolishedText {
        state.withLock { $0.polishes += 1 }
        if let gate = state.withLock({ $0.gate }) { await gate.pass() }
        if let hook = state.withLock({ $0.beforeReturning }) { await hook() }
        if let reason = state.withLock({ $0.failure }) { 
            let (kind, summary) = state.withLock { ($0.failureKind, $0.failureSummary) }
            throw PolishFailure(reason: reason, model: "fake-llm", kind: kind, summary: summary)
        }
        return PolishedText(text: state.withLock { $0.text }, model: "fake-llm")
    }

    func warmup(settings: AppSettings) async { state.withLock { $0.warmups += 1 } }
}

final class FakeDraft: RecordingDraft {
    private let state = OSAllocatedUnfairLock<(appended: [Recording], discards: Int)>(initialState: ([], 0))
    let info: DraftInfo
    let log: EventLog?

    init(info: DraftInfo, log: EventLog?) {
        self.info = info
        self.log = log
    }

    var appended: [Recording] { state.withLock { $0.appended } }
    var discards: Int { state.withLock { $0.discards } }
    var isDiscarded: Bool { discards > 0 }

    func append(_ recording: Recording) { state.withLock { $0.appended.append(recording) } }

    func discard() {
        log?.add("discard")
        state.withLock { $0.discards += 1 }
    }
}

final class FakeJournal: RecordingJournal {
    private let state = OSAllocatedUnfairLock<(drafts: [FakeDraft], flushes: Int)>(initialState: ([], 0))
    let log: EventLog?

    init(log: EventLog?) { self.log = log }

    var drafts: [FakeDraft] { state.withLock { $0.drafts } }
    var flushes: Int { state.withLock { $0.flushes } }

    func begin(_ info: DraftInfo) -> any RecordingDraft {
        let draft = FakeDraft(info: info, log: log)
        state.withLock { $0.drafts.append(draft) }
        return draft
    }

    func flush() { state.withLock { $0.flushes += 1 } }
    func pending() -> [PendingDraft] { [] }
}

final class FakeDiagnostics: DiagnosticsSink {
    private let lines = OSAllocatedUnfairLock<[DiagnosticRecord]>(initialState: [])
    func record(_ record: DiagnosticRecord) { lines.withLock { $0.append(record) } }
    var records: [DiagnosticRecord] { lines.withLock { $0 } }
}

final class FakeHealth: LLMHealthChecker {
    struct State {
        var result = LLMHealth.available
        var gate: Gate?
        var checks = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func set(_ change: (inout State) -> Void) { state.withLockUnchecked { change(&$0) } }
    var checks: Int { state.withLock { $0.checks } }

    func check(settings: AppSettings) async -> LLMHealth {
        state.withLock { $0.checks += 1 }
        if let gate = state.withLock({ $0.gate }) { await gate.pass() }
        return state.withLock { $0.result }
    }
}

/// Everything a Dictation test needs, wired together.
@MainActor final class Env {
    let clock = TestClock()
    let log = EventLog()
    let box = SettingsBox()
    let recorder = FakeRecorder()
    let delivery: FakeDelivery
    let feedback = FakeFeedback()
    let fakeHistory: FakeHistory
    let transcriber = FakeTranscriber()
    let polisher = FakePolisher()
    let diagnostics = FakeDiagnostics()
    let health = FakeHealth()
    let fakeJournal: FakeJournal
    let dictation: Dictation

    var settings: AppSettings {
        get { box.value }
        set { box.value = newValue }
    }

    init(
        history: (any HistorySink)? = nil, autoTick: Bool = false, recheckInterval: Duration = .seconds(10),
        journal: (any RecordingJournal)? = nil, journalInLog: Bool = false
    ) {
        delivery = FakeDelivery(log: log)
        fakeHistory = FakeHistory(log: log)
        fakeJournal = FakeJournal(log: journalInLog ? log : nil)
        let box = box
        let clock = clock
        dictation = Dictation(
            recorder: recorder, delivery: delivery, feedback: feedback, history: history ?? fakeHistory,
            pipeline: Pipeline(transcriber: transcriber, polisher: polisher),
            settings: { box.value }, now: { clock.time }, autoTick: autoTick, healthChecker: health,
            diagnostics: diagnostics, recheckInterval: recheckInterval,
            journal: journal ?? fakeJournal)
    }

    /// Lets tasks that are ready run. Enough for a fake that never suspends on its own.
    func pump() async {
        for _ in 0..<10 { await Task.yield() }
    }

    func send(_ event: DictationEvent) { dictation.handle(event, at: clock.time) }

    /// Presses the key and waits for the microphone to open.
    func startRecording() async {
        send(.triggerDown)
        await pump()
    }

    /// Ends the recording (toggle mode: press again) and waits until every job is done.
    func finishAndWait() async {
        send(.triggerDown)
        await dictation.drain()
    }

    func useHoldMode() { settings.hotkey.mode = .hold }
}
