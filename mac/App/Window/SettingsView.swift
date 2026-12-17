import DistillCore
import SwiftUI

/// The settings page. Every list and every line of words comes from DistillCore (`HotkeyChoices`,
/// `MicrophoneChoices`, `ModelChoices`, `RetentionChoices`, `MicTestContent`, `ModelServiceNote`); this view lays them out.
struct SettingsView: View {
    let model: WindowModel

    private let selectWidth: CGFloat = 240

    var body: some View {
        let settings = model.settings.settings
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                unreadableNotice
                PageHeader(title: "设置")
                shortcuts(settings)
                sound(settings)
                sending(settings)
                models(settings)
                history(settings)
                general(settings)
            }
            .padding(EdgeInsets(top: 40, leading: 40, bottom: 72, trailing: 40))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Parts

    @ViewBuilder private var unreadableNotice: some View {
        if !model.settings.unreadableSections.isEmpty {
            NoticeBar(message: UnreadableSettings.pageMessage(model.settings.unreadableSections))
                .padding(.bottom, Space.s5)
        }
    }

    private func shortcuts(_ settings: AppSettings) -> some View {
        let trigger = settings.hotkey.trigger
        return PageSection(title: "快捷键") {
            rows {
                SettingsRow(title: "录音键", caption: HotkeyChoices.consequence(of: trigger)) {
                    if trigger == .fn {
                        Button(HotkeyChoices.consequenceButton) { model.openKeyboardSettings() }.buttonStyle(QuietButtonStyle())
                    }
                    SelectBox(label: "录音键", choices: HotkeyChoices.all, selection: trigger, width: selectWidth) { model.setTrigger($0) }
                }
                SettingsRow(title: "怎么按", isLast: true) {
                    SegmentedControl(
                        label: "录音方式", options: [(false, "按一下开始，再按一下结束"), (true, "按住说话")],
                        selection: Binding(get: { settings.hotkey.mode == .hold }, set: { model.setHoldToTalk($0) }))
                }
            }
        }
    }

    private func sound(_ settings: AppSettings) -> some View {
        let mics = MicrophoneChoices.make(devices: model.devices, setting: settings.audio.inputDevice, systemDefault: model.defaultDeviceID)
        let test = MicTestContent.make(state: model.micTest.state, isRecording: model.isRecordingNow)
        return PageSection(title: "声音") {
            rows {
                SettingsRow(title: "麦克风", caption: mics.caption, captionIsProblem: mics.isMissing) {
                    SelectBox(label: "麦克风", choices: mics.choices, selection: mics.selected, width: selectWidth) { model.setMicrophone($0) }
                }
                SettingsRow(title: "试一下麦克风", caption: test.text, captionIsProblem: test.isProblem) {
                    if test.showsMeter { LevelMeter(level: model.micTest.level) }
                    if let button = test.settingsButton {
                        Button(button) { model.openMicrophoneSettings() }.buttonStyle(QuietButtonStyle())
                    }
                    Button(test.buttonTitle) { model.micTest.toggle() }
                        .buttonStyle(QuietButtonStyle())
                        .disabled(!test.buttonEnabled)
                        .accessibilityLabel(test.buttonTitle == "停止" ? "停止试麦克风" : "试一下麦克风")
                }
                SettingsRow(title: "开始、结束和出错时播放提示音", isLast: true) {
                    switchControl("提示音", isOn: Binding(get: { settings.ui.sounds }, set: { model.setSounds($0) }))
                }
            }
        }
    }

    private func sending(_ settings: AppSettings) -> some View {
        PageSection(title: "发送") {
            rows {
                SettingsRow(title: "自动发送", caption: "粘贴后自动按发送键。终端和密码框除外") {
                    switchControl("自动发送", isOn: Binding(get: { settings.output.autoSend }, set: { model.setAutoSend($0) }))
                }
                SettingsRow(title: "发送键") {
                    SelectBox(
                        label: "发送键", choices: [Choice(SendKey.enter, "回车"), Choice(.cmdEnter, "⌘ 回车")], selection: settings.output.sendKey,
                        width: selectWidth) { model.setSendKey($0) }
                }
                SettingsRow(title: "粘贴后恢复原来的剪贴板", isLast: true) {
                    switchControl("恢复剪贴板", isOn: Binding(get: { settings.output.restoreClipboard }, set: { model.setRestoreClipboard($0) }))
                }
            }
        }
    }

    private func models(_ settings: AppSettings) -> some View {
        let listed: [String]? = if case .loaded(let names) = model.modelList.state { names } else { nil }
        let choices = ModelChoices.make(current: settings.llm.model, listed: listed)
        let note = ModelServiceNote.make(llm: settings.llm, state: model.modelList.state, ollama: model.ollama)
        let speech = model.speechProblem
        return PageSection(title: "模型") {
            rows {
                if !settings.llm.enabled {
                    SettingsRow(title: "大模型整理已关闭，说完直接发原话") {
                        Button("打开") { model.enableOrganizing() }.buttonStyle(QuietButtonStyle())
                    }
                }
                SettingsRow(title: "语音识别", caption: speech, captionIsProblem: speech != nil) {
                    Text("SenseVoice，在本机运行").font(.body13).foregroundStyle(Palette.text2)
                }
                SettingsRow(title: "整理用的大模型", caption: note.text, captionIsProblem: note.isProblem, isLast: true) {
                    if let title = model.buttonTitle(of: note) {
                        Button(title) { model.runNote(note) }.buttonStyle(QuietButtonStyle()).fixedSize()
                    }
                    SelectBox(label: "大模型", choices: choices.choices, selection: choices.selected, width: selectWidth) { model.setModel($0) }
                }
            }
        }
    }

    private func history(_ settings: AppSettings) -> some View {
        let retention = RetentionChoices.make(settings.history)
        return PageSection(title: "历史") {
            rows {
                if !settings.history.enabled {
                    SettingsRow(title: "历史已关闭，说过的话不会保存") {
                        Button("打开") { model.enableHistory() }.buttonStyle(QuietButtonStyle())
                    }
                }
                SettingsRow(title: "保留录音", caption: RetentionChoices.caption(settings.history, shortened: model.retentionShortened), isLast: true) {
                    SelectBox(label: "保留录音", choices: retention.choices, selection: retention.selected, width: selectWidth) { model.setRetention($0) }
                }
            }
        }
    }

    private func general(_ settings: AppSettings) -> some View {
        PageSection(title: "通用") {
            rows {
                SettingsRow(title: "外观") {
                    SegmentedControl(
                        label: "外观", options: [(Appearance.system, "跟随系统"), (.light, "浅色"), (.dark, "深色")],
                        selection: Binding(get: { settings.ui.appearance }, set: { model.setAppearance($0) }))
                }
                SettingsRow(
                    title: "登录时打开", caption: model.loginItem.row.caption, captionIsProblem: model.loginItem.row.captionIsProblem
                ) {
                    if model.loginItem.row.showsSettingsButton {
                        Button("打开登录项设置") { model.loginItem.openSystemSettings() }.buttonStyle(QuietButtonStyle()).fixedSize()
                    }
                    switchControl(
                        "登录时打开",
                        isOn: Binding(get: { model.loginItem.row.isOn }, set: { model.loginItem.set($0) })
                    ).disabled(!model.loginItem.row.isEnabled)
                }
                SettingsRow(
                    title: "在程序坞显示", caption: settings.ui.showInDock ? nil : "关掉后，从菜单栏图标打开，或在「应用程序」里再打开一次"
                ) {
                    switchControl("在程序坞显示", isOn: Binding(get: { settings.ui.showInDock }, set: { model.setShowInDock($0) }))
                }
                SettingsRow(title: "首次引导", isLast: true) {
                    Button("重新走一遍") { model.restartGuide() }.buttonStyle(QuietButtonStyle())
                }
            }
        }
    }

    // MARK: Helpers

    private func rows<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
    }

    private func switchControl(_ label: String, isOn: Binding<Bool>) -> some View {
        Toggle(label, isOn: isOn).labelsHidden().toggleStyle(BrandSwitchStyle())
    }
}
