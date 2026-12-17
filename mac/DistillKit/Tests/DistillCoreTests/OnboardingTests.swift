import Foundation
import Testing

@testable import DistillCore

/// docs/mac-app/design.md section 5: the words, buttons and "继续" of every state, and N15's launch decision.
@Suite struct OnboardingTests {
    // MARK: Launch decision (N15)

    private func readiness(
        _ microphone: OnboardingMicrophone = .granted, listener: Bool = true, model: SpeechModelStatus = .ready
    ) -> OnboardingReadiness {
        OnboardingReadiness(microphone: microphone, listenerRunning: listener, speechModel: model)
    }

    @Test func aFirstLaunchWithEverythingReadyIsRememberedAndNotShown() {
        #expect(readiness().launch(completed: false) == .completeWithoutOpening)
        #expect(readiness(model: .mismatch).launch(completed: false) == .completeWithoutOpening)
        #expect(readiness(model: .checking).launch(completed: false) == .completeWithoutOpening)
    }

    @Test func aFirstLaunchOpensAtTheFirstStepThatIsNotReady() {
        #expect(readiness(.notDetermined, listener: false, model: .missing).launch(completed: false) == .open(.microphone))
        #expect(readiness(.denied).launch(completed: false) == .open(.microphone))
        #expect(readiness(.restricted).launch(completed: false) == .open(.microphone))
        #expect(readiness(listener: false, model: .missing).launch(completed: false) == .open(.accessibility))
        #expect(readiness(model: .missing).launch(completed: false) == .open(.model))
        #expect(readiness(model: .unloadable("x")).launch(completed: false) == .open(.model))
    }

    @Test func aCompletedGuideOnlyReopensForAModelThatCannotBeUsed() {
        #expect(readiness().launch(completed: true) == .dontOpen)
        #expect(readiness(.denied, listener: false).launch(completed: true) == .dontOpen)
        #expect(readiness(model: .mismatch).launch(completed: true) == .dontOpen)
        #expect(readiness(model: .checking).launch(completed: true) == .dontOpen)
        #expect(readiness(model: .missing).launch(completed: true) == .open(.model))
        #expect(readiness(model: .unloadable("x")).launch(completed: true) == .open(.model))
        // Even when the other steps are not ready: the model step is the one that matters.
        #expect(readiness(.denied, listener: false, model: .missing).launch(completed: true) == .open(.model))
    }

    @Test func theFirstUnreadyStepIsTryItWhenEverythingIsReady() {
        #expect(readiness().firstUnreadyStep == .tryIt)
        #expect(readiness(listener: false).firstUnreadyStep == .accessibility)
    }

    @Test func theCompletedFlagLivesInTheGivenDefaultsUnderItsOwnKey() {
        let defaults = InMemoryDefaults()
        let flag = OnboardingFlag(defaults: defaults)
        #expect(!flag.isCompleted)
        flag.isCompleted = true
        #expect(OnboardingFlag(defaults: defaults).isCompleted)
        #expect(defaults.object(forKey: "onboarding.completed") as? Bool == true)
        flag.isCompleted = false
        #expect(!OnboardingFlag(defaults: defaults).isCompleted)
        #expect(OnboardingFlag(defaults: InMemoryDefaults()).isCompleted == false)
    }

    @Test func titlesAndButtonsFollowTheDocument() {
        #expect(OnboardingStep.allCases.map(\.title) == ["先听听你的声音", "让它替你粘贴", "装好两个模型", "随便说一段"])
        #expect(OnboardingStep.allCases.map(\.continueTitle) == ["继续", "继续", "继续", "开始使用"])
        #expect(OnboardingStep.microphone.subtitle == "Distill 在你的 Mac 上识别语音，录音不会上传。")
        #expect(OnboardingStep.accessibility.subtitle.hasPrefix("macOS 把这项权限叫「辅助功能」。"))
        #expect(OnboardingStep.model.subtitle == "一个负责听，一个负责整理。都在本机运行，装好以后断网也能用。")
        #expect(OnboardingStep.tryIt.subtitle == "不用组织语言。说乱一点，看看它会变成什么。")
    }

    // MARK: Step 1

    @Test func theMicrophoneStepInEveryState() {
        let ask = Onboarding.microphone(permission: .notDetermined, test: .idle, heardDevice: nil)
        #expect(ask == OnboardingContent(button: "允许使用麦克风"))
        let denied = Onboarding.microphone(permission: .denied, test: .idle, heardDevice: nil)
        #expect(denied.button == "打开系统设置" && !denied.canContinue)
        #expect(denied.lines == ["之前选了不允许，系统不会再问。在「隐私与安全性 → 麦克风」里打开 Distill"])
        let restricted = Onboarding.microphone(permission: .restricted, test: .idle, heardDevice: nil)
        #expect(restricted.lines == ["这台 Mac 的管理设置不允许使用麦克风，需要管理员打开"])
        #expect(restricted.button == nil && !restricted.canContinue)

        for test in [MicTestState.idle, .opening, .listening(device: "内置", heard: false)] {
            let listening = Onboarding.microphone(permission: .granted, test: test, heardDevice: nil)
            #expect(listening.lines == ["说句话，看电平条会不会动", "不动的话，换一个麦克风"])
            #expect(listening.showsLevelMeter && listening.showsMicrophonePicker && !listening.canContinue && listening.button == nil)
        }
        let heard = Onboarding.microphone(permission: .granted, test: .listening(device: "内置", heard: true), heardDevice: "内置")
        #expect(heard.lines == ["听到了，用的是 内置"] && heard.showsLevelMeter && heard.canContinue && heard.button == nil)
        // Once heard, the answer stays even after the test ended or restarted.
        #expect(Onboarding.microphone(permission: .granted, test: .idle, heardDevice: "内置").canContinue)
        #expect(Onboarding.microphone(permission: .granted, test: .finished(device: "内置", heard: true), heardDevice: "内置").canContinue)
        let silent = Onboarding.microphone(permission: .granted, test: .finished(device: "内置", heard: false), heardDevice: nil)
        #expect(silent.lines == ["没听到声音。看看麦克风有没有静音，或者换一个"] && silent.button == "再听一次" && !silent.canContinue)
        for failure in [MicTestFailure.unavailable, .permission] {
            let broken = Onboarding.microphone(permission: .granted, test: .failed(failure), heardDevice: nil)
            #expect(broken.lines == ["麦克风打不开，换一个麦克风再试"] && broken.button == "再听一次" && !broken.canContinue)
        }
    }

    // MARK: Step 2

    @Test func theAccessibilityStepInEveryState() {
        let hint = "也可以自己去：系统设置 → 隐私与安全性 → 辅助功能 → 打开 Distill"
        let extra = "打开了还是没反应？在列表里选中 Distill，点 − 删掉，再点 + 重新添加"
        let fresh = Onboarding.accessibility(listenerRunning: false, buttonPressedAt: nil, now: 500)
        #expect(fresh == OnboardingContent(lines: [hint], button: "打开系统设置"))
        let soon = Onboarding.accessibility(listenerRunning: false, buttonPressedAt: 490, now: 509.9)
        #expect(soon.lines == [hint])
        let late = Onboarding.accessibility(listenerRunning: false, buttonPressedAt: 490, now: 510)
        #expect(late.lines == [hint, extra] && late.button == "打开系统设置" && !late.canContinue)
        let done = Onboarding.accessibility(listenerRunning: true, buttonPressedAt: 490, now: 600)
        #expect(done == OnboardingContent(lines: ["已经打开，可以继续了。"], canContinue: true))
    }

    // MARK: Step 3, speech model

    private func row(_ status: SpeechModelStatus, _ download: SpeechModelDownloadState = .idle) -> Onboarding.ModelRow {
        Onboarding.speechModel(status: status, download: download, totalBytes: 239_549_735)
    }

    @Test func theSpeechModelRowInEveryState() {
        #expect(row(.missing) == Onboarding.ModelRow(status: "240 MB", button: "下载"))
        #expect(row(.checking) == Onboarding.ModelRow(status: "正在检查"))
        #expect(row(.ready) == Onboarding.ModelRow(status: "已安装"))
        #expect(row(.unloadable("x")) == Onboarding.ModelRow(button: "重新下载", note: "模型文件无法加载，可能已损坏"))
        #expect(row(.mismatch) == Onboarding.ModelRow(button: "重新下载", note: "模型文件和官方版本不一致，识别可能出错"))
    }

    @Test func theDownloadStatesOverrideTheFileStatus() {
        let total: Int64 = 239_549_735
        let hugging = SpeechModelSource.standard[0].host
        let going = row(.missing, .downloading(received: 86_400_000, total: total, source: hugging))
        #expect(going.status == "86 / 240 MB" && going.button == "暂停" && going.note == nil)
        #expect(abs((going.progress ?? 0) - 86_400_000.0 / 239_549_735) < 1e-9)
        let mirror = row(.missing, .downloading(received: 86_400_000, total: total, source: "hf-mirror.com"))
        #expect(mirror.note == "huggingface.co 连不上，改从 hf-mirror.com 下载")
        let paused = row(.missing, .paused(received: 86_400_000, total: total))
        #expect(paused.status == "86 / 240 MB" && paused.button == "继续" && paused.progress != nil)
        #expect(row(.missing, .verifying) == Onboarding.ModelRow(status: "正在校验"))
        #expect(row(.missing, .installed) == Onboarding.ModelRow(status: "已安装"))
    }

    @Test func theFailuresNameTheReasonAndOfferARetry() {
        let unreachable = row(.missing, .failed(.unreachable))
        #expect(unreachable.button == "重试" && unreachable.showsManualHelp)
        #expect(unreachable.note == "下载不了：两个下载地址都连不上。检查网络或代理后再试")
        let space = row(.missing, .failed(.insufficientSpace(missingBytes: 320_400_000)))
        #expect(space.button == "重试" && space.note == "磁盘空间不够，还需要 320 MB" && !space.showsManualHelp)
        let mismatch = row(.missing, .failed(.mismatch))
        #expect(mismatch.note == "下回来的文件和官方的不一致，已经删掉，没有装上" && mismatch.button == "重试")
        let write = row(.missing, .failed(.writeFailed("磁盘已满")))
        #expect(write.note == "写不进模型文件夹：磁盘已满" && write.button == "重试")
    }

    @Test func continueFromTheModelStepNeedsTheSpeechModelOnly() {
        func can(_ status: SpeechModelStatus, _ download: SpeechModelDownloadState = .idle) -> Bool {
            Onboarding.canContinueFromModel(status: status, download: download)
        }
        #expect(can(.ready) && can(.mismatch) && can(.missing, .installed))
        #expect(!can(.missing) && !can(.checking) && !can(.unloadable("x")))
        #expect(!can(.missing, .downloading(received: 1, total: 2, source: "huggingface.co")))
        #expect(!can(.missing, .paused(received: 1, total: 2)) && !can(.missing, .verifying))
        #expect(!can(.missing, .failed(.unreachable)))
    }

    @Test func anUnloadableModelBeatsInstalledButInstalledBeatsMissingAndChecking() {
        #expect(row(.unloadable("x"), .installed) == Onboarding.ModelRow(button: "重新下载", note: "模型文件无法加载，可能已损坏"))
        #expect(!Onboarding.canContinueFromModel(status: .unloadable("x"), download: .installed))
        #expect(row(.missing, .installed).status == "已安装" && row(.checking, .installed).status == "已安装")
        #expect(Onboarding.canContinueFromModel(status: .missing, download: .installed))
        #expect(Onboarding.canContinueFromModel(status: .checking, download: .installed))
    }

    // MARK: Step 3, polishing

    private func polish(
        _ health: LLMHealth, install: OllamaInstall = .none, backend: LLMBackend = .ollama,
        url: String = "http://127.0.0.1:11434", mode: PolishMode = .pyramid, model: String = "qwen3:8b"
    ) -> Onboarding.PolishRow {
        Onboarding.polish(health: health, install: install, backend: backend, baseURL: url, defaultMode: mode, model: model)
    }

    @Test func thePolishRowInEveryState() {
        #expect(polish(.available) == Onboarding.PolishRow(status: "已在 Ollama 里找到 qwen3:8b"))
        #expect(polish(.unreachable, mode: .raw) == Onboarding.PolishRow(status: "原话直出不需要大模型"))
        #expect(polish(.unknown) == Onboarding.PolishRow(status: "正在检查"))

        let skip = "先不装也能用，说完会粘贴原话，不整理也不发送"
        #expect(
            polish(.unreachable, install: .none)
                == Onboarding.PolishRow(button: "打开 Ollama 官网", action: .openOllamaWebsite, note: skip))
        #expect(
            polish(.unreachable, install: .app)
                == Onboarding.PolishRow(button: "打开 Ollama", action: .openOllamaApp, note: skip))
        #expect(
            polish(.unreachable, install: .homebrew)
                == Onboarding.PolishRow(button: "复制启动命令", action: .copy("brew services start ollama"), note: skip))
        #expect(
            polish(.modelMissing("qwen3:8b"), install: .homebrew)
                == Onboarding.PolishRow(button: "复制下载命令", action: .copy("ollama pull qwen3:8b"), note: "在终端里粘贴运行，大约 5 GB"))
    }

    @Test func theFiveGigabyteNoteOnlyFitsTheSuggestedModel() {
        #expect(polish(.modelMissing(LLMPolisher.suggestedModel), install: .app).note == "在终端里粘贴运行，大约 5 GB")
        #expect(polish(.modelMissing("llama3:70b"), install: .app).note == "在终端里粘贴运行")
    }

    @Test func anotherServiceThatCannotBeReachedOnlyGetsTheAddress() {
        let other = polish(.unreachable, install: .homebrew, backend: .openai, url: "http://127.0.0.1:1234")
        #expect(other == Onboarding.PolishRow(note: "连不上 http://127.0.0.1:1234，请先启动它"))
        let remote = polish(.unreachable, install: .homebrew, url: "http://example.com:11434")
        #expect(remote.note == "连不上 http://example.com:11434，请先启动它" && remote.button == nil)
        #expect(polish(.available, backend: .openai, model: "m").status == "已找到 m")
        #expect(polish(.modelMissing("m"), backend: .openai, url: "http://x:1").button == nil)
    }

    @Test func theCommandsComeFromTheProblemList() {
        // One copy of every command: the guide and the menu must give the same remedy.
        for install in [OllamaInstall.homebrew, .app, .none] {
            let problem = menuProblems(ProblemInputs(llm: .unreachable, ollama: install)).first
            let found = polish(.unreachable, install: install)
            if install != .none { #expect(found.action == problem?.action && found.button == problem?.buttonTitle) }
        }
        let pull = menuProblems(ProblemInputs(llm: .modelMissing(LLMPolisher.suggestedModel))).first
        #expect(polish(.modelMissing(LLMPolisher.suggestedModel)).action == pull?.action)
    }

    // MARK: Step 4

    @Test func theTryItStepInEveryState() {
        let hold = Onboarding.tryIt(triggerLabel: "右⌥", isToggle: false, defaultMode: .pyramid, organizingWillFail: false, hasText: false)
        #expect(hold == OnboardingContent(lines: ["按 右⌥ 开始，松开结束"]))
        let toggle = Onboarding.tryIt(triggerLabel: "F5", isToggle: true, defaultMode: .pyramid, organizingWillFail: false, hasText: true)
        #expect(toggle == OnboardingContent(lines: ["按 F5 开始，再按一次结束"], canContinue: true))
        let off = Onboarding.tryIt(triggerLabel: "右⌥", isToggle: false, defaultMode: .clean, organizingWillFail: true, hasText: false)
        #expect(off.lines == ["按 右⌥ 开始，松开结束", "大模型没开，这里会是原话"])
        let raw = Onboarding.tryIt(triggerLabel: "右⌥", isToggle: false, defaultMode: .raw, organizingWillFail: true, hasText: false)
        #expect(raw.lines == ["按 右⌥ 开始，松开结束", "现在是原话直出，不经过整理"])
        #expect(Onboarding.tryPlaceholder == "整理好的话会出现在这里")
    }
}
