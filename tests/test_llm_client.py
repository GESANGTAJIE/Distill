from __future__ import annotations

import threading
import time

import pytest

from distill.interfaces import Cancelled, Mode
from distill.llm.client import (
    LLMError,
    OllamaClient,
    OpenAICompatClient,
    make_client,
)
from distill.llm.polisher import LLMPolisher, PolishError

MSGS = [{"role": "user", "content": "hi"}]


def ollama(server, **kw):
    return OllamaClient(server.url, "qwen2.5:7b", timeout=kw.pop("timeout", 5.0), **kw)


def openai(server, **kw):
    return OpenAICompatClient(server.url, "m", timeout=kw.pop("timeout", 5.0), **kw)


# ---------------- Ollama
def test_ollama_stream(llm_server):
    r = ollama(llm_server).chat(MSGS, temperature=0.3, max_tokens=99)
    assert r.text == "你好世界"
    assert (r.prompt_tokens, r.completion_tokens) == (11, 7)
    assert r.model == "qwen2.5:7b"
    body = llm_server.requests[0]["body"]
    assert llm_server.requests[0]["path"] == "/api/chat"
    assert body["stream"] is True and body["think"] is False
    assert body["keep_alive"] == "30m"
    assert body["options"] == {"temperature": 0.3, "top_p": 0.9, "num_ctx": 8192, "num_predict": 99}


def test_ollama_models_and_ping(llm_server):
    c = ollama(llm_server)
    assert c.list_models() == ["qwen2.5:7b", "nomic-embed-text"]
    assert c.ping() is True


def test_ollama_connect_error():
    c = OllamaClient("http://127.0.0.1:9", "m", timeout=2)
    with pytest.raises(LLMError, match="连不上 Ollama"):
        c.chat(MSGS)
    assert c.ping() is False


def test_ollama_error_json_http(llm_server):
    llm_server.error_status = 500
    llm_server.error_body = {"error": "out of memory"}
    with pytest.raises(LLMError, match="out of memory"):
        ollama(llm_server).chat(MSGS)


def test_ollama_model_not_found_404(llm_server):
    llm_server.error_status = 404
    llm_server.error_body = {"error": "model 'x' not found"}
    with pytest.raises(LLMError, match="找不到模型 qwen2.5:7b"):
        ollama(llm_server).chat(MSGS)


def test_ollama_inline_error(llm_server):
    llm_server.inline_error = "something broke"
    with pytest.raises(LLMError, match="something broke"):
        ollama(llm_server).chat(MSGS)
    llm_server.inline_error = "model not found, try pulling it first"
    with pytest.raises(LLMError, match="找不到模型"):
        ollama(llm_server).chat(MSGS)


def test_ollama_think_400_retries_without_think(llm_server):
    llm_server.reject_think = True
    r = ollama(llm_server).chat(MSGS)
    assert r.text == "你好世界"
    assert len(llm_server.requests) == 2
    assert "think" in llm_server.requests[0]["body"]
    assert "think" not in llm_server.requests[1]["body"]


def test_ollama_400_other_not_retried(llm_server):
    llm_server.error_status = 400
    llm_server.error_body = {"error": "bad request"}
    with pytest.raises(LLMError, match="bad request"):
        ollama(llm_server).chat(MSGS)
    assert len(llm_server.requests) == 1


def test_ollama_cancel_mid_stream(llm_server):
    llm_server.chunks = ["a"] * 50
    llm_server.chunk_delay = 0.05
    cancel = threading.Event()
    threading.Timer(0.3, cancel.set).start()
    t0 = time.monotonic()
    with pytest.raises(Cancelled):
        ollama(llm_server).chat(MSGS, cancel=cancel)
    assert time.monotonic() - t0 < 2.0


def test_cancel_before_start(llm_server):
    cancel = threading.Event()
    cancel.set()
    with pytest.raises(Cancelled):
        ollama(llm_server).chat(MSGS, cancel=cancel)
    assert llm_server.requests == []


def test_total_timeout(llm_server):
    llm_server.chunks = ["a"] * 50
    llm_server.chunk_delay = 0.1
    with pytest.raises(LLMError, match="大模型超时"):
        ollama(llm_server, timeout=0.5).chat(MSGS)


# ---------------- OpenAI 兼容
def test_openai_stream(llm_server):
    r = openai(llm_server, api_key="sk-x").chat(MSGS, temperature=0.1, max_tokens=5)
    assert r.text == "你好世界"
    req = llm_server.requests[0]
    assert req["path"] == "/v1/chat/completions"
    assert req["auth"] == "Bearer sk-x"
    assert req["body"]["stream"] is True and req["body"]["max_tokens"] == 5
    assert req["body"]["temperature"] == 0.1


def test_openai_base_url_with_v1_not_duplicated(llm_server):
    c = OpenAICompatClient(llm_server.url + "/v1", "m", timeout=5)
    assert c.chat(MSGS).text == "你好世界"
    assert llm_server.requests[0]["path"] == "/v1/chat/completions"
    assert c.list_models() == ["qwen2.5:7b", "nomic-embed-text"]


def test_openai_no_auth_header_without_key(llm_server):
    openai(llm_server).chat(MSGS)
    assert llm_server.requests[0]["auth"] is None


def test_openai_error(llm_server):
    llm_server.error_status = 401
    llm_server.error_body = {"error": {"message": "bad key"}}
    with pytest.raises(LLMError, match="bad key"):
        openai(llm_server).chat(MSGS)


def test_openai_cancel(llm_server):
    llm_server.chunks = ["a"] * 50
    llm_server.chunk_delay = 0.05
    cancel = threading.Event()
    threading.Timer(0.3, cancel.set).start()
    with pytest.raises(Cancelled):
        openai(llm_server).chat(MSGS, cancel=cancel)


def test_openai_connect_error():
    with pytest.raises(LLMError, match="连不上"):
        OpenAICompatClient("http://127.0.0.1:9", "m", timeout=2).chat(MSGS)


def test_make_client(cfg):
    c = make_client(cfg.llm)
    assert isinstance(c, OllamaClient) and c.num_ctx == 8192
    cfg.llm.backend = "openai"
    cfg.llm.api_key = "k"
    c2 = make_client(cfg.llm, "foo")
    assert isinstance(c2, OpenAICompatClient) and c2.model == "foo" and c2.api_key == "k"


# ---------------- Polisher
def polisher(server, cfg, chunks=None, model="qwen2.5:7b"):
    cfg.dictionary.terms = ["Distill"]
    if chunks is not None:
        server.chunks = chunks
    return LLMPolisher(OllamaClient(server.url, model, timeout=5), cfg)


def test_polisher_polish(llm_server, cfg):
    p = polisher(llm_server, cfg, ["<think>x</think>", "我看过了，", "没问题。"])
    out = p.polish("我看过了这个方案没问题", Mode.PYRAMID)
    assert out == "我看过了，没问题。"
    body = llm_server.requests[0]["body"]
    assert body["messages"][0]["content"].endswith("【术语表】Distill")
    assert body["messages"][-1]["content"] == "【原文】我看过了这个方案没问题"
    assert body["options"]["num_predict"] == 256
    assert p.model_name == "qwen2.5:7b"


def test_polisher_qwen3_suffix(llm_server, cfg):
    p = polisher(llm_server, cfg, ["好"], model="qwen3:8b")
    p.polish("好的好的好", Mode.CLEAN)
    assert llm_server.requests[0]["body"]["messages"][-1]["content"].endswith("\n/no_think")


def test_polisher_guard_raises(llm_server, cfg):
    p = polisher(llm_server, cfg, ["好" * 200])
    with pytest.raises(PolishError, match="太多"):
        p.polish("你好吗", Mode.PYRAMID)


def test_polisher_empty_raises(llm_server, cfg):
    p = polisher(llm_server, cfg, [""])
    with pytest.raises(PolishError, match="为空"):
        p.polish("你好吗", Mode.PYRAMID)


def test_polisher_warmup_never_raises(cfg):
    p = LLMPolisher(OllamaClient("http://127.0.0.1:9", "m", timeout=1), cfg)
    p.warmup()  # 连不上也不抛


def test_polisher_warmup_request_and_throttle(llm_server, cfg):
    p = polisher(llm_server, cfg)
    p.warmup()
    p.warmup()  # 120 秒内不重复
    assert len(llm_server.requests) == 1
    body = llm_server.requests[0]["body"]
    assert body["options"]["num_predict"] == 1
    assert body["messages"][-1]["content"] == "【原文】你好"
    assert len(body["messages"]) == 8


# ---------------- 本机地址不走代理
DEAD_PROXY = "http://127.0.0.1:9"


@pytest.fixture
def dead_proxies(monkeypatch):
    for k in ("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"):
        monkeypatch.setenv(k, DEAD_PROXY)
    monkeypatch.delenv("NO_PROXY", raising=False)
    monkeypatch.delenv("no_proxy", raising=False)


def test_is_local_url():
    from distill.llm.client import is_local_url

    for u in ("http://127.0.0.1:11434", "http://localhost:1234/v1", "http://[::1]:8080", "http://0.0.0.0:9"):
        assert is_local_url(u), u
    for u in ("https://api.example.com/v1", "http://192.168.1.5:11434", "http://10.0.0.2"):
        assert not is_local_url(u), u


def test_local_requests_ignore_env_proxies(llm_server, dead_proxies):
    from distill.llm.detect import detect_backends

    assert ollama(llm_server).chat(MSGS).text == "你好世界"
    assert openai(llm_server).chat(MSGS).text == "你好世界"
    assert ollama(llm_server).list_models()
    assert openai(llm_server).list_models()
    assert detect_backends(candidates=[("ollama", llm_server.url)])


def test_remote_urls_keep_trust_env():
    assert OllamaClient("http://127.0.0.1:1", "m").trust_env is False
    assert OpenAICompatClient("https://api.example.com", "m").trust_env is True
