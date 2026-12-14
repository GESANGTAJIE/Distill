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


def _seg(text="你好", lang="zh", event="speech", rms=0.1, seconds=2.0):
    from distill.stt.sensevoice import Segment

    return Segment(text=text, lang=lang, event=event, rms=rms, seconds=seconds)


def _fake_transcriber(decoded, vad_segs=None, **kw):
    kw.setdefault("drop_bgm", True)  # 这些用例验证 BGM 过滤，显式开启（生产默认已关闭）
    t = SenseVoiceTranscriber("/x", **kw)
    t.load = lambda: None
    t.vad_model = Path(__file__)  # 存在的文件，充当 VAD 模型
    t._vad_segments = lambda a: vad_segs if vad_segs is not None else [a]
    t._decode = lambda chunks: decoded
    return t


def _audio(seconds=3.0):
    return (0.1 * np.ones(int(16000 * seconds))).astype(np.float32)


def test_select_quiet_dropped():
    from distill.stt.sensevoice import select_segments

    loud, far = _seg("近处", rms=0.1), _seg("远处", rms=0.005)  # -26 dB
    kept, dropped = select_segments([loud, far], min_relative_level_db=-20)
    assert kept == [loud] and [(g.text, r) for g, r in dropped] == [("远处", "quiet")]


def test_select_quiet_needs_two_segments_and_can_be_off():
    from distill.stt.sensevoice import select_segments

    only = _seg(rms=0.0001)
    assert select_segments([only], min_relative_level_db=-20)[0] == [only]
    loud, far = _seg(rms=0.1), _seg(rms=0.001)
    assert len(select_segments([loud, far], min_relative_level_db=0)[0]) == 2


def test_select_bgm_dropped_and_switch():
    from distill.stt.sensevoice import select_segments

    bgm = _seg("歌词", event="bgm")
    assert select_segments([bgm], drop_bgm=True)[1][0][1] == "bgm"
    assert select_segments([bgm], drop_bgm=False)[0] == [bgm]


def test_select_language_rules():
    from distill.stt.sensevoice import select_segments

    allowed = ("zh", "en", "yue")
    ja = _seg("ど是た", lang="ja")
    assert select_segments([ja], allowed_languages=allowed)[1][0][1] == "language"
    # 非 auto：不按语言过滤
    assert select_segments([ja], language="zh", allowed_languages=allowed)[0] == [ja]
    # 空 / 未知语言保留；空列表不过滤；混合标签只要有一个允许就保留
    for lang in ("", "unknown", "nospeech"):
        assert select_segments([_seg(lang=lang)], allowed_languages=allowed)[0]
    assert select_segments([ja], allowed_languages=())[0] == [ja]
    assert select_segments([_seg(lang="zh/en")], allowed_languages=allowed)[0]
    assert select_segments([_seg(lang="JA")], allowed_languages=allowed)[1]


def test_select_order_quiet_before_bgm_before_language():
    from distill.stt.sensevoice import select_segments

    loud = _seg(rms=0.1)
    g = _seg(event="bgm", lang="ja", rms=0.001)
    assert select_segments([loud, g], allowed_languages=("zh",), min_relative_level_db=-20)[1][0][1] == "quiet"
    g2 = _seg(event="bgm", lang="ja", rms=0.1)
    assert select_segments([loud, g2], drop_bgm=True, allowed_languages=("zh",), min_relative_level_db=-20)[1][0][1] == "bgm"


def test_norm_tag():
    from distill.stt.sensevoice import _norm_tag

    assert _norm_tag("<|BGM|>") == "bgm" and _norm_tag("<|zh|>") == "zh" and _norm_tag(None) == ""


def test_transcribe_drops_and_logs(caplog):
    caplog.set_level("INFO", logger="distill.stt")
    decoded = [_seg("你好世界", rms=0.1), _seg("歌词", event="bgm", rms=0.1), _seg("どれ", lang="ja", rms=0.1)]
    t = _fake_transcriber(decoded, vad_segs=[_audio(1)] * 3)
    assert t.transcribe(_audio(4), 16000) == "你好世界"
    msgs = [r.getMessage() for r in caplog.records]
    assert any("共 3" in m and "保留 1" in m and "丢弃 2" in m for m in msgs)
    assert any("原因=bgm" in m and "歌词" in m for m in msgs)
    assert any("原因=language" in m and "语言=ja" in m for m in msgs)


def test_transcribe_all_dropped_returns_empty():
    t = _fake_transcriber([_seg("歌词", event="bgm")])
    assert t.transcribe(_audio(), 16000) == ""


def test_transcribe_without_vad_still_filters_bgm_and_language():
    t = SenseVoiceTranscriber("/x", drop_bgm=True)  # 没有 VAD 模型：整段识别
    t.load = lambda: None
    t._decode = lambda chunks: [_seg("歌词", event="bgm")]
    assert t.transcribe(_audio(), 16000) == ""
    t._decode = lambda chunks: [_seg("ok text", lang="en")]
    assert t.transcribe(_audio(), 16000) == "ok text"


def test_vad_always_off_uses_whole_audio_for_short():
    called = []
    t = _fake_transcriber([_seg("整段")], vad_always=False)
    t._vad_segments = lambda a: called.append(1) or [a]
    assert t.transcribe(_audio(3), 16000) == "整段"
    assert not called


def test_vad_no_segments_returns_empty():
    t = _fake_transcriber([], vad_segs=[])
    assert t.transcribe(_audio(), 16000) == ""


def test_make_transcriber_wires_filter_keys(tmp_path):
    from types import SimpleNamespace

    from distill.stt import make_transcriber

    root = tmp_path / "models"
    (root / "sensevoice").mkdir(parents=True)
    for f in ("model.int8.onnx", "tokens.txt"):
        (root / "sensevoice" / f).write_text("x")
    cfg = SimpleNamespace(
        engine="sensevoice",
        language="auto",
        num_threads=2,
        vad_always=False,
        drop_bgm=False,
        allowed_languages=["zh"],
        min_relative_level_db=-12,
    )
    t = make_transcriber(cfg, root)
    assert (t.vad_always, t.drop_bgm, t.allowed_languages, t.min_relative_level_db) == (
        False,
        False,
        ("zh",),
        -12.0,
    )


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


@pytest.mark.integration
@needs_models
def test_real_result_fields_and_speech_not_dropped(tr):
    """真实模型：结果对象有 lang / event 字段；普通语音样例不被过滤掉。"""
    tr.load()
    for name, lang in [("zh.wav", "zh"), ("en.wav", "en"), ("yue.wav", "yue")]:
        a, sr = wav(name)
        segs = tr._decode([a])
        assert segs[0].lang == lang and segs[0].event == "speech" and segs[0].text
        assert tr.transcribe(a, sr).strip(), f"{name} 被误丢"


@pytest.mark.integration
@pytest.mark.skipif(not HAVE_VAD, reason="VAD 模型未安装")
def test_vad_always_keeps_normal_speech(tr):
    assert tr.vad_always
    for name in ("zh.wav", "en.wav"):
        a, sr = wav(name)
        assert tr.transcribe(a, sr).strip(), f"{name} 经 VAD 后被丢空"
