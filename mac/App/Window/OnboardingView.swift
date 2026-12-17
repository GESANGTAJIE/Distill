import DistillCore
import SwiftUI

/// The sidebar while the guide is on screen: the four steps, the finished ones ticked (prototype.css `.steps`).
struct GuideSteps: View {
    let model: WindowModel

    var body: some View {
        VStack(spacing: 2) {
            ForEach(OnboardingStep.allCases, id: \.self) { step in
                let current = model.guide.step == step
                HStack(spacing: Space.s2) {
                    Group {
                        if model.guide.isDone(step) {
                            Image("check-bold").resizable().renderingMode(.template).frame(width: 14, height: 14)
                                .foregroundStyle(Palette.text).accessibilityHidden(true)
                        } else {
                            Text("\(step.rawValue + 1)").font(.body13).monospacedDigit()
                        }
                    }
                    .frame(width: 16)
                    Text(step.listTitle).font(.system(size: TextSize.body, weight: current ? .medium : .regular))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(current ? Palette.text : Palette.text2)
                .padding(.horizontal, Space.s2)
                .frame(height: 30)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("第 \(step.rawValue + 1) 步，\(step.listTitle)\(model.guide.isDone(step) ? "，已完成" : "")")
                .accessibilityAddTraits(current ? [.isSelected] : [])
            }
            Spacer(minLength: 0)
        }
        .padding(EdgeInsets(top: 44, leading: 10, bottom: Space.s2, trailing: 10))
        .frame(width: 200)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("步骤")
    }
}

/// A big button: 36 pt, 15 pt text. The orange one is the step's way on, the plain one the way back or out.
private struct GuideButtonStyle: ButtonStyle {
    enum Kind { case primary, quiet, plain }
    var kind: Kind
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let active = hovering || configuration.isPressed
        let usable = isEnabled
        let foreground: Color =
            switch kind {
            case .primary: usable ? Color("OnAccent") : Palette.text2
            case .quiet: usable ? Palette.text : Palette.text2
            case .plain: usable && active ? Palette.text : Palette.text2
            }
        let fill: Color =
            switch kind {
            case .primary: usable ? Palette.accent.opacity(active ? 0.88 : 1) : Palette.fill
            case .quiet: usable ? (active ? Palette.text.opacity(0.18) : Palette.fillStrong) : Palette.fill
            case .plain: usable && active ? Palette.fill : .clear
            }
        return configuration.label
            .font(.system(size: TextSize.title3, weight: .medium))
            .foregroundStyle(foreground)
            .lineLimit(1)
            .padding(.horizontal, Space.s4)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(fill))
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .onHover { hovering = $0 }
            .animation(Motion.tint(reduceMotion: reduceMotion), value: hovering)
    }
}

/// The page of one step: title, one line, what the step needs, and the buttons right under it (not at the bottom of the
/// window, where the overlay would cover them on a 1280 x 800 screen). All words come from `Onboarding`.
struct OnboardingView: View {
    let model: WindowModel

    var body: some View {
        if let step = model.guide.step {
            let content = model.guideContent(step)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(step.title).font(.hero).foregroundStyle(Palette.text).tracking(-TextSize.hero * 0.01)
                        .accessibilityAddTraits(.isHeader)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(step.subtitle).font(.system(size: TextSize.title3)).foregroundStyle(Palette.text2).lineSpacing(4)
                        .frame(maxWidth: 450, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Space.s3)
                    task(step, content)
                        .padding(.vertical, Space.s6)
                    footer(step, content)
                }
                .padding(EdgeInsets(top: 56, leading: 56, bottom: 40, trailing: 56))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Parts

    @ViewBuilder private func task(_ step: OnboardingStep, _ content: OnboardingContent) -> some View {
        switch step {
        case .microphone: MicrophoneStep(model: model, content: content)
        case .accessibility: AccessibilityStep(model: model, content: content)
        case .model: ModelStep(model: model)
        case .tryIt: TryItStep(model: model, content: content)
        }
    }

    private func footer(_ step: OnboardingStep, _ content: OnboardingContent) -> some View {
        HStack(spacing: Space.s2) {
            Button(step.continueTitle) { step == .tryIt ? model.finishGuide() : model.guideNext() }
                .buttonStyle(GuideButtonStyle(kind: content.canContinue ? .primary : .quiet))
                .disabled(!content.canContinue)
            if step != .microphone {
                Button("上一步") { model.guideBack() }.buttonStyle(GuideButtonStyle(kind: .plain))
            }
            if step == .tryIt {
                Button("跳过") { model.finishGuide() }.buttonStyle(GuideButtonStyle(kind: .plain))
            }
        }
    }
}

/// A line of explanation under a button or a row.
private func caption(_ text: String, problem: Bool = false) -> some View {
    Text(text).font(.callout).foregroundStyle(problem ? Palette.danger : Palette.text2).lineSpacing(2)
        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
}

// MARK: Step 1

private struct MicrophoneStep: View {
    let model: WindowModel
    let content: OnboardingContent

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            if content.showsLevelMeter {
                VStack(spacing: 0) {
                    ListRow(isLast: !content.showsMicrophonePicker) {
                        HStack(spacing: Space.s3) {
                            Text(content.lines[0]).font(.body13).foregroundStyle(Palette.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            LevelMeter(level: model.micTest.level)
                        }
                    }
                    if content.showsMicrophonePicker {
                        ListRow(isLast: true) {
                            HStack(spacing: Space.s3) {
                                Text(content.lines[1]).font(.body13).foregroundStyle(Palette.text)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                picker
                            }
                        }
                    }
                }
            } else if model.microphonePermission == .granted {
                // The test ended without a sound, or could not open the microphone: the words first, then the way on.
                ForEach(content.lines, id: \.self) { Text($0).font(.body13).foregroundStyle(Palette.text) }
                button
            } else {
                button
                ForEach(content.lines, id: \.self) { caption($0) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var button: some View {
        if let title = content.button {
            Button(title) {
                switch title {
                case "允许使用麦克风": model.requestMicrophone()
                case "再听一次": model.listenAgain()
                default: model.openMicrophoneSettings()
                }
            }
            .buttonStyle(GuideButtonStyle(kind: title == "再听一次" ? .quiet : .primary))
        }
    }

    private var picker: some View {
        let setting = model.settings.settings.audio.inputDevice
        let mics = MicrophoneChoices.make(devices: model.devices, setting: setting, systemDefault: model.defaultDeviceID)
        return SelectBox(label: "麦克风", choices: mics.choices, selection: mics.selected, width: 240) { model.setMicrophone($0) }
    }
}

// MARK: Step 2

private struct AccessibilityStep: View {
    let model: WindowModel
    let content: OnboardingContent

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            if let title = content.button {
                Button(title) { model.requestAccessibility() }.buttonStyle(GuideButtonStyle(kind: .primary))
                ForEach(content.lines, id: \.self) { caption($0) }
            } else {
                ForEach(content.lines, id: \.self) {
                    Text($0).font(.system(size: TextSize.title3)).foregroundStyle(Palette.text)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Step 3

private struct ModelStep: View {
    let model: WindowModel

    var body: some View {
        let speech = model.speechModelRow
        let polish = model.polishRow
        VStack(spacing: 0) {
            ListRow(isLast: false) {
                VStack(alignment: .leading, spacing: Space.s2) {
                    HStack(spacing: Space.s3) {
                        name("语音识别", "SenseVoice")
                        if let status = speech.status {
                            Text(status).font(.callout).monospacedDigit().foregroundStyle(Palette.text2).lineLimit(1)
                        }
                        if let title = speech.button {
                            Button(title) { model.pressSpeechModelButton(title) }.buttonStyle(QuietButtonStyle()).fixedSize()
                        }
                    }
                    if let progress = speech.progress { bar(progress) }
                    if let note = speech.note { caption(note, problem: speech.noteIsProblem) }
                    if speech.showsManualHelp { manualHelp }
                }
            }
            ListRow(isLast: true) {
                VStack(alignment: .leading, spacing: Space.s2) {
                    HStack(spacing: Space.s3) {
                        name("整理", model.polishModelName)
                        if let status = polish.status {
                            Text(status).font(.callout).foregroundStyle(Palette.text2).lineLimit(1)
                        }
                        if let title = polish.button {
                            Button(title) { model.runPolishRow(polish) }.buttonStyle(QuietButtonStyle()).fixedSize()
                        }
                    }
                    if let note = polish.note { caption(note) }
                }
            }
        }
    }

    private func name(_ title: String, _ detail: String) -> some View {
        HStack(spacing: Space.s2) {
            Text(title).font(.body13).foregroundStyle(Palette.text)
            Text(detail).font(.body13).foregroundStyle(Palette.text2).lineLimit(1).truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bar(_ value: Double) -> some View {
        Capsule().fill(Palette.ghost).frame(height: 4)
            .overlay(alignment: .leading) {
                GeometryReader { box in
                    Rectangle().fill(Palette.accent).frame(width: box.size.width * CGFloat(min(1, max(0, value))))
                }
            }
            .clipShape(Capsule())
            .accessibilityElement()
            .accessibilityLabel("下载进度")
            .accessibilityValue("\(Int((min(1, max(0, value)) * 100).rounded()))%")
    }

    /// When no address can be reached: the two files can be fetched by hand and put in the folder.
    private var manualHelp: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            caption("也可以用浏览器下载这两个文件，放进模型文件夹的 sensevoice 文件夹里。回到这个窗口时会自动检查。")
            ForEach(SpeechModelFile.standard, id: \.path) { file in
                Text(SpeechModelSource.standard[0].url(for: file).absoluteString)
                    .font(.callout).foregroundStyle(Palette.text).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            Button("打开模型文件夹") { model.openModelFolder() }.buttonStyle(QuietButtonStyle())
        }
    }
}

// MARK: Step 4

private struct TryItStep: View {
    @Bindable var model: WindowModel
    let content: OnboardingContent
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            editor
            VStack(alignment: .leading, spacing: Space.s2) {
                keyLine
                ForEach(content.lines.dropFirst(), id: \.self) { caption($0) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { focused = true }
        .onChange(of: model.practiceFocusRequest) { focused = true }
    }

    /// 132 pt tall, 15 pt text. The result is pasted here and never sent (N10).
    private var editor: some View {
        TextEditor(text: $model.practiceText)
            .font(.system(size: TextSize.title3))
            .foregroundStyle(Palette.text)
            .scrollContentBackground(.hidden)
            .focused($focused)
            .padding(Space.s3 - 5)
            .frame(minHeight: 132)
            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.fill))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.card + 2, style: .continuous).strokeBorder(Palette.accent, lineWidth: 2)
                    .padding(-2).opacity(focused ? 1 : 0))
            .overlay(alignment: .topLeading) {
                if model.practiceText.isEmpty {
                    Text(Onboarding.tryPlaceholder).font(.system(size: TextSize.title3)).foregroundStyle(Palette.text2)
                        .padding(Space.s3).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .accessibilityLabel("试一次")
    }

    /// "按 [键] 开始，松开结束": the key is a button that starts the recording, the cursor first going back into the box.
    private var keyLine: some View {
        let label = model.settings.settings.hotkey.trigger.label
        let line = content.lines[0]
        let rest = line.hasPrefix("按 \(label) ") ? String(line.dropFirst("按 \(label) ".count)) : line
        return HStack(spacing: Space.s2) {
            Text("按").font(.body13).foregroundStyle(Palette.text)
            Button { model.pressTriggerInGuide() } label: { KeyCap(label: label, highlightsOnHover: true) }
                .buttonStyle(.plain)
                .help("开始录音")
                .accessibilityLabel("开始录音，快捷键 \(label)")
            Text(rest).font(.body13).foregroundStyle(Palette.text)
        }
    }
}
