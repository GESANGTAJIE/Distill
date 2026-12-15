import AVFoundation
import ApplicationServices
import AppKit
import Foundation
import UserNotifications
import os

private let log = Logger(subsystem: "app.distill", category: "system")

public enum MicrophoneStatus: Sendable, Equatable {
    case notDetermined, authorized, denied, restricted
}

public enum SettingsPane: Sendable {
    case accessibility, microphone, keyboard, notifications

    var url: String {
        switch self {
        case .accessibility: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .microphone: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .keyboard: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
        case .notifications:
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")"
        }
    }
}

/// Permission checks and system pages. Only the functions that say so ever show a system prompt.
public enum SystemChecks {
    /// With `prompt` true the system asks the user to grant access (once per call).
    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        // The literal is the value of kAXTrustedCheckOptionPrompt (a mutable C global, not usable in Swift 6).
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary)
    }

    public static func microphoneStatus() -> MicrophoneStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .authorized
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .denied
        }
    }

    /// Asks the first time; later calls only report the stored answer.
    public static func requestMicrophone() async -> Bool {
        switch microphoneStatus() {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted: return false
        }
    }

    /// True only when the user has refused notifications; "not asked yet" is not a problem.
    public static func notificationsDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    @MainActor public static func openSettings(_ pane: SettingsPane) {
        guard let url = URL(string: pane.url) else { return }
        NSWorkspace.shared.open(url)
    }

    /// True when the Python version (`distill run`) is running in another process. Any failure counts as "no".
    public static func isPythonVersionRunning() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-f", "distill run"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            // pgrep exits with 1 when nothing matched.
            guard p.terminationStatus == 0 || p.terminationStatus == 1 else {
                log.error("pgrep 异常退出：\(p.terminationStatus)")
                return false
            }
            return pgrepFoundOthers(String(decoding: data, as: UTF8.self), ownPID: ProcessInfo.processInfo.processIdentifier)
        } catch {
            log.error("无法运行 pgrep：\(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

/// pgrep prints one pid per line; true when any pid other than ours is listed.
func pgrepFoundOthers(_ output: String, ownPID: Int32) -> Bool {
    output.split(whereSeparator: \.isNewline)
        .compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
        .contains { $0 != ownPID }
}
