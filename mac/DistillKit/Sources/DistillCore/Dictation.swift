import Foundation
import Observation
import os

private let log = Logger(subsystem: "app.distill", category: "dictation")

// MARK: - Dependencies

/// Samples at the recorder's own sample rate.
public struct Recording: Sendable, Equatable {
    public var samples: [Float]
    public var sampleRate: Int

    public init(samples: [Float], sampleRate: Int) {
        self.samples = samples
        self.sampleRate = sampleRate
    }
}

public enum MicrophoneError: Error, Equatable, Sendable {
    /// The system refused access to the microphone.
    case permissionDenied
    case unavailable
}

public enum InputHealth: Sendable, Equatable {
    /// Data is arriving.
    case receiving
    /// No data; the same device is being reopened.
    case reopening
    /// Gave up after 2 reopens.
    case stopped
}

/// What one recording's input looked like. Reset by every `start()`.
public struct InputStats: Sendable, Equatable, Codable {
    public var deviceName: String
    /// builtIn, bluetooth, usb, virtual, aggregate, other
    public var transport: String
    public var isSystemDefault: Bool
    public var sampleRate: Int
    /// Seconds from opening to the first buffer; nil if no data ever came.
    public var firstBufferDelay: Double?
    public var bufferCount: Int
    public var reopenCount: Int
    /// Times the engine was restarted in place after a configuration change.
    public var engineRestarts: Int
    /// The microphone chosen in settings, when it was not there at the start and the system default was used (N28).
    public var missingDevice: String?

    public init(
        deviceName: String, transport: String, isSystemDefault: Bool, sampleRate: Int, firstBufferDelay: Double?,
        bufferCount: Int, reopenCount: Int, engineRestarts: Int = 0, missingDevice: String? = nil
    ) {
        self.missingDevice = missingDevice
        self.engineRestarts = engineRestarts
        self.deviceName = deviceName
        self.transport = transport
        self.isSystemDefault = isSystemDefault
        self.sampleRate = sampleRate
        self.firstBufferDelay = firstBufferDelay
        self.bufferCount = bufferCount
        self.reopenCount = reopenCount
    }
}

@MainActor
public protocol MicRecorder: AnyObject {
    /// Real time since the microphone opened. It keeps running when the device delivers no samples at all;
    /// otherwise a dead microphone would never trigger the silence hint or the longest-recording limit.
    /// "Too short" is still decided by the number of samples.
    var elapsed: TimeInterval { get }
    /// Smoothed level (RMS x 8).
    var level: Float { get }
    /// Largest absolute sample so far.
    var peak: Float { get }
    /// The microphone in use now.
    var deviceName: String { get }
    var health: InputHealth { get }
    var stats: InputStats { get }
    /// Returns once the microphone is really open. `cancel()` during the wait must end it promptly
    /// (return or throw) without touching a session that was started after the cancel.
    func start() async throws
    /// Stops at once and returns what was recorded, at the device's sample rate.
    func stop() -> Recording
    func cancel()
    /// Keeps recording on the old device until the new one delivers sound. Throws if the switch fails.
    func switchInput(to deviceID: String) async throws
    /// What was recorded since the last call (several parts when the device changed in between, each at its own
    /// rate). Reset by `start()`.
    func takeNewSamples() -> [Recording]
}

@MainActor
public protocol TextDelivery: AnyObject {
    func frontmostApp() -> AppInfo?
    /// An implementation falls back to copying by itself; `.failed` means even the clipboard could not be written.
    /// It must check for task cancellation before it presses the send key, and look at the window and at `stillHere`
    /// again before every key it presses (N23).
    func deliver(
        _ text: String, to target: AppInfo?, autoSend: Bool, sendKey: SendKey, stillHere: @escaping @MainActor () -> Bool
    ) async -> DeliveryStatus
    /// Only puts the text on the clipboard: no paste, no send. Used when the user has left (N19).
    func copy(_ text: String) -> DeliveryStatus
}

/// Why the user is no longer there (N19). Display sleep is not one of them.
public enum AwayReason: String, Sendable, Equatable {
    case sleep, lock, sessionSwitch

    var endedBy: DiagnosticEndedBy {
        switch self {
        case .sleep: .sleep
        case .lock: .lock
        case .sessionSwitch: .sessionSwitch
        }
    }

    var notificationTitle: String {
        switch self {
        case .sleep: "睡眠前说的话已复制"
        case .lock: "锁屏前说的话已复制"
        case .sessionSwitch: "切换用户前说的话已复制"
        }
    }
}

public enum FeedbackSound: Sendable, Equatable { case start, stop, error }

@MainActor
public protocol DictationFeedback: AnyObject {
    func play(_ sound: FeedbackSound)
    func notify(title: String, body: String)
}

public protocol HistorySink: Sendable {
    func saveAudio(_ samples: [Float], sampleRate: Int, at date: Date) async throws -> String
    func insert(_ record: HistoryRecord) async throws -> Int64
    func update(_ record: HistoryRecord) async throws
}

extension HistoryStore: HistorySink {}

// MARK: - State machine

public enum DictationPhase: Sendable, Equatable {
    case idle
    /// The microphone is being opened.
    case starting
    case recording
    case transcribing
    case organizing
}

public enum DictationEvent: Sendable, Equatable {
    case triggerDown, triggerUp, otherKey, escape
}

/// Recording, recognising, organising and delivering one dictation at a time. The table is in docs/plans/0005-mac-core.md.
@MainActor @Observable
public final class Dictation {
    // MARK: Read by the interface

    public private(set) var phase = DictationPhase.idle
    /// Counts the dictations that have started; the overlay picks its screen again when it changes.
    public private(set) var startedCount = 0
    public private(set) var isLocked = false
    public private(set) var target: AppInfo?
    public private(set) var notice: Notice?
    public private(set) var hint: String?
    public private(set) var isSilent = false
    /// The voice is too quiet to be recognised well.
    public private(set) var isFaint = false
    /// The microphone delivers nothing and is being reopened.
    public private(set) var isReopening = false
    /// For 2 seconds after recording starts or the microphone changes.
    public private(set) var showsMicrophoneName = false
    public private(set) var phaseStartedAt: TimeInterval = 0
    public private(set) var lastText: String?
    /// The model service as last checked; the overlay and the menu read it.
    public private(set) var llmHealth = LLMHealth.unknown

    /// Organizing is known to fail for the next recording, so the words will only be pasted as they are.
    public var organizingWillFail: Bool {
        let current = settings()
        return llmHealth.isProblem && current.llm.enabled && current.effective(bundleID: target?.bundleID).mode != .raw
    }

    // MARK: Internals

    private struct Recoverable {
        var recording: Recording
        var target: AppInfo?
        var until: TimeInterval
        var peak: Float
        var stats: InputStats
    }

    /// What one recording looks like in the diagnostics; written once, by whichever path ends the recording.
    private final class Trace {
        var record: DiagnosticRecord
        var isWritten = false
        /// The recording's draft on disk (docs/plans/0008). It belongs to this recording, not to the dictation, so
        /// a newer recording cannot take it over.
        var draft: (any RecordingDraft)?
        var lastAppend: TimeInterval = 0
        /// "没听到声音" was shown at some time in this recording. It belongs to the recording, so a newer one
        /// cannot change the answer of an older one.
        var heardNoSound = false

        init(target: AppInfo?, mode: PolishMode, health: LLMHealth) {
            record = DiagnosticRecord(
                time: HistoryStore.createdAt(), targetBundleID: target?.bundleID, mode: mode.rawValue, outcome: .cancelled,
                llmHealth: health.diagnosticName)
        }
    }

    @ObservationIgnored private let recorder: any MicRecorder
    @ObservationIgnored private let delivery: any TextDelivery
    @ObservationIgnored private let feedback: any DictationFeedback
    @ObservationIgnored private let history: any HistorySink
    @ObservationIgnored private let pipeline: Pipeline
    @ObservationIgnored private let settings: @MainActor () -> AppSettings
    @ObservationIgnored private let now: @MainActor () -> TimeInterval
    @ObservationIgnored private let autoTick: Bool
    @ObservationIgnored private let healthChecker: (any LLMHealthChecker)?
    @ObservationIgnored private let diagnostics: (any DiagnosticsSink)?
    @ObservationIgnored private let journal: (any RecordingJournal)?
    /// Where the speech model stands; read at every key press (N17). The default is "usable".
    @ObservationIgnored public var speechModel: @MainActor () -> SpeechModelStatus = { .ready }
    @ObservationIgnored private var healthCheckID = 0
    @ObservationIgnored private let recheckInterval: Duration
    @ObservationIgnored private var recheckTask: Task<Void, Never>?
    @ObservationIgnored private var trace: Trace?
    /// Set when the user left (N19) while a dictation was under way; the delivery is then copy-only.
    @ObservationIgnored private var awayReason: AwayReason?

    @ObservationIgnored private var downAt: TimeInterval = 0
    @ObservationIgnored private var ignoreNextUp = false
    @ObservationIgnored private var recordingID = 0
    @ObservationIgnored private var currentJob = 0
    @ObservationIgnored private var jobTasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var recoverable: Recoverable?
    @ObservationIgnored private var silence = SilenceDetector()
    @ObservationIgnored private var noticeUntil: TimeInterval?
    @ObservationIgnored private var hintUntil: TimeInterval?
    @ObservationIgnored private var nameUntil: TimeInterval?
    /// The microphone this recording uses, to notice when the watchdog changed it (N22). nil while the user changes it.
    @ObservationIgnored private var microphoneName: String?
    @ObservationIgnored private var tickTask: Task<Void, Never>?

    /// Starts the `error` column of a record whose polishing failed and fell back to the original words.
    public nonisolated static let polishFailedPrefix = "整理失败："
    nonisolated static let lowDensityMessage = "识别到的内容太少，可能是背景声，未发送（原文已存入历史）"
    private static let minPeak: Float = 1e-4
    private static let recoverableSeconds: TimeInterval = 10

    /// `settings` and `now` are read every time they are needed, so changes apply to the next recording.
    /// `autoTick: false` leaves calling `tick()` to the caller (tests).
    public init(
        recorder: any MicRecorder, delivery: any TextDelivery, feedback: any DictationFeedback,
        history: any HistorySink, pipeline: Pipeline,
        settings: @escaping @MainActor () -> AppSettings,
        now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        autoTick: Bool = true, healthChecker: (any LLMHealthChecker)? = nil, diagnostics: (any DiagnosticsSink)? = nil,
        recheckInterval: Duration = .seconds(10), journal: (any RecordingJournal)? = nil
    ) {
        self.recheckInterval = recheckInterval
        self.recorder = recorder
        self.delivery = delivery
        self.feedback = feedback
        self.history = history
        self.pipeline = pipeline
        self.settings = settings
        self.now = now
        self.autoTick = autoTick
        self.healthChecker = healthChecker
        self.diagnostics = diagnostics
        self.journal = journal
    }

    // MARK: Small helpers

    /// Writes only when the value changed, so the interface is not refreshed for nothing.
    private func assign<T: Equatable>(_ path: ReferenceWritableKeyPath<Dictation, T>, _ value: T) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    private func setPhase(_ new: DictationPhase) {
        assign(\.phase, new)
        if new != .starting, new != .recording {
            assign(\.isLocked, false)
            assign(\.isSilent, false)
            assign(\.isFaint, false)
            assign(\.isReopening, false)
            assign(\.showsMicrophoneName, false)
            nameUntil = nil
        }
        // A hint belongs to the phase it was shown in; organizing follows transcribing, so it stays through that.
        if new == .idle { awayReason = nil }
        if new == .idle || new == .transcribing {
            assign(\.hint, nil)
            hintUntil = nil
        }
        if new != .idle {
            assign(\.phaseStartedAt, now())
            startTicking()
        }
    }

    private func show(_ new: Notice) {
        assign(\.notice, new)
        noticeUntil = now() + new.seconds
        startTicking()
    }

    private func setHint(_ text: String) {
        assign(\.hint, text)
        hintUntil = now() + 3
        startTicking()
    }

    private func play(_ sound: FeedbackSound) {
        if settings().ui.sounds { feedback.play(sound) }
    }

    /// A failure notice always comes with the error sound.
    private func fail(_ new: Notice) {
        show(new)
        play(.error)
    }

    private func clearMessages() {
        assign(\.notice, nil)
        assign(\.hint, nil)
        noticeUntil = nil
        hintUntil = nil
    }

    private func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }

    // MARK: Model service health

    /// Checks the model service in the background and returns at once. The old state stays until the answer arrives.
    /// With a raw mode nothing is checked. At launch and menu opening (`keepsStateWhenSkipped` false) that resets the
    /// state to unknown; at a recording start it leaves what is known alone.
    public func refreshLLMHealth(bundleID: String? = nil, keepsStateWhenSkipped: Bool = false) {
        guard let healthChecker else { return }
        let current = settings()
        guard current.llm.enabled, current.effective(bundleID: bundleID).mode != .raw else {
            if !keepsStateWhenSkipped {
                healthCheckID += 1
                setHealth(.unknown)
            }
            return
        }
        healthCheckID += 1
        let id = healthCheckID
        Task {
            let result = await healthChecker.check(settings: current)
            // "No answer" (a timeout) keeps the old state.
            guard id == healthCheckID, result != .unknown else { return }
            setHealth(result)
        }
    }

    private func setHealth(_ new: LLMHealth) {
        assign(\.llmHealth, new)
        guard new.isProblem, recheckTask == nil, healthChecker != nil else { return }
        // While the service is known to be down, look again now and then so the warning goes away by itself.
        recheckTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: self?.recheckInterval ?? .seconds(10))
                guard let self, llmHealth.isProblem else { break }
                if phase == .idle { refreshLLMHealth() }
            }
            self?.recheckTask = nil
        }
    }

    // MARK: Diagnostics

    private func makeTrace(target: AppInfo?) -> Trace {
        Trace(target: target, mode: settings().effective(bundleID: target?.bundleID).mode, health: llmHealth)
    }

    /// Fills in what the input looked like. `recording` is nil when no samples were kept.
    private func capture(_ trace: Trace?, recording: Recording?, peak: Float, stats: InputStats? = nil) {
        guard let trace, diagnostics != nil else { return }
        trace.record.input = stats ?? recorder.stats
        trace.record.peakDbfs = Levels.dbfs(Double(peak))
        if let recording {
            let rate = max(1, recording.sampleRate)
            trace.record.recordedSeconds = round2(Double(recording.samples.count) / Double(rate))
            trace.record.averageDbfs = Levels.averageDbfs(recording.samples)
        } else {
            trace.record.recordedSeconds = round2(recorder.elapsed)
        }
    }

    private func endTrace(_ trace: Trace?, _ outcome: DiagnosticOutcome) {
        guard let trace, !trace.isWritten else { return }
        trace.isWritten = true
        trace.record.outcome = outcome
        diagnostics?.record(trace.record)
    }

    // MARK: Input

    public func handle(_ event: DictationEvent, at time: TimeInterval) {
        let toggle = settings().hotkey.mode == .toggle
        switch event {
        case .escape:
            cancel()
        case .triggerDown:
            switch phase {
            case .idle:
                startRecording(at: time, toggle: toggle)
            case .starting:
                // A second press while the microphone is still opening: nothing has been recorded.
                if toggle || isLocked {
                    ignoreNextUp = !toggle
                    abortStarting(.tooShort)
                }
            case .recording:
                if toggle {
                    finishRecording()
                } else if isLocked {
                    ignoreNextUp = true
                    finishRecording()
                }
            case .transcribing, .organizing:
                setHint("上一段还在整理")
                ignoreNextUp = true
            }
        case .triggerUp:
            if toggle { return }
            if ignoreNextUp {
                ignoreNextUp = false
                return
            }
            guard phase == .starting || phase == .recording, !isLocked else { return }
            if time - downAt < Double(settings().hotkey.tapThresholdMs) / 1000 {
                assign(\.isLocked, true)
            } else if phase == .starting {
                abortStarting(.tooShort)
            } else {
                finishRecording()
            }
        case .otherKey:
            guard !toggle, phase == .starting || phase == .recording, !isLocked else { return }
            // Part of a key combination: drop the recording quietly.
            capture(trace, recording: nil, peak: recorder.peak)
            recorder.cancel()
            trace?.draft?.discard()
            endTrace(trace, .abandoned)
            recordingID += 1
            ignoreNextUp = true
            setPhase(.idle)
        }
    }

    /// The overlay's check mark.
    public func finish() {
        switch phase {
        case .recording: finishRecording()
        case .starting: abortStarting(.tooShort)
        default: break
        }
    }

    /// The user left: system sleep, screen lock or user switch (N19). A recording ends as if the user had stopped it;
    /// whatever is under way is only copied when it is done. Idle does nothing.
    public func userLeft(_ reason: AwayReason) {
        guard phase != .idle else { return }
        log.info("user left (\(reason.rawValue, privacy: .public)) while \(String(describing: self.phase), privacy: .public)")
        awayReason = reason
        switch phase {
        case .starting:
            trace?.record.endedBy = reason.endedBy
            abortStarting(.tooShort)
        case .recording:
            finishRecording(endedBy: reason.endedBy)
        default: break
        }
    }

    /// Esc or the overlay's cross.
    public func cancel() {
        switch phase {
        case .idle:
            break
        case .starting:
            abortStarting(.cancelled(canRecover: false))
        case .recording:
            let elapsed = recorder.elapsed
            let peak = recorder.peak
            if elapsed >= Self.recoverableSeconds, peak >= Self.minPeak {
                let notice = Notice.cancelled(canRecover: true)
                let stats = recorder.stats
                let recording = recorder.stop()
                capture(trace, recording: recording, peak: peak, stats: stats)
                recoverable = Recoverable(
                    recording: recording, target: target, until: now() + notice.seconds, peak: peak, stats: stats)
                show(notice)
            } else {
                capture(trace, recording: nil, peak: peak)
                recorder.cancel()
                show(.cancelled(canRecover: false))
            }
            trace?.draft?.discard()  // what the user did not want does not stay on the disk
            endTrace(trace, .cancelled)
            recordingID += 1
            ignoreNextUp = false
            setPhase(.idle)
        case .transcribing, .organizing:
            // The running job finishes by itself but may no longer change the screen or deliver.
            currentJob += 1
            jobTasks.values.forEach { $0.cancel() }
            show(.cancelled(canRecover: false))
            setPhase(.idle)
        }
    }

    /// The "恢复" button: process the recording that was cancelled by mistake.
    public func recover() {
        guard phase == .idle, let saved = recoverable, now() < saved.until else { return }
        recoverable = nil
        clearMessages()
        assign(\.target, saved.target)
        let recovered = makeTrace(target: saved.target)
        capture(recovered, recording: saved.recording, peak: saved.peak, stats: saved.stats)
        process(saved.recording, target: saved.target, trace: recovered)
    }

    public func switchMicrophone(to deviceID: String) async {
        guard phase == .recording else { return }
        let id = recordingID
        microphoneName = nil
        defer { if id == recordingID { microphoneName = recorder.deviceName } }
        do {
            try await recorder.switchInput(to: deviceID)
            guard id == recordingID, phase == .recording else { return }
            silence.restart(at: recorder.elapsed)
            assign(\.isSilent, false)
            assign(\.isFaint, false)
            assign(\.showsMicrophoneName, true)
            nameUntil = now() + 2
        } catch {
            guard id == recordingID, phase == .recording else { return }
            setHint("没换成，还在用 \(recorder.deviceName)")
        }
    }

    // MARK: Time

    /// Handles everything that has come due. Called every 0.1 s by the class itself unless `autoTick` is off.
    public func tick() {
        let t = now()
        if let until = noticeUntil, t >= until {
            assign(\.notice, nil)
            noticeUntil = nil
        }
        if let until = hintUntil, t >= until {
            assign(\.hint, nil)
            hintUntil = nil
        }
        if let until = nameUntil, t >= until {
            assign(\.showsMicrophoneName, false)
            nameUntil = nil
        }
        if let saved = recoverable, t >= saved.until { recoverable = nil }
        if phase == .recording {
            if let trace, trace.draft != nil, t - trace.lastAppend >= 1 { journalNewSamples(trace) }
            let elapsed = recorder.elapsed
            let health = recorder.health
            assign(\.isReopening, health == .reopening)
            if let name = microphoneName, name != recorder.deviceName {
                microphoneName = recorder.deviceName
                silence.restart(at: elapsed)
                setHint("麦克风已换成 \(recorder.deviceName)")
            }
            if health == .stopped {
                if !isLocked { ignoreNextUp = true }
                return finishRecording(endedBy: .microphoneStopped)
            }
            assign(\.isSilent, silence.update(level: recorder.level, at: elapsed))
            assign(\.isFaint, silence.isFaint)
            if isSilent { trace?.heardNoSound = true }
            if elapsed >= settings().audio.maxSeconds {
                if !isLocked { ignoreNextUp = true }
                finishRecording(endedBy: .maxDuration)
            }
        }
    }

    private var isQuiet: Bool {
        phase == .idle && notice == nil && hint == nil && !showsMicrophoneName && recoverable == nil
    }

    /// Runs only while something is on screen or in progress, so an idle app costs nothing.
    private func startTicking() {
        guard autoTick, tickTask == nil else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self else { return }
                tick()
                if isQuiet {
                    tickTask = nil
                    return
                }
            }
        }
    }

    // MARK: Recording

    private func startRecording(at time: TimeInterval, toggle: Bool) {
        startedCount += 1
        ignoreNextUp = false
        recoverable = nil
        clearMessages()
        assign(\.target, delivery.frontmostApp())
        trace = makeTrace(target: target)
        let model = speechModel()
        if model.blocksRecording {
            // Nothing is recorded and the microphone stays closed; the key-up that follows finds the dictation idle.
            log.warning("speech model not usable, recording refused")
            endTrace(trace, .speechModelMissing)
            fail(model == .missing ? .speechModelMissing : .speechModelUnusable)
            return
        }
        refreshLLMHealth(bundleID: target?.bundleID, keepsStateWhenSkipped: true)
        assign(\.isLocked, toggle)
        assign(\.isSilent, false)
        assign(\.isFaint, false)
        downAt = time
        recordingID += 1
        silence = SilenceDetector()
        setPhase(.starting)
        let id = recordingID

        let current = settings()
        if current.effective(bundleID: target?.bundleID).mode != .raw, current.llm.enabled {
            let pipeline = pipeline
            Task { await pipeline.warmup(settings: current) }
        }
        Task { await openMicrophone(id) }
    }

    private func openMicrophone(_ id: Int) async {
        let error: (any Error)?
        do {
            try await recorder.start()
            error = nil
        } catch let failure {
            error = failure
        }
        guard id == recordingID, phase == .starting else {
            // Cancelled while the microphone was opening: make sure it is not left running,
            // unless a newer recording owns it by now.
            if phase == .idle { recorder.cancel() }
            return
        }
        if let error {
            log.warning("microphone failed to open: \(error.localizedDescription, privacy: .public)")
            let denied = error as? MicrophoneError == .permissionDenied
            capture(trace, recording: nil, peak: 0)
            endTrace(trace, denied ? .microphoneDenied : .microphoneFailed)
            setPhase(.idle)
            fail(denied ? .microphoneDenied : .microphoneFailed)
            return
        }
        setPhase(.recording)
        microphoneName = recorder.deviceName
        if let journal, let trace, settings().history.enabled {
            trace.draft = journal.begin(DraftInfo(record: trace.record, appName: target?.name))
            trace.lastAppend = now()
        }
        silence = SilenceDetector(at: recorder.elapsed)
        assign(\.showsMicrophoneName, true)
        nameUntil = now() + 2
        if let missing = recorder.stats.missingDevice { setHint("\(missing) 没接上，在用 \(recorder.deviceName)") }
        play(.start)
        log.info("recording started")
    }

    private func abortStarting(_ message: Notice) {
        capture(trace, recording: nil, peak: 0)
        endTrace(trace, message == .tooShort ? .tooShort : .cancelled)
        recorder.cancel()
        recordingID += 1
        setPhase(.idle)
        if message == .tooShort { fail(message) } else { show(message) }
    }

    /// `.microphoneStopped`: the watchdog gave up; what was recorded is used if it is long enough and has a signal.
    private func finishRecording(endedBy: DiagnosticEndedBy = .user) {
        let microphoneStopped = endedBy == .microphoneStopped
        trace?.record.endedBy = endedBy
        let peak = recorder.peak
        let stats = recorder.stats
        journalNewSamples(trace)
        let recording = recorder.stop()
        recordingID += 1
        let seconds = recording.sampleRate > 0 ? Double(recording.samples.count) / Double(recording.sampleRate) : 0
        let current = trace
        capture(current, recording: recording, peak: peak, stats: stats)
        if microphoneStopped, seconds < settings().audio.minSeconds || peak < Self.minPeak {
            log.info("microphone stopped, nothing usable")
            current?.draft?.discard()
            endTrace(current, .microphoneStopped)
            setPhase(.idle)
            fail(.microphoneStopped)
        } else if seconds < settings().audio.minSeconds {
            log.info("recording too short")
            current?.draft?.discard()
            endTrace(current, .tooShort)
            setPhase(.idle)
            fail(.tooShort)
        } else if peak < Self.minPeak {
            log.info("recording has no signal")
            current?.draft?.discard()
            endTrace(current, .noSignal)
            setPhase(.idle)
            fail(.noSignal)
        } else {
            log.info("recording stopped: \(seconds, format: .fixed(precision: 1)) s")
            play(.stop)
            if microphoneStopped {
                feedback.notify(title: "麦克风中途停止工作，只录到前 \(OverlayContent.clock(seconds))", body: "已录到的部分照常处理")
            }
            process(recording, target: target, trace: current)
        }
    }

    /// Hands what the microphone recorded since the last time to the draft (which writes it elsewhere).
    private func journalNewSamples(_ trace: Trace?) {
        guard let trace, let draft = trace.draft else { return }
        trace.lastAppend = now()
        for part in recorder.takeNewSamples() { draft.append(part) }
    }

    /// Before the app quits: whatever is being recorded goes to the draft and the disk. Delivers nothing, plays
    /// nothing and leaves the screen alone; the recording is found again at the next launch.
    public func prepareToQuit() {
        if phase == .recording { journalNewSamples(trace) }
        journal?.flush()
    }

    // MARK: Processing

    private func process(_ recording: Recording, target: AppInfo?, trace: Trace?) {
        currentJob += 1
        let job = currentJob
        setPhase(.transcribing)
        jobTasks[job] = Task { await run(job, recording, target, trace) }
    }

    private func isCurrent(_ job: Int) -> Bool { job == currentJob && !Task.isCancelled }

    /// One status for the history and the screen. The record is written even when the job was cancelled:
    /// it holds the real outcome. Failing to write only goes to the log.
    private func write(_ record: HistoryRecord?) async -> HistoryRecord? {
        await store(record).record
    }

    /// `stored`: the history really has this state now.
    private func store(_ record: HistoryRecord?) async -> (record: HistoryRecord?, stored: Bool) {
        guard var record else { return (nil, false) }
        do {
            if record.id == nil {
                record.id = try await history.insert(record)
            } else {
                try await history.update(record)
            }
            return (record, true)
        } catch {
            log.error("history write failed: \(error.localizedDescription, privacy: .public)")
            return (record, false)
        }
    }

    private func run(_ job: Int, _ recording: Recording, _ target: AppInfo?, _ trace: Trace?) async {
        defer { jobTasks[job] = nil }
        let started = ContinuousClock.now
        let current = settings()
        let eff = current.effective(bundleID: target?.bundleID)
        var draft = trace?.draft
        func settleDraft() {
            draft?.discard()
            draft = nil
        }
        // With the history off there is nothing to keep the words in, and the user does not want them kept.
        if !current.history.enabled { settleDraft() }

        let samples = await Task.detached(priority: .userInitiated) {
            resample(recording.samples, from: recording.sampleRate, to: Pipeline.sampleRate)
        }.value

        // The record exists before recognition starts, so a crash or a failure still leaves the recording findable.
        var record: HistoryRecord?
        if current.history.enabled {
            var audioPath: String?
            if current.history.keepAudio {
                do {
                    audioPath = try await history.saveAudio(samples, sampleRate: Pipeline.sampleRate, at: Date())
                } catch {
                    log.error("saving the recording failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            let first = await store(
                HistoryRecord(
                    createdAt: HistoryStore.createdAt(), mode: eff.mode.rawValue, status: "processing",
                    appName: target?.name, appBundleID: target?.bundleID,
                    audioSeconds: round2(Double(samples.count) / Double(Pipeline.sampleRate)),
                    sttEngine: pipeline.sttName, audioPath: audioPath))
            record = first.record
            // The history holds the recording: the draft has done its job. Without a saved file it waits for the words.
            if first.stored, audioPath != nil { settleDraft() }
        }

        func markCancelled() async {
            settleDraft()
            record?.status = "cancelled"
            record = await write(record)
            endTrace(trace, .cancelled)
        }

        guard isCurrent(job) else { return await markCancelled() }

        trace?.record.prepareMs = started.millisecondsUntilNow()
        let transcript: Transcript
        do {
            transcript = try await pipeline.transcribe(samples, settings: current)
        } catch is CancellationError {
            return await markCancelled()
        } catch {
            log.error("recognition failed: \(error.localizedDescription, privacy: .public)")
            record?.status = "error"
            record?.error = error.localizedDescription
            record = await write(record)
            endTrace(trace, .recognitionFailed)
            if isCurrent(job) {
                setPhase(.idle)
                fail(.recognitionFailed)
                feedback.notify(title: Notice.recognitionFailed.text, body: error.localizedDescription)
            }
            return
        }

        // Keep the words first, then look at whether anyone still wants them.
        record?.rawText = transcript.raw
        record?.sttMs = transcript.milliseconds
        trace?.record.sttMs = transcript.milliseconds
        trace?.record.segments = transcript.segments
        record?.audioSeconds = round2(transcript.audioSeconds)
        let words = await store(record)
        record = words.record
        if words.stored { settleDraft() }
        guard isCurrent(job) else { return await markCancelled() }

        if let foreign = transcript.segments?.foreignSeconds, foreign > foreignSecondsWorthTelling {
            let saved = words.stored && record?.audioPath != nil
            feedback.notify(
                title: "有 \(Int(foreign.rounded())) 秒的话没有写进去", body: "识别成了别的语言。" + (saved ? "录音在历史里" : ""))
        }
        if transcript.kind != .text {
            record?.status = "empty"
            record?.error = transcript.emptyReason
            record = await write(record)
            endTrace(trace, transcript.kind == .lowDensity ? .backgroundNoise : .noText)
            if isCurrent(job) {
                setPhase(.idle)
                fail(transcript.kind == .lowDensity ? .backgroundSound(recordID: record?.id) : (trace?.heardNoSound == true ? .noTextAfterSilence : .noText))
            }
            return
        }

        setPhase(.organizing)
        let organized: Organized
        do {
            organized = try await pipeline.organize(transcript.raw, mode: eff.mode, settings: current)
        } catch {
            // organize throws nothing but CancellationError.
            return await markCancelled()
        }

        record?.finalText = organized.final
        record?.llmModel = organized.model
        record?.llmMs = organized.milliseconds
        if organized.fallback { record?.error = "\(Self.polishFailedPrefix)\(organized.error ?? "")" }
        if let trace {
            trace.record.organizeMs = organized.usedLLM || organized.fallback ? organized.milliseconds : nil
            trace.record.usedFallback = organized.fallback
            // The kind and the error's own description; the full message may quote the server's reply.
            trace.record.fallbackReason =
                organized.fallback ? [organized.errorKind?.rawValue, organized.errorSummary].compactMap { $0 }.joined(separator: "：") : nil
        }
        if organized.fallback, organized.errorKind == .connection {
            setHealth(.unreachable)
        } else if organized.usedLLM, !organized.fallback {
            setHealth(.available)
        }

        if organized.final.isEmpty {
            record?.status = "empty"
            record?.error = organized.error
            record = await write(record)
            endTrace(trace, .noText)
            if isCurrent(job) {
                setPhase(.idle)
                fail(trace?.heardNoSound == true ? .noTextAfterSilence : .noText)
            }
            return
        }

        // The last look before the text leaves: after this it can no longer be taken back.
        guard isCurrent(job) else { return await markCancelled() }

        // Like Python's total_ms: without the wait for the paste.
        record?.totalMs = started.millisecondsUntilNow()
        let deliveryStarted = ContinuousClock.now
        // N19 comes before every other check: the user left, so nothing is pasted or sent.
        let away = awayReason
        let status: DeliveryStatus
        if let away {
            log.info("user left (\(away.rawValue, privacy: .public)), delivery is copy-only")
            status = delivery.copy(organized.final)
        } else {
            status = await delivery.deliver(
                organized.final, to: target, autoSend: eff.autoSend && !organized.fallback, sendKey: eff.sendKey,
                stillHere: { [weak self] in self?.awayReason == nil })
        }
        // Leaving in the middle of the delivery counts too: `deliver` looks before every key.
        let left = awayReason
        trace?.record.away = left?.rawValue
        trace?.record.deliveryMs = deliveryStarted.millisecondsUntilNow()
        trace?.record.delivery = status.rawValue
        record?.status = status.historyStatus
        let written = await store(record)
        record = written.record
        switch status {
        case .sent: endTrace(trace, .sent)
        case .pasted, .pastedNotSent: endTrace(trace, .pasted)
        case .copied: endTrace(trace, .copied)
        case .failed: endTrace(trace, .deliveryFailed)
        }
        log.info(
            "delivered: \(status.rawValue, privacy: .public), \(visibleLength(organized.final)) characters, \(started.millisecondsUntilNow()) ms"
        )
        guard isCurrent(job) else { return }

        if let left, status == .copied {
            let how = written.stored ? "按 ⌘V 粘贴，文字也在历史里" : "按 ⌘V 粘贴"
            feedback.notify(title: left.notificationTitle, body: organized.fallback ? "整理失败，复制的是原文。" + how : how)
        }
        assign(\.lastText, organized.final)
        setPhase(.idle)
        let polished = organized.usedLLM && !organized.fallback
        let inTerminal = target.map { AppSettings.terminalBundleIDs.contains($0.bundleID) } ?? false
        if status == .failed {
            let failed = Notice.clipboardFailed(recordID: record?.id)
            fail(failed)
            feedback.notify(title: failed.text, body: "剪贴板写不进去")
        } else if organized.fallback {
            let off = organized.errorKind == .connection
            let failed = status == .copied ? (off ? Notice.llmOffCopied : .fallbackCopied) : (off ? .llmOffPasted : .fallbackPasted)
            fail(failed)
            if left == nil || status != .copied { feedback.notify(title: failed.text, body: organized.error ?? "") }
        } else {
            switch status {
            case .sent: show(.sent(to: target?.name, polished: polished))
            case .copied: show(.copied(polished: polished))
            case .pastedNotSent: show(.pastedNotSent(polished: polished))
            default:
                let terminalRule = !eff.autoSend && inTerminal && current.output.autoSend
                show(terminalRule ? .pastedInTerminal(polished: polished) : .pasted(to: target?.name, polished: polished))
            }
        }
    }

    // MARK: Test support

    /// Waits for every running job, including cancelled ones that are still writing their record.
    func drain() async {
        while let task = jobTasks.values.first { await task.value }
    }
}
