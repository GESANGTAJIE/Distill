"""Distill 菜单栏程序入口：组装 录音 → 识别 → 整理 → 送达 → 历史 并启动界面。"""

from __future__ import annotations

import logging
import signal
import sys
import threading
import time
from pathlib import Path
from typing import Any

log = logging.getLogger("distill.app")


class LiveSection:
    """配置某一节的"活"代理：cfg.reload() 会替换整节对象，代理始终读到最新值。"""

    def __init__(self, cfg: Any, section: str):
        object.__setattr__(self, "_cfg", cfg)
        object.__setattr__(self, "_section", section)

    def __getattr__(self, name: str) -> Any:
        return getattr(getattr(self._cfg, self._section), name)


def _start_background(target: Any, name: str) -> threading.Thread:
    def runner() -> None:
        try:
            target()
        except Exception:  # noqa: BLE001
            log.exception("后台任务 %s 失败", name)

    t = threading.Thread(target=runner, name=name, daemon=True)
    t.start()
    return t


def _make_save_audio() -> Any:
    from distill import paths
    from distill.audio.utils import write_wav

    def save_audio(audio: Any, sample_rate: int) -> str | None:
        directory = paths.audio_dir()
        directory.mkdir(parents=True, exist_ok=True)
        stem = time.strftime("%Y%m%d-%H%M%S")
        path = directory / f"{stem}.wav"
        n = 1
        while path.exists():
            n += 1
            path = directory / f"{stem}-{n}.wav"
        write_wav(path, audio, sample_rate)
        return str(path)

    return save_audio


def _build_polisher(cfg: Any) -> tuple[Any, str | None]:
    """构造大模型整理器；失败时返回 (None, 中文提示)，程序照常启动（原话直出）。"""
    from distill.llm.client import LLMError
    from distill.llm.polisher import build_polisher

    try:
        return build_polisher(cfg), None
    except LLMError as e:
        log.warning("本地大模型不可用：%s", e)
        return None, f"本地大模型不可用：{e}（暂时原话直出）"
    except Exception as e:  # noqa: BLE001
        log.exception("初始化大模型失败")
        return None, f"本地大模型不可用：{e}（暂时原话直出）"


def run_app(cfg: Any) -> int:
    if sys.platform != "darwin":
        print("distill run 只支持 macOS；可以用 distill polish / transcribe / record 测试核心功能")
        return 2

    from distill import paths
    from distill.logging_setup import setup_logging

    paths.ensure_dirs()
    setup_logging()

    from distill.audio.recorder import SoundDeviceRecorder
    from distill.controller import Controller
    from distill.history import HistoryStore
    from distill.macos import permissions
    from distill.macos.hotkey import HotkeyListener
    from distill.macos.keys import parse_trigger, trigger_label
    from distill.macos.menubar import DistillMenuBar
    from distill.macos.paste import MacOutput
    from distill.macos.sounds import MacFeedback
    from distill.pipeline import Pipeline
    from distill.stt import SttUnavailable, make_transcriber

    history = HistoryStore(paths.history_db_path())
    try:
        removed = history.prune_audio(int(cfg.history.audio_retention_days))
        if removed:
            log.info("已清理 %d 个过期录音", removed)
    except Exception:  # noqa: BLE001
        log.exception("清理录音失败")

    try:
        transcriber = make_transcriber(cfg.stt, paths.models_dir())
    except SttUnavailable as e:
        print(f"❌ {e}", file=sys.stderr)
        return 1
    _start_background(transcriber.load, "stt-load")

    polisher, llm_problem = _build_polisher(cfg)
    if llm_problem:
        print(f"⚠️ {llm_problem}", file=sys.stderr)
    if polisher is not None:
        _start_background(polisher.warmup, "llm-warmup")
    pipeline = Pipeline(cfg, transcriber, polisher)

    recorder = SoundDeviceRecorder(cfg.audio.input_device or None, float(cfg.audio.max_seconds))
    output = MacOutput(LiveSection(cfg, "output"))
    feedback = MacFeedback(LiveSection(cfg, "ui"))

    controller = Controller(
        cfg,
        recorder,
        pipeline,
        output,
        feedback,
        history=history,
        save_audio=_make_save_audio(),
        warmup=polisher.warmup if polisher is not None else None,
    )
    controller.start()

    # 权限：辅助功能（粘贴 / 监听）、输入监控（全局快捷键）、麦克风
    permissions.accessibility(prompt=True)
    permissions.listen_events(request=True)
    if permissions.microphone_status() == "not_determined":
        permissions.request_microphone()

    trigger = cfg.hotkey.trigger
    try:
        parse_trigger(trigger)
    except ValueError as e:
        print(f"⚠️ {e}，改用 right_option", file=sys.stderr)
        trigger = "right_option"
    listener = HotkeyListener(trigger, controller)
    hotkey_ok = listener.start()
    if not hotkey_ok:
        print(f"⚠️ 快捷键不可用：{listener.error}", file=sys.stderr)
    label = trigger_label(trigger)

    from AppKit import NSApplication, NSApplicationActivationPolicyAccessory
    from Foundation import NSActivityUserInitiatedAllowingIdleSystemSleep, NSProcessInfo

    NSApplication.sharedApplication().setActivationPolicy_(NSApplicationActivationPolicyAccessory)
    # 防 App Nap：保留返回的 token，否则会被立刻回收而失效
    activity = NSProcessInfo.processInfo().beginActivityWithOptions_reason_(
        NSActivityUserInitiatedAllowingIdleSystemSleep, "Distill 监听全局快捷键并实时录音"
    )

    shutdown_lock = threading.Lock()
    shut = {"done": False}

    def shutdown() -> None:
        with shutdown_lock:
            if shut["done"]:
                return
            shut["done"] = True
        for step in (listener.stop, controller.stop, recorder.cancel, history.close):
            try:
                step()
            except Exception:  # noqa: BLE001
                log.exception("退出清理失败")

    def on_first_tick() -> None:
        # rumps.App.run() 会安装自己的 SIGINT 处理，所以在运行循环起来之后（主线程）再接管
        def handler(signum: int, frame: Any) -> None:
            import rumps

            shutdown()
            rumps.quit_application()

        signal.signal(signal.SIGINT, handler)
        if llm_problem:
            controller.flash(llm_problem, "warn", 6.0)
            try:
                feedback.notify("Distill", llm_problem)
            except Exception:  # noqa: BLE001
                log.exception("发送通知失败")
        else:
            if getattr(cfg.hotkey, "mode", "toggle") == "toggle":
                controller.flash(f"Distill 已就绪：按一下 {label} 开始，再按一下结束", "ok", 3.0)
            else:
                controller.flash(f"Distill 已就绪：按住 {label} 说话", "ok", 3.0)

    _print_usage(cfg, label, hotkey_ok)
    app = DistillMenuBar(
        cfg,
        controller,
        history,
        hotkey_ok=hotkey_ok,
        hotkey_error=listener.error,
        on_quit=shutdown,
        on_first_tick=on_first_tick,
    )
    try:
        app.run()
    finally:
        shutdown()
        del activity
    return 0


def _print_usage(cfg: Any, label: str, hotkey_ok: bool) -> None:
    from distill import paths

    log_file: Path = paths.logs_dir() / "distill.log"
    print("🎙 Distill 已启动（菜单栏图标）")
    if hotkey_ok:
        if getattr(cfg.hotkey, "mode", "toggle") == "toggle":
            print(f"  · 按一下 {label} 开始录音，再按一下结束，自动整理并粘贴")
        else:
            print(f"  · 按住 {label} 说话，松开后自动整理并粘贴；轻点 {label} = 免提录音，再按一次结束")
        print("  · 录音或整理中按 Esc 取消")
    else:
        print(
            "  · ⚠️ 快捷键暂不可用：请在「系统设置 → 隐私与安全性」给终端打开「辅助功能」和「输入监控」后重启"
        )
    print(
        f"  · 整理模式：{cfg.output.mode}（菜单栏可切换）；自动发送：{'开' if cfg.output.auto_send else '关'}"
    )
    print("  · 退出：菜单栏 → 退出 Distill，或在此终端按 Ctrl-C")
    print(f"  · 日志：{log_file}")
