import AppKit
import SwiftUI

struct ContentView: View {
    @State private var permissions = PermissionLab()
    @State private var tap = EventTapLab()
    @State private var panel = PanelLab()
    @State private var focus = FocusLab()
    @State private var tone = ToneLab()
    @State private var switcher = SwitchLab()
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("这是技术验证用的临时界面，验证完会被正式界面替换。").foregroundStyle(.secondary)
                    Spacer()
                    Text("结果里含设备名称").foregroundStyle(.secondary)
                    Button(copied ? "已复制" : "复制全部结果") { copyReport() }
                }
                permissionSection
                tapSection
                panelSection
                focusSection
                toneSection
                switchSection
            }
            .padding(20)
        }
        .task {
            while !Task.isCancelled {
                permissions.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onAppear { switcher.reloadDevices() }
    }

    // MARK: Sections

    private var permissionSection: some View {
        GroupBox("权限与签名（S1）") {
            VStack(alignment: .leading, spacing: 6) {
                Text("目的：看重新编译之后，已经给过的授权还在不在。App 不会自己弹出权限请求，需要时点下面的按钮。")
                row("辅助功能", permissions.accessibility ? "已授权" : "未授权") {
                    Button("请求") { permissions.requestAccessibility() }
                    Button("打开设置") { permissions.openSettings("Privacy_Accessibility") }
                }
                row("输入监控", permissions.inputMonitoring ? "已授权" : "未授权") {
                    Button("请求") { permissions.requestInputMonitoring() }
                    Button("打开设置") { permissions.openSettings("Privacy_ListenEvent") }
                }
                row("麦克风", permissions.microphone) {
                    Button("请求") { Task { await permissions.requestMicrophone() } }
                    Button("打开设置") { permissions.openSettings("Privacy_Microphone") }
                }
                Text("发送按键权限：\(permissions.postEvents ? "已授权" : "未授权")")
                Divider()
                Text("签名身份：\(permissions.signingKind)")
                Text("代码指纹（cdhash）：\(permissions.cdhash)").textSelection(.enabled)
                Text("系统用来认这个 App 的依据：\(permissions.requirementKind)")
                Text("结论：\(permissions.s1Conclusion)").fontWeight(.medium)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var tapSection: some View {
        GroupBox("右⌥ 与 Esc（S2）") {
            VStack(alignment: .leading, spacing: 6) {
                Text("目的：只有辅助功能授权时，能不能监听右⌥并拦截 Esc？先只授权其中一项再点「开始监听」，换另一项再试。")
                HStack {
                    Button(tap.created ? "停止监听" : "开始监听") { tap.created ? tap.stop() : tap.start() }
                    Toggle("模拟录音中（按住右⌥也算录音）", isOn: $tap.simulateRecording)
                }
                Text("监听是否创建成功：\(tap.created ? "成功" : "未创建")")
                if !tap.error.isEmpty { Text(tap.error).foregroundStyle(.red) }
                Text("右⌥ 按下次数：\(tap.rightOptionPresses)；Esc 拦截次数：\(tap.escSwallowed)；被系统停用后重新启用：\(tap.reenabled) 次")
                Text("开始监听时：\(tap.permsAtStart.isEmpty ? "尚未开始" : tap.permsAtStart)")
                Text("最近一次按键时：\(tap.permsAtLastEvent.isEmpty ? "尚无按键" : tap.permsAtLastEvent)")
                Text("怎么试：打开监听，勾选「模拟录音中」，按几次 Esc。别的 App 里的 Esc 不该有反应，拦截次数应增加。")
                    .foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var panelSection: some View {
        GroupBox("点浮层不抢焦点（S3）") {
            VStack(alignment: .leading, spacing: 6) {
                Text("目的：点胶囊浮层上的按钮后，原来的输入框还是不是焦点，并把「Distill 验证」粘贴进去（不按回车）。")
                Button(panel.shown ? "隐藏浮层" : "显示浮层") { panel.toggle() }
                Text("怎么试：先在别的 App 里点进一个输入框，再点屏幕底部浮层上的按钮。")
                    .foregroundStyle(.secondary)
                Text(panel.result).textSelection(.enabled)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var focusSection: some View {
        GroupBox("各 App 的焦点角色（S4）") {
            VStack(alignment: .leading, spacing: 6) {
                Text("目的：看常用 App 的输入框在辅助功能里是什么角色，落进 N4 的哪一类。只读角色和开关，不读任何文字。需要辅助功能授权。")
                Button(focus.running ? "停止记录" : "开始记录（每 0.5 秒）") { focus.toggle() }
                Text("怎么试：开始后切到微信、备忘录、Safari、Chrome、VS Code、终端、Claude，各点一下输入框和别的地方。在 Chrome、Safari 的登录页各点一次密码框和普通输入框，不用输入内容。")
                    .foregroundStyle(.secondary)
                if focus.entries.isEmpty {
                    Text("还没有记录").foregroundStyle(.secondary)
                } else {
                    ForEach(focus.reportLines, id: \.self) { Text($0).textSelection(.enabled) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var toneSection: some View {
        GroupBox("开始音会不会被录进去（S6）") {
            VStack(alignment: .leading, spacing: 6) {
                Text("目的：外放时，开始音是否被麦克风录到并影响识别。测试时请用扬声器，并保持安静。")
                HStack {
                    Button("先开麦，立刻播放开始音") { Task { await tone.run(playFirst: false) } }
                    Button("对照：响完再开始录") { Task { await tone.run(playFirst: true) } }
                }.disabled(tone.busy)
                if tone.virtualWarning {
                    Text("当前输入是虚拟声卡，测不出外放的声音").foregroundStyle(.red)
                }
                Text("状态：\(tone.status)")
                Text("先开麦：").fontWeight(.medium)
                ForEach(tone.linesA, id: \.self) { Text($0).textSelection(.enabled) }
                Text("对照：").fontWeight(.medium)
                ForEach(tone.linesB, id: \.self) { Text($0).textSelection(.enabled) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var switchSection: some View {
        GroupBox("录音中途换麦克风（S7）") {
            VStack(alignment: .leading, spacing: 6) {
                Text("目的：录音时换输入设备，已经录下的部分能不能保留。录音只放在内存里，不会存盘。")
                HStack {
                    Picker("输入设备", selection: $switcher.selected) {
                        ForEach(switcher.devices) { Text($0.name).tag($0.id) }
                    }
                    Button("刷新") { switcher.reloadDevices() }
                }
                HStack {
                    Button("开始录音") { Task { await switcher.start() } }.disabled(switcher.recording)
                    Button("切换到所选设备") { Task { await switcher.switchDevice() } }
                        .disabled(!switcher.recording || switcher.switching)
                    Button("停止") { Task { await switcher.stop() } }.disabled(!switcher.recording)
                    Button("播放拼接结果") { switcher.playMerged() }.disabled(!switcher.hasResult || switcher.recording)
                }
                Text("状态：\(switcher.status)")
                ForEach(switcher.switchLines, id: \.self) { Text($0).textSelection(.enabled) }
                ForEach(switcher.lines, id: \.self) { Text($0).textSelection(.enabled) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row<Buttons: View>(_ title: String, _ value: String, @ViewBuilder buttons: () -> Buttons) -> some View {
        HStack {
            Text("\(title)：\(value)")
            Spacer()
            buttons()
        }
    }

    // MARK: Report

    private func copyReport() {
        var out = ["Distill 技术验证结果", ""]
        out += ["【S1 权限与签名】", "签名身份：\(permissions.signingKind)", "cdhash：\(permissions.cdhash)",
                "认证依据：\(permissions.requirementKind)", "要求：\(permissions.requirementText)",
                "辅助功能=\(permissions.accessibility) 输入监控=\(permissions.inputMonitoring) 麦克风=\(permissions.microphone) 发送按键=\(permissions.postEvents)",
                "结论：\(permissions.s1Conclusion)", ""]
        out += ["【S2 右⌥ 与 Esc】", "监听创建：\(tap.created ? "成功" : "未创建") \(tap.error)",
                "右⌥ 按下 \(tap.rightOptionPresses) 次；Esc 拦截 \(tap.escSwallowed) 次；重新启用 \(tap.reenabled) 次",
                "开始监听时：\(tap.permsAtStart)", "最近按键时：\(tap.permsAtLastEvent)", ""]
        out += ["【S3 浮层焦点与粘贴】", panel.result, ""]
        out += ["【S4 焦点角色】"] + (focus.entries.isEmpty ? ["（无记录）"] : focus.reportLines) + [""]
        out += ["【S6 开始音】", "状态：\(tone.status)", tone.virtualWarning ? "注意：当前输入是虚拟声卡" : ""]
        out += ["先开麦："] + tone.linesA + ["对照："] + tone.linesB + [""]
        out += ["【S7 换麦克风】", "状态：\(switcher.status)"] + switcher.switchLines + switcher.lines
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(out.joined(separator: "\n"), forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}
