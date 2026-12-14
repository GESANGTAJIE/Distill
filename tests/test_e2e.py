"""端到端测试：真实 SenseVoice + 假大模型服务。

集成测试需要已下载的模型：DISTILL_HOME 指向含 models/ 的目录（测试会把它链接进临时数据目录）。
"""

from __future__ import annotations

import os
from types import SimpleNamespace

import pytest

from distill import paths
from distill.audio.utils import read_wav
from distill.cli import main
from distill.config import load_config
from distill.interfaces import AppInfo, DeliveryStatus, Mode
from distill.llm.client import make_client
from distill.llm.polisher import LLMPolisher
from distill.stt import make_transcriber, models

REAL_HOME = os.environ.get("DISTILL_HOME", "")
REAL_MODELS = (REAL_HOME and os.path.join(REAL_HOME, "models")) or None
HAVE = bool(REAL_MODELS) and models.is_installed("sensevoice", REAL_MODELS)
needs_models = pytest.mark.skipif(not HAVE, reason="需要已下载的 SenseVoice（设置 DISTILL_HOME）")

POLISHED = "开饭时间：早上9点至下午5点。"


@pytest.fixture
def real_models(distill_home):
    """把真实模型目录链接进（临时的）数据目录。"""
    distill_home.mkdir(parents=True, exist_ok=True)
    os.symlink(REAL_MODELS, paths.models_dir(), target_is_directory=True)
    return paths.models_dir()


@pytest.fixture
def zh_wav(real_models):
    return models.model_path("sensevoice", real_models) / "test_wavs" / "zh.wav"


@pytest.fixture
def fake_llm_cfg(cfg, llm_server):
    llm_server.chunks = [POLISHED[:6], POLISHED[6:]]
    cfg.llm.base_url = llm_server.url
    cfg.llm.model = "qwen2.5:7b"
    cfg.update("llm.base_url", llm_server.url)
    cfg.update("llm.model", "qwen2.5:7b")
    return cfg


@pytest.mark.integration
@needs_models
def test_cli_transcribe_polish(fake_llm_cfg, llm_server, zh_wav, capsys):
    rc = main(["transcribe", str(zh_wav), "--polish"])
    cap = capsys.readouterr()
    assert rc == 0, cap.err
    assert cap.out.strip() == POLISHED
    assert "识别" in cap.err and "整理" in cap.err and "qwen2.5:7b" in cap.err
    sent = llm_server.requests[0]["body"]["messages"]
    assert "开饭时间早上9点至下午5点" in sent[-1]["content"].replace("：", "").replace("，", "")


@pytest.mark.integration
@needs_models
def test_real_stt_with_llm_polisher(fake_llm_cfg, llm_server, zh_wav, real_models):
    from distill.pipeline import Pipeline

    cfg = fake_llm_cfg
    cfg.hotkey.mode = "hold"  # 本用例走「按住 1 秒」路径
    audio, sr = read_wav(zh_wav)
    stt = make_transcriber(cfg.stt, real_models)
    pol = LLMPolisher(make_client(cfg.llm), cfg)
    got = []
    res = Pipeline(cfg, stt, pol).process_audio(audio, sr, Mode.PYRAMID, on_transcript=got.append)
    assert got and "开饭" in got[0]
    assert res.final_text == POLISHED
    assert res.used_llm and not res.fallback and res.error is None
    assert res.stt_ms > 0 and res.total_ms >= res.stt_ms


class _Recorder:
    def __init__(self, audio, sr):
        self.audio, self.sr = audio, sr
        self.level = 0.2
        self.elapsed = 0.0

    def start(self):
        pass

    def stop(self):
        return self.audio, self.sr

    def cancel(self):
        pass


class _Output:
    def __init__(self):
        self.delivered = []

    def frontmost_app(self):
        return AppInfo("Chat", "com.example.chat", 1)

    def deliver(self, text, *, target, auto_send, send_key):
        self.delivered.append(SimpleNamespace(text=text, auto_send=auto_send, target=target))
        return DeliveryStatus.SENT if auto_send else DeliveryStatus.PASTED

    def copy(self, text):
        pass


class _Feedback:
    def play(self, sound):
        pass

    def notify(self, title, message):
        pass


@pytest.mark.integration
@needs_models
def test_controller_real_pipeline_delivers_and_saves_history(fake_llm_cfg, zh_wav, real_models):
    from distill.controller import Controller
    from distill.history import HistoryStore
    from distill.pipeline import Pipeline

    cfg = fake_llm_cfg
    cfg.hotkey.mode = "hold"  # 本用例走「按住 1 秒」路径
    audio, sr = read_wav(zh_wav)
    pipe = Pipeline(cfg, make_transcriber(cfg.stt, real_models), LLMPolisher(make_client(cfg.llm), cfg))
    out = _Output()
    history = HistoryStore(paths.history_db_path())
    clock = SimpleNamespace(t=100.0)
    ctl = Controller(
        cfg, _Recorder(audio, sr), pipe, out, _Feedback(), history=history, clock=lambda: clock.t, sync=True
    )
    try:
        ctl.post("trigger_down", 100.0)
        ctl.post("trigger_up", 101.0)  # 按住 1 s = 按住说话 → 结束并处理
        assert [d.text for d in out.delivered] == [POLISHED]
        assert out.delivered[0].auto_send is True
        rows = history.recent(5)
        assert len(rows) == 1
        r = rows[0]
        assert r.status == "sent" and r.final_text == POLISHED
        assert "开饭" in r.raw_text and r.llm_model == "qwen2.5:7b" and r.stt_engine == "sensevoice"
        assert r.app_bundle_id == "com.example.chat"
    finally:
        history.close()


# ---------------- 非集成：doctor / setup 的端到端
def test_cli_doctor_quick_runs(cfg, capsys, monkeypatch):
    from distill.llm import detect

    monkeypatch.setattr(detect, "_CANDIDATES", [("ollama", "http://127.0.0.1:9")])
    rc = main(["doctor", "--quick"])
    out = capsys.readouterr().out
    assert rc in (0, 1)
    assert "【1 系统】" in out and "【8 总结】" in out


def test_cli_setup_with_models_and_fake_backend(cfg, llm_server, monkeypatch, capsys):
    from distill.llm import detect

    root = paths.models_dir()
    (root / "sensevoice").mkdir(parents=True)
    (root / "sensevoice" / "model.int8.onnx").write_bytes(b"x")
    (root / "sensevoice" / "tokens.txt").write_text("a", encoding="utf-8")
    (root / "silero_vad.onnx").write_bytes(b"v")
    monkeypatch.setattr(detect, "_CANDIDATES", [("openai", llm_server.url)])
    monkeypatch.setattr(
        models, "download", lambda *a, **k: (_ for _ in ()).throw(AssertionError("不应下载"))
    )
    cfg.update("llm.base_url", "http://127.0.0.1:9")
    assert main(["setup", "--yes"]) == 0
    fresh = load_config()
    assert fresh.llm.model == "qwen2.5:7b" and fresh.llm.backend == "openai"
    assert fresh.llm.base_url == llm_server.url
