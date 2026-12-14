"""全局快捷键：独立线程里跑 CGEventTap，回调只做分类 + controller.post()。"""

from __future__ import annotations

import logging
import threading
from typing import Any

from distill.macos.apps import autorelease_pool
from distill.macos.keys import DISTILL_EVENT_MARKER, KeyTracker, parse_trigger

log = logging.getLogger("distill.hotkey")

PERMISSION_HINT = (
    "无法创建键盘事件监听：请在「系统设置 → 隐私与安全性」里给运行 Distill 的程序"
    "（终端 / Python）打开「辅助功能」和「输入监控」，然后重启 Distill"
)


class HotkeyListener:
    def __init__(self, trigger_name: str, controller: Any):
        self.spec = parse_trigger(trigger_name)
        self.controller = controller
        self.tracker = KeyTracker(self.spec)
        self.error: str | None = None
        self._thread: threading.Thread | None = None
        self._ready = threading.Event()
        self._ok = False
        self._running = False
        self._esc_swallowed = False
        # 强引用：防止 tap / source / callback 被回收导致回调失效或崩溃
        self._tap: Any = None
        self._source: Any = None
        self._loop: Any = None
        self._callback = self._on_event

    # ------------------------------------------------------------------ 生命周期

    def start(self) -> bool:
        if self._thread is not None:
            return self._ok
        self._running = True
        self._thread = threading.Thread(target=self._run, name="distill-hotkey", daemon=True)
        self._thread.start()
        self._ready.wait(5.0)
        return self._ok

    def stop(self) -> None:
        self._running = False
        try:
            import Quartz

            if self._tap is not None:
                Quartz.CGEventTapEnable(self._tap, False)
            if self._loop is not None:
                Quartz.CFRunLoopStop(self._loop)
        except Exception:  # noqa: BLE001
            log.exception("停止快捷键监听失败")

    def _run(self) -> None:
        try:
            import Quartz

            mask = 0
            for t in (Quartz.kCGEventKeyDown, Quartz.kCGEventKeyUp, Quartz.kCGEventFlagsChanged):
                mask |= 1 << t
            tap = Quartz.CGEventTapCreate(
                Quartz.kCGSessionEventTap,
                Quartz.kCGHeadInsertEventTap,
                Quartz.kCGEventTapOptionDefault,
                mask,
                self._callback,
                None,
            )
            if tap is None:
                self.error = PERMISSION_HINT
                log.error(self.error)
                return
            source = Quartz.CFMachPortCreateRunLoopSource(None, tap, 0)
            loop = Quartz.CFRunLoopGetCurrent()
            self._tap, self._source, self._loop = tap, source, loop
            Quartz.CFRunLoopAddSource(loop, source, Quartz.kCFRunLoopDefaultMode)
            Quartz.CGEventTapEnable(tap, True)
            self._ok = True
            self._ready.set()
            while self._running:
                with autorelease_pool():
                    Quartz.CFRunLoopRunInMode(Quartz.kCFRunLoopDefaultMode, 1.0, False)
        except Exception as e:  # noqa: BLE001
            self.error = f"快捷键监听启动失败：{e}"
            log.exception("快捷键监听启动失败")
        finally:
            self._ok = self._ok and self._running
            self._ready.set()

    # ------------------------------------------------------------------ 事件回调（必须极快）

    def _on_event(self, proxy: Any, event_type: int, event: Any, refcon: Any) -> Any:
        try:
            import Quartz

            if event_type in (Quartz.kCGEventTapDisabledByTimeout, Quartz.kCGEventTapDisabledByUserInput):
                log.warning("事件监听被系统停用（type=%s），重新启用", event_type)
                Quartz.CGEventTapEnable(self._tap, True)
                if self.tracker.down:  # 停用期间可能丢了松开事件
                    log.info("监听停用时触发键处于按下状态，补发 trigger_up（toggle 模式下会被忽略）")
                    self.tracker.reset()
                    self.controller.post("trigger_up")
                else:
                    log.info("监听停用时触发键未按下，无需补发 trigger_up")
                self._esc_swallowed = False
                return event

            # 我们自己合成的按键（⌘V / 回车）：直接放行
            if (
                Quartz.CGEventGetIntegerValueField(event, Quartz.kCGEventSourceUserData)
                == DISTILL_EVENT_MARKER
            ):
                return event

            keycode = int(Quartz.CGEventGetIntegerValueField(event, Quartz.kCGKeyboardEventKeycode))
            flags = int(Quartz.CGEventGetFlags(event))
            autorepeat = False
            if event_type == Quartz.kCGEventKeyDown:
                autorepeat = bool(
                    Quartz.CGEventGetIntegerValueField(event, Quartz.kCGKeyboardEventAutorepeat)
                )
            sem = self.tracker.feed(int(event_type), keycode, flags, autorepeat)
            if sem is None:
                return event
            if sem == "esc_down":
                if self._esc_swallowed:  # Esc 自动重复：继续吞
                    return None
                if self.controller.is_busy():
                    self._esc_swallowed = True
                    self.controller.post("cancel")
                    return None
                return event
            if sem == "esc_up":
                if self._esc_swallowed:
                    self._esc_swallowed = False
                    return None
                return event
            self.controller.post(sem)
            return event
        except Exception:  # noqa: BLE001 - 回调里的异常不能逃出（会导致键盘卡顿）
            log.exception("快捷键回调出错")
            return event
