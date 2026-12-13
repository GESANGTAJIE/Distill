"""屏幕底部的悬浮提示条（NSPanel）。只能在主线程调用；窗口在第一次需要显示时才创建。"""

from __future__ import annotations

import logging
from collections import deque
from typing import Any

from distill.interfaces import Phase

log = logging.getLogger("distill.hud")

BARS = "▁▂▃▄▅▆▇█"
WIDTH = 460.0
HEIGHT = 44.0
BOTTOM_MARGIN = 90.0
LEVEL_HISTORY = 8


def level_bars(levels: list[float] | deque) -> str:
    out = []
    for lv in levels:
        idx = int(max(0.0, min(1.0, float(lv))) * (len(BARS) - 1) + 0.5)
        out.append(BARS[idx])
    return "".join(out)


def format_elapsed(seconds: float) -> str:
    s = max(0, int(seconds))
    return f"{s // 60}:{s % 60:02d}"


def hud_text(state: Any, trigger_label: str, levels: list[float] | deque = ()) -> str | None:
    """根据 UiState 生成 HUD 文案；None 表示应隐藏。"""
    if state.phase == Phase.RECORDING:
        bars = level_bars(levels)
        if state.locked:
            return f"🔴 免提录音 {format_elapsed(state.elapsed)} {bars}  再按 {trigger_label} 结束 · Esc 取消"
        return f"🔴 正在聆听 {format_elapsed(state.elapsed)} {bars}  松开结束 · Esc 取消"
    if state.flash:
        return str(state.flash)
    if state.phase == Phase.PROCESSING:
        verb = "识别" if str(state.message).startswith("识别") else "整理"
        return f"💭 正在{verb}… {int(max(0, state.elapsed))}s  Esc 取消"
    return None


class Hud:
    def __init__(self) -> None:
        self._panel: Any = None
        self._field: Any = None
        self._visible = False
        self._text: str | None = None
        self._levels: deque[float] = deque([0.0] * LEVEL_HISTORY, maxlen=LEVEL_HISTORY)
        self._failed = False

    def update(self, state: Any, trigger_label: str) -> None:
        if self._failed:
            return
        try:
            if state.phase == Phase.RECORDING:
                self._levels.append(float(state.level))
            text = hud_text(state, trigger_label, self._levels)
            if text is None:
                self._hide()
                return
            if self._panel is None:
                self._create()
            if text != self._text:
                self._field.setStringValue_(text)
                self._text = text
            if not self._visible:
                self._position()
                self._panel.orderFrontRegardless()
                self._visible = True
        except Exception:  # noqa: BLE001
            log.exception("HUD 更新失败，已停用")
            self._failed = True

    def _hide(self) -> None:
        if self._visible and self._panel is not None:
            self._panel.orderOut_(None)
        self._visible = False
        self._text = None
        self._levels.extend([0.0] * LEVEL_HISTORY)

    def _create(self) -> None:
        import Quartz  # noqa: F401 - 先加载 Quartz，注册 CGColor 等 CF 类型的桥接
        from AppKit import (
            NSBackingStoreBuffered,
            NSColor,
            NSFont,
            NSPanel,
            NSStatusWindowLevel,
            NSTextAlignmentCenter,
            NSTextField,
            NSView,
            NSWindowCollectionBehaviorCanJoinAllSpaces,
            NSWindowCollectionBehaviorFullScreenAuxiliary,
            NSWindowCollectionBehaviorStationary,
            NSWindowStyleMaskBorderless,
            NSWindowStyleMaskNonactivatingPanel,
        )

        style = NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        panel = NSPanel.alloc().initWithContentRect_styleMask_backing_defer_(
            ((0.0, 0.0), (WIDTH, HEIGHT)), style, NSBackingStoreBuffered, False
        )
        panel.setOpaque_(False)
        panel.setBackgroundColor_(NSColor.clearColor())
        panel.setHasShadow_(True)
        panel.setIgnoresMouseEvents_(True)
        panel.setLevel_(NSStatusWindowLevel)
        panel.setHidesOnDeactivate_(False)
        panel.setFloatingPanel_(True)
        panel.setReleasedWhenClosed_(False)
        panel.setCollectionBehavior_(
            NSWindowCollectionBehaviorCanJoinAllSpaces
            | NSWindowCollectionBehaviorStationary
            | NSWindowCollectionBehaviorFullScreenAuxiliary
        )

        content = NSView.alloc().initWithFrame_(((0.0, 0.0), (WIDTH, HEIGHT)))
        content.setWantsLayer_(True)
        layer = content.layer()
        layer.setCornerRadius_(12.0)
        layer.setMasksToBounds_(True)
        layer.setBackgroundColor_(NSColor.colorWithCalibratedWhite_alpha_(0.08, 0.85).CGColor())

        field = NSTextField.alloc().initWithFrame_(((12.0, 12.0), (WIDTH - 24.0, 20.0)))
        field.setBezeled_(False)
        field.setDrawsBackground_(False)
        field.setEditable_(False)
        field.setSelectable_(False)
        field.setTextColor_(NSColor.whiteColor())
        field.setFont_(NSFont.systemFontOfSize_(14.0))
        field.setAlignment_(NSTextAlignmentCenter)
        content.addSubview_(field)
        panel.setContentView_(content)
        self._panel, self._field = panel, field

    def _position(self) -> None:
        from AppKit import NSScreen

        screen = NSScreen.mainScreen()
        if screen is None:
            return
        frame = screen.visibleFrame()
        x = frame.origin.x + (frame.size.width - WIDTH) / 2.0
        y = frame.origin.y + BOTTOM_MARGIN
        self._panel.setFrameOrigin_((x, y))
