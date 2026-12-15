import DistillCore
import SwiftUI

/// The history page: the list on the left, the chosen record on the right, two panels with a gap.
struct HistoryView: View {
    let model: WindowModel
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @State private var copyStamp = 0
    @State private var copied = false

    private var page: HistoryPageModel { model.historyPage }

    var body: some View {
        HStack(spacing: Space.s2) {
            Panel { listPanel }.frame(minWidth: 220, maxWidth: 280)
            Panel { detailPanel }
        }
        .onAppear { takeSearchFocusIfAsked() }
        .onChange(of: model.wantsSearchFocus) { _, _ in takeSearchFocusIfAsked() }
    }

    private func takeSearchFocusIfAsked() {
        guard model.wantsSearchFocus else { return }
        model.wantsSearchFocus = false
        searchFocused = true
    }

    // MARK: List

    private var listPanel: some View {
        VStack(spacing: 0) {
            SearchField(
                prompt: "搜索说过的话", text: Binding(get: { page.query }, set: { page.setQuery($0) }), focused: $searchFocused,
                onExit: { page.clearQuery() }
            )
            .padding(EdgeInsets(top: Space.s3, leading: Space.s3, bottom: Space.s2, trailing: Space.s3))
            listBody
            if let bar = page.undoBar { undoBar(bar) }
        }
    }

    @ViewBuilder private var listBody: some View {
        switch page.list {
        case .loading:
            Spacer(minLength: 0)
        case .unreadable(let sentence):
            emptyNote(sentence, icon: "warning")
        case .noRecords:
            emptyNote("还没有记录")
        case .noMatches(let words):
            emptyNote("没有找到「\(words)」")
        case .sections(let sections):
            rows(sections)
        }
    }

    private func emptyNote(_ text: String, icon: String? = nil) -> some View {
        VStack(spacing: Space.s2) {
            if let icon {
                Image(icon).resizable().renderingMode(.template).frame(width: 18, height: 18).accessibilityHidden(true)
            }
            Text(text).font(.body13).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Palette.text2)
        .padding(Space.s5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func rows(_ sections: [HistorySection]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(sections) { section in
                        Text(section.title)
                            .font(.system(size: TextSize.callout, weight: .medium)).foregroundStyle(Palette.text2)
                            .padding(EdgeInsets(top: Space.s3, leading: Space.s2, bottom: Space.s1, trailing: Space.s2))
                            .accessibilityAddTraits(.isHeader)
                        ForEach(section.rows) { row in
                            HistoryRowButton(row: row, isCurrent: row.id == page.selectedID) {
                                page.select(row.id)
                                listFocused = true
                            }
                            .id(row.id)
                        }
                    }
                    if page.canLoadMore {
                        Color.clear.frame(height: 1).onAppear { page.loadMore() }
                    }
                }
                .padding(EdgeInsets(top: 0, leading: Space.s2, bottom: Space.s4, trailing: Space.s2))
            }
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onKeyPress(.upArrow) { page.move(by: -1); return .handled }
            .onKeyPress(.downArrow) { page.move(by: 1); return .handled }
            // The delete key reaches SwiftUI as backspace (U+0008) or as U+007F, depending on where the event comes from.
            .onKeyPress(keys: [.delete, .deleteForward, KeyEquivalent("\u{7f}")]) { _ in page.deleteSelected(); return .handled }
            .onAppear {
                // Chosen before the rows existed (home line, overlay button): bring it into view now.
                if let id = page.selectedID { proxy.scrollTo(id) }
            }
            .onChange(of: page.selectedID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
            .accessibilityLabel("历史记录")
        }
    }

    private func undoBar(_ bar: UndoBarContent) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(bar.title).font(.body13).foregroundStyle(Palette.text)
                Text(bar.detail)
                    .font(.system(size: TextSize.callout)).foregroundStyle(Palette.text2)
                    .lineLimit(1).truncationMode(.tail)
            }
            .help(bar.help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(bar.title)，\(bar.detail)")
            Spacer(minLength: Space.s2)
            Button("撤销") { page.undoDelete() }.buttonStyle(QuietButtonStyle(tone: .plain)).fixedSize()
        }
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s2)
        .overlay(alignment: .top) { Palette.line.frame(height: 1) }
        .accessibilityElement(children: .contain)
    }

    // MARK: Detail

    @ViewBuilder private var detailPanel: some View {
        if let detail = page.detail {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let notice = page.deletionNotice {
                        NoticeBar(message: notice).padding(.bottom, Space.s4)
                    }
                    tabs(detail)
                    words(detail)
                    facts(detail)
                    ForEach(detail.notices, id: \.self) { note in
                        Text(note).font(.callout).foregroundStyle(Palette.text).padding(.top, Space.s4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    buttons(detail)
                }
                .padding(Space.s5)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if case .loaded = page.load, page.list != .noRecords {
            Text("选一条记录，看整理结果和原文").font(.body13).foregroundStyle(Palette.text2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // The panel stays, empty: nothing to choose (no records, or the history cannot be read).
            Color.clear
        }
    }

    @ViewBuilder private func tabs(_ detail: HistoryDetail) -> some View {
        if detail.hasTabs {
            SegmentedControl(
                label: "显示内容", options: [(false, "整理后"), (true, "原文")],
                selection: Binding(get: { detail.showsRaw }, set: { page.showRaw($0) })
            )
            .fixedSize()
        } else if detail.showsOriginalLabel {
            Text("原文").font(.body13).foregroundStyle(Palette.text2)
        }
    }

    @ViewBuilder private func words(_ detail: HistoryDetail) -> some View {
        Group {
            switch detail.body {
            case .text(let text):
                Text(text).foregroundStyle(Palette.text)
            case .conclusion(let first, let rest):
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text(first).fontWeight(.semibold)
                        .padding(.leading, Space.s3)
                        .overlay(alignment: .leading) { Palette.accent.frame(width: 4) }
                    Text(rest)
                }
                .foregroundStyle(Palette.text)
            case .status(let text):
                Text(text).foregroundStyle(Palette.text2)
            }
        }
        .font(.read)
        .lineSpacing(6)
        .textSelection(.enabled)
        .frame(maxWidth: 540, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, Space.s4)
    }

    private func facts(_ detail: HistoryDetail) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: Space.s4, verticalSpacing: Space.s1) {
            ForEach(detail.facts, id: \.label) { fact in
                GridRow {
                    Text(fact.label).foregroundStyle(Palette.text2)
                    Text(fact.value).foregroundStyle(Palette.text).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, Space.s4)
        .overlay(alignment: .top) { Palette.line.frame(height: 1) }
        .accessibilityElement(children: .combine)
    }

    private func buttons(_ detail: HistoryDetail) -> some View {
        ButtonRow {
            Button {
                page.copySelected()
                copyStamp += 1
            } label: {
                copied ? IconLabel(icon: "check-bold", title: "已复制") : IconLabel(icon: "copy", title: "复制")
            }
            .buttonStyle(QuietButtonStyle())
            .disabled(!detail.copy.isEnabled)
            .help(detail.copy.why ?? "")
            .task(id: copyStamp) {
                guard copyStamp > 0 else { return }
                copied = true
                try? await Task.sleep(for: .seconds(1.2))
                if !Task.isCancelled { copied = false }
            }
            .onChange(of: page.selectedID) { _, _ in copied = false }

            Menu {
                ForEach(PolishMode.allCases, id: \.self) { mode in
                    Button { page.repolish(as: mode) } label: {
                        if detail.mode == mode {
                            Label(HistoryDetail.modeName(mode.rawValue), systemImage: "checkmark")
                        } else {
                            Text(HistoryDetail.modeName(mode.rawValue))
                        }
                    }
                }
            } label: {
                IconLabel(icon: "arrows-clockwise", title: detail.repolish.title)
            }
            .menuStyle(.button)
            .buttonStyle(QuietButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(!detail.repolish.isEnabled)
            .help(detail.repolish.why ?? "")
            .accessibilityLabel(detail.repolish.title)

            Button { page.togglePlayback() } label: {
                IconLabel(icon: detail.isPlaying ? "stop" : "play", title: detail.play.title).monospacedDigit()
            }
            .buttonStyle(QuietButtonStyle())
            .disabled(!detail.play.isEnabled)
            .help(detail.play.why ?? "")

            Button { page.deleteSelected() } label: { IconLabel(icon: "trash", title: "删除") }
                .buttonStyle(QuietButtonStyle(tone: .danger))
                .disabled(!detail.delete.isEnabled)
                .help(detail.delete.why ?? "")
        }
        .padding(.top, Space.s5)
    }
}

/// One line of the list. The chosen one is filled; the one under the pointer is filled lighter.
private struct HistoryRowButton: View {
    let row: HistoryRow
    let isCurrent: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(.body13).foregroundStyle(row.isPlaceholder ? Palette.text2 : Palette.text)
                    .lineLimit(2).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.s2) {
                    Text(row.app).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    Text(row.time).monospacedDigit().lineLimit(1).fixedSize()
                }
                .font(.callout).foregroundStyle(isCurrent ? Palette.text : Palette.text2)
            }
            .padding(Space.s2)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(isCurrent ? Palette.fillStrong : (hovering ? Palette.fill : .clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.tint(reduceMotion: reduceMotion), value: hovering)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
