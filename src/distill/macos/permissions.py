"""权限检查与引导。任何 API 不可用时返回保守值，不抛异常。"""

from __future__ import annotations

import logging
import subprocess

log = logging.getLogger("distill.permissions")

PANES = {
    "accessibility": "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
    "input_monitoring": "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent",
    "microphone": "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
}

# AVAuthorizationStatus
_MIC_STATUS = {0: "not_determined", 1: "restricted", 2: "denied", 3: "authorized"}


def accessibility(prompt: bool = False) -> bool:
    try:
        from ApplicationServices import AXIsProcessTrustedWithOptions, kAXTrustedCheckOptionPrompt

        return bool(AXIsProcessTrustedWithOptions({kAXTrustedCheckOptionPrompt: bool(prompt)}))
    except Exception:  # noqa: BLE001
        log.debug("检查辅助功能权限失败", exc_info=True)
        return False


def listen_events(request: bool = False) -> bool:
    """输入监控权限。"""
    try:
        import Quartz

        granted = bool(Quartz.CGPreflightListenEventAccess())
        if not granted and request:
            granted = bool(Quartz.CGRequestListenEventAccess())
        return granted
    except Exception:  # noqa: BLE001
        log.debug("检查输入监控权限失败", exc_info=True)
        return False


def post_events(request: bool = False) -> bool:
    """发送键盘事件的权限（⌘V / 回车）。"""
    try:
        import Quartz

        granted = bool(Quartz.CGPreflightPostEventAccess())
        if not granted and request:
            granted = bool(Quartz.CGRequestPostEventAccess())
        return granted
    except Exception:  # noqa: BLE001
        log.debug("检查事件发送权限失败", exc_info=True)
        return False


def microphone_status() -> str:
    """authorized / denied / restricted / not_determined / unknown"""
    try:
        import AVFoundation

        status = AVFoundation.AVCaptureDevice.authorizationStatusForMediaType_(AVFoundation.AVMediaTypeAudio)
        return _MIC_STATUS.get(int(status), "unknown")
    except Exception:  # noqa: BLE001
        log.debug("检查麦克风权限失败", exc_info=True)
        return "unknown"


def request_microphone() -> None:
    try:
        import AVFoundation

        AVFoundation.AVCaptureDevice.requestAccessForMediaType_completionHandler_(
            AVFoundation.AVMediaTypeAudio, lambda granted: None
        )
    except Exception:  # noqa: BLE001
        log.debug("请求麦克风权限失败", exc_info=True)


def open_privacy_pane(name: str) -> None:
    url = PANES.get(name)
    if url is None:
        raise ValueError(f"未知的隐私设置面板：{name}")
    try:
        subprocess.Popen(["open", url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError:
        log.exception("无法打开系统设置")
