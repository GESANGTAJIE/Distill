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
    var switching = false
    var status = "尚未测试"
    var switchLines: [String] = []
    var lines: [String] = []
    var hasResult = false

    private let recorder = Recorder()
    private var player: AVAudioPlayer?
    private var merged: [Float] = []

    func reloadDevices() {
        devices = AudioDevices.inputs()
        if !devices.contains(where: { $0.id == selected }) {
            selected = AudioDevices.defaultInputID() ?? devices.first?.id ?? 0
        }
    }

    private var selectedDevice: InputDevice? { devices.first { $0.id == selected } }

    func start() async {
        guard !recording else { return }
        lines = []
        switchLines = []
        hasResult = false
        recorder.begin()
        status = "正在启动录音设备……"
        recording = true
        do {
            try await recorder.start(device: selectedDevice)
            status = "正在录音（\(selectedDevice?.name ?? "默认设备")）。说几句话，然后在下拉菜单里换一个设备，点「切换」。"
        } catch is CancellationError {
            return  // stopped while starting; `recording` may already belong to the next recording
        } catch {
            recording = false
            status = "开始录音失败：\(error.localizedDescription)"
        }
    }

    func switchDevice() async {
        guard recording, !switching, let target = selectedDevice else { return }
        if recorder.currentDevice?.id == target.id {
            status = "已经在用这个设备"
            return
        }
        switching = true
        status = "正在启动 \(target.name)，旧设备继续录音……"
        let result = await recorder.switchDevice(to: target)
        switching = false
        switch result {
        case .switched(let startSeconds, let lost):
            switchLines.append(
                String(
                    format: "第 %d 次切换到 %@：新设备启动耗时 %.0f 毫秒，漏录估计 %.2f 秒", switchLines.count + 1,
                    target.name, startSeconds * 1000, lost))
            status = "已切换到 \(target.name)，继续录音。"
        case .keptOld(let reason):
            switchLines.append("第 \(switchLines.count + 1) 次切换到 \(target.name) 没成功：\(reason)")
            status = reason
        case .aborted:
            break
        }
    }

    func stop() async {
        guard recording else { return }
        recording = false
        switching = false
        let result = recorder.finish()
        var out: [String] = []
        var total = 0.0
        for (i, c) in result.chunks.enumerated() {
            let secs = Double(c.samples.count) / Double(c.rate)
            total += secs
            out.append(
                String(
                    format: "第 %d 段：%@，%d Hz，%.2f 秒，峰值 %.1f dB", i + 1, c.device, c.rate, secs,
                    decibels(Double(peak(c.samples)))))
        }
        if result.chunks.count < 2 { out.append("没有发生切换，只录了一段。") }
        let chunks = result.chunks
        // Resampling 48 kHz audio is heavy: keep it off the main thread.
        let all = await Task.detached { chunks.flatMap { resample($0.samples, from: $0.rate, to: 16000) } }.value
        out.append(
            String(
                format: "整段：总时间 %.2f 秒，拼接后 %.2f 秒（16 kHz），总漏录估计 %.2f 秒", result.wallSeconds,
                Double(all.count) / 16000, max(0, result.wallSeconds - total)))
        merged = all
        hasResult = !all.isEmpty
        lines = out
        status = "已停止。可以播放拼接结果，听前后两段是否都在。"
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
