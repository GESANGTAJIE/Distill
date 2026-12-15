import SwiftUI
import DistillCore

@main
struct DistillApp: App {
    // Created once here, so it lives as long as the process: the event tap keeps an unretained pointer to the hotkey.
    // Nil in the picture-export mode, which starts nothing else.
    @State private var model: AppModel?
    @State private var export: OverlayDemoExport?
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        if let flag = arguments.firstIndex(of: "--overlay-demo"), flag + 1 < arguments.count {
            let export = OverlayDemoExport(directory: URL(fileURLWithPath: arguments[flag + 1], isDirectory: true))
            _export = State(initialValue: export)
            _model = State(initialValue: nil)
            Task { @MainActor in
                let count = await export.run()
                print("overlay demo: \(count) pictures written")
                NSApp.terminate(nil)
            }
        } else if let flag = arguments.firstIndex(of: "--window-demo"), flag + 1 < arguments.count {
            let export = WindowDemoExport(directory: URL(fileURLWithPath: arguments[flag + 1], isDirectory: true))
            _model = State(initialValue: nil)
            Task { @MainActor in
                let count = await export.run()
                print("window demo: \(count) pictures written")
                print("application menu:")
                for line in export.menuLines { print("  \(line)") }
                print("lifecycle:")
                let life = await export.checkLifecycle()
                for (name, passed) in life { print("  \(name)：\(passed ? "通过" : "不通过")") }
                // Not all pictures, or a failed check: say so with the exit code, so a script can tell.
                exit(count == WindowDemoExport.pictureCount && life.allSatisfy(\.passed) ? 0 : 1)
            }
        } else {
            let model = AppModel()
            model.start()
            _model = State(initialValue: model)
            AppDelegate.openMainWindow = { model.openMainWindow() }
            AppDelegate.showsDockIcon = { model.settings.settings.ui.showInDock }
            AppDelegate.menuHandlers = MainMenu.Handlers(
                openHome: { model.openMainWindow()?.go(.home) }, openHistory: { model.openHistory() },
                openDictionary: { model.openMainWindow()?.go(.dictionary) }, openModes: { model.openMainWindow()?.go(.modes) },
                openSettings: { model.openMainWindow()?.go(.settings) }, find: { model.findInHistory() })
        }
    }

    var body: some Scene {
        MenuBarExtra(isInserted: .constant(model != nil)) {
            if let model { MenuContent(model: model) }
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.menu)
    }
}

/// Its own view, so reading the problems here is what refreshes the icon.
private struct MenuBarLabel: View {
    let model: AppModel?

    var body: some View {
        Image(nsImage: MenuBarIcon.image(hasProblem: shouldShowMenuBarDot(model?.problems ?? [])))
    }
}
