"""macOS 适配层在 Linux 上也必须可导入（pyobjc / rumps 只在函数内部导入），并测试其中的纯逻辑。"""

from __future__ import annotations

import importlib
import sys
from types import SimpleNamespace

import pytest

from distill.interfaces import Phase

MODULES = [
    "distill.controller",
    "distill.app",
    "distill.macos",
    "distill.macos.keys",
    "distill.macos.hotkey",
    "distill.macos.clipboard",
    "distill.macos.apps",
    "distill.macos.paste",
    "distill.macos.permissions",
    "distill.macos.sounds",
    "distill.macos.notify",
    "distill.macos.hud",
    "distill.macos.menubar",
]
FORBIDDEN = ["Quartz", "AppKit", "Foundation", "objc", "rumps", "ApplicationServices", "AVFoundation"]


@pytest.mark.parametrize("name", MODULES)
def test_module_imports(name):
    importlib.import_module(name)


def test_no_pyobjc_imported_at_module_level():
    if sys.platform == "darwin":
        pytest.skip("macOS 上这些模块可能被其他测试间接导入")
    for name in MODULES:
        importlib.import_module(name)
    leaked = [m for m in FORBIDDEN if m in sys.modules]
    assert not leaked, f"模块级别导入了 {leaked}"


def test_run_app_refuses_non_macos(monkeypatch, capsys):
    from distill import app

    monkeypatch.setattr(sys, "platform", "linux")
    assert app.run_app(SimpleNamespace()) == 2
    assert "只支持 macOS" in capsys.readouterr().out


def test_hotkey_listener_constructs_without_pyobjc():
    from distill.macos.hotkey import HotkeyListener

    listener = HotkeyListener("right_option", SimpleNamespace())
    assert listener.spec.keycode == 61
    with pytest.raises(ValueError):
        HotkeyListener("nope", SimpleNamespace())


def test_live_section_follows_replacement():
    from distill.app import LiveSection

    cfg = SimpleNamespace(ui=SimpleNamespace(sounds=True))
    live = LiveSection(cfg, "ui")
    assert live.sounds is True
    cfg.ui = SimpleNamespace(sounds=False)  # cfg.reload() 会整节替换
    assert live.sounds is False


def test_sound_and_notify_argv():
    from distill.macos.notify import notify_argv
    from distill.macos.sounds import SOUND_FILES, afplay_argv

    assert set(SOUND_FILES) == {"start", "stop", "done", "error", "cancel"}
    assert afplay_argv("start") == ["afplay", "-v", "0.6", "/System/Library/Sounds/Tink.aiff"]
    assert afplay_argv("cancel")[-1].endswith("Funk.aiff")
    assert afplay_argv("bogus") is None
    argv = notify_argv("标题", '消息 " \\ ; do shell script "x"')
    assert argv[0] == "osascript" and argv[-2:] == ["标题", '消息 " \\ ; do shell script "x"']
    assert "on run argv" in argv
    assert "display notification (item 2 of argv) with title (item 1 of argv)" in argv


def test_mac_feedback_muted_does_not_spawn(monkeypatch):
    from distill.macos import sounds

    called = []
    monkeypatch.setattr(sounds.subprocess, "Popen", lambda *a, **k: called.append(a))
    sounds.MacFeedback(SimpleNamespace(sounds=False)).play("start")
    assert called == []
    sounds.MacFeedback(SimpleNamespace(sounds=True)).play("start")
    assert called and called[0][0][0] == "afplay"


def _state(**kw):
    base = dict(
        phase=Phase.IDLE,
        locked=False,
        elapsed=0.0,
        level=0.0,
        message="",
        flash=None,
        flash_kind=None,
        last_text=None,
        history_version=0,
    )
    base.update(kw)
    return SimpleNamespace(**base)


def test_hud_text():
    from distill.macos.hud import hud_text, level_bars

    assert level_bars([0, 0.5, 1.0]) == "▁▅█"
    levels = [0.0, 0.2, 0.5, 1.0]
    held = hud_text(_state(phase=Phase.RECORDING, elapsed=7.2), "右⌥", levels)
    assert held == f"🔴 正在聆听 0:07 {level_bars(levels)}  松开结束 · Esc 取消"
    free = hud_text(_state(phase=Phase.RECORDING, locked=True, elapsed=75), "右⌥", levels)
    assert free.startswith("🔴 免提录音 1:15 ") and free.endswith("再按 右⌥ 结束 · Esc 取消")
    assert hud_text(_state(phase=Phase.PROCESSING, elapsed=3.4), "右⌥") == "💭 正在整理… 3s  Esc 取消"
    assert hud_text(_state(flash="✅ 已发送", flash_kind="ok"), "右⌥") == "✅ 已发送"
    assert hud_text(_state(), "右⌥") is None


def test_menubar_helpers():
    from distill.interfaces import HistoryRecord
    from distill.macos import menubar as m

    assert m.title_for(_state(), True) == "🎙"
    assert m.title_for(_state(), False) == "🎙⚠️"
    assert m.title_for(_state(phase=Phase.RECORDING), True) == "🔴"
    assert m.title_for(_state(phase=Phase.PROCESSING), True) == "💭"
    assert m.title_for(_state(flash="x", flash_kind="ok"), True) == "✅"
    assert m.title_for(_state(flash="x", flash_kind="warn"), True) == "⚠️"
    assert m.title_for(_state(flash="x", flash_kind="error"), True) == "⚠️"
    assert m.status_line(_state(), True, "右⌥") == "就绪：按住 右⌥ 说话 · 轻点免提 · Esc 取消"
    assert m.status_line(_state(phase=Phase.RECORDING), True, "右⌥") == "录音中…"
    assert m.status_line(_state(phase=Phase.PROCESSING), True, "右⌥") == "整理中…"
    assert "快捷键不可用" in m.status_line(_state(), False, "右⌥")
    rec = HistoryRecord(
        created_at="2025-01-02T13:45:10+08:00", mode="pyramid", status="sent", final_text="第一行\n第二行"
    )
    assert m.recent_title(rec) == "13:45  第一行"
    rec.final_text = "x" * 50
    assert m.recent_title(rec) == "13:45  " + "x" * 30 + "…"
