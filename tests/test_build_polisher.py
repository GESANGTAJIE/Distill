from __future__ import annotations

import pytest

from distill.llm import detect
from distill.llm.client import LLMError
from distill.llm.polisher import LLMPolisher, build_polisher


def test_explicit_model_no_network(cfg):
    cfg.llm.base_url = "http://127.0.0.1:9"
    p = build_polisher(cfg, "my-model")
    assert isinstance(p, LLMPolisher) and p.model_name == "my-model"


def test_configured_model_used(cfg):
    cfg.llm.model = "qwen2.5:7b"
    assert build_polisher(cfg).model_name == "qwen2.5:7b"


def test_autopick_from_configured_backend(cfg, llm_server):
    cfg.llm.base_url = llm_server.url
    assert build_polisher(cfg).model_name == "qwen2.5:7b"


def test_falls_back_to_detect_when_no_suitable_model(cfg, llm_server, monkeypatch):
    other = llm_server  # 配置的后端换成一个只有 embedding 模型的假服务
    from conftest import FakeLLMServer

    bad = FakeLLMServer()
    try:
        bad.models = ["nomic-embed-text"]
        cfg.llm.base_url = bad.url
        monkeypatch.setattr(detect, "_CANDIDATES", [("openai", other.url)])
        p = build_polisher(cfg)
        assert p.model_name == "qwen2.5:7b"
        assert cfg.llm.backend == "openai" and cfg.llm.base_url == other.url
    finally:
        bad.close()


def test_falls_back_to_detect_when_unreachable(cfg, llm_server, monkeypatch):
    cfg.llm.base_url = "http://127.0.0.1:9"
    monkeypatch.setattr(detect, "_CANDIDATES", [("ollama", llm_server.url)])
    assert build_polisher(cfg).model_name == "qwen2.5:7b"
    assert cfg.llm.base_url == llm_server.url


def test_raises_llmerror_when_nothing(cfg, monkeypatch):
    cfg.llm.base_url = "http://127.0.0.1:9"
    monkeypatch.setattr(detect, "_CANDIDATES", [("ollama", "http://127.0.0.1:9")])
    with pytest.raises(LLMError, match="没有找到可用的本地模型"):
        build_polisher(cfg)


def test_cli_imports_build_polisher_from_llm():
    from distill import cli

    assert cli.build_polisher is build_polisher


def test_app_build_polisher_degrades(cfg, monkeypatch):
    from distill import app

    cfg.llm.base_url = "http://127.0.0.1:9"
    monkeypatch.setattr(detect, "_CANDIDATES", [("ollama", "http://127.0.0.1:9")])
    pol, problem = app._build_polisher(cfg)
    assert pol is None and "本地大模型不可用" in problem and "暂时原话直出" in problem
