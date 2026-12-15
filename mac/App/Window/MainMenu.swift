import AppKit

/// The application menu bar, in Chinese. The Edit menu is not decoration: Command-V in a text field of our own
/// window only works because this menu carries the Paste item.
@MainActor
enum MainMenu {
    private final class Target: NSObject {
        let run: () -> Void
        init(run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }

    /// Menu items keep their target weakly.
    private static var targets: [Target] = []
    private static var openHome: (() -> Void)?

    /// Installs the menu once and keeps it installed: SwiftUI or an activation change may swap it out.
    static func install(openHome: @escaping () -> Void) {
        self.openHome = openHome
        NSApp.mainMenu = make(openHome: openHome)
    }

    static func installIfNeeded() {
        guard let openHome, NSApp.mainMenu?.items.map(\.title) != titles else { return }
        NSApp.mainMenu = make(openHome: openHome)
    }

    private static let titles = ["Distill", "编辑", "前往", "窗口"]

    static func make(openHome: @escaping () -> Void) -> NSMenu {
        targets = []
        let bar = NSMenu()

        let app = NSMenu(title: "Distill")
        app.addItem(item("关于 Distill", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        app.addItem(.separator())
        app.addItem(item("隐藏 Distill", #selector(NSApplication.hide(_:)), "h"))
        app.addItem(item("隐藏其他", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        app.addItem(item("全部显示", #selector(NSApplication.unhideAllApplications(_:))))
        app.addItem(.separator())
        app.addItem(item("退出 Distill", #selector(NSApplication.terminate(_:)), "q"))
        add(app, to: bar)

        let edit = NSMenu(title: "编辑")
        edit.addItem(item("撤销", Selector(("undo:")), "z"))
        edit.addItem(item("重做", Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(item("剪切", #selector(NSText.cut(_:)), "x"))
        edit.addItem(item("拷贝", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("粘贴", #selector(NSText.paste(_:)), "v"))
        edit.addItem(item("全选", #selector(NSText.selectAll(_:)), "a"))
        add(edit, to: bar)

        let go = NSMenu(title: "前往")
        let home = Target(run: openHome)
        targets.append(home)
        let homeItem = item("首页", #selector(Target.fire), "1")
        homeItem.target = home
        go.addItem(homeItem)
        add(go, to: bar)

        let window = NSMenu(title: "窗口")
        window.addItem(item("最小化", #selector(NSWindow.performMiniaturize(_:)), "m"))
        window.addItem(item("缩放", #selector(NSWindow.performZoom(_:))))
        window.addItem(item("进入全屏", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))
        window.addItem(.separator())
        window.addItem(item("关闭", #selector(NSWindow.performClose(_:)), "w"))
        add(window, to: bar)
        NSApp.windowsMenu = window
        return bar
    }

    private static func item(
        _ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty { item.keyEquivalentModifierMask = modifiers }
        return item
    }

    private static func add(_ submenu: NSMenu, to bar: NSMenu) {
        let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        bar.addItem(item)
    }

    /// One line per item, for the picture export to print: `编辑 > 粘贴  ⌘V`.
    static func describe(_ menu: NSMenu) -> [String] {
        var lines: [String] = []
        for top in menu.items {
            guard let sub = top.submenu else { continue }
            for entry in sub.items where !entry.isSeparatorItem {
                let key = entry.keyEquivalent.isEmpty ? "" : "  " + modifierText(entry.keyEquivalentModifierMask) + entry.keyEquivalent.uppercased()
                lines.append("\(top.title) > \(entry.title)\(key)")
            }
        }
        return lines
    }

    private static func modifierText(_ flags: NSEvent.ModifierFlags) -> String {
        (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "") + (flags.contains(.shift) ? "⇧" : "")
            + (flags.contains(.command) ? "⌘" : "")
    }
}
