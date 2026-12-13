from __future__ import annotations

import numpy as np
import pytest

from distill import doctor, paths
from distill.doctor import run_doctor


def fake_models(root=None):
    root = root or paths.models_dir()
    sv = root / "sensevoice"
    sv.mkdir(parents=True)
    (sv / "model.int8.onnx").write_bytes(b"x" * 2048)
    (sv / "tokens.txt").write_text("a", encoding="utf-8")
    (root / "silero_vad.onnx").write_bytes(b"v" * 64)


@pytest.fixture
def offline(monkeypatch):
    """让探测其他后端的步骤找不到任何服务。"""
    from distill.llm import detect

    monkeypatch.setattr(detect, "_CANDIDATES", [("ollama", "http://127.0.0.1:9")])


def test_quick_on_linux_never_crashes(cfg, offline, capsys):
    rc = run_doctor(cfg, quick=True)
    out = capsys.readouterr().out
    for title in ("1 系统", "2 依赖", "3 配置", "4 权限", "5 麦克风", "6 语音模型", "7 本地大模型", "8 总结"):
        assert f"【{title}】" in out
    if not doctor.IS_MAC:
        assert "非 macOS，跳过" in out
    assert rc == 1  # 没有语音模型、没有大模型服务
    assert "uv run distill setup" in out


def test_all_good_exit_zero(cfg, llm_server, offline, capsys, monkeypatch):
    fake_models()
    cfg.llm.base_url = llm_server.url
    cfg.llm.model = "qwen2.5:7b"
    monkeypatch.setattr(doctor, "check_permissions", lambda r: r.warn("跳过"))
    monkeypatch.setattr(doctor, "check_dependencies", lambda r: r.ok("deps"))
    monkeypatch.setattr(doctor, "check_microphone", lambda r, c, m: r.ok("mic"))
    rc = run_doctor(cfg, quick=True)
    out = capsys.readouterr().out
    assert rc == 0, out
    assert "SenseVoice-Small int8" in out and "已安装" in out
    assert "模型 qwen2.5:7b 存在" in out
    assert "跳过试生成" in out


def test_model_missing_on_server(cfg, llm_server, offline, capsys):
    cfg.llm.base_url = llm_server.url
    cfg.llm.model = "qwen9:1b"
    rc = run_doctor(cfg, quick=True)
    out = capsys.readouterr().out
    assert rc == 1 and "服务里没有模型 qwen9:1b" in out


def test_full_runs_one_token_generation(cfg, llm_server, offline, capsys):
    cfg.llm.base_url = llm_server.url
    cfg.llm.model = "qwen2.5:7b"
    run_doctor(cfg, quick=False)
    out = capsys.readouterr().out
    assert "生成 1 个 token" in out
    assert any(r["path"] == "/api/chat" for r in llm_server.requests)


def test_section_exception_is_isolated(cfg, offline, capsys, monkeypatch):
    def boom(r):
        raise RuntimeError("炸了")

    monkeypatch.setattr(doctor, "check_dependencies", boom)
    rc = run_doctor(cfg, quick=True)
    out = capsys.readouterr().out
    assert rc == 1
    assert "这一项自检本身出错了：RuntimeError: 炸了" in out
    assert "【8 总结】" in out and "【7 本地大模型】" in out


def test_config_warnings_shown(cfg, offline, capsys):
    cfg.warnings.append("配置项 x.y 非法")
    run_doctor(cfg, quick=True)
    assert "配置项 x.y 非法" in capsys.readouterr().out


def test_mic_silence_is_permission_problem(cfg, monkeypatch, capsys):
    from distill.audio import recorder

    monkeypatch.setattr(
        recorder,
        "list_input_devices",
        lambda: [{"index": 0, "name": "Fake Mic", "default_samplerate": 48000.0, "is_default": True}],
    )
    monkeypatch.setattr(recorder, "record_seconds", lambda s, d=None: (np.zeros(16000, np.float32), 16000))
    r = doctor.Report()
    doctor.check_microphone(r, cfg, mic=True)
    out = capsys.readouterr().out
    assert r.fail_n == 1 and "权限" in out and "Fake Mic" in out


def test_mic_ok(cfg, monkeypatch, capsys):
    from distill.audio import recorder

    monkeypatch.setattr(
        recorder,
        "list_input_devices",
        lambda: [{"index": 0, "name": "Fake Mic", "default_samplerate": 48000.0, "is_default": True}],
    )
    sig = (0.3 * np.sin(np.arange(16000) / 10)).astype(np.float32)
    monkeypatch.setattr(recorder, "record_seconds", lambda s, d=None: (sig, 16000))
    r = doctor.Report()
    doctor.check_microphone(r, cfg, mic=True)
    assert r.fail_n == 0 and "录音正常" in capsys.readouterr().out


def test_report_counts():
    r = doctor.Report()
    r.ok("a")
    r.warn("b", "fix b")
    r.fail("c", "fix c")
    assert (r.ok_n, r.warn_n, r.fail_n) == (1, 1, 1)
    assert r.fixes == ["fix c"]
