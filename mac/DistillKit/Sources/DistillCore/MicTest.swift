import Foundation
import Observation
import os

private let log = Logger(subsystem: "app.distill", category: "mic-test")

public enum MicTestFailure: Equatable, Sendable {
    case permission
    case unavailable
}

public enum MicTestState: Equatable, Sendable {
    case idle
    case opening
    case listening(device: String, heard: Bool)
    case finished(device: String, heard: Bool)
    case failed(MicTestFailure)

    public var isRunning: Bool {
        switch self {
        case .opening, .listening: true
        case .idle, .finished, .failed: false
        }
    }
}

/// "试一下" on the settings page: opens the microphone for at most ten seconds and shows its level. It has a recorder of
/// its own, never the one dictation uses, and what it hears is thrown away: nothing is kept or stored.
///
/// The microphone must not stay open: it is let go when the time is up, on a second press, and (through `cancel()`)
/// when the page is left, the window is closed, a recording starts or the app quits. Another microphone chosen while it
/// listens makes it start again on the new one.
@MainActor @Observable
public final class MicTest {
    public nonisolated static let limit: Duration = .seconds(10)

    public private(set) var state = MicTestState.idle
    /// Smoothed level (RMS x 8) of the microphone; 0 while nothing is open.
    public private(set) var level: Float = 0

    @ObservationIgnored private let makeRecorder: @MainActor () -> any MicRecorder
    @ObservationIgnored private let isRecording: @MainActor () -> Bool
    @ObservationIgnored private let deviceSetting: @MainActor () -> String
    @ObservationIgnored private let limit: Duration
    @ObservationIgnored private let tick: Duration
    @ObservationIgnored private var recorder: (any MicRecorder)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    /// `isRecording`: the microphone is open for a dictation. `deviceSetting` is the chosen microphone's name.
    public init(
        makeRecorder: @escaping @MainActor () -> any MicRecorder, isRecording: @escaping @MainActor () -> Bool,
        deviceSetting: @escaping @MainActor () -> String, limit: Duration = MicTest.limit, tick: Duration = .milliseconds(50)
    ) {
        self.makeRecorder = makeRecorder
        self.isRecording = isRecording
        self.deviceSetting = deviceSetting
        self.limit = limit
        self.tick = tick
    }

    /// Nothing is open and nothing is waiting.
    public var isIdle: Bool { task == nil && recorder == nil }

    /// The button: start, or end it and say what was heard.
    public func toggle() {
        switch state {
        case .listening: end()
        case .opening: cancel()
        case .idle, .finished, .failed: start()
        }
    }

    /// Refused while a dictation has the microphone.
    public func start() {
        guard !isRecording(), !state.isRunning else { return }
        begin()
    }

    /// Lets the microphone go and forgets the test: the page was left, the window closed, a recording starts, the app quits.
    public func cancel() {
        guard recorder != nil || task != nil || state != .idle else { return }
        release()
        state = .idle
    }

    private func release() {
        generation += 1
        task?.cancel()
        task = nil
        recorder?.cancel()
        recorder = nil
        level = 0
    }

    /// Ends the test with a result: the time is up, or the button was pressed while listening.
    private func end() {
        guard case .listening(let device, let heard) = state else { return }
        release()
        state = .finished(device: device, heard: heard)
    }

    private func fail(_ reason: MicTestFailure) {
        release()
        state = .failed(reason)
    }

    private func begin() {
        release()
        let mine = generation
        let recorder = makeRecorder()
        self.recorder = recorder
        let chosen = deviceSetting()
        state = .opening
        task = Task {
            do {
                try await recorder.start()
            } catch {
                guard mine == generation else { return }
                log.info("the microphone test could not open the microphone")
                fail((error as? MicrophoneError) == .permissionDenied ? .permission : .unavailable)
                return
            }
            // Opening takes time: look again at whether this test is still wanted.
            guard !Task.isCancelled, mine == generation else { return }
            var heard = false
            state = .listening(device: recorder.deviceName, heard: false)
            let began = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: tick)
                guard !Task.isCancelled, mine == generation else { return }
                if isRecording() {
                    cancel()
                    return
                }
                if deviceSetting() != chosen {
                    begin()
                    return
                }
                if recorder.health == .stopped {
                    fail(.unavailable)
                    return
                }
                level = recorder.level
                if !heard, level >= SilenceDetector.threshold {
                    heard = true
                    state = .listening(device: recorder.deviceName, heard: true)
                }
                if began.duration(to: .now) >= limit {
                    end()
                    return
                }
            }
        }
    }
}

/// What the page shows for the test.
public struct MicTestContent: Equatable, Sendable {
    public var showsMeter: Bool
    public var buttonTitle: String
    public var buttonEnabled: Bool
    public var text: String?
    public var isProblem: Bool
    /// Set when the microphone permission is what is missing: the way to the system's settings.
    public var settingsButton: String?

    public static func make(state: MicTestState, isRecording: Bool) -> MicTestContent {
        switch state {
        case .idle:
            return MicTestContent(
                showsMeter: false, buttonTitle: "试一下", buttonEnabled: !isRecording, text: isRecording ? "正在录音，说完再试" : nil,
                isProblem: false)
        case .opening:
            return MicTestContent(showsMeter: true, buttonTitle: "停止", buttonEnabled: true, text: "正在打开麦克风…", isProblem: false)
        case .listening(let device, let heard):
            return MicTestContent(
                showsMeter: true, buttonTitle: "停止", buttonEnabled: true,
                text: heard ? "听到了，用的是 \(device)" : "正在听，用的是 \(device)", isProblem: false)
        case .finished(let device, let heard):
            return MicTestContent(
                showsMeter: false, buttonTitle: "试一下", buttonEnabled: !isRecording,
                text: heard ? "听到了，用的是 \(device)" : "没听到声音。换一个麦克风，或检查它有没有静音", isProblem: !heard)
        case .failed(.permission):
            return MicTestContent(
                showsMeter: false, buttonTitle: "试一下", buttonEnabled: !isRecording, text: "没有麦克风权限", isProblem: true,
                settingsButton: "打开设置")
        case .failed(.unavailable):
            return MicTestContent(
                showsMeter: false, buttonTitle: "试一下", buttonEnabled: !isRecording, text: "麦克风打不开，换一个麦克风再试",
                isProblem: true)
        }
    }

    init(
        showsMeter: Bool, buttonTitle: String, buttonEnabled: Bool, text: String?, isProblem: Bool, settingsButton: String? = nil
    ) {
        self.showsMeter = showsMeter
        self.buttonTitle = buttonTitle
        self.buttonEnabled = buttonEnabled
        self.text = text
        self.isProblem = isProblem
        self.settingsButton = settingsButton
    }
}
