import DistillCore
import SwiftUI

/// The first page: can I talk now, and what did I say just now.
struct HomeView: View {
    let model: WindowModel

    var body: some View {
        let content = model.home
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                notices(content.problems)
                hero(content)
                quickControls(content)
                recent(content)
            }
            .padding(EdgeInsets(top: 40, leading: 40, bottom: 72, trailing: 40))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func notices(_ problems: [HomeProblem]) -> some View {
        if !problems.isEmpty {
            VStack(spacing: Space.s3) {
                ForEach(problems) { problem in
                    NoticeBar(message: problem.message, buttonTitle: model.buttonTitle(of: problem)) { model.run(problem) }
                }
            }
            .padding(.bottom, Space.s5)
        }
    }

    private func hero(_ content: HomeContent) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: TextSize.hero * 0.3) {
                Text("按").font(.hero)
                Button(action: model.pressTrigger) { KeyCap(label: content.triggerLabel, size: TextSize.hero * 0.82, highlightsOnHover: true) }
                    .buttonStyle(.plain)
                    .help("开始录音")
                    .accessibilityLabel("开始录音，快捷键 \(content.triggerLabel)")
                Text("开始说").font(.hero)
            }
            .tracking(-TextSize.hero * 0.01)
            .foregroundStyle(Palette.text)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            Text(content.subtitle)
                .font(.body13).foregroundStyle(Palette.text2).lineSpacing(2)
                .frame(maxWidth: 442, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func quickControls(_ content: HomeContent) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s5) { modePicker(content); autoSend(content) }
            VStack(alignment: .leading, spacing: Space.s4) { modePicker(content); autoSend(content) }
        }
        .padding(.top, Space.s5)
    }

    private func modePicker(_ content: HomeContent) -> some View {
        SegmentedControl(
            label: "整理模式",
            options: [(PolishMode.pyramid, "金字塔整理"), (.clean, "仅润色"), (.raw, "原话直出")],
            selection: Binding(get: { content.mode }, set: { model.setMode($0) }))
    }

    private func autoSend(_ content: HomeContent) -> some View {
        HStack(spacing: Space.s2) {
            Text("自动发送").font(.body13).foregroundStyle(Palette.text)
            Toggle("自动发送", isOn: Binding(get: { content.autoSend }, set: { model.setAutoSend($0) }))
                .labelsHidden()
                .toggleStyle(BrandSwitchStyle())
        }
        .fixedSize()
    }

    private func recent(_ content: HomeContent) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(alignment: .firstTextBaseline) {
                Text("最近").font(.title3).foregroundStyle(Palette.text)
                Spacer(minLength: Space.s3)
                if let line = content.summaryLine {
                    Text(line).font(.callout).monospacedDigit().foregroundStyle(Palette.text2).lineLimit(1)
                }
            }
            recentBody(content.recent)
        }
        .padding(.top, Space.s6)
    }

    @ViewBuilder private func recentBody(_ recent: RecentList) -> some View {
        switch recent {
        case .loading:
            EmptyView()
        case .empty:
            ListRow(isLast: true) {
                Text("还没有记录").font(.body13).foregroundStyle(Palette.text2).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.s2)
            }
        case .unreadable(let sentence):
            ListRow(isLast: true) {
                HStack(spacing: Space.s2) {
                    Image("warning").resizable().renderingMode(.template).frame(width: 16, height: 16).accessibilityHidden(true)
                    Text(sentence).font(.body13).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Palette.text)
                .padding(.horizontal, Space.s2)
            }
        case .rows(let rows):
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    ListRow(isLast: index == rows.count - 1) {
                        Button { model.open(recordID: row.id) } label: {
                            // The state is never cut. When the line is too long the words give way first, then the app name.
                            ViewThatFits(in: .horizontal) {
                                recentLine(row, capped: false)
                                recentLine(row, capped: true)
                            }
                            .padding(.horizontal, Space.s2)
                            .accessibilityElement(children: .combine)
                        }
                        .buttonStyle(RecentRowStyle())
                        .accessibilityHint("在历史里打开")
                    }
                }
            }
        }
    }

    private func recentLine(_ row: RecentRow, capped: Bool) -> some View {
        HStack(spacing: Space.s3) {
            Text(row.time).font(.callout).monospacedDigit().foregroundStyle(Palette.text2)
                .frame(width: 72, alignment: .leading).lineLimit(1)
            Text(row.firstLine).font(.body13).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) {
                if !row.app.isEmpty {
                    Text(row.app).lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: capped ? 120 : nil, alignment: .trailing)
                        .fixedSize(horizontal: !capped, vertical: false)
                    Text(" · ").fixedSize()
                }
                Text(row.status).lineLimit(1).fixedSize()
            }
            .font(.callout).foregroundStyle(Palette.text2)
        }
    }
}

/// A line of "recent": plain until the pointer is over it, then filled like a list row.
private struct RecentRowStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minHeight: 28)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(hovering || configuration.isPressed ? Palette.fill : .clear))
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .onHover { hovering = $0 }
            .animation(Motion.tint(reduceMotion: reduceMotion), value: hovering)
    }
}
