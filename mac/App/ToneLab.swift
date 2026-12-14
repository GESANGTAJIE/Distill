import AVFoundation
import DistillCore
import Foundation
import Observation

/// S6: is the start sound picked up by the microphone when played through the speakers?
@MainActor @Observable
final class ToneLab {
    var busy = false
    var status = "尚未测试"
    var lines: [String] = []

    private let recorder = Recorder()
    private var player: AVAudioPlayer?

    func run(playFirst: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        lines = []
        do {
            guard let url = Bundle.main.url(forResource: "start", withExtension: "wav") else {
                throw NSError(domain: "Distill", code: 3, userInfo: [NSLocalizedDescriptionKey: "App 里找不到开始音"])
            }
            let player = try AVAudioPlayer(contentsOf: url)
            self.player = player
            player.prepareToPlay()
            let tone = player.duration

            if playFirst {
                status = "正在播放开始音，响完后开始录音……"
                player.play()
                try await Task.sleep(for: .seconds(tone + 0.3))
            }
            status = "正在录音 4 秒，请保持安静……"
            recorder.begin()
            try recorder.start(device: nil)
            let playIndex: Int
            if playFirst {
                playIndex = 0
            } else {
                playIndex = recorder.sampleCount
                player.play()
            }
            try await Task.sleep(for: .seconds(4))
            guard let chunk = recorder.finish().first else { return }

            let rate = Double(chunk.rate)
            let toneEnd = playIndex + Int((tone + 0.2) * rate)
            let toneWindow = Array(chunk.samples[min(playIndex, chunk.samples.count)..<min(toneEnd, chunk.samples.count)])
            let tail = Array(chunk.samples.suffix(Int(1.5 * rate)))
            let tonePeak = decibels(Double(peak(toneWindow)))
            let noise = decibels(rms(tail))
            let diff = tonePeak - noise
            lines.append("录音设备：\(chunk.device)；采样率 \(chunk.rate) Hz；开始音长 \(String(format: "%.2f", tone)) 秒")
            if playFirst {
                lines.append("对照组：响完才开始录音，所以录音里没有开始音（这一组只用来看识别结果）。")
            }
            lines.append(
                String(
                    format: "开始音段峰值 %.1f dB，环境噪声（录音最后 1.5 秒的均方根）%.1f dB，差 %.1f dB", tonePeak, noise, diff))

            status = "正在识别……"
            let r = try await SpeechProvider.transcriber.transcribe(chunk.samples, sampleRate: chunk.rate)
            lines.append(
                r.text.isEmpty
                    ? "识别结果：空（没有把开始音识别成文字）" : "识别结果：不为空，共 \(r.text.count) 个字（开始音被识别成了文字）")
            status = "完成"
        } catch {
            _ = recorder.finish()
            lines.append("出错：\(error.localizedDescription)")
            status = "失败"
        }
    }
}
