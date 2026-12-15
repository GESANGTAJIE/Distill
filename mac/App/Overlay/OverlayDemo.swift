import AppKit
import DistillCore
import Observation
import os

private let log = Logger(subsystem: "app.distill", category: "overlay-demo")

/// Feeds the overlay one sample state at a time and a made-up level. Its buttons do nothing.
@MainActor @Observable
final class DemoOverlaySource: OverlaySource {
    var input: OverlayInput?

    /// Silent while the overlay shows a flat line, like a microphone that hears nothing.
    var level: Double {
        if input.flatMap(OverlayContent.make)?.graphic == .flatLine { return 0 }
        let t = ProcessInfo.processInfo.systemUptime
        return min(1, max(0, 0.45 + 0.35 * sin(t * 7) * sin(t * 2.3) + 0.1 * sin(t * 19)))
    }

    var deviceName: String { "MacBook Pro 麦克风" }

    func content(isHovering: Bool) -> OverlayContent? {
        guard var input else { return nil }
        input.isHovering = input.isHovering || isHovering
        return OverlayContent.make(input)
    }

    func cancel() {}
    func finish() {}
    func perform(_ action: OverlayContent.ActionKind) {}
    func switchMicrophone(to name: String) {}
}

/// Plays `OverlayDemo.states` through the real panel, 2 seconds each. Started from the menu; stopped when a dictation
/// starts, which gives the panel back to the real source.
@MainActor
final class OverlayDemoPlayer {
    private let controller: OverlayController
    private let live: any OverlaySource
    private let demo = DemoOverlaySource()
    private var task: Task<Void, Never>?

    var isPlaying: Bool { task != nil }

    init(controller: OverlayController, live: any OverlaySource) {
        self.controller = controller
        self.live = live
    }

    func start() {
        guard task == nil else { return }
        controller.source = demo
        task = Task {
            for state in OverlayDemo.states {
                demo.input = state.input
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
            }
            demo.input = nil
            // Let the exit animation finish before the real source takes over.
            try? await Task.sleep(for: .seconds(0.5))
            if !Task.isCancelled { finish() }
        }
    }

    func stop() {
        guard task != nil else { return }
        task?.cancel()
        finish()
    }

    private func finish() {
        task = nil
        demo.input = nil
        controller.source = live
    }
}

/// `--overlay-demo <directory>`: shows every state once, saves a picture of each, and nothing else.
@MainActor
final class OverlayDemoExport {
    private let directory: URL
    private let demo = DemoOverlaySource()
    private let controller: OverlayController

    init(directory: URL) {
        self.directory = directory
        controller = OverlayController(source: demo)
    }

    /// Returns the number of pictures written.
    func run() async -> Int {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            log.error("演示图目录建不了：\(error.localizedDescription, privacy: .public)")
            return 0
        }
        var written = 0
        for (index, state) in OverlayDemo.states.enumerated() {
            demo.input = state.input
            // Long enough for the entrance, the fade, the curl into a ring and the width to finish; a flat line
            // also waits for the old bars to scroll out (30 bars, 0.07 s each).
            let flat = OverlayContent.make(state.input)?.graphic == .flatLine
            try? await Task.sleep(for: .seconds(flat ? 2.4 : 1.3))
            for _ in 0..<30 where !controller.isSettled { try? await Task.sleep(for: .milliseconds(100)) }
            let name = String(format: "%02d-%@.png", index + 1, state.slug)
            guard let png = controller.snapshot()?.representation(using: .png, properties: [:]) else {
                log.error("截图失败：\(name, privacy: .public)")
                continue
            }
            do {
                try png.write(to: directory.appendingPathComponent(name))
                written += 1
            } catch {
                log.error("演示图写不进去：\(error.localizedDescription, privacy: .public)")
            }
        }
        demo.input = nil
        return written
    }
}
