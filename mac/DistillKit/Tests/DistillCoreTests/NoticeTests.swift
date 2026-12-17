import Testing

@testable import DistillCore

@Suite struct NoticeTests {
    /// docs/mac-app/design.md section 3: wording, button and seconds of every result notice.
    @Test func everyNoticeMatchesTheTable() {
        let table: [(Notice, Notice.Icon, String, Notice.Action?, Double)] = [
            (.sent(to: "聊天", polished: true), .success, "整理完成，已发送到 聊天", nil, 1.5),
            (.sent(to: "聊天", polished: false), .success, "已发送到 聊天", nil, 1.5),
            (.sent(to: nil, polished: true), .success, "整理完成，已发送", nil, 1.5),
            (.sent(to: "", polished: false), .success, "已发送", nil, 1.5),
            (.pasted(to: "备忘录", polished: true), .success, "整理完成，已粘贴到 备忘录", nil, 1.5),
            (.pasted(to: nil, polished: false), .success, "已粘贴", nil, 1.5),
            (.pastedInTerminal(polished: true), .success, "整理完成，已粘贴，终端里不自动发送", nil, 3),
            (.pastedInTerminal(polished: false), .success, "已粘贴，终端里不自动发送", nil, 3),
            (.copied(polished: true), .copy, "整理完成，已复制，按 ⌘V 粘贴", nil, 3),
            (.copied(polished: false), .copy, "已复制，按 ⌘V 粘贴", nil, 3),
            (.fallbackPasted, .warning, "整理失败，已粘贴原文，没有发送", nil, 4),
            (.fallbackCopied, .warning, "整理失败，原文已复制，按 ⌘V 粘贴", nil, 4),
            (.noSignal, .warning, "没录到声音，没有发送", .checkMicrophone, 6),
            (.noText, .warning, "没识别到内容，没有发送", nil, 3),
            (.noTextAfterSilence, .warning, "没识别到内容，没有发送", .checkMicrophone, 6),
            (.recognitionFailed, .warning, "识别出错，没有发送", nil, 4),
            (.backgroundSound(recordID: 7), .warning, "没听清，没有发送。原文在历史里", .view(recordID: 7), 6),
            (.backgroundSound(recordID: nil), .warning, "没听清，没有发送", nil, 6),
            (.tooShort, .warning, "太短了，没有录上", nil, 3),
            (.microphoneDenied, .warning, "没有麦克风权限", .openMicrophoneSettings, 6),
            (.speechModelMissing, .warning, "语音模型还没装好，没有录音", .openSpeechModel, 6),
            (.speechModelUnusable, .warning, "语音模型不能用，没有录音", .openSpeechModel, 6),
            (.microphoneFailed, .warning, "麦克风打不开，没有录上", .checkMicrophone, 6),
            (.microphoneStopped, .warning, "麦克风停止工作，没有发送", .checkMicrophone, 6),
            (.clipboardFailed(recordID: 9), .warning, "出错了，没有发送。文字在历史里", .view(recordID: 9), 6),
            (.clipboardFailed(recordID: nil), .warning, "出错了，没有发送", nil, 4),
            (.cancelled(canRecover: false), .cancel, "已取消", nil, 1.5),
            (.cancelled(canRecover: true), .cancel, "已取消", .recover, 6),
        ]
        for (notice, icon, text, action, seconds) in table {
            #expect(notice == Notice(icon: icon, text: text, action: action, seconds: seconds), "\(text)")
        }
    }
}
