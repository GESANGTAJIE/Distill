import DistillCore
import SwiftUI

/// The modes page: the same spoken paragraph in each mode, the default, and the apps that go their own way.
struct ModesView: View {
    let model: WindowModel

    private let modeOptions: [(value: PolishMode, title: String)] = [
        (.pyramid, "金字塔整理"), (.clean, "仅润色"), (.raw, "原话直出"),
    ]

    var body: some View {
        let shown = model.previewedMode
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHeader(title: "整理模式", subtitle: "同一段话，看看三种模式各会怎么改。")
                FlowLayout(spacing: Space.s4) {
                    SegmentedControl(
                        label: "预览模式", options: modeOptions,
                        selection: Binding(get: { shown }, set: { model.modesPreview = $0 }))
                    if shown == model.settings.settings.output.mode {
                        Text("当前默认").font(.body13).foregroundStyle(Palette.text2)
                    } else {
                        Button("设为默认") { model.setMode(shown) }.buttonStyle(QuietButtonStyle(tone: .primary))
                    }
                }
                .padding(.top, Space.s5)
                Text(ModeSamples.hint(for: shown)).font(.callout).foregroundStyle(Palette.text2).frame(minHeight: 17).padding(.top, Space.s3)
                ColumnsOrStack {
                    sample("你说的", .status(ModeSamples.heard))
                    sample("发出去的", ModeSamples.body(for: shown))
                }
                .padding(.top, Space.s4)
                apps
            }
            .padding(EdgeInsets(top: 40, leading: 40, bottom: 72, trailing: 40))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func sample(_ title: String, _ words: HistoryDetail.Body) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(title).font(.callout).fontWeight(.medium).foregroundStyle(Palette.text2)
            ResultWords(words, font: .body13)
                .frame(maxWidth: 468, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var apps: some View {
        PageSection(title: "单独设置某个 App", caption: "单独设置优先于全局。没列出的 App 都跟随默认。") {
            if let rows = model.overrideRows {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        appRow(row, isLast: index == rows.count - 1)
                    }
                }
            }
            MenuButton(title: "添加 App", entries: addEntries).padding(.top, Space.s3)
            if let notice = model.addAppNotice {
                Text(notice).font(.callout).foregroundStyle(Palette.danger).padding(.top, Space.s2)
            }
        }
    }

    private func appRow(_ row: OverrideRow, isLast: Bool) -> some View {
        SettingsRow(title: row.name, caption: row.note, isLast: isLast) {
            SelectBox(
                label: "\(row.name)的整理模式",
                options: [(PolishMode?.none, "默认模式")] + modeOptions.map { (PolishMode?.some($0.value), $0.title) },
                selection: row.mode, width: 136) { model.setOverrideMode(row.id, $0) }
            SelectBox(
                label: "\(row.name)的发送方式",
                options: (row.hasDefaultSend ? [(Bool?.none, "默认发送方式")] : []) + [(Bool?.some(true), "自动发送"), (Bool?.some(false), "不自动发送")],
                selection: row.autoSend, width: 136) { model.setOverrideAutoSend(row.id, $0) }
            if row.canRemove {
                SmallXButton(label: "移除 \(row.name) 的单独设置") { model.removeOverride(row.id) }
            } else {
                Color.clear.frame(width: 26, height: 26)
            }
        }
    }

    private func addEntries() -> [MenuEntry] {
        let menu = model.addAppMenu()
        var entries: [MenuEntry] = []
        for (title, group) in [("正在运行", menu.running), ("最近说过话的", menu.recent)] where !group.isEmpty {
            entries.append(.header(title))
            entries += group.map { app in .item(app.name) { model.addApp(app) } }
        }
        if !entries.isEmpty { entries.append(.separator) }
        entries.append(.item("从「应用程序」里选…", checked: false) { if let url = ApplicationPicker.choose() { model.addApp(at: url) } })
        return entries
    }
}
