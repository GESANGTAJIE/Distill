import AVFoundation
import DistillCore
import Foundation
import UserNotifications
import os

private let log = Logger(subsystem: "app.distill", category: "feedback")

/// The three tones and system notifications. Failures are logged, never shown.
@MainActor
public final class Feedback: DictationFeedback {
    private struct Tone {
        let data: Data
        let player: AVAudioPlayer
    }

    private var tones: [FeedbackSound: Tone] = [:]
    /// Extra players for sounds that start while the same sound is still playing.
    private var overlapping: [AVAudioPlayer] = []

    /// Loads every file now, so playing later does not touch the disk. The app bundles the files.
    public init(sounds: [FeedbackSound: URL]) {
        for (sound, url) in sounds {
            do {
                let data = try Data(contentsOf: url)
                let player = try AVAudioPlayer(data: data)
                player.volume = 0.7
                player.prepareToPlay()
                tones[sound] = Tone(data: data, player: player)
            } catch {
                log.error("加载提示音失败 \(url.lastPathComponent, privacy: .public)：\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    public func play(_ sound: FeedbackSound) {
        guard let tone = tones[sound] else { return }
        overlapping.removeAll { !$0.isPlaying }
        var player = tone.player
        if player.isPlaying {
            do {
                player = try AVAudioPlayer(data: tone.data)
                player.volume = 0.7
                overlapping.append(player)
            } catch {
                log.error("提示音播放失败：\(error.localizedDescription, privacy: .public)")
                return
            }
        } else {
            player.currentTime = 0
        }
        player.play()
    }

    public func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { @Sendable error in
            if let error { log.error("发送通知失败：\(error.localizedDescription, privacy: .public)") }
        }
    }

    /// Asks once; the answer is remembered by the system.
    public static func requestNotificationPermission() async {
        do {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
        } catch {
            log.error("请求通知权限失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
