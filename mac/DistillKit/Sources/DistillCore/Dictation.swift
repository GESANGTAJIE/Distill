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

    public init(
        deviceName: String, transport: String, isSystemDefault: Bool, sampleRate: Int, firstBufferDelay: Double?,
        bufferCount: Int, reopenCount: Int, engineRestarts: Int = 0
    ) {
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
}

@MainActor
public protocol TextDelivery: AnyObject {
    func frontmostApp() -> AppInfo?
    /// An implementation falls back to copying by itself; `.failed` means even the clipboard could not be written.
    /// It must check for task cancellation before it presses the send key.
    func deliver(_ text: String, to target: AppInfo?, autoSend: Bool, sendKey: SendKey) async -> DeliveryStatus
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
    public private(set) var isLocked = false
    public private(set) var target: AppInfo?
    public private(set) var notice: Notice?
    public private(set) var hint: String?
    public private(set) var isSilent = false
    /// The microphone delivers nothing and is being reopened.
    public private(set) var isReopening = false
    /// For 2 seconds after recording starts or the microphone changes.
    public private(set) var showsMicrophoneName = false
    public private(set) var phaseStartedAt: TimeInterval = 0
    public private(set) var lastText: String?

    // MARK: Internals

    private struct Recoverable {
        var recording: Recording
        var target: AppInfo?
        var until: TimeInterval
    }

    @ObservationIgnored private let recorder: any MicRecorder
    @ObservationIgnored private let delivery: any TextDelivery
    @ObservationIgnored private let feedback: any DictationFeedback
    @ObservationIgnored private let history: any HistorySink
    @ObservationIgnored private let pipeline: Pipeline
    @ObservationIgnored private let settings: @MainActor () -> AppSettings
    @ObservationIgnored private let now: @MainActor () -> TimeInterval
    @ObservationIgnored private let autoTick: Bool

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
    @ObservationIgnored private var tickTask: Task<Void, Never>?

    private static let lowDensityMessage = "识别到的内容太少，可能是背景声，未发送（原文已存入历史）"
    private static let minPeak: Float = 1e-4
    private static let recoverableSeconds: TimeInterval = 10

    /// `settings` and `now` are read every time they are needed, so changes apply to the next recording.
    /// `autoTick: false` leaves calling `tick()` to the caller (tests).
    public init(
        recorder: any MicRecorder, delivery: any TextDelivery, feedback: any DictationFeedback,
        history: any HistorySink, pipeline: Pipeline,
        settings: @escaping @MainActor () -> AppSettings,
        now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        autoTick: Bool = true
    ) {
        self.recorder = recorder
        self.delivery = delivery
        self.feedback = feedback
        self.history = history
        self.pipeline = pipeline
        self.settings = settings
        self.now = now
        self.autoTick = autoTick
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
            assign(\.isReopening, false)
            assign(\.showsMicrophoneName, false)
            nameUntil = nil
        }
        // A hint belongs to the phase it was shown in; organizing follows transcribing, so it stays through that.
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
            recorder.cancel()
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

    /// Esc or the overlay's cross.
    public func cancel() {
        switch phase {
        case .idle:
            break
        case .starting:
            abortStarting(.cancelled(canRecover: false))
        case .recording:
            let elapsed = recorder.elapsed
            if elapsed >= Self.recoverableSeconds, recorder.peak >= Self.minPeak {
                let notice = Notice.cancelled(canRecover: true)
                recoverable = Recoverable(recording: recorder.stop(), target: target, until: now() + notice.seconds)
                show(notice)
            } else {
                recorder.cancel()
                show(.cancelled(canRecover: false))
            }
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
        process(saved.recording, target: saved.target)
    }

    public func switchMicrophone(to deviceID: String) async {
        guard phase == .recording else { return }
        let id = recordingID
        do {
            try await recorder.switchInput(to: deviceID)
            guard id == recordingID, phase == .recording else { return }
            silence.restart(at: recorder.elapsed)
            assign(\.isSilent, false)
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
            let elapsed = recorder.elapsed
            let health = recorder.health
            assign(\.isReopening, health == .reopening)
            if health == .stopped {
                if !isLocked { ignoreNextUp = true }
                return finishRecording(microphoneStopped: true)
            }
            assign(\.isSilent, silence.update(level: recorder.level, at: elapsed))
            if elapsed >= settings().audio.maxSeconds {
                if !isLocked { ignoreNextUp = true }
                finishRecording()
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
        ignoreNextUp = false
        recoverable = nil
        clearMessages()
        assign(\.target, delivery.frontmostApp())
        assign(\.isLocked, toggle)
        assign(\.isSilent, false)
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
            log.warning("microphone failed to open")
            setPhase(.idle)
            fail(error as? MicrophoneError == .permissionDenied ? .microphoneDenied : .microphoneFailed)
            return
        }
        setPhase(.recording)
        silence = SilenceDetector(at: recorder.elapsed)
        assign(\.showsMicrophoneName, true)
        nameUntil = now() + 2
        play(.start)
        log.info("recording started")
    }

    private func abortStarting(_ message: Notice) {
        recorder.cancel()
        recordingID += 1
        setPhase(.idle)
        if message == .tooShort { fail(message) } else { show(message) }
    }

    /// `microphoneStopped`: the watchdog gave up; what was recorded is used if it is long enough and has a signal.
    private func finishRecording(microphoneStopped: Bool = false) {
        let peak = recorder.peak
        let recording = recorder.stop()
        recordingID += 1
        let seconds = recording.sampleRate > 0 ? Double(recording.samples.count) / Double(recording.sampleRate) : 0
        if microphoneStopped, seconds < settings().audio.minSeconds || peak < Self.minPeak {
            log.info("microphone stopped, nothing usable")
            setPhase(.idle)
            fail(.microphoneStopped)
        } else if seconds < settings().audio.minSeconds {
            log.info("recording too short")
            setPhase(.idle)
            fail(.tooShort)
        } else if peak < Self.minPeak {
            log.info("recording has no signal")
            setPhase(.idle)
            fail(.noSignal)
        } else {
            log.info("recording stopped: \(seconds, format: .fixed(precision: 1)) s")
            play(.stop)
            if microphoneStopped {
                feedback.notify(title: "麦克风中途停止工作，只录到前 \(OverlayContent.clock(seconds))", body: "已录到的部分照常处理")
            }
            process(recording, target: target)
        }
    }

    // MARK: Processing

    private func process(_ recording: Recording, target: AppInfo?) {
        currentJob += 1
        let job = currentJob
        setPhase(.transcribing)
        jobTasks[job] = Task { await run(job, recording, target) }
    }

    private func isCurrent(_ job: Int) -> Bool { job == currentJob && !Task.isCancelled }

    /// One status for the history and the screen. The record is written even when the job was cancelled:
    /// it holds the real outcome. Failing to write only goes to the log.
    private func write(_ record: HistoryRecord?) async -> HistoryRecord? {
        guard var record else { return nil }
        do {
            if record.id == nil {
                record.id = try await history.insert(record)
            } else {
                try await history.update(record)
            }
        } catch {
            log.error("history write failed: \(error.localizedDescription)")
        }
        return record
    }

    private func run(_ job: Int, _ recording: Recording, _ target: AppInfo?) async {
        defer { jobTasks[job] = nil }
        let started = ContinuousClock.now
        let current = settings()
        let eff = current.effective(bundleID: target?.bundleID)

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
                    log.error("saving the recording failed: \(error.localizedDescription)")
                }
            }
            record = await write(
                HistoryRecord(
                    createdAt: HistoryStore.createdAt(), mode: eff.mode.rawValue, status: "processing",
                    appName: target?.name, appBundleID: target?.bundleID,
                    audioSeconds: round2(Double(samples.count) / Double(Pipeline.sampleRate)),
                    sttEngine: pipeline.sttName, audioPath: audioPath))
        }

        func markCancelled() async {
            record?.status = "cancelled"
            record = await write(record)
        }

        guard isCurrent(job) else { return await markCancelled() }

        let transcript: Transcript
        do {
            transcript = try await pipeline.transcribe(samples, settings: current)
        } catch is CancellationError {
            return await markCancelled()
        } catch {
            log.error("recognition failed")
            record?.status = "error"
            record?.error = error.localizedDescription
            record = await write(record)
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
        record?.audioSeconds = round2(transcript.audioSeconds)
        record = await write(record)
        guard isCurrent(job) else { return await markCancelled() }

        if transcript.kind != .text {
            record?.status = "empty"
            record?.error =
                transcript.kind == .lowDensity
                ? Self.lowDensityMessage : (transcript.raw.isEmpty ? "没有识别到语音内容" : "没有识别到有效内容")
            record = await write(record)
            if isCurrent(job) {
                setPhase(.idle)
                fail(transcript.kind == .lowDensity ? .backgroundSound(recordID: record?.id) : .noText)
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
        if organized.fallback { record?.error = "整理失败：\(organized.error ?? "")" }

        if organized.final.isEmpty {
            record?.status = "empty"
            record?.error = organized.error
            record = await write(record)
            if isCurrent(job) {
                setPhase(.idle)
                fail(.noText)
            }
            return
        }

        // The last look before the text leaves: after this it can no longer be taken back.
        guard isCurrent(job) else { return await markCancelled() }

        // Like Python's total_ms: without the wait for the paste.
        record?.totalMs = started.millisecondsUntilNow()
        let status = await delivery.deliver(
            organized.final, to: target, autoSend: eff.autoSend && !organized.fallback, sendKey: eff.sendKey)
        record?.status = status.rawValue
        record = await write(record)
        log.info("delivered: \(status.rawValue), \(visibleLength(organized.final)) characters, \(started.millisecondsUntilNow()) ms")
        guard isCurrent(job) else { return }

        assign(\.lastText, organized.final)
        setPhase(.idle)
        let polished = organized.usedLLM && !organized.fallback
        let inTerminal = target.map { AppSettings.terminalBundleIDs.contains($0.bundleID) } ?? false
        if status == .failed {
            let failed = Notice.clipboardFailed(recordID: record?.id)
            fail(failed)
            feedback.notify(title: failed.text, body: "剪贴板写不进去")
        } else if organized.fallback {
            let failed = status == .copied ? Notice.fallbackCopied : Notice.fallbackPasted
            fail(failed)
            feedback.notify(title: failed.text, body: organized.error ?? "")
        } else {
            switch status {
            case .sent: show(.sent(to: target?.name, polished: polished))
            case .copied: show(.copied(polished: polished))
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
