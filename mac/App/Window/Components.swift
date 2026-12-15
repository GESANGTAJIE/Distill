import SwiftUI

// The pieces every page is built from. One of each; the pages only arrange them.

/// A rounded module on the window's base colour: gaps separate modules, not lines.
struct Panel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Palette.panel)
            .clipShape(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
    }
}

/// A key as it is printed on the keyboard. `size` is the text size; the box follows it (min 1.9 x 1.6 em).
struct KeyCap: View {
    let label: String
    var size: CGFloat = TextSize.body
    /// A key you can press: its face fills a little while the pointer is over it.
    var highlightsOnHover = false
    @State private var hovering = false

    var body: some View {
        Text(label)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(Palette.text)
            .lineLimit(1)
            .padding(.horizontal, size * 0.4)
            .frame(minWidth: size * 1.9, minHeight: size * 1.6)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(highlightsOnHover && hovering ? Palette.fillStrong : .clear))
            .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).strokeBorder(Palette.text2, lineWidth: 1))
            .onHover { hovering = $0 }
    }
}

/// The quiet button: grey fill, 28 pt high. Orange is not for buttons that only fix something.
struct QuietButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: TextSize.body, weight: .medium))
            .foregroundStyle(Palette.text)
            .padding(.horizontal, Space.s3)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(configuration.isPressed || hovering ? Palette.text.opacity(0.18) : Palette.fillStrong)
            )
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .onHover { hovering = $0 }
            .animation(Motion.tint(reduceMotion: reduceMotion), value: hovering)
    }
}

/// A row of options of which one is chosen. Reads out its name and the chosen option.
struct SegmentedControl<Value: Hashable>: View {
    let label: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let selected = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    Text(option.title)
                        .font(.system(size: TextSize.body, weight: selected ? .medium : .regular))
                        .foregroundStyle(selected ? Palette.text : Palette.text2)
                        .lineLimit(1)
                        .padding(.horizontal, Space.s3)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                                .fill(selected ? Palette.fillStrong : .clear))
                        .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.fill))
        .animation(Motion.tint(reduceMotion: reduceMotion), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .accessibilityValue(options.first { $0.value == selection }?.title ?? "")
    }
}

/// A line at the top of a page that says what is wrong and, when there is one, offers the fix.
struct NoticeBar: View {
    let message: String
    var buttonTitle: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(alignment: .center, spacing: Space.s3) {
            Image("warning").resizable().renderingMode(.template).frame(width: 18, height: 18).foregroundStyle(Palette.text)
                .accessibilityHidden(true)
            Text(message)
                .font(.body13)
                .foregroundStyle(Palette.text)
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if let buttonTitle {
                Button(action: action) { Text(buttonTitle).lineLimit(1) }
                    .buttonStyle(QuietButtonStyle())
                    .fixedSize()
                    .accessibilityLabel(buttonTitle)
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s3)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

/// One entry of the sidebar: an icon and a name; the current page is filled and a little stronger.
struct SidebarButton: View {
    let title: String
    let icon: String
    let isCurrent: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s2) {
                Image(isCurrent ? "\(icon)-fill" : icon).resizable().renderingMode(.template).frame(width: 18, height: 18)
                Text(title).font(.system(size: TextSize.body, weight: isCurrent ? .medium : .regular))
                Spacer(minLength: 0)
            }
            .foregroundStyle(isCurrent || hovering ? Palette.text : Palette.text2)
            .padding(.horizontal, Space.s2)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(isCurrent ? Palette.fillStrong : (hovering ? Palette.fill : .clear)))
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.tint(reduceMotion: reduceMotion), value: hovering)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
    }
}

/// A row of a list: at least 44 pt, a hairline above it, and one below when it is the last.
struct ListRow<Content: View>: View {
    var isLast = false
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.vertical, Space.s2)
            .frame(minHeight: 44)
            .overlay(alignment: .top) { Palette.line.frame(height: 1) }
            .overlay(alignment: .bottom) { if isLast { Palette.line.frame(height: 1) } }
    }
}

/// The switch of prototype.css `.switch`: 38 x 22, 2 pt inside, an 18 pt knob. Off is grey, on is the brand orange.
struct BrandSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule()
                .fill(configuration.isOn ? Palette.accent : Palette.ghost)
                .frame(width: 38, height: 22)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(scheme == .dark ? Palette.text : Palette.surface).frame(width: 18, height: 18).padding(2)
                }
                .animation(Motion.knob(reduceMotion: reduceMotion), value: configuration.isOn)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}
