import AVFoundation
import DistillCore
import Foundation
import Observation

/// S6: is the start sound picked up by the microphone when played through the speakers?
@MainActor @Observable
final class ToneLab {
    var busy = false
    var status = "尚未测试"
    var linesA: [String] = []  // start recording, then play at once
    var linesB: [String] = []  // control: play first, record after it ends
    var virtualWarning = false

    private let recorder = Recorder()
    private var player: AVAudioPlayer?

    func run(playFirst: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        var lines: [String] = []
        defer {
            if playFirst { linesB = lines } else { linesA = lines }
        }
        do {
            guard let url = Bundle.main.url(forResource: "start", withExtension: "wav") else {
                throw NSError(domain: "Distill", code: 3, userInfo: [NSLocalizedDescriptionKey: "App 里找不到开始音"])
            }
            let player = try AVAudioPlayer(contentsOf: url)
            self.player = player
            player.prepareToPlay()
            let tone = player.duration
            let device = AudioDevices.defaultInput()
            virtualWarning = device.map { AudioDevices.isVirtual($0.id) } ?? false

            if playFirst {
                status = "正在播放开始音，响完后开始录音……"
                player.play()
                try await Task.sleep(for: .seconds(tone + 0.3))
            }
            status = "正在启动录音设备……"
            recorder.begin()
            try await recorder.start(device: device)
            status = "正在录音 4 秒，请保持安静……"
            let playIndex: Int
            if playFirst {
                playIndex = 0
            } else {
                playIndex = recorder.sampleCount
                player.play()
            }
            try await Task.sleep(for: .seconds(4))
            guard let chunk = recorder.finish().chunks.first else { return }

            let rate = Double(chunk.rate)
            let toneEnd = playIndex + Int((tone + 0.2) * rate)
            let toneWindow = Array(chunk.samples[min(playIndex, chunk.samples.count)..<min(toneEnd, chunk.samples.count)])
            let tail = Array(chunk.samples.suffix(Int(1.5 * rate)))
            let tonePeak = decibels(Double(peak(toneWindow)))
            let noise = decibels(rms(tail))
            lines.append("录音设备：\(chunk.device)；采样率 \(chunk.rate) Hz；开始音长 \(String(format: "%.2f", tone)) 秒")
            if playFirst {
                lines.append("对照组：响完才开始录音，录音里没有开始音，下面的峰值只是环境声。")
            }
            lines.append(
                String(
                    format: "开始音段峰值 %.1f dB，环境噪声（录音最后 1.5 秒的均方根）%.1f dB，差 %.1f dB", tonePeak, noise,
                    tonePeak - noise))
            if noise > -45 { lines.append("环境太吵，结果不可靠") }

            status = "正在识别……"
            let r = try await SpeechProvider.transcriber.transcribe(chunk.samples, sampleRate: chunk.rate)
            if r.text.isEmpty {
                lines.append("识别结果：空")
            } else if playFirst {
                lines.append("识别结果：不为空，共 \(r.text.count) 个字。环境声被识别成了文字，请换安静的环境重测")
            } else {
                lines.append("识别结果：不为空，共 \(r.text.count) 个字（开始音或环境声被识别成了文字）")
            }
            status = "完成"
        } catch {
            _ = recorder.finish()
            lines.append("出错：\(error.localizedDescription)")
            status = "失败"
        }
    }
}
