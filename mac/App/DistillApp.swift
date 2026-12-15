import SwiftUI

@main
struct DistillApp: App {
    // Created once here, so it lives as long as the process: the event tap keeps an unretained pointer to the hotkey.
    @State private var model: AppModel

    init() {
        let model = AppModel()
        model.start()
        _model = State(initialValue: model)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            Image("waveform-bold")
        }
        .menuBarExtraStyle(.menu)
    }
}
