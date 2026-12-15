import Testing

@testable import DistillCore

/// The menu's problem block (docs/mac-app/design.md section 4, plan 0007 R4).
@Suite struct ProblemsTests {
    private func problems(_ change: (inout ProblemInputs) -> Void) -> [Problem] {
        var input = ProblemInputs()
        change(&input)
        return menuProblems(input)
    }

    @Test func nothingWrongMeansNoProblems() throws {
        #expect(problems { _ in }.isEmpty)
        #expect(problems { $0.llm = .unknown }.isEmpty)
    }

    @Test func theOrderIsAccessibilityMicrophoneModelPythonLLMHistory() throws {
        let all = problems {
            $0.historyProblem = "历史库打不开"
            $0.llm = .unreachable
            $0.pythonRunning = true
            $0.speechProblem = "找不到语音模型文件"
            $0.microphoneDenied = true
            $0.accessibilityGranted = false
        }
        #expect(all.map(\.kind) == [.accessibility, .microphone, .speechModel, .pythonVersion, .llm, .history])
        #expect(all.map(\.id) == Array(0..<6))
    }

    @Test func permissionsOpenTheirSettings() throws {
        let all = problems {
            $0.accessibilityGranted = false
            $0.microphoneDenied = true
        }
        #expect(try all.element(0).action == .openAccessibilitySettings && all.element(0).text == "没有辅助功能权限，快捷键不能用：点此打开设置")
        #expect(try all.element(1).action == .openMicrophoneSettings)
    }

    @Test func unreachableOllamaOffersTheRightRemedy() throws {
        let brew = problems { $0.llm = .unreachable; $0.ollama = .homebrew }
        #expect(brew.first?.text == "大模型没开，整理会退回原文：点此复制启动命令")
        #expect(brew.first?.action == .copy("brew services start ollama"))
        let app = problems { $0.llm = .unreachable; $0.ollama = .app }
        #expect(app.first?.text == "大模型没开，整理会退回原文：点此打开 Ollama")
        #expect(app.first?.action == .openOllamaApp)
        let none = problems { $0.llm = .unreachable; $0.ollama = .none }
        #expect(none.first?.text == "大模型没开，整理会退回原文：连不上 http://127.0.0.1:11434，请先启动它")
        #expect(none.first?.action == nil)
    }

    @Test func anotherBackendOrARemoteAddressHasNoAction() throws {
        let other = problems {
            $0.llm = .unreachable
            $0.backend = .openai
            $0.baseURL = "http://127.0.0.1:1234"
            $0.ollama = .homebrew
        }
        #expect(other.first?.action == nil && other.first?.text.contains("http://127.0.0.1:1234") == true)
        let remote = problems { $0.llm = .unreachable; $0.baseURL = "http://example.com:11434"; $0.ollama = .homebrew }
        #expect(remote.first?.action == nil)
    }

    @Test func aMissingModelOffersThePullCommandForOllama() throws {
        let ollama = problems { $0.llm = .modelMissing("qwen2.5:7b") }
        #expect(ollama.first?.text == "找不到模型 qwen2.5:7b：点此复制下载命令")
        #expect(ollama.first?.action == .copy("ollama pull qwen2.5:7b"))
        let other = problems { $0.llm = .modelMissing("m"); $0.backend = .openai }
        #expect(other.first?.action == nil)
    }

    @Test func theNotificationProblemComesLastWithItsText() throws {
        let all = problems { $0.notificationsDenied = true; $0.historyProblem = "历史库打不开" }
        #expect(all.map(\.kind) == [.history, .notifications])
        #expect(all.last?.text == "没有通知权限，整理失败时不会提醒你：点此打开设置")
        #expect(all.last?.action == .openNotificationSettings)
        #expect(problems { _ in }.isEmpty)
    }

    @Test func unreadableSettingsComeAfterHistoryAndBeforeNotificationsWithAButtonToTheSettingsPage() throws {
        let all = problems { $0.notificationsDenied = true; $0.historyProblem = "历史库打不开"; $0.settingsUnreadable = true }
        #expect(all.map(\.kind) == [.history, .settings, .notifications])
        let found = try #require(all.first { $0.kind == .settings })
        #expect(found.text == "有设置读不出来，已改回默认值：点此查看设置")
        #expect(found.message == "有设置读不出来，已改回默认值" && found.buttonTitle == "查看设置" && found.action == .openSettingsPage)
        #expect(found.affectsUse && shouldShowMenuBarDot([found]))
        #expect(problems { _ in }.isEmpty)
    }

    @Test func onlyNotificationsDoesNotLightTheDot() throws {
        #expect(!shouldShowMenuBarDot(problems { $0.notificationsDenied = true }))
        #expect(!shouldShowMenuBarDot([]))
        #expect(shouldShowMenuBarDot(problems { $0.notificationsDenied = true; $0.microphoneDenied = true }))
        #expect(shouldShowMenuBarDot(problems { $0.llm = .unreachable }))
    }

    @Test func installDetectionLooksAtTheUsualPaths() throws {
        #expect(OllamaInstall.detect { $0 == "/opt/homebrew/opt/ollama" } == .homebrew)
        #expect(OllamaInstall.detect { $0 == "/usr/local/opt/ollama" } == .homebrew)
        #expect(OllamaInstall.detect { $0 == "/Applications/Ollama.app" } == .app)
        #expect(OllamaInstall.detect { _ in true } == .homebrew)
        #expect(OllamaInstall.detect { _ in false } == .none)
    }

    /// The window shows `message` and `buttonTitle`; the menu joins `message` and `menuHint` into the old sentence.
    @Test func theMenuLineIsTheMessageAndTheHintJoined() throws {
        let access = problems { $0.accessibilityGranted = false }.first
        #expect(access?.message == "没有辅助功能权限，快捷键不能用")
        #expect(access?.menuHint == "点此打开设置" && access?.buttonTitle == "打开设置")
        #expect(access?.text == "没有辅助功能权限，快捷键不能用：点此打开设置")
        let brew = problems { $0.llm = .unreachable; $0.ollama = .homebrew }.first
        #expect(brew?.buttonTitle == "复制启动命令" && brew?.message == "大模型没开，整理会退回原文")
        let app = problems { $0.llm = .unreachable; $0.ollama = .app }.first
        #expect(app?.buttonTitle == "打开 Ollama")
        let pull = problems { $0.llm = .modelMissing("qwen2.5:7b") }.first
        #expect(pull?.buttonTitle == "复制下载命令" && pull?.message == "找不到模型 qwen2.5:7b")
        // Without a remedy there is no button, and the whole sentence is the message.
        let none = problems { $0.llm = .unreachable }.first
        #expect(none?.buttonTitle == nil && none?.menuHint == "" && none?.text == none?.message)
        #expect(problems { $0.pythonRunning = true }.first?.text == "Python 版还在运行，会重复录音：请先退出它")
    }

    @Test func onlyProblemsThatBreakUseCountForTheWindow() throws {
        let all = problems { $0.notificationsDenied = true; $0.microphoneDenied = true }
        #expect(all.map(\.affectsUse) == [true, false])
    }

    @Test func theReportListsProblemsAndRecords() throws {
        let record = DiagnosticRecord(time: "2026-12-15T10:00:00+08:00", targetBundleID: "com.x", mode: "pyramid", outcome: .sent)
        let text = DiagnosticsReport.text(
            appVersion: "0.1", build: "7", osVersion: "15.7", problems: problems { $0.llm = .unreachable },
            llm: .unreachable, records: [record])
        #expect(text.contains("Distill 0.1（7）") && text.contains("macOS 15.7"))
        #expect(text.contains("大模型：unreachable") && text.contains("- 大模型没开"))
        let withNotifications = DiagnosticsReport.text(
            appVersion: "0.1", build: "7", osVersion: "15.7", problems: problems { $0.notificationsDenied = true },
            llm: .available, records: [])
        #expect(withNotifications.contains("- 没有通知权限，整理失败时不会提醒你：点此打开设置"))
        #expect(text.contains("最近 1 次录音：") && text.contains("2026-12-15T10:00:00+08:00 | sent | com.x"))
    }
}
