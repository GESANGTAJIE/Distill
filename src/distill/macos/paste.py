"""MacOutput：把文字送达前台 App（剪贴板 + ⌘V + 回车，事后恢复剪贴板）。"""

from __future__ import annotations

import logging
import threading
import time
from typing import Any

from distill.interfaces import AppInfo, DeliveryStatus
from distill.macos import apps, clipboard
from distill.macos.keys import (
    DISTILL_EVENT_MARKER,
    FLAG_MASK_COMMAND,
    KEYCODE_RETURN,
    KEYCODE_V,
)

log = logging.getLogger("distill.paste")


def post_key(keycode: int, flags: int) -> None:
    """合成一次按键（按下 + 抬起）。flags 显式设置，防止用户仍按着 ⌥ 等修饰键造成串键。"""
    import Quartz

    source = Quartz.CGEventSourceCreate(Quartz.kCGEventSourceStateHIDSystemState)
    for down in (True, False):
        ev = Quartz.CGEventCreateKeyboardEvent(source, keycode, down)
        if ev is None:
            raise RuntimeError("无法创建键盘事件")
        Quartz.CGEventSetFlags(ev, flags)
        Quartz.CGEventSetIntegerValueField(ev, Quartz.kCGEventSourceUserData, DISTILL_EVENT_MARKER)
        Quartz.CGEventPost(Quartz.kCGHIDEventTap, ev)
        time.sleep(0.01)


class MacOutput:
    def __init__(self, output_cfg: Any):
        self.cfg = output_cfg

    def frontmost_app(self) -> AppInfo | None:
        return apps.frontmost_app()

    def copy(self, text: str) -> None:
        clipboard.set_text(text, transient=False)

    def deliver(self, text: str, *, target: AppInfo | None, auto_send: bool, send_key: str) -> DeliveryStatus:
        # 在工作线程里调用 Cocoa，需要自己的 autorelease pool
        with apps.autorelease_pool():
            return self._deliver(text, target=target, auto_send=auto_send, send_key=send_key)

    def _deliver(
        self, text: str, *, target: AppInfo | None, auto_send: bool, send_key: str
    ) -> DeliveryStatus:
        try:
            # 1. 目标窗口已切换：只复制，不粘贴到别的地方
            if target is not None:
                current = apps.frontmost_app()
                if current is not None and current.pid != target.pid:
                    self.copy(text)
                    return DeliveryStatus.COPIED
            # 2. 焦点在密码框：不粘贴
            if apps.focused_is_secure_field():
                self.copy(text)
                return DeliveryStatus.COPIED

            restore_enabled = bool(self.cfg.restore_clipboard)
            snap = None
            if restore_enabled:
                try:
                    snap = clipboard.snapshot()
                except Exception:  # noqa: BLE001
                    log.exception("读取剪贴板快照失败")
                    snap = None

            # 4. 写入文字并 ⌘V
            cc = clipboard.set_text(text, transient=True)
            time.sleep(0.03)
            post_key(KEYCODE_V, FLAG_MASK_COMMAND)

            # 5. 等待粘贴完成后发送
            time.sleep(max(0, int(self.cfg.paste_delay_ms)) / 1000.0)
            status = DeliveryStatus.PASTED
            if auto_send:
                if send_key == "cmd_enter":
                    post_key(KEYCODE_RETURN, FLAG_MASK_COMMAND)
                else:
                    post_key(KEYCODE_RETURN, 0)
                status = DeliveryStatus.SENT

            # 6. 延迟恢复剪贴板（期间用户又复制了别的内容就不恢复）
            if restore_enabled and snap is not None:
                delay = max(0, int(self.cfg.restore_delay_ms)) / 1000.0
                timer = threading.Timer(delay, self._restore, args=(snap, cc))
                timer.daemon = True
                timer.start()
            return status
        except Exception:  # noqa: BLE001
            log.exception("送达失败，改为复制到剪贴板")
            try:
                self.copy(text)
                return DeliveryStatus.COPIED
            except Exception:  # noqa: BLE001
                log.exception("复制到剪贴板也失败")
                return DeliveryStatus.FAILED

    @staticmethod
    def _restore(snap: list[dict[str, bytes]], expected_count: int) -> None:
        try:
            with apps.autorelease_pool():
                if clipboard.change_count() == expected_count:
                    clipboard.restore(snap)
        except Exception:  # noqa: BLE001
            log.exception("恢复剪贴板失败")
