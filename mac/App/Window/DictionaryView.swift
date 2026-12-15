import DistillCore
import SwiftUI

/// The dictionary page: words the model should spell right, and fixed replacements. The rules are `DictionaryRules`;
/// this view only shows what they say.
struct DictionaryView: View {
    @Bindable var model: WindowModel
    @FocusState private var focus: Box?

    private enum Box: Hashable { case term, from, to }

    private var dictionary: DictionarySettings { model.settings.settings.dictionary }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHeader(title: "词典", subtitle: "总是写错的词，在这里纠正一次。")
                PageSection(title: "专有名词", caption: "人名、产品名、行业词。整理时大模型会照这个写法改。") {
                    FlowLayout {
                        ForEach(Array(dictionary.terms.enumerated()), id: \.offset) { index, text in chip(text, index: index) }
                    }
                    termForm
                }
                PageSection(title: "固定替换", caption: "直接把左边换成右边，三种模式都生效。从上到下依次替换。") {
                    VStack(spacing: 0) {
                        ForEach(Array(dictionary.replace.enumerated()), id: \.offset) { index, item in replacementRow(item, index: index) }
                    }
                    pairForm
                }
            }
            .padding(EdgeInsets(top: 40, leading: 40, bottom: 72, trailing: 40))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func chip(_ text: String, index: Int) -> some View {
        HStack(spacing: 0) {
            Text(text).font(.body13).foregroundStyle(Palette.text).lineLimit(1).padding(.leading, 9)
            SmallXButton(label: "删除 \(text)") { model.removeTerm(at: index) }
        }
        .padding(1)
        .frame(height: 28)
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
    }

    private var termForm: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                InputField(
                    prompt: "添加一个词", label: "添加专有名词", text: $model.termDraft.text, focus: $focus, value: Box.term, onSubmit: addTerm)
                Button("添加", action: addTerm).buttonStyle(QuietButtonStyle()).disabled(!model.termDraft.canSubmit)
            }
            EntryNoticeView(notice: model.termDraft.notice)
        }
        .padding(.top, Space.s3)
    }

    private func addTerm() {
        if let added = model.termDraft.submit(existing: dictionary.terms) { model.addTerm(added) }
        focus = .term
    }

    private func replacementRow(_ item: Replacement, index: Int) -> some View {
        HStack(spacing: 0) {
            Text(item.from).frame(maxWidth: .infinity, alignment: .leading)
            Image("arrow-right").resizable().renderingMode(.template).frame(width: 16, height: 16)
                .foregroundStyle(Palette.text2).frame(width: 24).accessibilityHidden(true)
            Text(item.to).frame(maxWidth: .infinity, alignment: .leading)
            SmallXButton(label: "删除替换 \(item.from)") { model.removeReplacement(at: index) }.frame(width: 28, alignment: .trailing)
        }
        .font(.body13)
        .foregroundStyle(Palette.text)
        .padding(.vertical, Space.s1)
        .frame(minHeight: 36)
        .overlay(alignment: .top) { Palette.line.frame(height: 1) }
        .accessibilityElement(children: .contain)
    }

    private var pairForm: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                InputField(prompt: "听成了", text: $model.pairDraft.from, focus: $focus, value: Box.from) { addPair(in: .from) }
                InputField(prompt: "应该是", text: $model.pairDraft.to, focus: $focus, value: Box.to) { addPair(in: .to) }
                Button(model.pairDraft.buttonTitle) { addPair(in: nil) }.buttonStyle(QuietButtonStyle()).disabled(!model.pairDraft.canSubmit)
            }
            EntryNoticeView(notice: model.pairDraft.notice)
        }
        .padding(.top, Space.s3)
    }

    private func addPair(in box: ReplacementDraft.Box?) {
        switch model.pairDraft.submit(existing: dictionary.replace, pressedIn: box) {
        case .moveToRight: focus = .to
        case .added(let added):
            model.addReplacement(added)
            focus = .from
        case .said: focus = box == .to ? .to : .from
        case .nothing: break
        }
    }
}

/// What the dictionary says about the last try, under the boxes: a refusal in the warning colour, a reminder in the
/// ordinary one.
struct EntryNoticeView: View {
    let notice: EntryNotice?

    var body: some View {
        switch notice {
        case .refusal(let sentence):
            Text(sentence).font(.callout).foregroundStyle(Palette.danger).fixedSize(horizontal: false, vertical: true)
        case .reminders(let sentences):
            VStack(alignment: .leading, spacing: 2) {
                ForEach(sentences, id: \.self) { Text($0) }
            }
            .font(.callout).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
        case nil:
            EmptyView()
        }
    }
}
