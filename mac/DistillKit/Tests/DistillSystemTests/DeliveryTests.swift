import DistillCore
import Foundation
import Testing
import os

@testable import DistillSystem

private final class EventLog: Sendable {
    private let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
    func add(_ line: String) { lines.withLock { $0.append(line) } }
    func reset() { lines.withLock { $0.removeAll() } }
    var all: [String] { lines.withLock { $0 } }
}

@MainActor private final class FakePasteboard: Pasteboard {
    let log: EventLog
    var changeCount = 10
    var text: String?
    var transient = false
    var items: [[String: Data]] = [["public.utf8-plain-text": Data("旧内容".utf8)]]
    /// The next this many `setText` calls throw.
    var failures = 0

    init(log: EventLog) { self.log = log }

    func snapshot() -> PasteboardSnapshot {
        log.add("snapshot")
        return PasteboardSnapshot(items: items)
    }

    func restore(_ snapshot: PasteboardSnapshot) {
        log.add("restore")
        items = snapshot.items
        text = nil
        changeCount += 1
    }

    func setText(_ text: String, transient: Bool) throws -> Int {
        if failures > 0 {
            failures -= 1
            throw DeliveryError(message: "写入失败")
        }
        log.add("setText transient=\(transient)")
        self.text = text
        self.transient = transient
        changeCount += 1
        return changeCount
    }
}

private final class FakeKeys: KeyPoster {
    let log: EventLog
    private let failing = OSAllocatedUnfairLock<Int?>(initialState: nil)
    var failOn: Int? {
        get { failing.withLock { $0 } }
        set { failing.withLock { $0 = newValue } }
    }
    init(log: EventLog) { self.log = log }

    func press(keyCode: Int, command: Bool) throws {
        if keyCode == failOn { throw DeliveryError(message: "按键失败") }
        log.add("key \(keyCode) command=\(command)")
    }
}

@MainActor @Suite struct DeliveryTests {
    private let log = EventLog()
    private let board: FakePasteboard
    private let keys: FakeKeys
    private let focusBox = Box()
    private let outputBox = OutputBox()
    private let chat = AppInfo(name: "聊天", bundleID: "c", pid: 10)
    /// Sleeps whose duration is in `held` wait for the gate.
    private let gates = Gates()

    @MainActor final class Box {
        var frontmost: AppInfo? = AppInfo(name: "聊天", bundleID: "c", pid: 10)
        var focus = FocusSnapshot(role: "AXTextField")
    }
    @MainActor final class OutputBox { var value = OutputSettings() }
    @MainActor final class Gates { var byMs: [Int: Gate] = [:] }

    init() {
        board = FakePasteboard(log: log)
        keys = FakeKeys(log: log)
    }

    private func makeDelivery(ownPID: Int32 = 99999) -> Delivery {
        let log = log, gates = gates
        return Delivery(
            pasteboard: board, keys: keys,
            frontmost: { [focusBox] in focusBox.frontmost }, focus: { [focusBox] in focusBox.focus },
            settings: { [outputBox] in outputBox.value }, ownPID: ownPID,
            sleep: { ms in
                log.add("sleep \(ms)")
                if let gate = await MainActor.run(body: { gates.byMs[ms] }) { await gate.pass() }
            })
    }

    // MARK: A second look before every key (N23, N24)

    /// Runs `change` while the delivery sleeps for `ms`.
    private func deliver(during ms: Int, _ change: () -> Void, stillHere: @escaping @MainActor () -> Bool = { true }) async -> DeliveryStatus {
        let gate = Gate()
        gates.byMs[ms] = gate
        let d = makeDelivery()
        let task = Task { await d.deliver("你好", to: chat, autoSend: true, sendKey: .enter, stillHere: stillHere) }
        #expect(await eventually { log.all.contains("sleep \(ms)") })
        change()
        await gate.release()
        let status = await task.value
        await d.restoreTask?.value
        return status
    }

    private var pressed: [String] { log.all.filter { $0.hasPrefix("key") } }

    @Test func anAppSwitchAfterThePasteHoldsBackTheSendKey() async {
        let status = await deliver(during: 250) { focusBox.frontmost = AppInfo(name: "备忘录", bundleID: "n", pid: 20) }
        #expect(status == .pastedNotSent)
        #expect(pressed == ["key 9 command=true"])
        #expect(log.all.last == "restore")
    }

    @Test func aFocusThatNoLongerTakesTextHoldsBackTheSendKey() async {
        for focus in [FocusSnapshot(role: "AXButton"), FocusSnapshot(role: "AXTextField", subrole: "AXSecureTextField"), FocusSnapshot(secureInput: true)] {
            log.reset()
            focusBox.focus = FocusSnapshot(role: "AXTextField")
            #expect(await deliver(during: 250) { focusBox.focus = focus } == .pastedNotSent)
            #expect(pressed == ["key 9 command=true"])
        }
    }

    @Test func leavingAfterThePasteHoldsBackTheSendKey() async {
        let here = Box()
        #expect(await deliver(during: 250, { here.frontmost = nil }, stillHere: { here.frontmost != nil }) == .pastedNotSent)
        #expect(pressed == ["key 9 command=true"])
    }

    @Test func anAppSwitchBeforeThePasteOnlyCopies() async {
        let status = await deliver(during: 30) { focusBox.frontmost = AppInfo(name: "备忘录", bundleID: "n", pid: 20) }
        #expect(status == .copied && pressed.isEmpty)
        #expect(board.text == "你好" && !board.transient)
        #expect(!log.all.contains("restore"))  // the words have to stay on the clipboard
    }

    @Test func leavingBeforeThePasteOnlyCopies() async {
        let here = Box()
        #expect(await deliver(during: 30, { here.frontmost = nil }, stillHere: { here.frontmost != nil }) == .copied)
        #expect(pressed.isEmpty)
    }

    /// The window changes while the focus is being read: the look afterwards must compare with the window from before.
    @Test func anAppSwitchWhileReadingTheFocusOnlyCopies() async {
        let box = focusBox
        let d = Delivery(
            pasteboard: board, keys: keys, frontmost: { box.frontmost },
            focus: {
                box.frontmost = AppInfo(name: "备忘录", bundleID: "n", pid: 20)
                return FocusSnapshot(role: "AXTextField")
            }, settings: { OutputSettings() }, ownPID: 99999, sleep: { _ in })
        #expect(await d.deliver("你好", to: chat, autoSend: true, sendKey: .enter) == .copied)
        #expect(pressed.isEmpty)
    }

    @Test func withoutThePermissionTheWordsAreCopied() async {
        let box = focusBox
        let d = Delivery(
            pasteboard: board, keys: keys, frontmost: { box.frontmost }, focus: { box.focus },
            settings: { OutputSettings() }, canPressKeys: { false }, ownPID: 99999, sleep: { _ in })
        #expect(await d.deliver("你好", to: chat, autoSend: true, sendKey: .enter) == .copied)
        #expect(pressed.isEmpty && board.text == "你好" && !board.transient)
    }

    @Test func pastesSendsAndRestoresInTheDocumentedOrder() async {
        let d = makeDelivery()
        let status = await d.deliver("你好", to: chat, autoSend: true, sendKey: .enter)
        #expect(status == .sent)
        await d.restoreTask?.value
        #expect(
            log.all == [
                "snapshot", "setText transient=true", "sleep 30", "key 9 command=true", "sleep 250",
                "key 36 command=false", "sleep 1000", "restore",
            ])
        #expect(board.items == [["public.utf8-plain-text": Data("旧内容".utf8)]])
    }

    @Test func cmdEnterSendsReturnWithCommand() async {
        let status = await makeDelivery().deliver("x", to: chat, autoSend: true, sendKey: .cmdEnter)
        #expect(status == .sent)
        #expect(log.all.contains("key 36 command=true"))
    }

    @Test func withoutAutoSendItOnlyPastes() async {
        let status = await makeDelivery().deliver("x", to: chat, autoSend: false, sendKey: .enter)
        #expect(status == .pasted)
        #expect(!log.all.contains { $0.hasPrefix("key 36") })
    }

    @Test func restoreCanBeSwitchedOffAndTheDelaysComeFromTheSettings() async {
        outputBox.value.restoreClipboard = false
        outputBox.value.pasteDelayMs = 400
        let d = makeDelivery()
        _ = await d.deliver("x", to: chat, autoSend: false, sendKey: .enter)
        #expect(d.restoreTask == nil)
        #expect(log.all == ["setText transient=true", "sleep 30", "key 9 command=true", "sleep 400"])
        // The next delivery sees the new setting at once.
        outputBox.value.pasteDelayMs = 100
        _ = await d.deliver("y", to: chat, autoSend: false, sendKey: .enter)
        #expect(log.all.contains("sleep 100"))
    }

    @Test func clipboardIsNotRestoredWhenSomeoneElseCopiedInTheMeantime() async {
        let gate = Gate()
        gates.byMs[1000] = gate
        let d = makeDelivery()
        let status = await d.deliver("x", to: chat, autoSend: false, sendKey: .enter)
        #expect(status == .pasted)  // returns without waiting for the restore
        board.changeCount += 1  // the user copies something
        await gate.release()
        await d.restoreTask?.value
        #expect(!log.all.contains("restore"))
    }

    @Test func cancelledWhileWaitingStillPastesButDoesNotPressSend() async {
        let gate = Gate()
        gates.byMs[250] = gate
        let d = makeDelivery()
        let task = Task { await d.deliver("x", to: chat, autoSend: true, sendKey: .enter) }
        for _ in 0..<2000 where !log.all.contains("sleep 250") { try? await Task.sleep(for: .milliseconds(1)) }
        task.cancel()
        await gate.release()
        #expect(await task.value == .pasted)
        await d.restoreTask?.value
        #expect(log.all.contains("key 9 command=true"))
        #expect(!log.all.contains { $0.hasPrefix("key 36") })
        #expect(log.all.last == "restore")
    }

    @Test func anotherAppInFrontOnlyCopies() async {
        focusBox.frontmost = AppInfo(name: "别的", bundleID: "o", pid: 11)
        let status = await makeDelivery().deliver("x", to: chat, autoSend: true, sendKey: .enter)
        #expect(status == .copied)
        #expect(log.all == ["setText transient=false"])  // plain copy: clipboard managers may record it, nothing is restored
        #expect(board.text == "x")
    }

    @Test func passwordFieldsAndNonEditableFocusOnlyCopy() async {
        focusBox.focus = FocusSnapshot(role: "AXTextField", secureInput: true)
        #expect(await makeDelivery().deliver("x", to: chat, autoSend: true, sendKey: .enter) == .copied)
        focusBox.focus = FocusSnapshot(role: "AXButton")
        #expect(await makeDelivery().deliver("x", to: chat, autoSend: true, sendKey: .enter) == .copied)
        #expect(!log.all.contains { $0.hasPrefix("key") })
    }

    /// N10: in Distill's own window, whatever the auto-send settings say, only Command-V is pressed.
    @Test func ownWindowTextBoxGetsAPasteAndNeverTheSendKey() async {
        focusBox.frontmost = AppInfo(name: "Distill", bundleID: "app.distill", pid: 77)
        let own = AppInfo(name: "Distill", bundleID: "app.distill", pid: 77)
        for key in [SendKey.enter, .cmdEnter] {
            log.reset()
            let status = await makeDelivery(ownPID: 77).deliver("你好", to: own, autoSend: true, sendKey: key)
            #expect(status == .pasted)
            let keysPressed = log.all.filter { $0.hasPrefix("key ") }
            #expect(keysPressed == ["key 9 command=true"])
        }
    }

    @Test func ownWindowWithoutATextBoxOnlyCopies() async {
        let own = AppInfo(name: "Distill", bundleID: "app.distill", pid: 77)
        focusBox.frontmost = own
        for focus in [FocusSnapshot(role: "AXButton"), FocusSnapshot(readError: -1), FocusSnapshot(role: "AXWebArea")] {
            focusBox.focus = focus
            log.reset()
            #expect(await makeDelivery(ownPID: 77).deliver("x", to: own, autoSend: true, sendKey: .enter) == .copied)
            #expect(log.all.allSatisfy { !$0.hasPrefix("key ") })
        }
    }

    @Test func aFailedKeyPressFallsBackToCopy() async {
        keys.failOn = KeyCode.v
        let d = makeDelivery()
        #expect(await d.deliver("x", to: chat, autoSend: true, sendKey: .enter) == .copied)
        #expect(!board.transient && board.text == "x")
        #expect(d.restoreTask == nil)
        keys.failOn = KeyCode.returnKey
        #expect(await d.deliver("y", to: chat, autoSend: true, sendKey: .enter) == .copied)
        #expect(board.text == "y")
    }

    @Test func failureOnTheClipboardIsFailed() async {
        board.failures = 5
        #expect(await makeDelivery().deliver("x", to: chat, autoSend: true, sendKey: .enter) == .failed)
        board.failures = 1  // the temporary write fails, the plain copy works
        #expect(await makeDelivery().deliver("x", to: chat, autoSend: true, sendKey: .enter) == .copied)
    }

    @Test func frontmostAppComesFromTheInjectedLookup() {
        #expect(makeDelivery().frontmostApp() == chat)
        focusBox.frontmost = nil
        #expect(makeDelivery().frontmostApp() == nil)
    }
}
