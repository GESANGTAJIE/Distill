import AVFoundation
import ApplicationServices
import AppKit
import Observation
import Security

/// Permission status and signing identity. Never triggers a system prompt by itself.
@MainActor @Observable
final class PermissionLab {
    var accessibility = false
    var inputMonitoring = false
    var postEvents = false
    var microphone = "未知"
    var signingKind = "未知"
    var cdhash = ""
    var requirementKind = "未知"
    var requirementText = ""
    var s1Conclusion = ""

    private let previousHash = UserDefaults.standard.string(forKey: "lastCdhash")
    private let previousAccessibility = UserDefaults.standard.bool(forKey: "lastAccessibility")

    init() {
        loadSignature()
        refresh()
    }

    func refresh() {
        accessibility = AXIsProcessTrusted()
        inputMonitoring = CGPreflightListenEventAccess()
        postEvents = CGPreflightPostEventAccess()
        microphone = Self.micName(AVCaptureDevice.authorizationStatus(for: .audio))
        UserDefaults.standard.set(accessibility, forKey: "lastAccessibility")
        updateS1()
    }

    static func micName(_ s: AVAuthorizationStatus) -> String {
        switch s {
        case .authorized: "已授权"
        case .denied: "已拒绝"
        case .restricted: "受限制"
        case .notDetermined: "尚未询问"
        @unknown default: "未知"
        }
    }

    func requestAccessibility() {
        // The literal is the value of kAXTrustedCheckOptionPrompt (a mutable C global, not usable in Swift 6).
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    func requestInputMonitoring() { _ = CGRequestListenEventAccess() }

    func requestMicrophone() async {
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        refresh()
    }

    func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func loadSignature() {
        var me: SecCode?
        var staticCode: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
            SecCodeCopyStaticCode(me, [], &staticCode) == errSecSuccess, let staticCode
        else {
            signingKind = "读取失败"
            return
        }
        var info: CFDictionary?
        if SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
            let dict = info as? [String: Any]
        {
            if let unique = dict[kSecCodeInfoUnique as String] as? Data {
                cdhash = unique.map { String(format: "%02x", $0) }.joined()
            }
            let flags = (dict[kSecCodeInfoFlags as String] as? UInt32) ?? 0
            let hasCert = !((dict[kSecCodeInfoCertificates as String] as? [Any]) ?? []).isEmpty
            signingKind = (flags & 0x2) != 0 || !hasCert ? "临时签名（ad-hoc）" : "证书签名"
        }
        var req: SecRequirement?
        if SecCodeCopyDesignatedRequirement(staticCode, [], &req) == errSecSuccess, let req {
            var cf: CFString?
            if SecRequirementCopyString(req, [], &cf) == errSecSuccess, let cf {
                let text = cf as String
                requirementKind = text.contains("cdhash") ? "cdhash 形式（每次编译都会变）" : "证书形式（编译后保持不变）"
                // Hide the certificate owner's name.
                requirementText = text.replacingOccurrences(
                    of: #"subject\.CN\] = "[^"]*""#, with: #"subject.CN] = "<已隐去>""#, options: .regularExpression)
            }
        }
        UserDefaults.standard.set(cdhash, forKey: "lastCdhash")
    }

    private func updateS1() {
        guard let previousHash, !previousHash.isEmpty else {
            s1Conclusion = "待用户验证：这是第一次运行。先授权辅助功能，改一点代码重新编译再打开，这里会自动给出结论。"
            return
        }
        if previousHash == cdhash {
            s1Conclusion = "待用户验证：本次与上次是同一个编译产物，无法判断。请重新编译后再打开。"
        } else if previousAccessibility {
            s1Conclusion =
                accessibility
                ? "通过：代码指纹变了，辅助功能授权仍然有效。" : "不通过：代码指纹变了，辅助功能授权失效了。"
        } else {
            s1Conclusion = "待用户验证：上次运行时辅助功能还没授权。授权后再重新编译一次。"
        }
    }
}
