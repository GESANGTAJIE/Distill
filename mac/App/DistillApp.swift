import SwiftUI

@main
struct DistillApp: App {
    // Owned here so it lives as long as the process: the event tap keeps an unretained pointer to it.
    @State private var tap = EventTapLab()

    var body: some Scene {
        WindowGroup("Distill 技术验证") {
            ContentView(tap: tap)
                .frame(minWidth: 720, minHeight: 640)
        }
    }
}
