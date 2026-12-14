import AVFoundation
import DistillCore
import Foundation
import Observation

/// S7: switch the input device while recording and keep what was already captured.
@MainActor @Observable
final class SwitchLab {
    var devices: [InputDevice] = []
    var selected: AudioDeviceID = 0
    var recording = false
    var status = "尚未测试"
    var lines: [String] = []
    var hasResult = false

    private let recorder = Recorder()
    private var player: AVAudioPlayer?
    private var startedAt = Date()
    private var switchSeconds: Double?
    private var merged: [Float] = []

    func reloadDevices() {
        devices = AudioDevices.inputs()
        if !devices.contains(where: { $0.id == selected }) {
            selected = AudioDevices.defaultInputID() ?? devices.first?.id ?? 0
        }
    }

    private var selectedDevice: InputDevice? { devices.first { $0.id == selected } }

    func start() {
        lines = []
        hasResult = false
        switchSeconds = nil
        do {
            recorder.begin()
            try recorder.start(device: selectedDevice)
            startedAt = Date()
            recording = true
            status = "正在录音（\(selectedDevice?.name ?? "默认设备")）。说几句话，然后在下拉菜单里换一个设备，点「切换」。"
        } catch {
            status = "开始录音失败：\(error.localizedDescription)"
        }
    }

    func switchDevice() {
        guard recording else { return }
        let t0 = Date()
        recorder.stopCurrent()
        do {
            try recorder.start(device: selectedDevice)
            switchSeconds = Date().timeIntervalSince(t0)
            status = "已切换到 \(selectedDevice?.name ?? "默认设备")，继续录音。"
        } catch {
            recording = false
            status = "切换失败，已停止：\(error.localizedDescription)"
            finishAndReport(failed: true)
        }
    }

    func stop() {
        guard recording else { return }
        recording = false
        finishAndReport(failed: false)
    }

    private func finishAndReport(failed: Bool) {
        let wall = Date().timeIntervalSince(startedAt)
        let chunks = recorder.finish()
        recording = false
        var out: [String] = []
        var total = 0.0
        var all: [Float] = []
        for (i, c) in chunks.enumerated() {
            let secs = Double(c.samples.count) / Double(c.rate)
            total += secs
            all += resample(c.samples, from: c.rate, to: 16000)
            out.append(
                String(
                    format: "第 %d 段：%@，%d Hz，%.2f 秒，峰值 %.1f dB", i + 1, c.device, c.rate, secs,
                    decibels(Double(peak(c.samples)))))
        }
        if let s = switchSeconds {
            out.append(String(format: "切换耗时 %.0f 毫秒", s * 1000))
            out.append(String(format: "丢失时长估计 %.2f 秒（总时间 %.2f 秒 减去两段实际录到的 %.2f 秒，含切换耗时）", max(0, wall - total), wall, total))
        } else if chunks.count < 2 {
            out.append("没有发生切换，只录了一段。")
        }
        out.append("拼接结果：16 kHz，\(String(format: "%.2f", Double(all.count) / 16000)) 秒")
        merged = all
        hasResult = !all.isEmpty
        lines = out
        if !failed { status = "已停止。可以播放拼接结果，听前后两段是否都在。" }
    }

    func playMerged() {
        do {
            let p = try AVAudioPlayer(data: encodeWAV(merged, sampleRate: 16000))
            player = p
            p.play()
        } catch {
            status = "播放失败：\(error.localizedDescription)"
        }
    }
}
