import Foundation
import Testing

@testable import DistillCore

@Suite struct SettingsChoicesTests {
    // MARK: Recording key

    @Test func allTwelveKeysAreOfferedAndTheOnesAMacBookLacksSayWhere() {
        #expect(HotkeyChoices.all.count == 12 && HotkeyChoices.all.map(\.value) == HotkeyTrigger.allCases)
        let titles = Dictionary(uniqueKeysWithValues: HotkeyChoices.all.map { ($0.value, $0.title) })
        #expect(titles[.rightOption] == "右⌥" && titles[.rightCommand] == "右⌘" && titles[.rightShift] == "右⇧" && titles[.fn] == "🌐 Fn")
        #expect(titles[.rightControl] == "右⌃（外接键盘）")
        for trigger in [HotkeyTrigger.f13, .f14, .f15, .f16, .f17, .f18, .f19] { #expect(titles[trigger] == "\(trigger.label)（外接键盘）") }
    }

    @Test func fnSaysWhatTheSystemStillNeedsAndNoOtherKeyDoes() {
        #expect(HotkeyChoices.consequence(of: .fn) == "还要在「系统设置 › 键盘」里，把「按下 🌐 键时」改成「不执行任何操作」")
        #expect(HotkeyTrigger.allCases.filter { HotkeyChoices.consequence(of: $0) != nil } == [.fn])
    }

    // MARK: Microphone

    private let builtIn = AudioDeviceInfo(id: 1, name: "MacBook Pro 麦克风")
    private let usb = AudioDeviceInfo(id: 2, name: "USB Mic")
    private let virtual = AudioDeviceInfo(id: 3, name: "BlackHole 2ch", isVirtual: true)

    @Test func theSystemChoiceNamesTheDeviceItFollows() {
        let result = MicrophoneChoices.make(devices: [builtIn, usb], setting: "", systemDefault: 2)
        #expect(result.selected == "" && result.choices.map(\.title) == ["跟随系统（USB Mic）", "MacBook Pro 麦克风", "USB Mic"])
        #expect(MicrophoneChoices.make(devices: [builtIn], setting: "", systemDefault: nil).choices.first?.title == "跟随系统")
    }

    @Test func virtualDevicesSayTheyAreAndTheStoredValueIsTheName() {
        let result = MicrophoneChoices.make(devices: [builtIn, virtual], setting: "BlackHole 2ch", systemDefault: 1)
        #expect(result.choices.map(\.title).last == "BlackHole 2ch（虚拟）" && result.choices.last?.value == "BlackHole 2ch")
        #expect(result.selected == "BlackHole 2ch")
    }

    @Test func twoDevicesWithOneNameAreListedOnce() {
        let twin = AudioDeviceInfo(id: 9, name: "usb mic")
        let result = MicrophoneChoices.make(devices: [usb, twin], setting: "USB Mic", systemDefault: 2)
        #expect(result.choices.count == 2 && result.selected == "USB Mic")
    }

    @Test func aStoredNameThatIsOnlyAPartOfTheNameChoosesTheDeviceTheRecordingWouldUse() {
        let result = MicrophoneChoices.make(devices: [builtIn, usb], setting: "usb", systemDefault: 1)
        #expect(result.selected == "USB Mic")
        #expect(result.choices.map(\.title) == ["跟随系统（MacBook Pro 麦克风）", "MacBook Pro 麦克风", "USB Mic"], "no extra entry for the part")
    }

    @Test func aMicrophoneThatIsGoneStaysListedAndChosenWithTheWords() {
        let result = MicrophoneChoices.make(devices: [builtIn], setting: "AirPods", systemDefault: 1)
        #expect(result.selected == "AirPods")
        #expect(result.choices.last == Choice("AirPods", "AirPods（不在）"))
        #expect(result.isMissing && result.caption == "选的麦克风不在，现在用系统默认")
        #expect(result.choices.contains { $0.value == result.selected }, "never an empty select box")
    }

    @Test func noDevicesAtAllStillGivesAChoice() {
        let result = MicrophoneChoices.make(devices: [], setting: "", systemDefault: nil)
        #expect(result.choices == [Choice("", "跟随系统")])
        #expect(!result.isMissing && result.caption == "点「试一下」，说话时电平条会动，就是选对了")
    }

    // MARK: Keeping recordings

    private func history(keep: Bool = true, days: Int = 7) -> HistorySettings {
        var h = HistorySettings()
        h.keepAudio = keep
        h.audioRetentionDays = days
        return h
    }

    @Test func theUsualChoicesAndTheOneThatIsStoredAreAlwaysThere() {
        let usual = RetentionChoices.make(history())
        #expect(usual.choices.map(\.title) == ["不保留", "7 天", "30 天", "一直保留"] && usual.selected == 7)
        let old = RetentionChoices.make(history(days: 14))
        #expect(old.choices.map(\.title) == ["不保留", "7 天", "14 天", "30 天", "一直保留"] && old.selected == 14)
        #expect(RetentionChoices.make(history(days: 90)).choices.map(\.title) == ["不保留", "7 天", "30 天", "90 天", "一直保留"])
        let forever = RetentionChoices.make(history(days: 0))
        #expect(forever.selected == RetentionChoices.forever && forever.choices.last?.title == "一直保留")
    }

    @Test func notKeepingIsChosenAndKeepsTheDays() {
        let result = RetentionChoices.make(history(keep: false, days: 14))
        #expect(result.selected == RetentionChoices.none)
        #expect(result.choices.map(\.title).contains("14 天"), "the days are still there to go back to")
        var h = history(days: 14)
        RetentionChoices.apply(RetentionChoices.none, to: &h)
        #expect(!h.keepAudio && h.audioRetentionDays == 14)
        RetentionChoices.apply(30, to: &h)
        #expect(h.keepAudio && h.audioRetentionDays == 30)
        RetentionChoices.apply(RetentionChoices.forever, to: &h)
        #expect(h.keepAudio && h.audioRetentionDays == 0)
    }

    @Test func theWordsUnderItFollowTheChoice() {
        #expect(RetentionChoices.caption(history(), shortened: false) == "文字一直保留在本机，直到你删除")
        #expect(RetentionChoices.caption(history(keep: false), shortened: false) == "以后的录音不再保存。已有的满 7 天后清理")
        #expect(RetentionChoices.caption(history(keep: false, days: 0), shortened: false) == "以后的录音不再保存。已有的不会自动清理")
        #expect(RetentionChoices.caption(history(days: 7), shortened: true) == "下次启动或一天后才清理过期的录音，选错了可以改回来")
        #expect(RetentionChoices.caption(history(keep: false), shortened: true).hasPrefix("以后的录音不再保存"))
    }

    @Test func shorteningIsWhatDeletesSooner() {
        #expect(RetentionChoices.isShortened(from: history(days: 30), to: history(days: 7)))
        #expect(RetentionChoices.isShortened(from: history(days: 0), to: history(days: 30)))
        #expect(!RetentionChoices.isShortened(from: history(days: 7), to: history(days: 30)))
        #expect(!RetentionChoices.isShortened(from: history(days: 7), to: history(days: 0)))
        #expect(!RetentionChoices.isShortened(from: history(days: 7), to: history(keep: false, days: 7)))
        #expect(!RetentionChoices.isShortened(from: history(days: 7), to: history(days: 7)))
    }

    // MARK: Model

    @Test func theModelListLeavesOutWhatCannotOrganizeText() {
        let listed = ["nomic-embed-text", "qwen2.5vl:7b", "whisper-large", "qwen2.5-coder:7b", "llava:7b", "llama3.1:8b", "qwen2.5:7b"]
        let result = ModelChoices.make(current: "", listed: listed)
        #expect(result.choices.map(\.title) == ["自动选择（qwen2.5:7b）", "llama3.1:8b", "qwen2.5:7b"])
        #expect(result.selected == "")
        for name in listed { #expect(canPolish(name) == !["nomic-embed-text", "qwen2.5vl:7b", "whisper-large", "qwen2.5-coder:7b", "llava:7b"].contains(name)) }
    }

    @Test func aModelThatIsChosenIsAlwaysListedAlsoWhenTheServiceDoesNotHaveIt() {
        let gone = ModelChoices.make(current: "old:7b", listed: ["qwen2.5:7b"])
        #expect(gone.selected == "old:7b" && gone.choices.last == Choice("old:7b", "old:7b（找不到）"))
        // Not known (still reading, or the service is down): no claim that it is missing.
        let unknown = ModelChoices.make(current: "old:7b", listed: nil)
        #expect(unknown.choices == [Choice("", "自动选择"), Choice("old:7b", "old:7b")])
        // Chosen by hand although it is an excluded kind: it stays, the others of that kind do not.
        let coder = ModelChoices.make(current: "qwen2.5-coder:7b", listed: ["qwen2.5-coder:7b", "nomic-embed-text", "llama3:8b"])
        #expect(coder.choices.map(\.value) == ["", "qwen2.5-coder:7b", "llama3:8b"])
    }

    @Test func latestIsTheSameModelAndIsNotListedTwice() {
        let result = ModelChoices.make(current: "llama3", listed: ["llama3:latest", "qwen2.5:7b"])
        #expect(result.choices.map(\.value) == ["", "llama3", "qwen2.5:7b"])
        #expect(result.choices.map(\.title) == ["自动选择（qwen2.5:7b）", "llama3:latest", "qwen2.5:7b"])
    }

    @Test func automaticNamesTheModelItWouldPickAndSaysNothingWhenNothingFits() {
        #expect(ModelChoices.make(current: "", listed: ["llama3.1:8b", "qwen2.5:3b"]).choices.first?.title == "自动选择（qwen2.5:3b）")
        #expect(ModelChoices.make(current: "", listed: ["nomic-embed-text"]).choices == [Choice("", "自动选择")])
        #expect(ModelChoices.make(current: "", listed: []).choices == [Choice("", "自动选择")])
    }
}
