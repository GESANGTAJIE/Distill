import AppKit
import DistillCore
import os

private let log = Logger(subsystem: "app.distill", category: "window-demo")

/// Plays nothing: it only pretends, with the clock where the picture wants it.
@MainActor
private final class DemoPlayer: RecordingPlayer {
    var isPlaying = false
    var elapsed: TimeInterval = 0
    var duration: TimeInterval = 21

    func play(_ file: URL) throws { isPlaying = true }
    func stop() { isPlaying = false }
}

private struct DemoTranscriber: Transcriber {
    let name = "demo"
    func transcribe(_ samples: [Float], settings: SpeechSettings) async throws -> String { "" }
}

/// A model service that never answers (organising stays "in progress") or always fails with a given reason.
private struct DemoPolisher: Polisher {
    enum Behavior: Sendable { case stalls, fails(String) }
    let behavior: Behavior

    func polish(_ text: String, mode: PolishMode, settings: AppSettings) async throws -> PolishedText {
        switch behavior {
        case .stalls:
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        case .fails(let reason):
            throw PolishFailure(reason: reason, model: "demo")
        }
    }

    func warmup(settings: AppSettings) async {}
}

/// `--window-demo <directory>`: the real window, model and views, fed with made-up words (from
/// docs/mac-app/prototype-data.js), an in-memory settings store and a throw-away history in the temporary folder. Saves
/// each state of the home page and of the history page in both appearances and prints the application menu. It starts no
/// hotkey, no microphone, no loudspeaker and no `AppModel`, and reads nothing of the user's.
@MainActor
final class WindowDemoExport {
    private enum Records { case normal, none, unreadable, longText }

    /// The seven states of the home page.
    private enum Scene: CaseIterable {
        case normal, empty, historyUnreadable, problems, longText, holdRaw, minWindow

        var slug: String {
            switch self {
            case .normal: "normal"
            case .empty: "empty"
            case .historyUnreadable: "history-unreadable"
            case .problems: "problems"
            case .longText: "long-text"
            case .holdRaw: "hold-raw"
            case .minWindow: "min-window"
            }
        }

        var records: Records {
            switch self {
            case .empty: .none
            case .historyUnreadable: .unreadable
            case .longText: .longText
            default: .normal
            }
        }

        var size: NSSize { self == .minWindow ? MainWindowController.minimumSize : MainWindowController.defaultSize }

        func configure(_ settings: inout AppSettings) {
            guard self == .holdRaw else { return }
            settings.hotkey.mode = .hold
            settings.hotkey.trigger = .rightCommand
            settings.output.autoSend = false
            settings.output.mode = .raw
        }

        func configure(_ inputs: inout ProblemInputs) {
            switch self {
            case .historyUnreadable:
                inputs.historyProblem = "历史库打不开，这次的话不会存入历史：unable to open database file"
            case .problems, .minWindow:
                inputs.accessibilityGranted = false
                inputs.llm = .unreachable
                inputs.ollama = .app
            case .longText:
                inputs.llm = .modelMissing("qwen2.5-coder-instruct-extra-long-model-name-for-layout-check:7b-q4_K_M")
            default:
                break
            }
        }
    }

    /// The thirteen states of the history page.
    private enum HistoryScene: CaseIterable {
        case normal, raw, empty, noMatches, unreadable, longText, errorNoWords, noAudio, organizing, organizingFailed
        case deletedPending, playing, minWindow

        var slug: String {
            switch self {
            case .normal: "normal"
            case .raw: "raw"
            case .empty: "empty"
            case .noMatches: "no-matches"
            case .unreadable: "unreadable"
            case .longText: "long-text"
            case .errorNoWords: "error-no-words"
            case .noAudio: "no-audio"
            case .organizing: "organizing"
            case .organizingFailed: "organizing-failed"
            case .deletedPending: "deleted-pending"
            case .playing: "playing"
            case .minWindow: "min-window"
            }
        }

        var size: NSSize { self == .minWindow ? MainWindowController.minimumSize : MainWindowController.defaultSize }
        var hasRecords: Bool { self != .empty && self != .unreadable }
        var hasAudio: Bool { self != .noAudio }

        var polisher: DemoPolisher {
            self == .organizingFailed
                ? DemoPolisher(behavior: .fails("连不上大模型，Ollama 没有启动")) : DemoPolisher(behavior: .stalls)
        }

        /// Records added to the usual ones.
        var extra: [Sample] {
            switch self {
            case .normal, .raw, .minWindow:
                [Sample(day: 0, hour: 9, minute: 40, app: "聊天", status: "cancelled", seconds: 3, raw: "", final: "")]
            case .errorNoWords:
                [
                    Sample(
                        day: 0, hour: 15, minute: 40, app: "聊天", status: "error", seconds: 8, raw: "", final: "",
                        error: "识别出错：语音模型没有返回结果")
                ]
            case .longText:
                [
                    Sample(
                        day: 0, hour: 15, minute: 30, app: "一个名字特别特别长的聊天应用 Pro Max", status: "pasted", seconds: 140,
                        raw: WindowDemoExport.longSentence, final: WindowDemoExport.longSentence + "\n" + WindowDemoExport.longSentence,
                        error: "整理失败：" + String(repeating: "原因也写得很长很长，", count: 8))
                ]
            default:
                []
            }
        }
    }

    private let directory: URL
    private(set) var menuLines: [String] = []

    init(directory: URL) { self.directory = directory }

    /// How many pictures a complete run writes: every state in both appearances.
    static var pictureCount: Int { (Scene.allCases.count + HistoryScene.allCases.count) * 2 }

    private static func noActions(_ settings: SettingsStore, windowClosed: @escaping () -> Void = {}) -> WindowActions {
        WindowActions(
            run: { _ in }, pressTrigger: {}, setMode: { mode in settings.update { $0.output.mode = mode } }, refreshSystem: {},
            copy: { _ in }, windowClosed: windowClosed)
    }

    /// The history the history page works on: pending deletions never expire by themselves, and the model service
    /// stalls or fails as the scene wants.
    private static func services(_ store: HistoryStore, polisher: DemoPolisher = DemoPolisher(behavior: .stalls)) -> HistoryServices {
        HistoryServices(
            store: store, pending: PendingDeletions(store: store, schedule: { _, _ in {} }),
            repolisher: Repolisher(
                store: store, pipeline: Pipeline(transcriber: DemoTranscriber(), polisher: polisher), settings: { AppSettings() }))
    }

    private static func scratchDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("distill-window-demo-\(UUID().uuidString)")
    }

    /// The window's life, step by step. Each line is `名称：通过` or `名称：不通过`; the caller fails on any of the latter.
    func checkLifecycle() async -> [(name: String, passed: Bool)] {
        var results: [(String, Bool)] = []
        let scratch = Self.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard let history = try? HistoryStore(directory: scratch) else { return [("历史库建不起来", false)] }
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        let model = WindowModel(
            settings: settings, services: Self.services(history), historyFailure: nil, player: DemoPlayer(), problems: { [] },
            actions: Self.noActions(settings))
        let controller = MainWindowController(model: model, autosaveName: nil)

        controller.show()
        try? await Task.sleep(for: .milliseconds(300))
        let first = controller.window
        results.append(("打开后可见且有内容", first?.isVisible == true && controller.isShown && model.isOpen))
        results.append(("显示后最小尺寸仍是 820 × 560", first?.minSize == MainWindowController.minimumSize))
        // The hosting view inside the container is what must be released, not only the container.
        weak var page = first?.contentView?.subviews.first
        results.append(("打开时承载视图存在", page != nil))
        controller.show()
        controller.show()
        results.append(("连续打开三次仍是同一个窗口", controller.window === first && NSApp.windows.filter { $0.title == "Distill" }.count == 1))

        controller.close()
        try? await Task.sleep(for: .milliseconds(400))
        results.append(("关闭后内容视图已释放", page == nil && !controller.isShown))
        results.append(("关闭后模型停止", model.isIdle))

        controller.show()
        try? await Task.sleep(for: .milliseconds(300))
        results.append(("关闭再打开后最小尺寸仍在", first?.minSize == MainWindowController.minimumSize))
        results.append(("再次打开可见且有内容", first?.isVisible == true && controller.isShown && model.isOpen))
        results.append(("再次打开仍是同一个窗口", controller.window === first))

        first?.miniaturize(nil)
        try? await Task.sleep(for: .milliseconds(1200))
        let minimised = first?.isMiniaturized == true
        controller.show()
        try? await Task.sleep(for: .milliseconds(1200))
        results.append(("最小化后打开能还原", minimised && first?.isMiniaturized == false && first?.isVisible == true))
        controller.close()

        // A frame saved too small (445 x 640, as an earlier build stored it) must come back at the minimum size with
        // its top left corner where it was. The frame is handed in; nothing real is read or written.
        let tooSmall = NSRect(x: 100, y: 100, width: 445, height: 640)
        let small = MainWindowController(model: model, autosaveName: nil, savedFrame: tooSmall)
        small.show()
        try? await Task.sleep(for: .milliseconds(300))
        let f = small.window?.frame ?? .zero
        results.append((
            "存了过小的尺寸，打开后恢复到最小尺寸",
            f.width >= MainWindowController.minimumSize.width && f.size.height >= MainWindowController.minimumSize.height
                && f.minX == tooSmall.minX && f.maxY == tooSmall.maxY
        ))
        small.close()
        return results + (await checkHistoryLifecycle())
    }

    /// What the history page leaves running (a playing recording, a waiting search) and where the keyboard goes.
    private func checkHistoryLifecycle() async -> [(name: String, passed: Bool)] {
        var results: [(String, Bool)] = []
        let scratch = Self.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard let store = try? HistoryStore(directory: scratch), (try? await Self.fill(store, extra: [], withAudio: true)) != nil else {
            return [("历史页自查的历史库建不起来", false)]
        }
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        let services = Self.services(store)
        let player = DemoPlayer()
        let model = WindowModel(
            settings: settings, services: services, historyFailure: nil, player: player, problems: { [] },
            actions: Self.noActions(settings) { Task { await services.pending.commit() } })
        let controller = MainWindowController(model: model, autosaveName: nil)

        // Playing, then closing the window.
        model.go(.history)
        controller.show()
        await model.refresh()?.value
        model.historyPage.togglePlayback()
        results.append(("播放前提：开始后确实在播放", player.isPlaying && model.historyPage.playing != nil))
        controller.close()
        try? await Task.sleep(for: .milliseconds(300))
        results.append(("播放中关窗口，播放停止", !player.isPlaying && model.historyPage.playing == nil))
        results.append(("播放中关窗口，模型空闲", model.isIdle))

        // Searching, then closing the window before the search has run.
        controller.show()
        await model.refresh()?.value
        model.historyPage.setQuery("PR")
        results.append(("搜索前提：搜索在等待中", !model.historyPage.isIdle))
        controller.close()
        try? await Task.sleep(for: .milliseconds(500))
        results.append(("搜索中关窗口，模型空闲", model.isIdle && model.historyPage.records.isEmpty))

        // Deleting, then closing the window within the six seconds.
        controller.show()
        await model.refresh()?.value
        let doomed = model.historyPage.selectedID
        model.historyPage.deleteSelected()
        results.append(("删除前提：记录在等待删除", doomed != nil && services.pending.hidden == Set([doomed].compactMap { $0 })))
        controller.close()
        try? await Task.sleep(for: .milliseconds(500))
        var gone = false
        if let doomed {
            do { gone = try await store.record(id: doomed) == nil } catch { log.error("自查读不到记录：\(error.localizedDescription, privacy: .public)") }
        }
        results.append(("删除后关窗口，记录真的删了", gone && services.pending.hidden.isEmpty))

        // Command-F: the cursor goes into the search box. From the home page, to be sure the page switches too.
        model.go(.home)
        controller.show()
        try? await Task.sleep(for: .milliseconds(500))
        func searchBoxHasFocus() -> Bool {
            guard let editor = controller.window?.firstResponder as? NSTextView, editor.isFieldEditor else { return false }
            return (editor.delegate as? NSTextField)?.placeholderString == "搜索说过的话"
        }
        results.append(("查找前提：光标还不在搜索框", !searchBoxHasFocus()))
        model.focusSearch()
        try? await Task.sleep(for: .milliseconds(600))
        results.append(("⌘F 后焦点在搜索框", model.page == .history && searchBoxHasFocus()))
        controller.close()
        return results + (await checkKeyboard(store: store, services: services, settings: settings))
    }

    /// Real events through the window, the way the keyboard reaches the history page: a click on a row, the down arrow,
    /// delete, and Escape in the search box.
    private func checkKeyboard(store: HistoryStore, services: HistoryServices, settings: SettingsStore) async -> [(name: String, passed: Bool)] {
        let model = WindowModel(
            settings: settings, services: services, historyFailure: nil, player: DemoPlayer(), problems: { [] },
            actions: Self.noActions(settings))
        let controller = MainWindowController(model: model, autosaveName: nil)
        model.go(.history)
        controller.show()
        await model.refresh()?.value
        try? await Task.sleep(for: .milliseconds(500))
        guard let window = controller.window, let content = window.contentView else { return [("键盘自查：没有窗口", false)] }
        let page = model.historyPage
        func click(x: CGFloat, y: CGFloat) {
            let point = NSPoint(x: x, y: content.bounds.height - y)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                window.sendEvent(event)
            }
        }
        func press(_ keyCode: UInt16, _ character: String) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character,
                    isARepeat: false, keyCode: keyCode) else { continue }
                window.sendEvent(event)
            }
        }
        var results: [(String, Bool)] = []
        let first = page.selectedID
        log.info("键盘自查：窗口内容 \(content.bounds.width) x \(content.bounds.height)，先选中 \(first ?? -1)")
        // Click down the list: the rows that get chosen must come in the order of the list, none skipped or repeated.
        let order = page.records.compactMap(\.id)
        var chosen: [Int64] = []
        for y in stride(from: 150, to: Int(content.bounds.height) - 40, by: 12) {
            click(x: 360, y: CGFloat(y))
            try? await Task.sleep(for: .milliseconds(50))
            if let now = page.selectedID, now != chosen.last ?? first { chosen.append(now) }
            if chosen.count == 3 { break }  // leaves rows below for the arrow key
        }
        log.info("键盘自查：点选的顺序 \(chosen) ，列表顺序 \(order)")
        results.append(("键盘前提：列表至少有五条", order.count >= 5))
        let expected = Array(order.dropFirst().prefix(chosen.count))
        results.append(("键盘：点选至少连续三行，且恰好是列表顺序", chosen.count >= 3 && chosen == expected))
        if let clicked = chosen.last {
            press(125, String(UnicodeScalar(NSDownArrowFunctionKey)!))
            try? await Task.sleep(for: .milliseconds(200))
            let expectedNext = order.firstIndex(of: clicked).flatMap { order.indices.contains($0 + 1) ? order[$0 + 1] : nil }
            results.append(("键盘：点了列表后，↓ 移动到下一行", expectedNext != nil && page.selectedID == expectedNext))
            let target = page.selectedID
            let targetRecord = page.records.first { $0.id == target }
            press(51, "\u{7f}")  // what the delete key sends
            try? await Task.sleep(for: .milliseconds(200))
            results.append(("键盘：⌫ 待删除的正是选中的那条", target != nil && services.pending.waiting == [target!]))
            let said = targetRecord.flatMap { RecordDisplay.firstLine(of: $0) }
            results.append(("键盘：撤销栏写出了删掉的那条", said != nil && page.undoBar?.detail == said && page.undoBar?.title == "已删除 1 条"))
        }
        model.focusSearch()
        try? await Task.sleep(for: .milliseconds(600))
        page.setQuery("PR")
        try? await Task.sleep(for: .milliseconds(400))
        results.append(("键盘前提：Esc 之前搜索框里有字，且焦点在搜索框", page.query == "PR" && (controller.window?.firstResponder as? NSTextView)?.isFieldEditor == true))
        press(53, "\u{1b}")
        try? await Task.sleep(for: .milliseconds(300))
        results.append(("键盘：搜索框里 Esc 清空搜索", page.query.isEmpty))
        await services.pending.commit()
        controller.close()
        return results
    }

    /// Returns the number of pictures written.
    func run() async -> Int {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            log.error("演示图目录建不了：\(error.localizedDescription, privacy: .public)")
            return 0
        }
        let scratch = Self.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        log.info("SwiftUI 自带的菜单栏：\(NSApp.mainMenu?.items.map(\.title).joined(separator: "、") ?? "无", privacy: .public)")
        menuLines = MainMenu.describe(MainMenu.make(.none))

        var written = 0
        for (index, scene) in Scene.allCases.enumerated() {
            for (appearance, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                let file = String(format: "%02d-home-%@-%@.png", index + 1, scene.slug, name)
                if await shoot(scene, appearance: appearance, file: file, scratch: scratch) { written += 1 }
            }
        }
        for (index, scene) in HistoryScene.allCases.enumerated() {
            for (appearance, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                let file = String(format: "%02d-history-%@-%@.png", index + 1, scene.slug, name)
                if await shoot(scene, appearance: appearance, file: file, scratch: scratch) { written += 1 }
            }
        }
        return written
    }

    private func shoot(_ scene: Scene, appearance: NSAppearance.Name, file: String, scratch: URL) async -> Bool {
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        settings.update { scene.configure(&$0) }
        var inputs = ProblemInputs()
        scene.configure(&inputs)
        let problems = menuProblems(inputs)

        let history: HistoryStore?
        var failure: String?
        do {
            history = scene.records == .unreadable ? nil : try HistoryStore(directory: scratch.appendingPathComponent(file))
            failure = history == nil ? "unable to open database file" : nil
            if let history { try await Self.fill(history, scene.records) }
        } catch {
            log.error("演示用的历史建不起来：\(error.localizedDescription, privacy: .public)")
            return false
        }

        let model = WindowModel(
            settings: settings, services: history.map { Self.services($0) }, historyFailure: failure, player: DemoPlayer(),
            problems: { problems }, actions: Self.noActions(settings))
        let controller = MainWindowController(model: model, autosaveName: nil)
        controller.show()
        guard let window = controller.window else { return false }
        window.appearance = NSAppearance(named: appearance)
        window.setContentSize(scene.size)
        Self.placeAwayFromPointer(window)
        await model.refresh()?.value
        // Layout, the first draw and the switch of appearance.
        try? await Task.sleep(for: .milliseconds(700))
        return await save(window, controller: controller, as: file)
    }

    private func shoot(_ scene: HistoryScene, appearance: NSAppearance.Name, file: String, scratch: URL) async -> Bool {
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        let history: HistoryStore?
        do {
            history = scene == .unreadable ? nil : try HistoryStore(directory: scratch.appendingPathComponent(file))
            if let history, scene.hasRecords { try await Self.fill(history, extra: scene.extra, withAudio: scene.hasAudio) }
        } catch {
            log.error("演示用的历史建不起来：\(error.localizedDescription, privacy: .public)")
            return false
        }
        let services = history.map { Self.services($0, polisher: scene.polisher) }
        let player = DemoPlayer()
        let model = WindowModel(
            settings: settings, services: services, historyFailure: history == nil ? "unable to open database file" : nil,
            player: player, problems: { [] }, actions: Self.noActions(settings))
        model.go(.history)
        let controller = MainWindowController(model: model, autosaveName: nil)
        controller.show()
        guard let window = controller.window else { return false }
        window.appearance = NSAppearance(named: appearance)
        window.setContentSize(scene.size)
        Self.placeAwayFromPointer(window)
        await model.refresh()?.value

        let page = model.historyPage
        var organizing: Task<Void, Never>?
        switch scene {
        case .raw:
            page.showRaw(true)
        case .noMatches:
            page.setQuery("不存在的词")
            await page.settled()
        case .longText:
            if let long = page.records.first(where: { ($0.appName ?? "").hasPrefix("一个名字特别") })?.id { page.select(long) }
        case .errorNoWords:
            if let id = page.records.first(where: { $0.status == "error" })?.id { page.select(id) }
        case .organizing, .organizingFailed:
            if let id = page.selectedID, let services { organizing = services.repolisher.start(id: id, mode: .clean) }
            if scene == .organizingFailed { await organizing?.value }
            try? await Task.sleep(for: .milliseconds(100))
        case .deletedPending:
            page.deleteSelected()
            page.deleteSelected()
            await page.settled()
        case .playing:
            player.elapsed = 12
            page.togglePlayback()
        default:
            break
        }
        // Layout, the first draw and the switch of appearance.
        try? await Task.sleep(for: .milliseconds(700))
        let saved = await save(window, controller: controller, as: file)
        organizing?.cancel()
        return saved
    }

    private func save(_ window: NSWindow, controller: MainWindowController, as file: String) async -> Bool {
        let png = Self.picture(of: window)
        controller.close()
        try? await Task.sleep(for: .milliseconds(100))
        guard let png else {
            log.error("截图失败：\(file, privacy: .public)")
            return false
        }
        do {
            try png.write(to: directory.appendingPathComponent(file))
            return true
        } catch {
            log.error("演示图写不进去：\(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// SwiftUI's hover follows the pointer even when the window ignores mouse events, so a picture would show a hover
    /// fill wherever the user's mouse happens to be. The window stays in the middle of the screen (a window outside
    /// every screen is drawn with other colours) unless that puts the pointer over it; then it slides sideways until
    /// the pointer is just outside, partly off the screen.
    private static func placeAwayFromPointer(_ window: NSWindow) {
        window.center()
        let pointer = NSEvent.mouseLocation
        if window.frame.contains(pointer) {
            var origin = window.frame.origin
            origin.x = pointer.x - window.frame.width - 1  // left edge of the pointer
            if let screen = NSScreen.main, origin.x < screen.frame.minX - window.frame.width + 40 {
                origin.x = pointer.x + 1
            }
            window.setFrameOrigin(origin)
        }
        print("演示图：指针 \(NSStringFromPoint(pointer))，窗口 \(NSStringFromRect(window.frame))，包含指针：\(window.frame.contains(pointer))")
    }

    /// The window with its title bar buttons, at the screen's scale.
    private static func picture(of window: NSWindow) -> Data? {
        guard let frameView = window.contentView?.superview,
            let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds)
        else { return nil }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: Made-up history

    private struct Sample {
        var day: Int  // 0 today, 1 yesterday
        var hour: Int
        var minute: Int
        var app: String
        var status: String
        var seconds: Double
        var raw: String
        var final: String
        var mode = "pyramid"
        var error: String?
    }

    private nonisolated static let longSentence = String(repeating: "这是一段特别长的话，用来检查单行省略号会不会把右边的应用名和状态挤掉，", count: 6)

    private static let samples: [Sample] = [
        Sample(
            day: 1, hour: 9, minute: 22, app: "聊天", status: "sent", seconds: 12,
            raw: "明天下午三点，不对，是四点，在三楼的那个大会议室开会，记得带上电脑，哦对了，还有上次的那个报价单",
            final: "明天下午四点在三楼大会议室开会，记得带上电脑和上次的报价单。"),
        Sample(
            day: 1, hour: 16, minute: 15, app: "邮件", status: "pasted", seconds: 34,
            raw: "呃跟大家同步一下这周的进展啊，就是那个新版本的首页改版基本上做完了，然后呢，设计稿那边还有两个页面没出",
            final: "新版首页改版基本完成，下周收尾并测试。\n1. 设计稿：还有两个页面没出，大概下周二给到。\n2. 性能：主要是图片太大，已经在压缩。"),
        Sample(day: 1, hour: 18, minute: 40, app: "聊天", status: "empty", seconds: 29, raw: "那边那边。", final: ""),
        Sample(
            day: 0, hour: 10, minute: 31, app: "聊天", status: "sent", seconds: 5, raw: "嗯好的好的，那就这么定了啊，我晚点把文件发你",
            final: "好的，那就这么定了，我晚点把文件发你。", mode: "clean"),
        Sample(
            day: 0, hour: 11, minute: 8, app: "备忘录", status: "pasted", seconds: 18,
            raw: "帮我记一下啊今天要干的事儿，第一个是给王总回个邮件，然后要把那个合同再看一遍",
            final: "帮我记一下今天要做的四件事。\n1. 给王总回邮件。\n2. 把合同再看一遍。\n3. 下午去银行办事。\n4. 晚上给我妈打电话。"),
        Sample(
            day: 0, hour: 14, minute: 52, app: "聊天", status: "sent", seconds: 21,
            raw: "那个PR我review了一下，整体没啥问题，就是有两个地方要改一下，一个是那个API的timeout设得太短了",
            final: "PR整体没问题，有两个地方要改。\n1. API的timeout太短，只有三秒，建议改成十秒。\n2. retry的逻辑没有加backoff，容易把下游打挂。"),
    ]

    /// The home page's records.
    private static func fill(_ store: HistoryStore, _ kind: Records) async throws {
        guard kind != .none else { return }
        var all = samples
        if kind == .longText {
            all.append(
                Sample(
                    day: 0, hour: 15, minute: 30, app: "一个名字特别特别长的聊天应用 Pro Max", status: "pasted", seconds: 140,
                    raw: longSentence, final: longSentence, mode: "clean"))
        }
        try await insert(all, into: store, withAudio: false)
    }

    /// The history page's records: the usual ones and a few more. A recording file exists for each (an empty stand-in),
    /// unless the scene is the one without recordings.
    private static func fill(_ store: HistoryStore, extra: [Sample], withAudio: Bool) async throws {
        try await insert(samples + extra, into: store, withAudio: withAudio)
    }

    private static func insert(_ all: [Sample], into store: HistoryStore, withAudio: Bool) async throws {
        var calendar = Calendar.current
        calendar.timeZone = .current
        try FileManager.default.createDirectory(at: store.audioDirectory, withIntermediateDirectories: true)
        for (index, sample) in all.enumerated() {
            let day = calendar.date(byAdding: .day, value: -sample.day, to: Date()) ?? Date()
            let at = calendar.date(bySettingHour: sample.hour, minute: sample.minute, second: 0, of: day) ?? day
            var audioPath: String?
            if withAudio {
                let file = store.audioDirectory.appendingPathComponent("demo-\(index).wav")
                try Data("RIFF".utf8).write(to: file)
                audioPath = file.path
            }
            try await store.insert(
                HistoryRecord(
                    createdAt: HistoryStore.createdAt(at), mode: sample.mode, status: sample.status, rawText: sample.raw,
                    finalText: sample.final, appName: sample.app, audioSeconds: sample.seconds, error: sample.error,
                    audioPath: audioPath))
        }
    }
}
