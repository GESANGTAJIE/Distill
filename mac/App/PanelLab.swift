import AppKit
import ApplicationServices
import Observation
import SwiftUI

/// A panel that can be clicked without taking focus from the app underneath.
private final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private let pasteMarker: Int64 = 0x4453_5431
private let pasteText = "Distill 验证"

/// S3: does clicking a non-activating capsule panel keep focus in the original input field, and can we paste there?
@MainActor @Observable
final class PanelLab {
    var shown = false
    var result = "尚未点击"
    var lastLines: [String] = []
    private var panel: NSPanel?

    func toggle() {
        if shown {
            panel?.orderOut(nil)
            shown = false
            return
        }
        let p = panel ?? makePanel()
        panel = p
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.midX - p.frame.width / 2, y: f.minY + 90))
        }
        p.orderFrontRegardless()
        shown = true
    }

    private func makePanel() -> NSPanel {
        let p = NonActivatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 48),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.contentView = NSHostingView(rootView: PanelContent { [weak self] in self?.clicked() })
        return p
    }

    private func clicked() {
        Task { await runClick() }
    }

    private func runClick() async {
        let before = FocusProbe.capture()
        try? await Task.sleep(for: .milliseconds(150))
        let after = FocusProbe.capture()
        let sameApp = before.pid == after.pid
        let sameElement: Bool
        if let a = before.element, let b = after.element { sameElement = CFEqual(a, b) } else { sameElement = false }
        var lines = [
            "点击前：\(before.appName)，\(before.description)",
            "点击后：\(after.appName)，\(after.description)",
            "前台 App 没变：\(sameApp ? "是" : "否")；焦点元素没变：\(sameElement ? "是" : "否（或读取不到）")",
        ]
        if before.pid == ProcessInfo.processInfo.processIdentifier {
            lines.append("前台是 Distill 自己，没有粘贴。请先点到别的 App 的输入框，再点浮层按钮。")
        } else if after.verdict == .secure {
            lines.append("当前是密码框，没有粘贴。")
        } else if !CGPreflightPostEventAccess() {
            lines.append("没有粘贴：缺少辅助功能权限，无法发送 ⌘V。")
        } else {
            do {
                lines.append(try await Self.paste(pasteText))
            } catch {
                lines.append("粘贴失败：\(error.localizedDescription)")
            }
        }
        lastLines = lines
        result = lines.joined(separator: "\n")
    }

    /// Design section 10: marked synthetic events, explicit flags, restore the clipboard only if nobody else changed it.
    private static func paste(_ text: String) async throws -> String {
        let pb = NSPasteboard.general
        let snapshot: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in item.types { if let data = item.data(forType: t) { d[t] = data } }
            return d
        }
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        pb.clearContents()
        pb.declareTypes([.string, transient], owner: nil)
        pb.setString(text, forType: .string)
        pb.setData(Data(), forType: transient)
        let changeCount = pb.changeCount
        try await Task.sleep(for: .milliseconds(30))

        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let ev = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down) else {
                throw NSError(domain: "Distill", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法创建键盘事件"])
            }
            ev.flags = .maskCommand
            ev.setIntegerValueField(.eventSourceUserData, value: pasteMarker)
            ev.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(600))
        if pb.changeCount == changeCount {
            pb.clearContents()
            let items = snapshot.map { d -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (t, data) in d { item.setData(data, forType: t) }
                return item
            }
            if !items.isEmpty { pb.writeObjects(items) }
            return "已发送 ⌘V（未按回车），剪贴板已恢复。"
        }
        return "已发送 ⌘V（未按回车），剪贴板期间被别人改过，没有恢复。"
    }
}

private struct PanelContent: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("点我：粘贴「Distill 验证」")
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(.separator))
        .padding(4)
    }
}
