import Foundation

public struct AudioDeviceInfo: Sendable, Equatable {
    public var id: UInt32
    public var name: String
    public var isVirtual: Bool

    public init(id: UInt32, name: String, isVirtual: Bool = false) {
        self.id = id
        self.name = name
        self.isVirtual = isVirtual
    }
}

public struct DeviceChoice: Sendable, Equatable {
    /// nil: let the system pick (the default device is not in the list).
    public var device: AudioDeviceInfo?
    /// A name was configured but no device matched, so the system default is used.
    public var fellBack: Bool
}

/// Picks the microphone for one recording: the device named exactly `setting`, else the first whose name contains it (case-insensitive);
/// an empty setting follows the system default; no match falls back to the default and says so.
public func chooseDevice(from devices: [AudioDeviceInfo], setting: String, systemDefault: UInt32?) -> DeviceChoice {
    let wanted = setting.trimmingCharacters(in: .whitespaces)
    let byDefault = devices.first { $0.id == systemDefault }
    if wanted.isEmpty { return DeviceChoice(device: byDefault, fellBack: false) }
    let exact = devices.first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
    if let match = exact ?? devices.first(where: { $0.name.range(of: wanted, options: .caseInsensitive) != nil }) {
        return DeviceChoice(device: match, fellBack: false)
    }
    return DeviceChoice(device: byDefault, fellBack: true)
}
