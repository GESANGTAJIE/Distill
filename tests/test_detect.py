from __future__ import annotations

import pytest

from distill.llm.detect import detect_backends, pick_model


def test_detect_finds_servers(llm_server):
    found = detect_backends(
        candidates=[("ollama", llm_server.url), ("openai", llm_server.url), ("ollama", "http://127.0.0.1:9")]
    )
    assert [d.backend for d in found] == ["ollama", "openai"]
    assert found[0].models == ["qwen2.5:7b", "nomic-embed-text"]
    assert found[1].models == ["qwen2.5:7b", "nomic-embed-text"]


def test_detect_none():
    assert detect_backends(timeout=0.3, candidates=[("ollama", "http://127.0.0.1:9")]) == []


@pytest.mark.parametrize(
    "models,expected",
    [
        ([], None),
        (["nomic-embed-text", "qwen2.5-vl:7b", "whisper-large", "qwen2.5-coder:7b", "llava"], None),
        (["llama3.1:8b", "qwen2.5:7b"], "qwen2.5:7b"),
        (["qwen2.5:7b", "qwen3:8b"], "qwen3:8b"),
        (["qwen2.5:3b", "qwen2.5:7b"], "qwen2.5:7b"),
        (["qwen3:4b", "qwen2.5:7b"], "qwen3:4b"),
        (["mistral:7b", "llama3:8b"], "llama3:8b"),
        (["llama2:7b", "llama3.2:3b"], "llama3.2:3b"),
        (["gemma2:9b", "qwen:14b"], "qwen:14b"),
        (["gemma2:9b"], "gemma2:9b"),
        (["qwen2.5:14b", "Qwen2.5:7B-instruct"], "Qwen2.5:7B-instruct"),
    ],
)
def test_pick_model(models, expected):
    assert pick_model(models) == expected
