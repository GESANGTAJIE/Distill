"""菜单栏界面（rumps）。rumps.App 的子类在第一次实例化时才定义，保证本模块可在 Linux 导入。"""

from __future__ import annotations

import logging
import subprocess
from collections.abc import Callable
from datetime import datetime
from typing import Any

from distill.interfaces import Mode, Phase
from distill.macos import hud as hud_mod
from distill.macos.keys import trigger_label

log = logging.getLogger("distill.menubar")

TITLE_IDLE = "🎙"
TITLE_RECORDING = "🔴"
TITLE_PROCESSING = "💭"
TITLE_OK = "✅"
TITLE_WARN = "⚠️"
TITLE_NO_HOTKEY = "🎙⚠️"

TICK_SECONDS = 0.1
TICKS_PER_CONTROLLER_TICK = 10
RECENT_LIMIT = 10
RECENT_TITLE_CHARS = 30


def title_for(state: Any, hotkey_ok: bool) -> str:
    if state.phase == Phase.RECORDING:
        return TITLE_RECORDING
    if state.phase == Phase.PROCESSING:
        return TITLE_PROCESSING
    if state.flash:
        return TITLE_OK if state.flash_kind == "ok" else TITLE_WARN
    return TITLE_IDLE if hotkey_ok else TITLE_NO_HOTKEY


def status_line(state: Any, hotkey_ok: bool, label: str) -> str:
    if not hotkey_ok:
        return "⚠️ 快捷键不可用：需要辅助功能/输入监控权限"
    if state.phase == Phase.RECORDING:
        return "录音中…"
    if state.phase == Phase.PROCESSING:
        return "整理中…"
    return f"就绪：按住 {label} 说话 · 轻点免提 · Esc 取消"


def recent_title(record: Any) -> str:
    text = (getattr(record, "final_text", "") or getattr(record, "raw_text", "") or "").strip()
    first = text.splitlines()[0] if text else "（空）"
    if len(first) > RECENT_TITLE_CHARS:
        first = first[:RECENT_TITLE_CHARS] + "…"
    stamp = ""
    created = getattr(record, "created_at", "") or ""
    try:
        stamp = datetime.fromisoformat(created).strftime("%H:%M")
    except ValueError:
        stamp = created[11:16]
    return f"{stamp}  {first}" if stamp else first


_CLASS: Any = None


def _build_class() -> Any:
    global _CLASS
    if _CLASS is not None:
        return _CLASS
    import rumps

    class _DistillMenuBar(rumps.App):
        def __init__(
            self,
            cfg: Any,
            controller: Any,
            history: Any,
            *,
            hotkey_ok: bool,
            hotkey_error: str | None,
            on_quit: Callable[[], None] | None = None,
            on_first_tick: Callable[[], None] | None = None,
        ):
            super().__init__("Distill", title=TITLE_IDLE if hotkey_ok else TITLE_NO_HOTKEY, quit_button=None)
            self.cfg = cfg
            self.controller = controller
            self.history = history
            self.hotkey_ok = hotkey_ok
            self.hotkey_error = hotkey_error
            self._on_quit = on_quit
            self._on_first_tick = on_first_tick
            self._label = trigger_label(cfg.hotkey.trigger)
            self._hud = hud_mod.Hud()
            self._ticks = 0
            self._shown_title = self.title
            self._shown_status = ""
            self._shown_history_version = -1
            self._mode_items: dict[Mode, Any] = {}
            self._build_menu()
            self._refresh_checks()
            self._refresh_recent(force=True)
            self._timer = rumps.Timer(self._on_timer, TICK_SECONDS)
            self._timer.start()

        # ------------------------------------------------------------ 菜单构建

        def _build_menu(self) -> None:
            self._status_item = rumps.MenuItem("…")  # 无回调 = 不可点（灰色）
            self.menu.add(self._status_item)
            if not self.hotkey_ok:
                self.menu.add(rumps.MenuItem("打开「辅助功能」设置…", callback=self._open_accessibility))
                self.menu.add(rumps.MenuItem("打开「输入监控」设置…", callback=self._open_input_monitoring))
            self.menu.add(rumps.separator)

            mode_menu = rumps.MenuItem("整理模式")
            for mode in (Mode.PYRAMID, Mode.CLEAN, Mode.RAW):
                item = rumps.MenuItem(mode.label, callback=self._make_mode_callback(mode))
                self._mode_items[mode] = item
                mode_menu.add(item)
            self.menu.add(mode_menu)

            self._auto_send_item = rumps.MenuItem("自动发送（回车）", callback=self._toggle_auto_send)
            self.menu.add(self._auto_send_item)

            self._recent_menu = rumps.MenuItem("最近记录")
            self._recent_menu.add(rumps.MenuItem("（暂无记录）"))  # 先建出子菜单，之后才能 clear()
            self.menu.add(self._recent_menu)
            self.menu.add(rumps.separator)

            self.menu.add(rumps.MenuItem("打开数据文件夹", callback=self._open_data_dir))
            self.menu.add(rumps.MenuItem("打开配置文件", callback=self._open_config))
            self.menu.add(rumps.MenuItem("重新加载配置", callback=self._reload_config))
            self.menu.add(rumps.separator)
            self.menu.add(rumps.MenuItem("退出 Distill", callback=self._quit))

        def _make_mode_callback(self, mode: Mode) -> Callable[[Any], None]:
            def cb(sender: Any) -> None:
                self.controller.set_mode(mode)
                self._refresh_checks()

            return cb

        def _toggle_auto_send(self, sender: Any) -> None:
            self.controller.set_auto_send(not bool(self.cfg.output.auto_send))
            self._refresh_checks()

        def _refresh_checks(self) -> None:
            current = str(self.cfg.output.mode)
            for mode, item in self._mode_items.items():
                item.state = 1 if mode.value == current else 0
            self._auto_send_item.state = 1 if self.cfg.output.auto_send else 0

        # ------------------------------------------------------------ 最近记录

        def _refresh_recent(self, force: bool = False) -> None:
            if self.history is None:
                return
            try:
                records = [r for r in self.history.recent(RECENT_LIMIT * 2) if (r.final_text or r.raw_text)][
                    :RECENT_LIMIT
                ]
            except Exception:  # noqa: BLE001
                log.exception("读取历史失败")
                return
            self._recent_menu.clear()
            if not records:
                self._recent_menu.add(rumps.MenuItem("（暂无记录）"))
                return
            seen: set[str] = set()
            for rec in records:
                title = recent_title(rec)
                while title in seen:  # rumps 以标题为键，重复会被忽略
                    title += "​"
                seen.add(title)
                text = rec.final_text or rec.raw_text
                self._recent_menu.add(rumps.MenuItem(title, callback=self._make_copy_callback(text)))

        def _make_copy_callback(self, text: str) -> Callable[[Any], None]:
            def cb(sender: Any) -> None:
                from distill.macos import clipboard

                try:
                    clipboard.set_text(text, transient=False)
                    self.controller.flash("已复制", "ok")
                except Exception:  # noqa: BLE001
                    log.exception("复制历史记录失败")
                    self.controller.flash("复制失败", "error")

            return cb

        # ------------------------------------------------------------ 其他菜单动作

        def _open_accessibility(self, sender: Any) -> None:
            from distill.macos import permissions

            permissions.open_privacy_pane("accessibility")

        def _open_input_monitoring(self, sender: Any) -> None:
            from distill.macos import permissions

            permissions.open_privacy_pane("input_monitoring")

        def _open_data_dir(self, sender: Any) -> None:
            from distill import paths

            subprocess.Popen(["open", str(paths.data_dir())])

        def _open_config(self, sender: Any) -> None:
            from distill import paths

            path = getattr(self.cfg, "path", None) or paths.config_path()
            subprocess.Popen(["open", "-t", str(path)])

        def _reload_config(self, sender: Any) -> None:
            try:
                self.cfg.reload()
                self._refresh_checks()
                warnings = getattr(self.cfg, "warnings", [])
                if warnings:
                    self.controller.flash(f"配置已重新加载（{len(warnings)} 个警告，见日志）", "warn")
                else:
                    self.controller.flash("配置已重新加载（快捷键与模型变更需重启）", "ok", 3.0)
            except Exception as e:  # noqa: BLE001
                log.exception("重新加载配置失败")
                self.controller.flash(f"重新加载配置失败：{e}", "error")

        def _quit(self, sender: Any) -> None:
            if self._on_quit is not None:
                try:
                    self._on_quit()
                except Exception:  # noqa: BLE001
                    log.exception("退出清理失败")
            rumps.quit_application()

        # ------------------------------------------------------------ 定时刷新（主线程）

        def _on_timer(self, timer: Any) -> None:
            try:
                if self._ticks == 0 and self._on_first_tick is not None:
                    self._on_first_tick()
                self._ticks += 1
                if self._ticks % TICKS_PER_CONTROLLER_TICK == 0:
                    self.controller.post("tick")
                state = self.controller.snapshot()
                title = title_for(state, self.hotkey_ok)
                if title != self._shown_title:
                    self.title = title
                    self._shown_title = title
                status = status_line(state, self.hotkey_ok, self._label)
                if status != self._shown_status:
                    self._status_item.title = status
                    self._shown_status = status
                if state.history_version != self._shown_history_version:
                    self._shown_history_version = state.history_version
                    self._refresh_recent()
                if getattr(self.cfg.ui, "hud", True):
                    self._hud.update(state, self._label)
            except Exception:  # noqa: BLE001
                log.exception("菜单栏刷新出错")

    _CLASS = _DistillMenuBar
    return _CLASS


def DistillMenuBar(  # noqa: N802 - 以类的形式使用
    cfg: Any,
    controller: Any,
    history: Any,
    *,
    hotkey_ok: bool,
    hotkey_error: str | None = None,
    on_quit: Callable[[], None] | None = None,
    on_first_tick: Callable[[], None] | None = None,
) -> Any:
    """构造菜单栏 App（rumps.App 子类的实例）。必须在主线程调用。"""
    cls = _build_class()
    return cls(
        cfg,
        controller,
        history,
        hotkey_ok=hotkey_ok,
        hotkey_error=hotkey_error,
        on_quit=on_quit,
        on_first_tick=on_first_tick,
    )
