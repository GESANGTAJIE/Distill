import AppKit
import DistillCore
import DistillSystem
import Observation
import SwiftUI

/// What the overlay shows and what its buttons do. The real one reads the state machine; the demo plays samples.
@MainActor
protocol OverlaySource: AnyObject {
    /// 0...1, for the moving bars.
    var level: Double { get }
    var deviceName: String { get }
    func content(isHovering: Bool) -> OverlayContent?
    func cancel()
    func finish()
    /// Every action except opening the microphone menu, which the controller does itself.
    func perform(_ action: OverlayContent.ActionKind)
    func switchMicrophone(to name: String)
    /// Changes whenever a new dictation starts, so the overlay can pick its screen again.
    var dictationSerial: Int { get }
}

extension OverlaySource {
    var dictationSerial: Int { 0 }
}

/// The overlay of the running app.
@MainActor
final class LiveOverlaySource: OverlaySource {
    private let dictation: Dictation
    private let microphone: Microphone
    private let settings: SettingsStore
    /// Opens the main window on a record of the history; set by the app once everything is built.
    var openRecord: (Int64) -> Void = { _ in }
    /// Opens the settings page, where the microphone is chosen and tried.
    var openSettings: () -> Void = {}
    var openSpeechModel: () -> Void = {}

    init(dictation: Dictation, microphone: Microphone, settings: SettingsStore) {
        self.dictation = dictation
        self.microphone = microphone
        self.settings = settings
    }

    var level: Double { shownLevel(microphone.level) }
    var deviceName: String { microphone.deviceName }
    var dictationSerial: Int { dictation.startedCount }

    func content(isHovering: Bool) -> OverlayContent? {
        let current = settings.settings
        return OverlayContent.make(
            OverlayInput(
                dictation, now: ProcessInfo.processInfo.systemUptime, elapsed: microphone.elapsed,
                deviceName: microphone.deviceName, maxSeconds: current.audio.maxSeconds,
                triggerLabel: current.hotkey.trigger.label, isHovering: isHovering))
    }

    func cancel() { dictation.cancel() }
    func finish() { dictation.finish() }

    func perform(_ action: OverlayContent.ActionKind) {
        switch action {
        case .recover: dictation.recover()
        case .checkMicrophone: openSettings()
        case .openMicrophoneSettings: SystemChecks.openSettings(.microphone)
        case .openSpeechModel: openSpeechModel()
        case .view(let recordID): openRecord(recordID)
        case .switchMicrophone: break
        }
    }

    func switchMicrophone(to name: String) {
        Task { await dictation.switchMicrophone(to: name) }
    }
}

/// Owns the overlay window and decides when it is on screen. Appearing, disappearing and every animation frame
/// come from `OverlayMotion`; this class feeds it the current content and puts the window where it says.
@MainActor @Observable
final class OverlayController {
    /// While false the view's timeline is paused, so a hidden overlay costs nothing.
    private(set) var isRunning = false
    @ObservationIgnored var isHovering = false

    /// Where the content comes from; the menu's demo swaps it for a while.
    var source: any OverlaySource
    @ObservationIgnored private let panel = OverlayPanel()
    @ObservationIgnored private let menuTarget = DeviceMenuTarget()
    @ObservationIgnored private var lastFrame: OverlayMotion.Frame?
    @ObservationIgnored private var hostingView: NSView?
    @ObservationIgnored private var motion = OverlayMotion()
    @ObservationIgnored private var lastDate: Date?
    @ObservationIgnored private var contentWidth = 0.0
    @ObservationIgnored private var spoken = ""
    /// The display the overlay appeared on; kept until it hides, so the overlay does not follow the mouse.
    @ObservationIgnored private var displayID: CGDirectDisplayID?
    @ObservationIgnored private var lastSerial = 0

    init(source: any OverlaySource) {
        self.source = source
        let host = OverlayHostingView(rootView: OverlayView(controller: self))
        host.sizingOptions = []
        host.onHover = { [weak self] in self?.isHovering = $0 }
        menuTarget.onPick = { [weak self] name in self?.source.switchMicrophone(to: name) }
        panel.contentView = host
        hostingView = host
        // A display that goes away: fall back to the main screen from then on.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let id = self.displayID, Self.screen(withID: id) == nil else { return }
                self.displayID = nil
            }
        }
        watch()
    }

    // MARK: Showing

    private func content() -> OverlayContent? { source.content(isHovering: isHovering) }

    /// Looks at what the state machine shows; when something appears while the window is away, brings it up.
    private func watch() {
        let (wants, serial) = withObservationTracking {
            (content() != nil, source.dictationSerial)
        } onChange: { [weak self] in
            Task { @MainActor in self?.watch() }
        }
        // A new dictation while the last result is still showing: pick the screen again, then keep it.
        if serial != lastSerial {
            lastSerial = serial
            if isRunning { displayID = Self.screenUnderMouse().flatMap(Self.displayID(of:)) }
        }
        if wants, !isRunning { present() }
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private static func screen(withID id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { displayID(of: $0) == id }
    }

    /// The screen under the mouse; the main screen and then the first one when the mouse is on none.
    private static func screenUnderMouse() -> NSScreen? {
        let screens = NSScreen.screens
        let index = OverlayPlacement.screenIndex(containing: NSEvent.mouseLocation, frames: screens.map(\.frame))
        return index.map { screens[$0] } ?? NSScreen.main ?? screens.first
    }

    private func present() {
        displayID = Self.screenUnderMouse().flatMap(Self.displayID(of:))
        isRunning = true
        lastDate = nil
        panel.alphaValue = 0
        panel.setFrame(frame(width: 200, offsetY: OverlayMotion.riseDistance), display: false)
        panel.orderFrontRegardless()
    }

    private func hide() {
        isRunning = false
        panel.orderOut(nil)
        lastDate = nil
    }

    private func frame(width: Double, offsetY: Double) -> NSRect {
        let screen = displayID.flatMap(Self.screen(withID:)) ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? .zero
        let width = max(48, width.rounded())
        return NSRect(
            x: (visible.midX - width / 2).rounded(), y: visible.minY + 24 - offsetY, width: width, height: 48)
    }

    // MARK: Frames

    /// Called by the view's timeline for every frame.
    func step(at date: Date) -> OverlayMotion.Frame {
        let dt = min(0.05, date.timeIntervalSince(lastDate ?? date))
        lastDate = date
        let frame = motion.step(
            dt: dt, content: content(), level: source.level, contentWidth: contentWidth,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        lastFrame = frame
        // The window is changed after this view update, never during it.
        Task { @MainActor in self.apply(frame) }
        return frame
    }

    private func apply(_ frame: OverlayMotion.Frame) {
        guard isRunning else { return }
        if frame.isHidden {
            hide()
            return
        }
        panel.setFrame(self.frame(width: frame.width, offsetY: frame.offsetY), display: false)
        panel.alphaValue = frame.presence
        // Read out new words; a countdown that only changes its number is not read every second.
        if let text = frame.content?.text.filter({ !$0.isNumber }), text != spoken, !text.isEmpty {
            spoken = text
            NSAccessibility.post(
                element: panel, notification: .announcementRequested,
                userInfo: [
                    .announcement: frame.content?.text ?? text,
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ])
        }
    }

    func setContentWidth(_ width: Double) { contentWidth = width }

    // MARK: Pictures

    /// True once the width, the fade and the entrance have finished moving.
    var isSettled: Bool {
        guard let lastFrame, !lastFrame.isHidden else { return false }
        return abs(lastFrame.width - contentWidth) < 0.5 && lastFrame.presence == 1 && lastFrame.textOpacity >= 1
    }

    /// The capsule as it is now, at 2x, on a mid-grey background with a margin.
    func snapshot() -> NSBitmapImageRep? {
        guard let view = panel.contentView else { return nil }
        let size = view.bounds.size
        guard size.width > 0, let capsule = bitmap(size: size, scale: 2) else { return nil }
        view.cacheDisplay(in: view.bounds, to: capsule)
        let margin = 24.0
        let full = NSSize(width: size.width + 2 * margin, height: size.height + 2 * margin)
        guard let picture = bitmap(size: full, scale: 2), let context = NSGraphicsContext(bitmapImageRep: picture) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(white: 0.5, alpha: 1).setFill()
        NSRect(origin: .zero, size: full).fill()
        // The captured view has a white background behind the rounded ends; keep only the capsule.
        let frame = NSRect(x: margin, y: margin, width: size.width, height: size.height)
        NSBezierPath(roundedRect: frame, xRadius: size.height / 2, yRadius: size.height / 2).addClip()
        capsule.draw(in: frame)
        NSGraphicsContext.restoreGraphicsState()
        return picture
    }

    private func bitmap(size: NSSize, scale: Double) -> NSBitmapImageRep? {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        rep?.size = size
        return rep
    }

    // MARK: Buttons

    func cancel() { source.cancel() }
    func finish() { source.finish() }

    func perform(_ action: OverlayContent.ActionKind) {
        if action == .switchMicrophone { showDeviceMenu() } else { source.perform(action) }
    }

    /// A menu at the pointer. Menus do not activate the app, so the focused field underneath keeps its focus.
    private func showDeviceMenu() {
        guard let hostingView else { return }
        let menu = NSMenu()
        for device in AudioDevices.inputs() {
            let item = NSMenuItem(
                title: device.isVirtual ? "\(device.name)（虚拟）" : device.name,
                action: #selector(DeviceMenuTarget.choose(_:)), keyEquivalent: "")
            item.target = menuTarget
            item.representedObject = device.name
            item.state = device.name == source.deviceName ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: hostingView.convert(panel.mouseLocationOutsideOfEventStream, from: nil), in: hostingView)
    }
}

@MainActor
final class DeviceMenuTarget: NSObject {
    var onPick: ((String) -> Void)?

    @objc func choose(_ item: NSMenuItem) {
        if let name = item.representedObject as? String { onPick?(name) }
    }
}
