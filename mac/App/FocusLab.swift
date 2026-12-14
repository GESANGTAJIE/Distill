import ApplicationServices
import AppKit
import DistillCore
import Foundation
import Observation

/// S4: poll the focused element of the frontmost app and classify it with N4.
@MainActor @Observable
final class FocusLab {
    struct Entry: Identifiable {
        let id: String
        var app: String
        var role: String
        var subrole: String
        var selectedRangeSettable: Bool
        var valueSettable: Bool
        var secureInput: Bool
        var error: Int32
        var verdict: FocusVerdict
    }

    var running = false
    var entries: [Entry] = []
    private var task: Task<Void, Never>?

    func toggle() {
        running.toggle()
        task?.cancel()
        guard running else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                self?.sample()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func sample() {
        guard AXIsProcessTrusted() else { return }
        let p = FocusProbe.capture()
        if p.pid == ProcessInfo.processInfo.processIdentifier || p.bundleID.isEmpty { return }
        let s = p.snapshot
        // One row per app + role + subrole: a single app can expose several kinds of focus.
        let key = "\(p.bundleID)|\(s.role ?? "-")|\(s.subrole ?? "-")|\(s.secureInput)"
        if entries.contains(where: { $0.id == key }) { return }
        entries.append(
            Entry(
                id: key, app: p.appName, role: s.role ?? "无", subrole: s.subrole ?? "无",
                selectedRangeSettable: s.selectedRangeSettable, valueSettable: s.valueSettable, secureInput: s.secureInput,
                error: s.readError, verdict: p.verdict))
    }

    var reportLines: [String] {
        entries.map {
            "\($0.app)：角色=\($0.role) 子角色=\($0.subrole) 选区可写=\($0.selectedRangeSettable) 值可写=\($0.valueSettable) 安全输入=\($0.secureInput ? "开" : "关") 错误码=\($0.error) → \($0.verdict.rawValue)"
        }
    }
}
