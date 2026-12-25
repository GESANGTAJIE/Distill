import AppKit
import CoreGraphics
import DistillCore
import Foundation
import os

private let log = Logger(subsystem: "app.distill", category: "delivery")

// MARK: - Seams

/// Everything on the clipboard, every type of every item.
public struct PasteboardSnapshot: Sendable, Equatable {
    public var items: [[String: Data]]
    public init(items: [[String: Data]]) { self.items = items }
}

@MainActor
public protocol Pasteboard: AnyObject {
    var changeCount: Int { get }
    func snapshot() -> PasteboardSnapshot
    func restore(_ snapshot: PasteboardSnapshot)
    /// Returns the new change count. `transient` keeps clipboard managers from recording the text.
    func setText(_ text: String, transient: Bool) throws -> Int
}

public protocol KeyPoster: Sendable {
    /// Presses and releases one key. The flags are set explicitly: Command or nothing, whatever the user holds.
    func press(keyCode: Int, command: Bool) throws
}

public struct DeliveryError: Error { public var message: String }

// MARK: - Real implementations

@MainActor
public final class SystemPasteboard: Pasteboard {
    private let board = NSPasteboard.general
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    public init() {}

    public var changeCount: Int { board.changeCount }

    public func snapshot() -> PasteboardSnapshot {
        PasteboardSnapshot(
            items: (board.pasteboardItems ?? []).map { item in
                var types: [String: Data] = [:]
                for type in item.types {
                    if let data = item.data(forType: type) { types[type.rawValue] = data }
                }
                return types
            })
    }

    public func restore(_ snapshot: PasteboardSnapshot) {
        board.clearContents()
        let items = snapshot.items.map { types -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: NSPasteboard.PasteboardType(type)) }
            return item
        }
        if !items.isEmpty { board.writeObjects(items) }
    }

    public func setText(_ text: String, transient: Bool) throws -> Int {
        board.clearContents()
        board.declareTypes(transient ? [.string, Self.transientType] : [.string], owner: nil)
        if transient { board.setData(Data(), forType: Self.transientType) }
        guard board.setString(text, forType: .string) else { throw DeliveryError(message: "写入剪贴板失败") }
        return board.changeCount
    }
}

public struct SystemKeyPoster: KeyPoster {
    public init() {}

    public func press(keyCode: Int, command: Bool) throws {
        guard let source = CGEventSource(stateID: .hidSystemState) else { throw DeliveryError(message: "无法创建按键来源") }
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: isDown)
            else { throw DeliveryError(message: "无法创建按键事件") }
            event.flags = command ? .maskCommand : []
            event.setIntegerValueField(.eventSourceUserData, value: distillEventMarker)
            event.post(tap: .cghidEventTap)
        }
    }
}

// MARK: - Delivery

/// Gets the text to the target app: paste (and send) when it is safe, copy when it is not. design.md section 10 paste.py
/// plus N4. Settings are read through `settings` at every delivery. `canPressKeys`: without the Accessibility
/// permission the system drops posted keys silently, so the text is copied instead (N24).
@MainActor
public final class Delivery: TextDelivery {
    private let pasteboard: any Pasteboard
    private let keys: any KeyPoster
    private let frontmost: @MainActor () -> AppInfo?
    private let focus: @MainActor () -> FocusSnapshot
    private let settings: @MainActor () -> OutputSettings
    private let canPressKeys: @MainActor () -> Bool
    private let sleep: @Sendable (Int) async -> Void
    private let ownPID: Int32
    /// The clipboard restore of the last paste; tests wait on it.
    private(set) var restoreTask: Task<Void, Never>?

    public init(
        pasteboard: any Pasteboard, keys: any KeyPoster,
        frontmost: @escaping @MainActor () -> AppInfo?, focus: @escaping @MainActor () -> FocusSnapshot,
        settings: @escaping @MainActor () -> OutputSettings, canPressKeys: @escaping @MainActor () -> Bool = { true },
        ownPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        sleep: @escaping @Sendable (Int) async -> Void = { ms in try? await Task.sleep(for: .milliseconds(ms)) }
    ) {
        self.pasteboard = pasteboard
        self.keys = keys
        self.frontmost = frontmost
        self.focus = focus
        self.settings = settings
        self.canPressKeys = canPressKeys
        self.ownPID = ownPID
        self.sleep = sleep
    }

    public func frontmostApp() -> AppInfo? { frontmost() }

    public func deliver(
        _ text: String, to target: AppInfo?, autoSend: Bool, sendKey: SendKey,
        stillHere: @escaping @MainActor () -> Bool = { true }
    ) async -> DeliveryStatus {
        guard canPressKeys() else {
            log.error("没有辅助功能权限，按键发不出去，改为复制")
            return copy(text)
        }
        // Taken before the focus is read, which can take a while: every later look compares with this one.
        let app = frontmost()
        func sameApp() -> Bool { stillHere() && frontmost()?.pid == app?.pid }
        func plan() -> DeliveryPlan { planDelivery(target: target, frontmost: app, focus: focus(), ownPID: ownPID) }
        let first = plan()
        if first == .copyOnly { return copy(text) }
        let output = settings()
        do {
            let saved = output.restoreClipboard ? pasteboard.snapshot() : nil
            let changeCount = try pasteboard.setText(text, transient: true)
            await sleep(30)
            // Reading the focus and the wait take time; the keys go to whatever is in front now (N23).
            guard sameApp() else {
                log.notice("粘贴前窗口变了，改为复制")
                return copy(text)
            }
            try keys.press(keyCode: KeyCode.v, command: true)
            await sleep(output.pasteDelayMs)
            var status = DeliveryStatus.pasted
            // Cancelled while waiting: the text is in, but the send key must not follow.
            // In Distill's own window (N10) the words are only pasted, whatever the settings say.
            if !Task.isCancelled, autoSend, first == .paste {
                if plan() == .paste, sameApp() {
                    try keys.press(keyCode: KeyCode.returnKey, command: sendKey == .cmdEnter)
                    status = .sent
                } else {
                    log.notice("粘贴后窗口变了，没有按发送键")
                    status = .pastedNotSent
                }
            }
            if let saved { scheduleRestore(saved, ifChangeCountIs: changeCount, after: output.restoreDelayMs) }
            return status
        } catch {
            log.error("粘贴失败，改为复制：\(error.localizedDescription, privacy: .public)")
            return copy(text)
        }
    }

    public func copy(_ text: String) -> DeliveryStatus {
        do {
            _ = try pasteboard.setText(text, transient: false)
            return .copied
        } catch {
            log.error("复制也失败：\(error.localizedDescription, privacy: .public)")
            return .failed
        }
    }

    /// Puts the old clipboard back after a while, unless somebody copied something else in the meantime.
    private func scheduleRestore(_ saved: PasteboardSnapshot, ifChangeCountIs expected: Int, after ms: Int) {
        restoreTask = Task {
            await sleep(ms)
            if pasteboard.changeCount == expected { pasteboard.restore(saved) }
        }
    }
}
