import AppKit
import DistillCore
import os

private let log = Logger(subsystem: "app.distill", category: "window-demo")

/// `--window-demo <directory>`: the real window, model and views, fed with made-up words (from
/// docs/mac-app/prototype-data.js), an in-memory settings store and a throw-away history in the temporary folder. Saves
/// each state of the home page in both appearances and prints the application menu. It starts no hotkey, no microphone
/// and no `AppModel`, and reads nothing of the user's.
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

    private let directory: URL
    private(set) var menuLines: [String] = []

    init(directory: URL) { self.directory = directory }

    /// How many pictures a complete run writes: every state in both appearances.
    static var pictureCount: Int { Scene.allCases.count * 2 }

    private static func noActions(_ settings: SettingsStore) -> WindowActions {
        WindowActions(
            run: { _ in }, pressTrigger: {}, setMode: { mode in settings.update { $0.output.mode = mode } }, refreshSystem: {})
    }

    /// The window's life, step by step. Each line is `名称：通过` or `名称：不通过`; the caller fails on any of the latter.
    func checkLifecycle() async -> [(name: String, passed: Bool)] {
        var results: [(String, Bool)] = []
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("distill-window-demo-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard let history = try? HistoryStore(directory: scratch) else { return [("历史库建不起来", false)] }
        let settings = SettingsStore(defaults: InMemoryDefaults(), configURL: nil)
        let model = WindowModel(
            settings: settings, history: history, historyFailure: nil, problems: { [] }, actions: Self.noActions(settings))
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
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("distill-window-demo-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        log.info("SwiftUI 自带的菜单栏：\(NSApp.mainMenu?.items.map(\.title).joined(separator: "、") ?? "无", privacy: .public)")
        menuLines = MainMenu.describe(MainMenu.make(openHome: {}))

        var written = 0
        var number = 0
        for (index, scene) in Scene.allCases.enumerated() {
            for (appearance, name) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                number += 1
                let file = String(format: "%02d-home-%@-%@.png", index + 1, scene.slug, name)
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
            settings: settings, history: history, historyFailure: failure, problems: { problems },
            actions: Self.noActions(settings))
        let controller = MainWindowController(model: model, autosaveName: nil)
        controller.show()
        guard let window = controller.window else { return false }
        window.appearance = NSAppearance(named: appearance)
        window.setContentSize(scene.size)
        window.center()
        await model.refresh()?.value
        // Layout, the first draw and the switch of appearance.
        try? await Task.sleep(for: .milliseconds(700))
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
    }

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

    private static func fill(_ store: HistoryStore, _ kind: Records) async throws {
        guard kind != .none else { return }
        var calendar = Calendar.current
        calendar.timeZone = .current
        var all = samples
        if kind == .longText {
            let long = String(repeating: "这是一段特别长的话，用来检查单行省略号会不会把右边的应用名和状态挤掉，", count: 6)
            all.append(
                Sample(
                    day: 0, hour: 15, minute: 30, app: "一个名字特别特别长的聊天应用 Pro Max", status: "pasted", seconds: 140, raw: long,
                    final: long, mode: "clean"))
        }
        for sample in all {
            let day = calendar.date(byAdding: .day, value: -sample.day, to: Date()) ?? Date()
            let at = calendar.date(bySettingHour: sample.hour, minute: sample.minute, second: 0, of: day) ?? day
            try await store.insert(
                HistoryRecord(
                    createdAt: HistoryStore.createdAt(at), mode: sample.mode, status: sample.status, rawText: sample.raw,
                    finalText: sample.final, appName: sample.app, audioSeconds: sample.seconds))
        }
    }
}
