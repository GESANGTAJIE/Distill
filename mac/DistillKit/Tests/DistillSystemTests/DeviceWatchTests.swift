import Testing

@testable import DistillSystem

@MainActor
@Suite struct DeviceWatchTests {
    // Plugging a device in cannot be done from a test; what can be checked is that the listener is added and removed.
    @Test func itListensUntilItIsStoppedAndStoppingTwiceIsHarmless() {
        let watch = DeviceWatch {}
        #expect(watch.isListening)
        watch.stop()
        #expect(!watch.isListening)
        watch.stop()
        #expect(!watch.isListening)
    }
}
