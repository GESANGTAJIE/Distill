import SwiftUI
import DistillCore

@main
struct DistillApp: App {
    // Created once here, so it lives as long as the process: the event tap keeps an unretained pointer to the hotkey.
    // Nil in the picture-export mode, which starts nothing else.
    @State private var model: AppModel?
    @State private var export: OverlayDemoExport?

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
        } else {
            let model = AppModel()
            model.start()
            _model = State(initialValue: model)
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
