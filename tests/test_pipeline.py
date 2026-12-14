from __future__ import annotations

import threading

import numpy as np
import pytest

from distill.interfaces import Cancelled, Mode
from distill.llm.polisher import PolishError
from distill.pipeline import Pipeline

SR = 16000


def tone(seconds: float = 1.0, amp: float = 0.3) -> np.ndarray:
    t = np.arange(int(seconds * SR)) / SR
    return (amp * np.sin(2 * np.pi * 220 * t)).astype(np.float32)


class FakeSTT:
    name = "fake"

    def __init__(self, text="嗯，我看过了这个方案没问题可以推进"):
        self.text = text
        self.calls = 0

    def load(self):
        pass

    def transcribe(self, audio, sample_rate):
        self.calls += 1
        return self.text


class FakePolisher:
    model_name = "fake-llm"

    def __init__(self, result=None, exc=None):
        self.result = result
        self.exc = exc
        self.calls: list[tuple[str, Mode]] = []

    def polish(self, text, mode, cancel=None):
        self.calls.append((text, mode))
        if self.exc:
            raise self.exc
        return self.result if self.result is not None else text + "。"

    def warmup(self):
        pass


def test_too_short(cfg):
    stt = FakeSTT()
    res = Pipeline(cfg, stt, None).process_audio(tone(0.2), SR, Mode.PYRAMID)
    assert res.final_text == "" and res.error == "录音太短"
    assert stt.calls == 0


def test_silence(cfg):
    stt = FakeSTT()
    res = Pipeline(cfg, stt, None).process_audio(np.zeros(SR, dtype=np.float32), SR, Mode.PYRAMID)
    assert res.final_text == "" and "没有检测到声音" in res.error
    assert stt.calls == 0


def test_empty_transcript(cfg):
    res = Pipeline(cfg, FakeSTT("  "), None).process_audio(tone(), SR, Mode.PYRAMID)
    assert res.final_text == "" and res.error == "没有识别到语音内容"
    assert res.audio_seconds == pytest.approx(1.0)


def test_happy_path_with_callback(cfg):
    got = []
    pol = FakePolisher(result="我看过了，方案没问题，可以推进。")
    pipe = Pipeline(cfg, FakeSTT(), pol)
    res = pipe.process_audio(tone(), SR, Mode.PYRAMID, on_transcript=got.append)
    assert got == ["嗯，我看过了这个方案没问题可以推进"]
    assert res.raw_text == got[0]
    assert res.cleaned_text == "我看过了这个方案没问题可以推进"
    assert pol.calls == [(res.cleaned_text, Mode.PYRAMID)]
    assert res.final_text == "我看过了，方案没问题，可以推进。"
    assert res.used_llm and res.llm_model == "fake-llm" and not res.fallback and res.error is None
    assert res.total_ms >= res.stt_ms >= 0
    assert pipe.stt_name == "fake"


def test_on_transcript_exception_ignored(cfg):
    def boom(_):
        raise RuntimeError("x")

    res = Pipeline(cfg, FakeSTT(), FakePolisher()).process_audio(tone(), SR, Mode.CLEAN, on_transcript=boom)
    assert res.final_text


def test_cancel_after_transcript(cfg):
    ev = threading.Event()
    pol = FakePolisher()
    with pytest.raises(Cancelled):
        Pipeline(cfg, FakeSTT(), pol).process_audio(
            tone(), SR, Mode.PYRAMID, cancel=ev, on_transcript=lambda _t: ev.set()
        )
    assert pol.calls == []


def test_short_text_skips_llm(cfg):
    pol = FakePolisher()
    res = Pipeline(cfg, FakeSTT("好的"), pol).process_audio(tone(), SR, Mode.PYRAMID)
    assert pol.calls == [] and not res.used_llm and res.final_text == "好的"
    assert res.fallback is False and res.llm_model is None


@pytest.mark.parametrize("which", ["raw", "disabled", "none"])
def test_skip_conditions(cfg, which):
    pol = FakePolisher()
    mode = Mode.PYRAMID
    if which == "raw":
        mode = Mode.RAW
    if which == "disabled":
        cfg.llm.enabled = False
    pipe = Pipeline(cfg, None, None if which == "none" else pol)
    res = pipe.process_text("这是一段足够长的话用来测试跳过大模型", mode)
    assert pol.calls == []
    assert res.final_text == "这是一段足够长的话用来测试跳过大模型" and not res.used_llm
    assert pipe.stt_name == "none"


def test_replacements_applied_before_and_after(cfg):
    pol = FakePolisher(result="问克劳德这个问题可以吗，我想知道")
    res = Pipeline(cfg, None, pol).process_text("我想问克劳德这个问题可以吗我想知道", Mode.PYRAMID)
    assert pol.calls[0][0] == "我想问Claude这个问题可以吗我想知道"
    assert res.final_text == "问Claude这个问题可以吗，我想知道"


@pytest.mark.parametrize(
    "exc", [PolishError("输出比原文长太多，疑似在回答而不是整理"), RuntimeError("连不上")]
)
def test_fallback_on_error(cfg, exc):
    res = Pipeline(cfg, None, FakePolisher(exc=exc)).process_text(
        "这是一段足够长的话用来测试兜底", Mode.PYRAMID
    )
    assert res.fallback is True and res.used_llm is False
    assert res.final_text == "这是一段足够长的话用来测试兜底"
    assert res.error == f"整理失败：{exc}"
    assert res.llm_model == "fake-llm"


def test_cancelled_propagates(cfg):
    with pytest.raises(Cancelled):
        Pipeline(cfg, None, FakePolisher(exc=Cancelled())).process_text(
            "这是一段足够长的话用来测试取消", Mode.CLEAN
        )


def test_fallback_with_real_guard(cfg, llm_server):
    """端到端：真实 Polisher + 假服务返回可疑长输出 → 退回原文。"""
    from distill.llm.client import OllamaClient
    from distill.llm.polisher import LLMPolisher

    llm_server.chunks = ["注意力机制" * 100]
    pol = LLMPolisher(OllamaClient(llm_server.url, "qwen2.5:7b", timeout=5), cfg)
    text = "你帮我解释一下注意力机制是怎么算的"
    res = Pipeline(cfg, None, pol).process_text(text, Mode.PYRAMID)
    assert res.fallback and res.final_text == text and "太多" in res.error


@pytest.mark.parametrize("junk", ["。", "，。！", "...", " . ", "嗯，。"])
def test_punctuation_only_transcript_is_empty(cfg, junk):
    pol = FakePolisher()
    res = Pipeline(cfg, FakeSTT(junk), pol).process_audio(tone(), SR, Mode.PYRAMID)
    assert res.final_text == "" and res.error == "没有识别到有效内容"
    assert pol.calls == []


def test_punctuation_only_after_cleaning_text(cfg):
    pol = FakePolisher()
    res = Pipeline(cfg, None, pol).process_text("嗯，。", Mode.PYRAMID)
    assert res.final_text == "" and res.error == "没有识别到有效内容" and not res.used_llm
    assert pol.calls == []
    assert Pipeline(cfg, None, None).process_text("？！", Mode.RAW).final_text == ""


# ---------------- 内容密度守卫（计划 0002 D4） ----------------


def test_density_guard_rejects_but_keeps_transcript(cfg, caplog):
    caplog.set_level("INFO", logger="distill.pipeline")
    stt = FakeSTT("只恨一")  # 29 秒 3 字 ≈ 0.1 字/秒
    pol = FakePolisher()
    got = []
    res = Pipeline(cfg, stt, pol).process_audio(tone(29), SR, Mode.PYRAMID, on_transcript=got.append)
    assert res.final_text == ""
    assert res.error == "识别到的内容太少，可能是背景声，未发送（原文已存入历史）"
    assert res.raw_text == "只恨一" and got == ["只恨一"]
    assert pol.calls == []
    assert any("内容密度过低" in r.getMessage() for r in caplog.records)


def test_density_guard_not_applied_below_min_seconds(cfg):
    res = Pipeline(cfg, FakeSTT("好"), None).process_audio(tone(7), SR, Mode.RAW)
    assert res.final_text == "好" and res.error is None


def test_density_guard_normal_speech_passes(cfg):
    text = "这是一段正常语速的话" * 4  # 40 字 / 12 秒
    res = Pipeline(cfg, FakeSTT(text), None).process_audio(tone(12), SR, Mode.RAW)
    assert res.final_text and res.error is None


def test_density_guard_can_be_disabled(cfg):
    cfg.stt.min_chars_per_second = 0
    res = Pipeline(cfg, FakeSTT("只恨一"), None).process_audio(tone(29), SR, Mode.RAW)
    assert res.final_text == "只恨一"


def test_pipeline_logs_timings(cfg, caplog):
    caplog.set_level("INFO", logger="distill.pipeline")
    Pipeline(cfg, FakeSTT(), FakePolisher()).process_audio(tone(2), SR, Mode.PYRAMID)
    msgs = [r.getMessage() for r in caplog.records]
    assert any("识别完成" in m and "ms" in m for m in msgs)
    assert any("处理完成" in m and "fake-llm" in m for m in msgs)
