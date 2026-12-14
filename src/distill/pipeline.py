"""处理流水线：识别 → 规则清理 → 大模型整理（含兜底）。见 docs/design.md §7。"""

from __future__ import annotations

import logging
import threading
import time
from collections.abc import Callable
from typing import TYPE_CHECKING

from distill.cleanup import apply_replacements, has_word_chars, rule_clean, visible_len
from distill.interfaces import Cancelled, Mode, PipelineResult, Polisher, Transcriber

if TYPE_CHECKING:
    import numpy as np

    from distill.config import Config

log = logging.getLogger(__name__)

LOW_DENSITY_MSG = "识别到的内容太少，可能是背景声，未发送（原文已存入历史）"
NO_SOUND_MSG = "没有检测到声音：请检查麦克风权限（系统设置 → 隐私与安全性 → 麦克风）"


class Pipeline:
    def __init__(self, cfg: Config, transcriber: Transcriber | None, polisher: Polisher | None) -> None:
        self.cfg = cfg
        self.transcriber = transcriber
        self.polisher = polisher
        self.stt_name: str = getattr(transcriber, "name", "none") if transcriber is not None else "none"

    def process_audio(
        self,
        audio: np.ndarray,
        sample_rate: int,
        mode: Mode,
        cancel: threading.Event | None = None,
        on_transcript: Callable[[str], None] | None = None,
    ) -> PipelineResult:
        import numpy as np

        t0 = time.monotonic()
        mode = Mode(mode)
        n = int(len(audio))
        seconds = n / sample_rate if sample_rate else 0.0

        def empty(error: str, raw: str = "") -> PipelineResult:
            return PipelineResult(
                raw_text=raw,
                cleaned_text="",
                final_text="",
                mode=mode,
                used_llm=False,
                llm_model=None,
                fallback=False,
                error=error,
                audio_seconds=seconds,
                total_ms=int((time.monotonic() - t0) * 1000),
            )

        if seconds < self.cfg.audio.min_seconds:
            return empty("录音太短")
        peak = float(np.max(np.abs(audio))) if n else 0.0
        if peak < 1e-4:
            return empty(NO_SOUND_MSG)
        if self.transcriber is None:
            return empty("语音识别模型未就绪，请先运行 distill setup")

        t1 = time.monotonic()
        raw = (self.transcriber.transcribe(audio, sample_rate) or "").strip()
        stt_ms = int((time.monotonic() - t1) * 1000)
        log.info("识别完成：耗时 %d ms，%d 字，录音 %.1fs", stt_ms, visible_len(raw), seconds)
        if not has_word_chars(raw):
            r = empty("没有识别到语音内容" if not raw else "没有识别到有效内容", raw)
            r.stt_ms = stt_ms
            return r

        if on_transcript is not None:
            try:
                on_transcript(raw)
            except Exception:  # noqa: BLE001
                log.exception("on_transcript 回调异常")
        if cancel is not None and cancel.is_set():
            raise Cancelled()

        stt_cfg = self.cfg.stt
        min_cps = float(getattr(stt_cfg, "min_chars_per_second", 0.0))
        min_secs = float(getattr(stt_cfg, "density_check_min_seconds", 8.0))
        if min_cps > 0 and seconds >= min_secs and visible_len(raw) / seconds < min_cps:
            log.info(
                "内容密度过低，拒绝送达：%d 字 / %.1fs = %.2f 字/秒 < %.2f",
                visible_len(raw),
                seconds,
                visible_len(raw) / seconds,
                min_cps,
            )
            r = empty(LOW_DENSITY_MSG, raw)
            r.stt_ms = stt_ms
            return r

        res = self.process_text(raw, mode, cancel)
        res.audio_seconds = seconds
        res.stt_ms = stt_ms
        res.total_ms = int((time.monotonic() - t0) * 1000)
        log.info(
            "处理完成：大模型 %s %d ms，总计 %d ms%s",
            res.llm_model or "未使用",
            res.llm_ms,
            res.total_ms,
            "（已退回规则清理）" if res.fallback else "",
        )
        return res

    def process_text(self, text: str, mode: Mode, cancel: threading.Event | None = None) -> PipelineResult:
        t0 = time.monotonic()
        mode = Mode(mode)
        cfg = self.cfg
        cleaned = apply_replacements(rule_clean(text), cfg.dictionary.replace)
        if not has_word_chars(cleaned):
            return PipelineResult(
                raw_text=text,
                cleaned_text="",
                final_text="",
                mode=mode,
                used_llm=False,
                llm_model=None,
                fallback=False,
                error="没有识别到有效内容",
                total_ms=int((time.monotonic() - t0) * 1000),
            )
        final = cleaned
        used_llm = False
        fallback = False
        error: str | None = None
        llm_ms = 0
        model: str | None = None

        skip = (
            mode is Mode.RAW
            or not cfg.llm.enabled
            or self.polisher is None
            or visible_len(cleaned) < cfg.llm.min_chars
        )
        if not skip:
            assert self.polisher is not None
            model = getattr(self.polisher, "model_name", None)
            t1 = time.monotonic()
            try:
                out = self.polisher.polish(cleaned, mode, cancel)
                final = out
                used_llm = True
            except Cancelled:
                raise
            except Exception as e:  # noqa: BLE001
                log.warning("大模型整理失败，退回规则清理结果：%s", e)
                fallback = True
                error = f"整理失败：{e}"
                final = cleaned
            llm_ms = int((time.monotonic() - t1) * 1000)

        final = apply_replacements(final, cfg.dictionary.replace)
        return PipelineResult(
            raw_text=text,
            cleaned_text=cleaned,
            final_text=final,
            mode=mode,
            used_llm=used_llm,
            llm_model=model if used_llm or fallback else None,
            fallback=fallback,
            error=error,
            llm_ms=llm_ms,
            total_ms=int((time.monotonic() - t0) * 1000),
        )
