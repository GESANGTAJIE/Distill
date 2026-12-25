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

    @Test func theOrderIsAccessibilityMicrophoneModelAppFilesPythonLLMHistory() throws {
        let all = problems {
            $0.historyProblem = "历史库打不开"
            $0.llm = .unreachable
            $0.pythonRunning = true
            $0.appFilesBroken = true
            $0.speechModel = .missing
            $0.microphoneDenied = true
            $0.accessibilityGranted = false
        }
        #expect(all.map(\.kind) == [.accessibility, .microphone, .speechModel, .appFiles, .pythonVersion, .llm, .history])
        #expect(all.map(\.id) == Array(0..<7))
    }

    @Test func brokenAppFilesAreOneLineWithoutAButtonThatLightsTheDot() throws {
        let found = try #require(problems { $0.appFilesBroken = true }.first)
        #expect(found.kind == .appFiles)
        #expect(found.text == "App 文件不完整，长段录音可能识别不好：请重新安装 Distill")
        #expect(found.buttonTitle == nil && found.action == nil)
        #expect(shouldShowMenuBarDot([found]))
        #expect(problems { $0.appFilesBroken = false }.isEmpty)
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
        let all = problems { $0.notificationsDenied = true; $0.historyProblem = "历史库打不开"; $0.settingsProblem = UnreadableSettings.problemMessage }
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

    /// docs/mac-app/design.md section 4: the four speech model lines, all with the same button and the same action.
    @Test func theSpeechModelLinesFollowTheTable() throws {
        let cases: [(SpeechModelStatus, Bool, String)] = [
            (.missing, false, "还没装语音模型，不能录音：点此去下载"),
            (.missing, true, "正在下载语音模型，下完才能录音：点此去下载"),
            (.unloadable("坏了"), false, "语音模型无法加载，不能录音：点此去下载"),
            (.mismatch, false, "语音模型文件和官方版本不一致，识别可能出错：点此去下载"),
        ]
        for (status, downloading, text) in cases {
            let found = try #require(problems { $0.speechModel = status; $0.speechModelDownloading = downloading }.first)
            #expect(found.text == text)
            #expect(found.kind == .speechModel && found.buttonTitle == "去下载" && found.action == .openSpeechModelStep)
            #expect(found.affectsUse, "\(text)")
        }
        #expect(shouldShowMenuBarDot(problems { $0.speechModel = .mismatch }))
        #expect(problems { $0.speechModel = .ready }.isEmpty && problems { $0.speechModel = .checking }.isEmpty)
        #expect(!problems { $0.speechModel = .unloadable("原因只进日志") }.contains { $0.text.contains("原因只进日志") })
    }

    @Test func theSuggestedModelIsQwen3() {
        #expect(LLMPolisher.suggestedModel == "qwen3:8b")
        #expect(LLMPolisher.noModelMessage.contains("ollama pull qwen3:8b"))
    }

    @Test func theReportHasOneLineForTheLastDownloadFailureOnlyWhenThereIsOne() {
        func report(_ failure: SpeechModelDownloadFailureInfo?) -> String {
            DiagnosticsReport.text(
                appVersion: "0.1", build: "7", osVersion: "15.7", problems: [], llm: .available, records: [],
                speechModelDownloadFailure: failure)
        }
        #expect(!report(nil).contains("语音模型下载失败"))
        let line = report(SpeechModelDownloadFailureInfo(kind: "unreachable", host: "hf-mirror.com", httpStatus: 503))
        #expect(line.contains("语音模型下载失败：unreachable，来源 hf-mirror.com，HTTP 503"))
        #expect(report(SpeechModelDownloadFailureInfo(kind: "mismatch", host: nil, httpStatus: nil)).contains("来源 无，HTTP 无"))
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
