"""交互状态机（纯 Python，不依赖 pyobjc）。详见 docs/design.md §6。

线程模型：快捷键线程 / 主线程调用 post()（只入队，极快）；worker 线程串行处理事件；
每次录音结束起一个 job 线程做 识别 → 整理 → 送达 → 写历史。``sync=True`` 时
post() 与 job 都在调用线程里同步执行（测试用）。
"""

from __future__ import annotations

import logging
import queue
import threading
import time
from collections.abc import Callable
from dataclasses import dataclass
from datetime import datetime
from typing import Any

from distill.interfaces import (
    AppInfo,
    Cancelled,
    DeliveryStatus,
    Effective,
    Feedback,
    HistoryRecord,
    HistorySink,
    Mode,
    Output,
    Phase,
    PipelineLike,
    PipelineResult,
    Recorder,
)

log = logging.getLogger("distill.controller")

FLASH_SECONDS = {"ok": 1.5, "warn": 3.0, "error": 4.0}
TICK_INTERVAL = 0.2

# 与 config.TERMINAL_BUNDLE_IDS 一致，仅用于给提示文案追加「（终端中不自动发送）」
_TERMINAL_BUNDLE_IDS = frozenset(
    {
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "dev.warp.Warp",
        "com.mitchellh.ghostty",
        "org.alacritty",
        "io.alacritty",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
        "co.zeit.hyper",
        "org.tabby",
        "com.raphaelamorim.rio",
    }
)


@dataclass
class UiState:
    phase: Phase = Phase.IDLE
    locked: bool = False
    elapsed: float = 0.0
    level: float = 0.0
    message: str = ""
    flash: str | None = None
    flash_kind: str | None = None  # "ok" | "warn" | "error"
    last_text: str | None = None
    history_version: int = 0


class _Job:
    """一次录音结束后的处理任务的可变上下文。"""

    def __init__(
        self, job_id: int, audio: Any, sample_rate: int, target: AppInfo | None, cancel: threading.Event
    ):
        self.id = job_id
        self.audio = audio
        self.sample_rate = sample_rate
        self.target = target
        self.cancel = cancel
        self.eff: Effective | None = None
        self.audio_path: str | None = None
        self.record_id: int | None = None
        self.raw: str = ""
        self.audio_seconds = (
            float(len(audio)) / sample_rate if sample_rate and hasattr(audio, "__len__") else 0.0
        )


class Controller:
    def __init__(
        self,
        cfg: Any,
        recorder: Recorder,
        pipeline: PipelineLike,
        output: Output,
        feedback: Feedback,
        *,
        history: HistorySink | None = None,
        save_audio: Callable[[Any, int], str | None] | None = None,
        warmup: Callable[[], None] | None = None,
        clock: Callable[[], float] = time.monotonic,
        sync: bool = False,
    ):
        self.cfg = cfg
        self.recorder = recorder
        self.pipeline = pipeline
        self.output = output
        self.feedback = feedback
        self.history = history
        self.save_audio = save_audio
        self.warmup = warmup
        self.clock = clock
        self.sync = sync

        self._lock = threading.RLock()
        self._queue: queue.Queue[tuple[str, float] | None] = queue.Queue()
        self._worker: threading.Thread | None = None

        # 以下状态受 self._lock 保护
        self._phase = Phase.IDLE
        self._locked = False
        self._down_at = 0.0
        self._target: AppInfo | None = None
        self._ignore_next_up = False
        self._job_id = 0
        self._cancel_event: threading.Event | None = None
        self._processing_since = 0.0
        self._message = ""
        self._flash: str | None = None
        self._flash_kind: str | None = None
        self._flash_until = 0.0
        self._last_text: str | None = None
        self._history_version = 0

    # ------------------------------------------------------------------ 生命周期

    def start(self) -> None:
        if self.sync or (self._worker and self._worker.is_alive()):
            return
        self._worker = threading.Thread(target=self._worker_loop, name="distill-controller", daemon=True)
        self._worker.start()

    def stop(self) -> None:
        worker = self._worker
        if worker is None:
            return
        self._queue.put(None)
        worker.join(timeout=2.0)
        self._worker = None

    def _worker_loop(self) -> None:
        while True:
            try:
                item = self._queue.get(timeout=TICK_INTERVAL)
            except queue.Empty:
                item = ("tick", self.clock())
            if item is None:
                return
            event, t = item
            try:
                self._dispatch(event, t)
            except Exception:  # noqa: BLE001 - worker 不能因任何异常退出
                log.exception("处理事件 %s 出错", event)

    # ------------------------------------------------------------------ 对外接口

    def post(self, event: str, t: float | None = None) -> None:
        if t is None:
            t = self.clock()
        if self.sync:
            try:
                self._dispatch(event, t)
            except Exception:  # noqa: BLE001
                log.exception("处理事件 %s 出错", event)
        else:
            self._queue.put((event, t))

    def is_busy(self) -> bool:
        # 无锁读取：快捷键回调（CGEventTap 线程）在按 Esc 时调用它，绝不能等锁。
        # _dispatch 持锁打开/关闭麦克风可能要几百毫秒，等锁会让全系统键盘卡住。
        # CPython 读单个属性是原子的；读到稍旧的状态只影响这一次 Esc 是否被吞掉。
        return self._phase is not Phase.IDLE

    def snapshot(self) -> UiState:
        with self._lock:
            now = self.clock()
            flash = self._flash if self._flash is not None and now < self._flash_until else None
            elapsed = 0.0
            level = 0.0
            if self._phase == Phase.RECORDING:
                elapsed = self._safe_float(lambda: self.recorder.elapsed)
                level = self._safe_float(lambda: self.recorder.level)
            elif self._phase == Phase.PROCESSING:
                elapsed = max(0.0, now - self._processing_since)
            return UiState(
                phase=self._phase,
                locked=self._locked,
                elapsed=elapsed,
                level=level,
                message=self._message,
                flash=flash,
                flash_kind=self._flash_kind if flash is not None else None,
                last_text=self._last_text,
                history_version=self._history_version,
            )

    def set_mode(self, mode: Mode) -> None:
        self.cfg.update("output.mode", Mode(mode).value)

    def set_auto_send(self, value: bool) -> None:
        self.cfg.update("output.auto_send", bool(value))

    def flash(self, text: str, kind: str = "ok", duration: float | None = None) -> None:
        """供界面层（如菜单栏「已复制」）显示一条临时提示。"""
        with self._lock:
            self._set_flash(text, kind, duration)

    # ------------------------------------------------------------------ 内部工具

    @staticmethod
    def _safe_float(getter: Callable[[], float]) -> float:
        try:
            return float(getter())
        except Exception:  # noqa: BLE001
            return 0.0

    def _set_flash(self, text: str, kind: str, duration: float | None = None) -> None:
        self._flash = text
        self._flash_kind = kind
        self._flash_until = self.clock() + (
            duration if duration is not None else FLASH_SECONDS.get(kind, 3.0)
        )

    def _play(self, sound: str) -> None:
        try:
            self.feedback.play(sound)
        except Exception:  # noqa: BLE001
            log.exception("播放提示音失败")

    def _notify(self, title: str, message: str) -> None:
        try:
            self.feedback.notify(title, message)
        except Exception:  # noqa: BLE001
            log.exception("发送通知失败")

    def _tap_threshold(self) -> float:
        return float(self.cfg.hotkey.tap_threshold_ms) / 1000.0

    def _toggle_mode(self) -> bool:
        """快捷键模式（每次事件都读配置）。缺省按 hold 处理，保持旧行为。"""
        return getattr(self.cfg.hotkey, "mode", "hold") == "toggle"

    # ------------------------------------------------------------------ 事件分发

    def _dispatch(self, event: str, t: float) -> None:
        with self._lock:
            handler = {
                "trigger_down": self._on_trigger_down,
                "trigger_up": self._on_trigger_up,
                "other_key": self._on_other_key,
                "cancel": self._on_cancel,
                "tick": self._on_tick,
            }.get(event)
            if handler is None:
                log.warning("未知事件：%s", event)
                return
            handler(t)

    def _on_trigger_down(self, t: float) -> None:
        if self._phase == Phase.IDLE:
            self._start_recording(t)
        elif self._phase == Phase.RECORDING:
            if self._toggle_mode():
                self._finish("toggle")
            elif self._locked:
                self._finish("toggle")
                self._ignore_next_up = True
            # 未锁定时的重复 down（按键去重失效时）直接忽略
        else:  # PROCESSING
            self._set_flash("上一段还在整理，请稍候", "warn")
            self._ignore_next_up = True

    def _on_trigger_up(self, t: float) -> None:
        if self._toggle_mode():
            return  # toggle 模式：松开一律忽略（含系统停用监听后补发的松开）
        if self._ignore_next_up:
            self._ignore_next_up = False
            return
        if self._phase == Phase.RECORDING and not self._locked:
            held = t - self._down_at
            if held < self._tap_threshold():
                self._locked = True
            else:
                self._finish("release")

    def _on_other_key(self, t: float) -> None:
        if self._toggle_mode():
            return
        if self._phase == Phase.RECORDING and not self._locked:
            log.info("录音取消：原因=other_key")
            self._safe_recorder_cancel()
            self._phase = Phase.IDLE
            self._ignore_next_up = True

    def _on_cancel(self, t: float) -> None:
        if self._phase == Phase.RECORDING:
            log.info("录音取消：原因=esc")
            self._safe_recorder_cancel()
            self._phase = Phase.IDLE
            self._locked = False
            self._set_flash("已取消", "warn")
            self._play("cancel")
        elif self._phase == Phase.PROCESSING:
            log.info("处理取消：原因=esc")
            if self._cancel_event is not None:
                self._cancel_event.set()
            self._job_id += 1
            self._phase = Phase.IDLE
            self._locked = False
            self._set_flash("已取消", "warn")
            self._play("cancel")

    def _on_tick(self, t: float) -> None:
        if self._phase == Phase.RECORDING:
            elapsed = self._safe_float(lambda: self.recorder.elapsed)
            if elapsed >= float(self.cfg.audio.max_seconds):
                if not self._locked:
                    self._ignore_next_up = True
                self._finish("max_seconds")

    def _safe_recorder_cancel(self) -> None:
        try:
            self.recorder.cancel()
        except Exception:  # noqa: BLE001
            log.exception("取消录音失败")

    # ------------------------------------------------------------------ 录音开始 / 结束

    def _start_recording(self, t: float) -> None:
        self._ignore_next_up = False
        try:
            target = self.output.frontmost_app()
        except Exception:  # noqa: BLE001
            log.exception("获取前台 App 失败")
            target = None
        try:
            self.recorder.start()
        except Exception as e:  # noqa: BLE001
            log.warning("开始录音失败：%s", e)
            self._set_flash(f"无法录音：{e}", "error")
            self._play("error")
            return
        self._target = target
        self._phase = Phase.RECORDING
        self._locked = self._toggle_mode()  # toggle 相当于已锁定的免提
        log.info(
            "开始录音：模式=%s 目标=%s",
            "toggle" if self._toggle_mode() else "hold",
            target.name if target else "未知",
        )
        self._down_at = t
        self._flash = None
        self._flash_kind = None
        self._message = ""
        self._play("start")
        if self.warmup is not None:
            if self.sync:
                self._run_warmup()
            else:
                threading.Thread(target=self._run_warmup, name="distill-warmup", daemon=True).start()

    def _run_warmup(self) -> None:
        try:
            assert self.warmup is not None
            self.warmup()
        except Exception:  # noqa: BLE001
            log.exception("预热失败")

    def _finish(self, reason: str = "release") -> None:
        """结束录音并开始处理。调用时必须持有 self._lock。reason 只用于日志。"""
        try:
            audio, sr = self.recorder.stop()
        except Exception as e:  # noqa: BLE001
            log.exception("停止录音失败")
            self._phase = Phase.IDLE
            self._locked = False
            self._set_flash(f"录音失败：{e}", "error")
            self._play("error")
            return
        self._play("stop")
        seconds = float(len(audio)) / sr if sr else 0.0
        if seconds < float(self.cfg.audio.min_seconds):
            log.info("结束录音：原因=too_short（触发=%s） 时长=%.1fs", reason, seconds)
            self._phase = Phase.IDLE
            self._locked = False
            self._set_flash("录音太短", "warn")
            return
        log.info(
            "结束录音：原因=%s 时长=%.1fs 峰值=%.3f", reason, seconds, _peak_level(audio)
        )
        self._phase = Phase.PROCESSING
        self._locked = False
        self._job_id += 1
        self._cancel_event = threading.Event()
        self._processing_since = self.clock()
        self._message = "识别中…"
        job = _Job(self._job_id, audio, sr, self._target, self._cancel_event)
        if self.sync:
            self._run_job(job)
        else:
            threading.Thread(
                target=self._run_job, args=(job,), name=f"distill-job-{job.id}", daemon=True
            ).start()

    # ------------------------------------------------------------------ job

    def _is_current(self, job: _Job) -> bool:
        with self._lock:
            return job.id == self._job_id

    def _history_enabled(self) -> bool:
        return self.history is not None and bool(self.cfg.history.enabled)

    def _record_fields(self, job: _Job) -> dict[str, Any]:
        eff = job.eff
        return {
            "mode": eff.mode.value if eff else "",
            "app_name": job.target.name if job.target else None,
            "app_bundle_id": job.target.bundle_id if job.target else None,
            "audio_seconds": round(job.audio_seconds, 2),
            "stt_engine": getattr(self.pipeline, "stt_name", None),
            "audio_path": job.audio_path,
        }

    def _history_update(self, job: _Job, **fields: Any) -> None:
        if job.record_id is None or self.history is None:
            return
        try:
            self.history.update(job.record_id, **fields)
        except Exception:  # noqa: BLE001
            log.exception("更新历史失败")

    def _run_job(self, job: _Job) -> None:
        try:
            self._run_job_body(job)
        except Exception as e:  # noqa: BLE001 - 任何异常都不能逃出
            self._handle_job_error(job, e)
        finally:
            with self._lock:
                if job.id == self._job_id and self._phase == Phase.PROCESSING:
                    self._phase = Phase.IDLE
                    self._locked = False
                    self._message = ""

    def _run_job_body(self, job: _Job) -> None:
        target = job.target
        # 1. 实际生效的输出设置
        job.eff = eff = self.cfg.effective(target.bundle_id if target else None)

        # 2. 录音先落盘
        if self.save_audio is not None and self.cfg.history.keep_audio:
            try:
                job.audio_path = self.save_audio(job.audio, job.sample_rate)
            except Exception:  # noqa: BLE001
                log.exception("保存录音失败")

        # 3. 识别出文字后立刻写历史（先保存再整理）
        def on_transcript(raw: str) -> None:
            job.raw = raw
            with self._lock:
                if job.id == self._job_id:
                    self._message = "整理中…"
            if self._history_enabled() and job.record_id is None and self.history is not None:
                try:
                    job.record_id = self.history.add(
                        HistoryRecord(
                            created_at=_now_iso(),
                            status="processing",
                            raw_text=raw,
                            **self._record_fields(job),
                        )
                    )
                except Exception:  # noqa: BLE001
                    log.exception("写入历史失败")

        # 4. 识别 + 整理
        try:
            result = self.pipeline.process_audio(
                job.audio, job.sample_rate, eff.mode, job.cancel, on_transcript
            )
        except Cancelled:
            self._history_update(job, status="cancelled")
            return
        if not job.raw and result.raw_text:
            job.raw = result.raw_text

        # 5. 被取消 / 作废的任务永远不送达
        if job.cancel.is_set() or not self._is_current(job):
            self._history_update(job, status="cancelled")
            return

        # 6. 没有可交付内容
        if not result.final_text:
            msg = result.error or "没有识别到内容"
            self._history_update(job, status="empty", error=msg, raw_text=result.raw_text or job.raw)
            with self._lock:
                if job.id == self._job_id:
                    self._set_flash(msg, "warn")
            return

        # 7. 送达（送达前最后一次原子地确认任务仍然有效）
        with self._lock:
            if job.cancel.is_set() or job.id != self._job_id:
                self._history_update(job, status="cancelled")
                return
        status = self.output.deliver(
            result.final_text,
            target=target,
            auto_send=bool(eff.auto_send) and not result.fallback,
            send_key=eff.send_key,
        )

        # 8. 历史
        self._write_final_history(job, result, status)
        with self._lock:
            self._history_version += 1
            self._last_text = result.final_text

        # 9. 反馈
        self._deliver_feedback(job, result, status)

    def _write_final_history(self, job: _Job, result: PipelineResult, status: DeliveryStatus) -> None:
        if not self._history_enabled() or self.history is None:
            return
        fields: dict[str, Any] = {
            **self._record_fields(job),
            "mode": result.mode.value,
            "status": status.value,
            "raw_text": result.raw_text,
            "final_text": result.final_text,
            "error": result.error,
            "audio_seconds": round(result.audio_seconds or job.audio_seconds, 2),
            "stt_ms": result.stt_ms,
            "llm_model": result.llm_model,
            "llm_ms": result.llm_ms,
            "total_ms": result.total_ms,
        }
        try:
            if job.record_id is not None:
                self.history.update(job.record_id, **fields)
            else:
                job.record_id = self.history.add(HistoryRecord(created_at=_now_iso(), **fields))
        except Exception:  # noqa: BLE001
            log.exception("写入历史失败")

    def _deliver_feedback(self, job: _Job, result: PipelineResult, status: DeliveryStatus) -> None:
        eff = job.eff
        assert eff is not None
        terminal_rule = bool(
            status == DeliveryStatus.PASTED
            and not eff.auto_send
            and job.target is not None
            and job.target.bundle_id in _TERMINAL_BUNDLE_IDS
            and _global_auto_send(self.cfg)
        )
        notify_msg: str | None = None
        if status == DeliveryStatus.FAILED:
            try:
                self.output.copy(result.final_text)
                text = "送达失败，已复制到剪贴板"
            except Exception:  # noqa: BLE001
                text = "送达失败"
            flash, kind, sound = f"❌ {text}", "error", "error"
        elif result.fallback:
            if status == DeliveryStatus.COPIED:
                flash = "整理失败，原文已复制到剪贴板"
            else:
                flash = "整理失败，已粘贴原文（未发送）"
            kind, sound = "warn", "error"
            notify_msg = result.error or flash
        elif status == DeliveryStatus.SENT:
            flash, kind, sound = "✅ 已发送", "ok", "done"
        elif status == DeliveryStatus.PASTED:
            flash = "✅ 已粘贴" + ("（终端中不自动发送）" if terminal_rule else "")
            kind, sound = "ok", "done"
        else:  # COPIED
            flash, kind, sound = "📋 已复制到剪贴板", "warn", "done"
        with self._lock:
            if job.id == self._job_id:
                self._set_flash(flash, kind)
        self._play(sound)
        if notify_msg is not None:
            self._notify("Distill", notify_msg)

    def _handle_job_error(self, job: _Job, exc: Exception) -> None:
        log.exception("处理任务出错")
        msg = f"处理失败：{exc}"
        self._history_update(job, status="error", error=str(exc))
        if not self._is_current(job):
            return
        flash = msg
        if job.raw:
            try:
                self.output.copy(job.raw)
                flash = f"{msg}（原文已复制到剪贴板）"
                msg = f"{msg}\n原文已复制到剪贴板"
            except Exception:  # noqa: BLE001
                log.exception("复制原文失败")
        with self._lock:
            if job.id == self._job_id:
                self._set_flash(flash, "error")
        self._play("error")
        self._notify("Distill 出错", msg)


def _peak_level(audio: Any) -> float:
    try:
        return float(max(abs(float(audio.max())), abs(float(audio.min())))) if len(audio) else 0.0
    except Exception:  # noqa: BLE001
        return 0.0


def _now_iso() -> str:
    return datetime.now().astimezone().isoformat(timespec="seconds")


def _global_auto_send(cfg: Any) -> bool:
    try:
        return bool(cfg.output.auto_send)
    except Exception:  # noqa: BLE001
        return True
