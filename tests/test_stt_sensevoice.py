import os
import time
from pathlib import Path

import numpy as np
import pytest

from distill.audio.utils import read_wav
from distill.interfaces import Transcriber
from distill.stt import models
from distill.stt.sensevoice import SenseVoiceTranscriber, join_segments
from distill.stt.whisper_mlx import MlxWhisperTranscriber


def test_join_segments():
    assert join_segments(["你好。", "今天天气不错。"]) == "你好。今天天气不错。"
    assert join_segments(["hello world", "this is a test"]) == "hello world this is a test"
    assert join_segments(["用 Python", "写代码"]) == "用 Python写代码"
    assert join_segments(["", "  ", "ok"]) == "ok"


def test_protocols():
    assert isinstance(SenseVoiceTranscriber("/x"), Transcriber)
    assert isinstance(MlxWhisperTranscriber("m"), Transcriber)


def test_short_audio_returns_empty_without_loading():
    t = SenseVoiceTranscriber("/nonexistent")
    t.load = lambda: None
    assert t.transcribe(np.zeros(100, dtype=np.float32), 16000) == ""


def test_whisper_missing_dependency_message():
    with pytest.raises(RuntimeError, match="mlx-whisper"):
        MlxWhisperTranscriber("m").load()


# ---------------- integration ----------------

ROOT = Path(os.environ.get("DISTILL_HOME", "")) / "models" if os.environ.get("DISTILL_HOME") else None
HAVE = ROOT is not None and models.is_installed("sensevoice", ROOT)
HAVE_VAD = HAVE and models.is_installed("silero_vad", ROOT)
needs_models = pytest.mark.skipif(not HAVE, reason="SenseVoice 模型未安装（设置 DISTILL_HOME）")


@pytest.fixture(scope="module")
def tr():
    return SenseVoiceTranscriber(
        models.model_path("sensevoice", ROOT),
        num_threads=4,
        vad_model=models.model_path("silero_vad", ROOT) if HAVE_VAD else None,
    )


def wav(name):
    return read_wav(models.model_path("sensevoice", ROOT) / "test_wavs" / name)


@pytest.mark.integration
@needs_models
def test_transcribe_zh(tr):
    a, sr = wav("zh.wav")
    t0 = time.perf_counter()
    text = tr.transcribe(a, sr)
    dt = time.perf_counter() - t0
    print(f"\nzh {a.size / sr:.1f}s -> {dt * 1000:.0f} ms: {text}")
    assert "开" in text and any("一" <= c <= "鿿" for c in text)


@pytest.mark.integration
@needs_models
def test_transcribe_en(tr):
    a, sr = wav("en.wav")
    t0 = time.perf_counter()
    text = tr.transcribe(a, sr).lower()
    print(f"\nen {a.size / sr:.1f}s -> {(time.perf_counter() - t0) * 1000:.0f} ms: {text}")
    assert "tribal" in text or "wealth" in text or "the" in text


@pytest.mark.integration
@needs_models
def test_transcribe_resamples_input(tr):
    from distill.audio.utils import resample

    a, sr = wav("zh.wav")
    up = resample(a, sr, 48000)
    assert tr.transcribe(up, 48000) == tr.transcribe(a, sr) or len(tr.transcribe(up, 48000)) > 3


@pytest.mark.integration
@needs_models
def test_silence_returns_empty(tr):
    assert tr.transcribe(np.zeros(32000, dtype=np.float32), 16000).strip() == ""


@pytest.mark.integration
@pytest.mark.skipif(not HAVE_VAD, reason="VAD 模型未安装")
def test_long_audio_vad_path(tr):
    zh, sr = wav("zh.wav")
    en, _ = wav("en.wav")
    gap = np.zeros(int(1.0 * sr), dtype=np.float32)
    parts = []
    for _ in range(3):
        parts += [zh, gap, en, gap]
    audio = np.concatenate(parts)
    assert audio.size / sr > 20
    expect_zh = tr.transcribe(zh, sr)
    t0 = time.perf_counter()
    text = tr.transcribe(audio, sr)
    dt = time.perf_counter() - t0
    print(f"\nlong {audio.size / sr:.1f}s -> {dt * 1000:.0f} ms: {text}")
    assert text.count("时间早上9点") >= 3
    assert text.lower().count("tribal") >= 3
    assert len(text) > 3 * len(expect_zh)
