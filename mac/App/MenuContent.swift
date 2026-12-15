import AppKit
import DistillCore
import DistillSystem
import SwiftUI

/// The menu under the menu bar icon. Wording follows docs/mac-app/design.md section 6.
struct MenuContent: View {
    let model: AppModel

    private var trigger: String { model.settings.settings.hotkey.trigger.label }

    private var status: String {
        switch model.dictation.phase {
        case .idle:
            model.settings.settings.hotkey.mode == .toggle ? "按一下 \(trigger) 开始，再按一下结束" : "按住 \(trigger) 说话"
        case .starting, .recording: "正在录音"
        case .transcribing: "识别中"
        case .organizing: "整理中"
        }
    }

    var body: some View {
        problems
        Text(status)
        Divider()

        Section("整理模式") {
            Picker("整理模式", selection: Binding(get: { model.settings.settings.output.mode }, set: { model.setMode($0) })) {
                ForEach(PolishMode.allCases, id: \.self) { Text(Self.name(of: $0)).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        Toggle("自动发送", isOn: binding(\.output.autoSend))
        Section("快捷键方式") {
            Picker("快捷键方式", selection: binding(\.hotkey.mode)) {
                Text("按一下开始，再按一下结束").tag(HotkeyMode.toggle)
                Text("按住说话").tag(HotkeyMode.hold)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        Divider()

        Menu("麦克风") {
            Picker("麦克风", selection: binding(\.audio.inputDevice)) {
                Text("跟随系统").tag("")
                ForEach(model.devices, id: \.id) { device in
                    Text(device.isVirtual ? "\(device.name)（虚拟）" : device.name).tag(device.name)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        Menu("最近记录") {
            if model.recent.isEmpty {
                Text("还没有记录")
            }
            ForEach(model.recent) { item in
                Button("\(item.title)　\(item.time)") { model.copy(item.text) }
            }
        }
        Menu("诊断") {
            Button("复制诊断信息") { model.copyDiagnostics() }
            Button("浮层演示") { model.playOverlayDemo() }
        }
        Button("打开 Distill") { model.openMainWindow() }
        Button("打开数据文件夹") { model.openDataFolder() }
        Divider()
        Button("退出 Distill") { NSApp.terminate(nil) }
    }

    /// The first thing in the menu: one line per problem, and clicking it does what the line says.
    @ViewBuilder private var problems: some View {
        let all = model.problems
        ForEach(all) { problem in
            if let action = problem.action {
                Button(problem.text) { model.run(action) }
            } else {
                Text(problem.text)
            }
        }
        if !all.isEmpty { Divider() }
    }

    private static func name(of mode: PolishMode) -> String {
        switch mode {
        case .pyramid: "金字塔整理"
        case .clean: "仅润色"
        case .raw: "原话直出"
        }
    }

    /// A setting in the store, saved the moment it changes.
    private func binding<Value>(_ path: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(
            get: { model.settings.settings[keyPath: path] },
            set: { value in model.settings.update { $0[keyPath: path] = value } })
    }
}
