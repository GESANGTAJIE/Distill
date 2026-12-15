import AppKit
import DistillCore
import SwiftUI
import UniformTypeIdentifiers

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

/// How a button looks: the quiet grey one, the plain one with no fill (the second choice next to it), the one that
/// deletes and the orange one (the one thing a page asks for, such as "设为默认").
enum ButtonTone { case normal, plain, danger, primary }

/// The look of the quiet button, 28 pt high. A modifier, so a menu can wear it too. Orange is not for buttons that only
/// fix something.
struct QuietLook: ViewModifier {
    var tone = ButtonTone.normal
    var isPressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    private var foreground: Color {
        if !isEnabled { return Palette.text2 }
        switch tone {
        case .normal: return Palette.text
        case .plain: return hovering || isPressed ? Palette.text : Palette.text2
        case .danger: return Palette.danger
        case .primary: return Palette.onAccent
        }
    }

    private var fill: Color {
        if !isEnabled { return Palette.fill }
        switch tone {
        case .normal: return isPressed || hovering ? Palette.text.opacity(0.18) : Palette.fillStrong
        case .plain, .danger: return isPressed || hovering ? Palette.fill : .clear
        case .primary: return Palette.accent
        }
    }

    func body(content: Content) -> some View {
        content
            .font(.system(size: TextSize.body, weight: .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, Space.s3)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(fill))
            .overlay {
                // The orange button darkens a little (the text colour mixed in at 12 %) while the pointer is over it.
                if tone == .primary, isEnabled {
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.text.opacity(hovering || isPressed ? 0.12 : 0))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .onHover { hovering = $0 }
            .animation(Motion.tint(reduceMotion: reduceMotion), value: hovering)
    }
}

struct QuietButtonStyle: ButtonStyle {
    var tone = ButtonTone.normal

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(QuietLook(tone: tone, isPressed: configuration.isPressed))
    }
}

/// An icon (a 16 pt template image from the asset catalog) and its words, side by side.
struct IconLabel: View {
    let icon: String
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Image(icon).resizable().renderingMode(.template).frame(width: 16, height: 16).accessibilityHidden(true)
            Text(title).lineLimit(1)
        }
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

/// The grey field every input shares: 28 pt high, a hairline, and the accent ring while it has the keyboard.
private struct FieldLook: ViewModifier {
    var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Space.s2)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.fill))
            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.control + 2, style: .continuous).strokeBorder(Palette.accent, lineWidth: 2)
                    .padding(-2).opacity(isFocused ? 1 : 0))
    }
}

/// The search box: a magnifying glass inside a grey field, 28 pt high. The accent ring shows while it has the keyboard.
struct SearchField: View {
    let prompt: String
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var onExit: () -> Void = {}

    var body: some View {
        HStack(spacing: Space.s2) {
            Image("magnifying-glass").resizable().renderingMode(.template).frame(width: 16, height: 16)
                .foregroundStyle(Palette.text2).accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.body13)
                .focused(focused)
                .onExitCommand(perform: onExit)
                .accessibilityLabel(prompt)
        }
        .modifier(FieldLook(isFocused: focused.wrappedValue))
    }
}

/// A one-line input. `value` names it among the page's inputs, so the page can put the cursor in any of them.
/// Return while the input method is still choosing characters belongs to the input method: it does nothing here.
struct InputField<Value: Hashable>: View {
    let prompt: String
    /// What is read out; the prompt when nil.
    var label: String?
    @Binding var text: String
    var focus: FocusState<Value?>.Binding
    let value: Value
    var width: CGFloat = 158
    var onSubmit: () -> Void = {}

    var body: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.plain)
            .font(.body13)
            .focused(focus, equals: value)
            .onSubmit { if !FieldEditor.returnWasForInputMethod { onSubmit() } }
            .onAppear { FieldEditor.watch() }
            .onDisappear { FieldEditor.unwatch() }
            .accessibilityLabel(label ?? prompt)
            .modifier(FieldLook(isFocused: focus.wrappedValue == value))
            .frame(width: width)
    }
}

/// Whether a Return belonged to the input method. By the time a text field says "submitted", the characters the input
/// method was still choosing have been taken in, so the field cannot tell any more: the key is looked at as it arrives,
/// before anyone handles it. Watching is on only while an input is on screen.
@MainActor
enum FieldEditor {
    private static var monitor: Any?
    private static var watchers = 0
    /// True when the last key was a Return pressed while the text input had marked (not yet chosen) characters.
    private(set) static var returnWasForInputMethod = false

    static var isWatching: Bool { monitor != nil }

    static func watch() {
        watchers += 1
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let isReturn = event.keyCode == 36 || event.keyCode == 76
            returnWasForInputMethod = isReturn && (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
            return event
        }
    }

    static func unwatch() {
        watchers = max(0, watchers - 1)
        guard watchers == 0, let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        returnWasForInputMethod = false
    }
}

/// The title of a page and the line under it.
struct PageHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            // The minimum heights are the prototype's line heights (22 and 13 pt at 1.4), so the page keeps its rhythm.
            Text(title).font(.title1).foregroundStyle(Palette.text).frame(minHeight: 31).accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle).font(.body13).foregroundStyle(Palette.text2).lineSpacing(2)
                    .frame(maxWidth: 442, minHeight: 18, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A part of a page: a heading, a line that says what it is for, then the content. 32 pt of air above.
struct PageSection<Content: View>: View {
    let title: String
    var caption: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.title3).foregroundStyle(Palette.text).frame(minHeight: 21).padding(.bottom, Space.s2)
                .accessibilityAddTraits(.isHeader)
            if let caption {
                Text(caption).font(.callout).foregroundStyle(Palette.text2).frame(minHeight: 17).padding(.bottom, Space.s3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, Space.s6)
    }
}

/// A row of settings: the name (and a smaller line under it) on the left, the control on the right.
struct SettingsRow<Trailing: View>: View {
    let title: String
    var caption: String?
    /// The caption says something is wrong: it is drawn in the warning colour.
    var captionIsProblem = false
    var isLast = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        ListRow(isLast: isLast) {
            HStack(spacing: Space.s3) {
                VStack(alignment: .leading, spacing: 0) {
                    // 13 pt and 12 pt at the prototype's 1.4 line height: 18 and 17 pt a line.
                    Text(title).font(.body13).foregroundStyle(Palette.text).frame(minHeight: 18, alignment: .leading)
                    if let caption {
                        Text(caption).font(.callout).foregroundStyle(captionIsProblem ? Palette.danger : Palette.text2)
                            .frame(minHeight: 17, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }
        }
    }
}

/// The small cross at the end of a chip or a row: a 26 pt target with a 12 pt mark.
struct SmallXButton: View {
    let label: String
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image("x-bold").resizable().renderingMode(.template).frame(width: 12, height: 12)
                .foregroundStyle(hovering ? Palette.text : Palette.text2)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(hovering ? Palette.fill : .clear))
                .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.tint(reduceMotion: reduceMotion), value: hovering)
        .accessibilityLabel(label)
    }
}

/// What a record or a sample says: plain, or a pyramid result with its conclusion line apart (bold, an orange bar on
/// its left). The one way to show it, in the history and on the modes page.
struct ResultWords: View {
    let words: HistoryDetail.Body
    var font = Font.read
    var lineSpacing: CGFloat = 6

    init(_ words: HistoryDetail.Body, font: Font = .read, lineSpacing: CGFloat = 6) {
        self.words = words
        self.font = font
        self.lineSpacing = lineSpacing
    }

    var body: some View {
        Group {
            switch words {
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
        .font(font)
        .lineSpacing(lineSpacing)
    }
}

/// Items one after the other, onto the next line when the line is full; the items of a line are centred on each other.
struct FlowLayout: Layout {
    var spacing: CGFloat = Space.s2

    private func place(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
        var rows: [[Int]] = [[]]
        var used: CGFloat = 0
        for (index, size) in sizes.enumerated() {
            if !rows[rows.count - 1].isEmpty, used + spacing + size.width > width {
                rows.append([])
                used = 0
            }
            used += (rows[rows.count - 1].isEmpty ? 0 : spacing) + size.width
            rows[rows.count - 1].append(index)
        }
        var frames = [CGRect](repeating: .zero, count: sizes.count)
        var y: CGFloat = 0
        var widest: CGFloat = 0
        for row in rows {
            let height = row.map { sizes[$0].height }.max() ?? 0
            var x: CGFloat = 0
            for index in row {
                frames[index] = CGRect(x: x, y: y + (height - sizes[index].height) / 2, width: sizes[index].width, height: sizes[index].height)
                x += sizes[index].width + spacing
            }
            widest = max(widest, x - spacing)
            y += height + spacing
        }
        return (frames, CGSize(width: max(widest, 0), height: max(y - spacing, 0)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = place(subviews, width: bounds.width).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}

/// Two columns side by side when the width allows, one under the other when it does not.
struct ColumnsOrStack: Layout {
    var minimumWidth: CGFloat = 560
    var spacing: CGFloat = Space.s5

    private func columns(_ width: CGFloat) -> Bool { width >= minimumWidth }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? minimumWidth
        if columns(width) {
            let each = ProposedViewSize(width: (width - spacing) / 2, height: nil)
            return CGSize(width: width, height: subviews.map { $0.sizeThatFits(each).height }.max() ?? 0)
        }
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if columns(bounds.width) {
            let each = (bounds.width - spacing) / 2
            for (index, subview) in subviews.enumerated() {
                subview.place(
                    at: CGPoint(x: bounds.minX + CGFloat(index) * (each + spacing), y: bounds.minY), anchor: .topLeading,
                    proposal: ProposedViewSize(width: each, height: nil))
            }
        } else {
            var y = bounds.minY
            for subview in subviews {
                let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
                y += size.height + spacing
            }
        }
    }
}

/// One entry of a menu the system draws.
enum MenuEntry {
    case header(String)
    case item(String, checked: Bool = false, () -> Void)
    case separator
}

/// What the demo reads from the pop-up buttons: how many menus were opened and the one that is open.
@MainActor enum PopUpTracking {
    static var opened = 0
    static weak var current: NSMenu?
}

/// Takes the mouse-down of a pop-up button, as the system's pop-up buttons do: the menu opens on press, and a drag to an
/// item and a release picks it.
final class PopUpMouseView: NSView {
    var onMouseDown: (() -> Void)?
    /// False while the control is disabled: this view takes the mouse before the button does, so it has to look itself.
    var isEnabled = true
    override var isFlipped: Bool { true }
    /// Like the buttons around it, the first click on a window that is behind works at once.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { if isEnabled { onMouseDown?() } }
}

/// A button that opens a menu right under itself. The menu is built when the button is pressed (so a list of running
/// apps is never old) and drawn by AppKit, so the keyboard, the tick and the look are the system's. The mouse opens it on
/// press through a view laid over the button; the keyboard and VoiceOver go through the Button itself.
struct PopUpButton<Label: View>: View {
    let entries: () -> [MenuEntry]
    @ViewBuilder var label: Label
    @State private var anchor = Anchor()

    /// The button's own view, to open the menu right under it.
    final class Anchor { weak var view: NSView? }

    private final class Action: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }

    private struct Locator: NSViewRepresentable {
        let anchor: Anchor
        let open: () -> Void
        func makeNSView(context: Context) -> PopUpMouseView {
            let view = PopUpMouseView()
            anchor.view = view
            view.onMouseDown = open
            view.isEnabled = context.environment.isEnabled
            return view
        }
        func updateNSView(_ view: PopUpMouseView, context: Context) {
            anchor.view = view
            view.onMouseDown = open
            view.isEnabled = context.environment.isEnabled
        }
    }

    var body: some View {
        Button(action: open) { label }
            .overlay(Locator(anchor: anchor, open: open))
            .accessibilityHint("打开菜单")
    }

    private func open() {
        guard let view = anchor.view else { return }
        let menu = NSMenu()
        for entry in entries() {
            switch entry {
            case .header(let text):
                menu.addItem(NSMenuItem.sectionHeader(title: text))
            case .separator:
                menu.addItem(.separator())
            case .item(let text, let checked, let run):
                let action = Action(run)
                let item = NSMenuItem(title: text, action: #selector(Action.fire), keyEquivalent: "")
                item.target = action
                item.representedObject = action  // the menu item keeps its target only weakly
                item.state = checked ? .on : .off
                menu.addItem(item)
            }
        }
        PopUpTracking.opened += 1
        PopUpTracking.current = menu
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
        PopUpTracking.current = nil
    }
}

/// A grey button that opens a menu.
struct MenuButton: View {
    let title: String
    let entries: () -> [MenuEntry]

    var body: some View {
        PopUpButton(entries: entries) { Text(title).lineLimit(1) }
            .buttonStyle(QuietButtonStyle())
            .accessibilityLabel(title)
    }
}

/// A choice of one from a few: a grey 28 pt field with a caret that opens a menu with the chosen one ticked.
struct SelectBox<Value: Hashable>: View {
    let label: String
    let options: [(value: Value, title: String)]
    let selection: Value
    var width: CGFloat?
    let onChange: (Value) -> Void

    private var title: String { options.first { $0.value == selection }?.title ?? "" }

    init(label: String, options: [(value: Value, title: String)], selection: Value, width: CGFloat? = nil, onChange: @escaping (Value) -> Void) {
        self.label = label
        self.options = options
        self.selection = selection
        self.width = width
        self.onChange = onChange
    }

    var body: some View {
        PopUpButton(entries: {
            options.map { option in .item(option.title, checked: option.value == selection) { onChange(option.value) } }
        }) {
            HStack(spacing: Space.s2) {
                Text(title).font(.body13).foregroundStyle(Palette.text).lineLimit(1)
                Spacer(minLength: 0)
                Image("caret-down-bold").resizable().renderingMode(.template).frame(width: 12, height: 12)
                    .foregroundStyle(Palette.text2).accessibilityHidden(true)
            }
            .modifier(FieldLook(isFocused: false))
            .frame(width: width)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(title)
    }
}

extension SelectBox where Value: Sendable {
    /// The settings page's lists come as `Choice`s.
    init(label: String, choices: [Choice<Value>], selection: Value, width: CGFloat? = nil, onChange: @escaping (Value) -> Void) {
        self.init(label: label, options: choices.map { (value: $0.value, title: $0.title) }, selection: selection, width: width, onChange: onChange)
    }
}

/// The microphone level: a 120 x 4 pt bar that fills from the left. It only follows the level, with no movement of its own.
struct LevelMeter: View {
    /// 0...1
    let level: Float

    var body: some View {
        Capsule().fill(Palette.ghost)
            .frame(width: 120, height: 4)
            .overlay(alignment: .leading) {
                Rectangle().fill(Palette.text).frame(width: 120 * CGFloat(min(1, max(0, level))), height: 4)
            }
            .clipShape(Capsule())
            .accessibilityHidden(true)
    }
}

/// The system's open panel, on the Applications folder, for one app.
@MainActor
enum ApplicationPicker {
    static func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "选一个 App"
        panel.prompt = "选择"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Buttons in a row that wraps when they do not fit; the last one sits at the right end of its line (the delete button).
struct ButtonRow: Layout {
    var spacing: CGFloat = Space.s2

    private func lines(_ subviews: Subviews, width: CGFloat) -> [[Int]] {
        var lines: [[Int]] = [[]]
        var used: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !lines[lines.count - 1].isEmpty, used + spacing + size.width > width {
                lines.append([])
                used = 0
            }
            used += (lines[lines.count - 1].isEmpty ? 0 : spacing) + size.width
            lines[lines.count - 1].append(index)
        }
        return lines
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = lines(subviews, width: width)
        let height = subviews.first.map { $0.sizeThatFits(.unspecified).height } ?? 0
        let widest = rows.map { row in row.reduce(CGFloat(0)) { $0 + subviews[$1].sizeThatFits(.unspecified).width } + spacing * CGFloat(max(0, row.count - 1)) }.max() ?? 0
        return CGSize(width: proposal.width ?? widest, height: height * CGFloat(rows.count) + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = lines(subviews, width: bounds.width)
        let rowHeight = subviews.first.map { $0.sizeThatFits(.unspecified).height } ?? 0
        let last = subviews.count - 1
        for (rowIndex, row) in rows.enumerated() {
            var x = bounds.minX
            let y = bounds.minY + CGFloat(rowIndex) * (rowHeight + spacing)
            for index in row {
                let size = subviews[index].sizeThatFits(.unspecified)
                let placeX = index == last ? bounds.maxX - size.width : x
                subviews[index].place(at: CGPoint(x: placeX, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }
}
