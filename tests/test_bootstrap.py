from __future__ import annotations

import pytest

from distill import bootstrap, paths
from distill.config import load_config
from distill.llm import detect
from distill.stt import models
from distill.stt.models import ModelDownloadError


def install_fake_models():
    root = paths.models_dir()
    (root / "sensevoice").mkdir(parents=True)
    (root / "sensevoice" / "model.int8.onnx").write_bytes(b"x")
    (root / "sensevoice" / "tokens.txt").write_text("a", encoding="utf-8")
    (root / "silero_vad.onnx").write_bytes(b"v")


@pytest.fixture
def no_download(monkeypatch):
    def boom(*a, **k):
        raise AssertionError("不应该下载")

    monkeypatch.setattr(models, "download", boom)


def test_models_present_no_download_and_model_written(cfg, llm_server, no_download, monkeypatch, capsys):
    install_fake_models()
    cfg.llm.backend = "ollama"
    cfg.llm.base_url = "http://127.0.0.1:9"  # 配置的后端连不上
    monkeypatch.setattr(detect, "_CANDIDATES", [("openai", llm_server.url)])
    assert bootstrap.run_setup(cfg, yes=True) == 0
    out = capsys.readouterr().out
    assert "已安装，跳过下载" in out
    # 写入内存与磁盘
    assert cfg.llm.model == "qwen2.5:7b" and cfg.llm.backend == "openai"
    fresh = load_config(cfg.path)
    assert fresh.llm.model == "qwen2.5:7b" and fresh.llm.base_url == llm_server.url
    assert "uv run distill polish" in out


def test_existing_valid_model_kept(cfg, llm_server, no_download, capsys):
    install_fake_models()
    llm_server.models = ["qwen2.5:7b", "qwen3:8b"]
    cfg.llm.base_url = llm_server.url
    cfg.llm.model = "qwen2.5:7b"
    assert bootstrap.run_setup(cfg) == 0
    assert cfg.llm.model == "qwen2.5:7b"
    assert "沿用配置" in capsys.readouterr().out


def test_model_missing_on_backend_is_replaced(cfg, llm_server, no_download, monkeypatch):
    install_fake_models()
    cfg.llm.base_url = llm_server.url
    cfg.llm.model = "gone:7b"
    monkeypatch.setattr(detect, "_CANDIDATES", [("ollama", llm_server.url)])
    assert bootstrap.run_setup(cfg) == 0
    assert cfg.llm.model == "qwen2.5:7b"


def test_no_llm_is_not_an_error(cfg, no_download, monkeypatch, capsys):
    install_fake_models()
    cfg.llm.base_url = "http://127.0.0.1:9"
    monkeypatch.setattr(detect, "_CANDIDATES", [("ollama", "http://127.0.0.1:9")])
    assert bootstrap.run_setup(cfg) == 0
    out = capsys.readouterr().out
    assert "没有探测到运行中的服务" in out and "ollama list" in out


def test_download_failure_prints_hints_and_returns_nonzero(cfg, monkeypatch, capsys):
    def fail(name, root, progress=None, proxy=None):
        raise ModelDownloadError("下载失败：连接超时")

    monkeypatch.setattr(models, "download", fail)
    monkeypatch.setattr(detect, "_CANDIDATES", [])
    assert bootstrap.run_setup(cfg) == 1
    out = capsys.readouterr().out
    assert "github.com/k2-fsa/sherpa-onnx" in out and "DISTILL_GITHUB_PROXY" in out


def test_vad_failure_alone_is_not_fatal(cfg, monkeypatch, capsys):
    install_fake_models()
    (paths.models_dir() / "silero_vad.onnx").unlink()

    def fail(name, root, progress=None, proxy=None):
        raise ModelDownloadError("x")

    monkeypatch.setattr(models, "download", fail)
    monkeypatch.setattr(detect, "_CANDIDATES", [])
    assert bootstrap.run_setup(cfg) == 0


def test_download_called_with_proxy_and_progress(cfg, monkeypatch, capsys):
    calls = []

    def fake(name, root, progress=None, proxy=None):
        calls.append((name, proxy))
        progress(50, 100)
        progress(100, 100)
        if name == "sensevoice":
            d = root / "sensevoice"
            d.mkdir(parents=True)
            (d / "model.int8.onnx").write_bytes(b"x")
            (d / "tokens.txt").write_text("a", encoding="utf-8")
        else:
            (root / "silero_vad.onnx").write_bytes(b"v")

    monkeypatch.setattr(models, "download", fake)
    monkeypatch.setattr(detect, "_CANDIDATES", [])
    assert bootstrap.run_setup(cfg, github_proxy="https://m.example/") == 0
    assert calls == [("sensevoice", "https://m.example/"), ("silero_vad", "https://m.example/")]
    assert "100%" in capsys.readouterr().out


def test_progress_bar_tty(capsys):
    import io

    class Tty(io.StringIO):
        def isatty(self):
            return True

    buf = Tty()
    bar = bootstrap.ProgressBar("x", buf)
    bar(5 * 1024 * 1024, 10 * 1024 * 1024)
    bar.finish()
    assert "50%" in buf.getvalue() and "█" in buf.getvalue() and buf.getvalue().endswith("\n")
