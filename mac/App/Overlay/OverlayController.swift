import AppKit
import DistillCore
import DistillSystem
import Observation
import SwiftUI

/// Owns the overlay window and decides when it is on screen. Appearing, disappearing and every animation frame
/// come from `OverlayMotion`; this class feeds it the current content and puts the window where it says.
@MainActor @Observable
final class OverlayController {
    /// While false the view's timeline is paused, so a hidden overlay costs nothing.
    private(set) var isRunning = false
    @ObservationIgnored var isHovering = false

    @ObservationIgnored private let dictation: Dictation
    @ObservationIgnored private let microphone: Microphone
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let panel = OverlayPanel()
    @ObservationIgnored private let hover = HoverTracker()
    @ObservationIgnored private let menuTarget = DeviceMenuTarget()
    @ObservationIgnored private var hostingView: NSView?
    @ObservationIgnored private var motion = OverlayMotion()
    @ObservationIgnored private var lastDate: Date?
    @ObservationIgnored private var contentWidth = 0.0
    @ObservationIgnored private var spoken = ""

    init(dictation: Dictation, microphone: Microphone, settings: SettingsStore) {
        self.dictation = dictation
        self.microphone = microphone
        self.settings = settings
        let host = OverlayHostingView(rootView: OverlayView(controller: self))
        host.sizingOptions = []
        hover.onChange = { [weak self] in self?.isHovering = $0 }
        hover.install(in: host)
        menuTarget.onPick = { [weak self] name in
            guard let self else { return }
            Task { await self.dictation.switchMicrophone(to: name) }
        }
        panel.contentView = host
        hostingView = host
        watch()
    }

    // MARK: Showing

    private func content() -> OverlayContent? {
        let current = settings.settings
        return OverlayContent.make(
            OverlayInput(
                dictation, now: ProcessInfo.processInfo.systemUptime, elapsed: microphone.elapsed,
                deviceName: microphone.deviceName, maxSeconds: current.audio.maxSeconds,
                triggerLabel: current.hotkey.trigger.label, isHovering: isHovering))
    }

    /// Looks at what the state machine shows; when something appears while the window is away, brings it up.
    private func watch() {
        let wants = withObservationTracking {
            content() != nil
        } onChange: { [weak self] in
            Task { @MainActor in self?.watch() }
        }
        if wants, !isRunning { present() }
    }

    private func present() {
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
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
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
            dt: dt, content: content(), level: Double(microphone.level), contentWidth: contentWidth,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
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

    // MARK: Buttons

    func cancel() { dictation.cancel() }
    func finish() { dictation.finish() }

    func perform(_ action: OverlayContent.ActionKind) {
        switch action {
        case .recover: dictation.recover()
        case .checkMicrophone: SystemChecks.openSettings(.soundInput)
        case .openMicrophoneSettings: SystemChecks.openSettings(.microphone)
        case .switchMicrophone: showDeviceMenu()
        }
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
            item.state = device.name == microphone.deviceName ? .on : .off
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
