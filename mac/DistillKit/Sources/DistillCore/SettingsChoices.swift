import Foundation

// What the settings page offers in each of its select boxes, and the words under them. Pure functions: the page only
// shows what they say. The rule is always the same: the choice the user has made is listed and chosen, also when the
// thing it names is gone, and the words say what is going on.

/// One entry of a select box.
public struct Choice<Value: Hashable & Sendable>: Hashable, Sendable {
    public var value: Value
    public var title: String

    public init(_ value: Value, _ title: String) {
        self.value = value
        self.title = title
    }
}

// MARK: Recording key

public enum HotkeyChoices {
    /// The keys a MacBook's own keyboard does not have.
    private static let external: Set<HotkeyTrigger> = [.rightControl, .f13, .f14, .f15, .f16, .f17, .f18, .f19]

    public static func title(_ trigger: HotkeyTrigger) -> String {
        external.contains(trigger) ? "\(trigger.label)（外接键盘）" : trigger.label
    }

    public static let all = HotkeyTrigger.allCases.map { Choice($0, title($0)) }

    /// What the system still has to be told for this key; nil when nothing.
    public static func consequence(of trigger: HotkeyTrigger) -> String? {
        trigger == .fn ? "还要在「系统设置 › 键盘」里，把「按下 🌐 键时」改成「不执行任何操作」" : nil
    }

    public static let consequenceButton = "打开设置"
}

// MARK: Microphone

public struct MicrophoneChoices: Equatable, Sendable {
    public var choices: [Choice<String>]
    /// The stored name, or "" for the system's choice.
    public var selected: String
    /// The chosen microphone is not here: the recording uses the system's.
    public var isMissing = false

    /// The line under the row: how to check the choice, or what is wrong with it.
    public var caption: String { isMissing ? "选的麦克风不在，现在用系统默认" : "点「试一下」，说话时电平条会动，就是选对了" }

    public static func make(devices: [AudioDeviceInfo], setting: String, systemDefault: UInt32?) -> MicrophoneChoices {
        let following = devices.first { $0.id == systemDefault }.map { "跟随系统（\($0.name)）" } ?? "跟随系统"
        var choices = [Choice("", following)]
        for device in devices where !choices.contains(where: { $0.value.caseInsensitiveCompare(device.name) == .orderedSame }) {
            choices.append(Choice(device.name, device.isVirtual ? "\(device.name)（虚拟）" : device.name))
        }
        let wanted = setting.trimmingCharacters(in: .whitespaces)
        if wanted.isEmpty { return MicrophoneChoices(choices: choices, selected: "") }
        // The same rule as the recording: an old setting may be only a part of the name.
        let found = chooseDevice(from: devices, setting: setting, systemDefault: systemDefault)
        if !found.fellBack, let device = found.device,
            let listed = choices.first(where: { $0.value.caseInsensitiveCompare(device.name) == .orderedSame }) {
            return MicrophoneChoices(choices: choices, selected: listed.value)
        }
        choices.append(Choice(setting, "\(wanted)（不在）"))
        return MicrophoneChoices(choices: choices, selected: setting, isMissing: true)
    }
}

// MARK: Keeping recordings

public enum RetentionChoices {
    /// "不保留". The other values are the days; 0 is "一直保留".
    public static let none = -1
    public static let forever = 0

    public static func make(_ history: HistorySettings) -> (choices: [Choice<Int>], selected: Int) {
        let days = max(0, history.audioRetentionDays)
        var kept = [7, 30]
        if days > 0, !kept.contains(days) { kept = (kept + [days]).sorted() }
        let choices = [Choice(none, "不保留")] + kept.map { Choice($0, "\($0) 天") } + [Choice(forever, "一直保留")]
        return (choices, history.keepAudio ? days : none)
    }

    /// "不保留" only stops saving: the days stay, so the recordings that exist still go when they are due.
    public static func apply(_ value: Int, to history: inout HistorySettings) {
        if value == none {
            history.keepAudio = false
        } else {
            history.keepAudio = true
            history.audioRetentionDays = value
        }
    }

    /// The new setting deletes sooner than the old one did.
    public static func isShortened(from old: HistorySettings, to new: HistorySettings) -> Bool {
        let before = max(0, old.audioRetentionDays)
        let after = max(0, new.audioRetentionDays)
        return new.keepAudio && after > 0 && (before == 0 || after < before)
    }

    public static let defaultCaption = "文字一直保留在本机，直到你删除"

    public static func caption(_ history: HistorySettings, shortened: Bool) -> String {
        if !history.keepAudio {
            let days = history.audioRetentionDays
            return "以后的录音不再保存。" + (days > 0 ? "已有的满 \(days) 天后清理" : "已有的不会自动清理")
        }
        return shortened ? "下次启动或一天后才清理过期的录音，选错了可以改回来" : defaultCaption
    }
}

// MARK: The model that organizes

public enum ModelChoices {
    /// `listed` is what the service said (nil: not known, still reading or unreachable). The configured model is always
    /// there; when the service is known not to have it, the title says so.
    public static func make(current: String, listed: [String]?) -> (choices: [Choice<String>], selected: String) {
        let usable = (listed ?? []).filter { canPolish($0) || (!current.isEmpty && hasModel([$0], current)) }
        let automatic = listed.flatMap(pickModel).map { "自动选择（\($0)）" } ?? "自动选择"
        var choices = [Choice("", automatic)]
        // Ollama's ":latest" is optional, so a model that is listed under the other spelling is the same model.
        for name in usable { choices.append(Choice(hasModel([name], current) ? current : name, name)) }
        if !current.isEmpty, !choices.contains(where: { $0.value == current }) {
            let gone = listed.map { !hasModel($0, current) } ?? false
            choices.append(Choice(current, gone ? "\(current)（找不到）" : current))
        }
        return (choices, current)
    }
}
