import Testing

@testable import DistillCore

@Suite struct DeviceChoiceTests {
    private let builtIn = AudioDeviceInfo(id: 1, name: "MacBook Pro麦克风")
    private let usb = AudioDeviceInfo(id: 2, name: "Blue Yeti USB Microphone")
    private let virtual = AudioDeviceInfo(id: 3, name: "BlackHole 2ch", isVirtual: true)
    private var all: [AudioDeviceInfo] { [builtIn, usb, virtual] }

    @Test func emptySettingFollowsTheSystemDefault() {
        #expect(chooseDevice(from: all, setting: "", systemDefault: 2) == DeviceChoice(device: usb, fellBack: false))
        #expect(chooseDevice(from: all, setting: "  ", systemDefault: 1) == DeviceChoice(device: builtIn, fellBack: false))
    }

    @Test func nameIsMatchedBySubstringIgnoringCase() {
        #expect(chooseDevice(from: all, setting: "yeti", systemDefault: 1) == DeviceChoice(device: usb, fellBack: false))
        #expect(chooseDevice(from: all, setting: "麦克风", systemDefault: 2).device == builtIn)  // first match wins
    }

    @Test func anExactNameBeatsAnEarlierPartialMatch() {
        let pro = AudioDeviceInfo(id: 4, name: "AirPods Pro")
        let plain = AudioDeviceInfo(id: 5, name: "AirPods")
        #expect(chooseDevice(from: [pro, plain], setting: "AirPods", systemDefault: 1).device == plain)
        #expect(chooseDevice(from: [pro, plain], setting: "airpods", systemDefault: 1).device == plain)
        #expect(chooseDevice(from: [pro, plain], setting: "Pro", systemDefault: 1).device == pro)
    }

    @Test func missingDeviceFallsBackToDefaultAndSaysSo() {
        #expect(chooseDevice(from: all, setting: "AirPods", systemDefault: 1) == DeviceChoice(device: builtIn, fellBack: true))
    }

    @Test func defaultNotInTheListLeavesTheChoiceToTheSystem() {
        #expect(chooseDevice(from: all, setting: "", systemDefault: 99) == DeviceChoice(device: nil, fellBack: false))
        #expect(chooseDevice(from: [], setting: "x", systemDefault: nil) == DeviceChoice(device: nil, fellBack: true))
    }
}
