import Foundation
import Testing

@testable import DistillCore

private let sentinel = "ZXQ-SECRET-7731"

/// One diagnostics record per recording, whatever way it ends (plan 0007, R5).
@MainActor @Suite struct DictationDiagnosticsTests {
    private func outcomes(_ e: Env) -> [DiagnosticOutcome] { e.diagnostics.records.map(\.outcome) }

    private func run(_ e: Env) async {
        await e.startRecording()
        await e.finishAndWait()
    }

    // MARK: Delivery

    @Test func everyDeliveryStatusHasItsOutcome() async throws {
        let cases: [(DeliveryStatus, DiagnosticOutcome)] = [
            (.sent, .sent), (.pasted, .pasted), (.copied, .copied), (.failed, .deliveryFailed),
        ]
        for (status, outcome) in cases {
            let e = Env()
            e.delivery.status = status
            await run(e)
            #expect(outcomes(e) == [outcome], "\(status)")
            #expect(e.diagnostics.records.first?.delivery == status.rawValue)
        }
    }

    @Test func theRecordCarriesTheMeasurements() async throws {
        let e = Env()
        e.recorder.peak = 0.5
        e.recorder.recording = Recording(samples: [Float](repeating: 0.1, count: 32000), sampleRate: 16000)
        e.recorder.stats.bufferCount = 41
        e.health.set { $0.result = .unreachable }
        e.dictation.refreshLLMHealth()
        await e.pump()
        await run(e)
        let r = try #require(e.diagnostics.records.first)
        #expect(r.targetBundleID == "com.example.chat" && r.mode == "pyramid")
        #expect(r.input == e.recorder.stats)
        #expect(r.recordedSeconds == 2)
        #expect(r.peakDbfs == -6.0)
        #expect(r.averageDbfs == -20.0)
        #expect(r.sttMs != nil && r.organizeMs != nil && r.deliveryMs != nil)
        #expect(r.llmHealth == "unreachable")
        #expect(!r.usedFallback && r.fallbackReason == nil)
        #expect(r.time.count == 25 && r.time.contains("T"))
    }

    @Test func aFallbackNamesTheKindAndOwnDescriptionOnly() async throws {
        let e = Env()
        e.polisher.set {
            $0.failure = "Ollama 返回错误（HTTP 500）：\(sentinel)"
            $0.failureKind = .http
            $0.failureSummary = "Ollama 返回错误（HTTP 500）"
        }
        await run(e)
        let r = try #require(e.diagnostics.records.first)
        #expect(r.usedFallback)
        #expect(r.fallbackReason == "http：Ollama 返回错误（HTTP 500）")
    }

    // MARK: Nothing delivered

    @Test func aShortRecording() async throws {
        let e = Env()
        e.recorder.recording = Recording(samples: [Float](repeating: 0.1, count: 3200), sampleRate: 16000)
        await run(e)
        #expect(outcomes(e) == [.tooShort])
    }

    @Test func noSignal() async throws {
        let e = Env()
        e.recorder.peak = 0.00005
        await run(e)
        #expect(outcomes(e) == [.noSignal])
        #expect(e.diagnostics.records.first?.input != nil)
    }

    @Test func theMicrophoneStoppedWithNothingUsable() async throws {
        let e = Env()
        e.recorder.recording = Recording(samples: [], sampleRate: 16000)
        e.recorder.peak = 0
        await e.startRecording()
        e.recorder.health = .stopped
        e.dictation.tick()
        await e.dictation.drain()
        #expect(outcomes(e) == [.microphoneStopped])
    }

    @Test func theMicrophoneStoppedButWhatWasRecordedIsUsed() async throws {
        let e = Env()
        e.recorder.stats.reopenCount = 2
        await e.startRecording()
        e.recorder.health = .stopped
        e.dictation.tick()
        await e.dictation.drain()
        #expect(outcomes(e) == [.sent])
        #expect(e.diagnostics.records.first?.input?.reopenCount == 2)
    }

    @Test func microphoneFailures() async throws {
        let denied = Env()
        denied.recorder.startError = MicrophoneError.permissionDenied
        await denied.startRecording()
        #expect(outcomes(denied) == [.microphoneDenied])
        let failed = Env()
        failed.recorder.startError = MicrophoneError.unavailable
        await failed.startRecording()
        #expect(outcomes(failed) == [.microphoneFailed])
    }

    @Test func recognitionFailureNoTextAndBackgroundSound() async throws {
        let broken = Env()
        broken.transcriber.set { $0.error = MicrophoneError.unavailable }
        await run(broken)
        #expect(outcomes(broken) == [.recognitionFailed])

        let empty = Env()
        empty.transcriber.set { $0.text = "" }
        await run(empty)
        #expect(outcomes(empty) == [.noText])

        let background = Env()
        background.recorder.recording = Recording(samples: [Float](repeating: 0.1, count: 16000 * 20), sampleRate: 16000)
        background.transcriber.set { $0.text = "嗯好的" }
        await run(background)
        #expect(outcomes(background) == [.backgroundNoise])
    }

    @Test func wordsThatCleanUpToNothingAreNoText() async throws {
        let e = Env()
        e.transcriber.set { $0.text = "呃 啊 嗯" }
        await run(e)
        #expect(outcomes(e) == [.noText])
    }

    // MARK: Cancelling

    @Test func escapeWhileOpeningAndWhileRecording() async throws {
        let opening = Env()
        opening.recorder.holdStart = true
        opening.send(.triggerDown)
        await opening.pump()
        opening.send(.escape)
        opening.recorder.releaseStart()
        await opening.pump()
        #expect(outcomes(opening) == [.cancelled])

        let recording = Env()
        await recording.startRecording()
        recording.send(.escape)
        #expect(outcomes(recording) == [.cancelled])
    }

    @Test func aSecondPressWhileOpeningIsTooShort() async throws {
        let e = Env()
        e.recorder.holdStart = true
        e.send(.triggerDown)
        await e.pump()
        e.send(.triggerDown)
        e.recorder.releaseStart()
        await e.pump()
        #expect(outcomes(e) == [.tooShort])
    }

    @Test func anotherKeyInHoldModeAbandonsTheRecording() async throws {
        let e = Env()
        e.useHoldMode()
        e.send(.triggerDown)
        await e.pump()
        e.send(.otherKey)
        #expect(outcomes(e) == [.abandoned])
    }

    @Test func cancellingWhileProcessingWritesOneRecordWhenTheJobEnds() async throws {
        for phase in [DictationPhase.transcribing, .organizing] {
            let e = Env()
            let gate = Gate()
            if phase == .transcribing { e.transcriber.set { $0.gate = gate } } else { e.polisher.set { $0.gate = gate } }
            await e.startRecording()
            e.send(.triggerDown)
            #expect(await gate.waitUntilEntered())
            #expect(e.dictation.phase == phase)
            e.send(.escape)
            await gate.release()
            await e.dictation.drain()
            #expect(outcomes(e) == [.cancelled], "\(phase)")
        }
    }

    @Test func aCancelledRecordingThatIsRecoveredCountsTwice() async throws {
        let e = Env()
        await e.startRecording()
        e.recorder.elapsed = 10
        e.send(.escape)
        #expect(outcomes(e) == [.cancelled])
        e.dictation.recover()
        await e.dictation.drain()
        #expect(outcomes(e) == [.cancelled, .sent])
        #expect(try e.diagnostics.records.element(1).recordedSeconds == 2)
    }

    @Test func eachRecordingWritesExactlyOne() async throws {
        let e = Env()
        for _ in 0..<3 { await run(e) }
        #expect(e.diagnostics.records.count == 3)
    }

    // MARK: No speech content

    @Test func nothingTheUserSaidReachesTheRecords() async throws {
        var lines: [String] = []
        // Successful polish, a fallback whose message quotes the server, a recognition error, a delivery failure.
        let scenarios: [(Env) -> Void] = [
            { e in e.polisher.set { $0.text = "整理后的\(sentinel)" } },
            {
                e in
                e.polisher.set {
                    $0.failure = "服务器说：\(sentinel)"
                    $0.failureKind = .http
                }
            },
            {
                e in
                e.polisher.set {
                    $0.failure = "服务器说：\(sentinel)"
                    $0.failureKind = .other
                    $0.failureSummary = "大模型的输出不完整"
                }
            },
            { e in e.transcriber.set { $0.error = SentinelError() } },
            { e in e.delivery.status = .failed },
            { e in e.transcriber.set { $0.text = "嗯\(sentinel)" } },
        ]
        for scenario in scenarios {
            let e = Env()
            e.transcriber.set { $0.text = "原文里有\(sentinel)可以按计划推进的事情" }
            scenario(e)
            await run(e)
            for record in e.diagnostics.records {
                lines.append(try record.jsonLine())
                lines.append(record.readableLine)
            }
        }
        #expect(lines.count >= 12)
        #expect(!lines.joined().contains(sentinel))
        #expect(!lines.joined().contains("原文里有"))
        #expect(!lines.joined().contains("整理后的"))
    }
}

private struct SentinelError: LocalizedError {
    var errorDescription: String? { "识别失败 \(sentinel)" }
}
