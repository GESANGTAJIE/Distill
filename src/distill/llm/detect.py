"""探测本机已启动的大模型服务，并挑选合适的模型。"""

from __future__ import annotations

import logging
from dataclasses import dataclass, field

from distill.llm.client import LLMError, OllamaClient, OpenAICompatClient

log = logging.getLogger(__name__)

_CANDIDATES = [
    ("ollama", "http://127.0.0.1:11434"),
    ("openai", "http://127.0.0.1:1234"),
    ("openai", "http://127.0.0.1:8080"),
]
_EXCLUDE = ("embed", "embedding", "vl", "vision", "llava", "whisper", "coder")
_FAMILIES = ("qwen3", "qwen2.5", "qwen", "llama3", "llama")


@dataclass
class DetectedBackend:
    backend: str
    base_url: str
    models: list[str] = field(default_factory=list)


def detect_backends(
    timeout: float = 0.6, candidates: list[tuple[str, str]] | None = None
) -> list[DetectedBackend]:
    found: list[DetectedBackend] = []
    for backend, url in candidates or _CANDIDATES:
        client = (
            OllamaClient(url, "", timeout=timeout)
            if backend == "ollama"
            else OpenAICompatClient(url, "", timeout=timeout)
        )
        try:
            models = client._get_json(
                f"{url}/api/tags" if backend == "ollama" else client._v1("models"), timeout=timeout
            )
            if backend == "ollama":
                names = [str(m.get("name")) for m in models.get("models", []) if isinstance(m, dict)]
            else:
                names = [str(m.get("id")) for m in models.get("data", []) if isinstance(m, dict)]
        except (LLMError, AttributeError, TypeError):
            continue
        found.append(DetectedBackend(backend, url, names))
    return found


def _family_rank(name: str) -> int:
    low = name.lower()
    for i, fam in enumerate(_FAMILIES):
        if fam in low:
            return i
    return len(_FAMILIES)


def pick_model(models: list[str]) -> str | None:
    ok = [m for m in models if not any(x in m.lower() for x in _EXCLUDE)]
    if not ok:
        return None

    def key(m: str) -> tuple[int, int]:
        low = m.lower()
        return (_family_rank(low), 0 if ("7b" in low or "8b" in low) else 1)

    return sorted(ok, key=key)[0]


def has_model(models: list[str], name: str) -> bool:
    """name 是否在 models 里（容忍 Ollama 的 :latest 后缀）。"""
    if not name:
        return False
    if name in models:
        return True
    if name.endswith(":latest"):
        return name[: -len(":latest")] in models
    return f"{name}:latest" in models
