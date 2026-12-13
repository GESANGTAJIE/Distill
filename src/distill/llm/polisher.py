"""LLMPolisher：实现 interfaces.Polisher。"""

from __future__ import annotations

import logging
import threading
import time
from typing import TYPE_CHECKING

from distill.interfaces import Mode
from distill.llm.client import LLMError, OllamaClient, OpenAICompatClient, make_client
from distill.llm.postprocess import clean_output, suspicious, visible_len
from distill.llm.prompts import build_messages

if TYPE_CHECKING:
    from distill.config import Config

log = logging.getLogger(__name__)

WARMUP_INTERVAL = 120.0


class PolishError(Exception):
    """大模型输出不可用（为空 / 可疑）；消息为中文。"""


def max_tokens_for(text: str) -> int:
    return min(2048, max(256, 2 * visible_len(text)))


class LLMPolisher:
    def __init__(self, client: OllamaClient | OpenAICompatClient, cfg: Config) -> None:
        self.client = client
        self.cfg = cfg
        self.model_name = client.model
        self._last_warmup = 0.0
        self._lock = threading.Lock()

    def polish(self, text: str, mode: Mode, cancel: threading.Event | None = None) -> str:
        if mode is Mode.RAW:
            return text
        messages = build_messages(text, mode, terms=self.cfg.dictionary.terms, model_name=self.model_name)
        result = self.client.chat(
            messages,
            temperature=self.cfg.llm.temperature,
            max_tokens=max_tokens_for(text),
            cancel=cancel,
        )
        out = clean_output(result.text, self.cfg.output.format)
        reason = suspicious(text, out)
        if reason:
            raise PolishError(reason)
        return out

    def warmup(self) -> None:
        """加载模型并填充前缀缓存；从不抛异常。"""
        try:
            with self._lock:
                now = time.monotonic()
                if self._last_warmup and now - self._last_warmup < WARMUP_INTERVAL:
                    return
                self._last_warmup = now
            messages = build_messages(
                "你好", Mode.PYRAMID, terms=self.cfg.dictionary.terms, model_name=self.model_name
            )
            self.client.chat(messages, temperature=self.cfg.llm.temperature, max_tokens=1)
        except Exception as e:  # noqa: BLE001 - 预热失败不影响使用
            log.info("大模型预热失败（可忽略）：%s", e)


NO_MODEL_MSG = (
    "没有找到可用的本地模型。请先启动 Ollama 并拉取千问模型"
    "（如 ollama pull qwen2.5:7b），然后运行 distill setup"
)


def build_polisher(cfg: Config, model: str | None = None) -> LLMPolisher:
    """按配置（或自动探测）构造 LLMPolisher；失败抛 LLMError。

    配置了模型名就直接用；否则先在配置的后端里挑，后端连不上或没有合适的模型时，
    再探测本机其他常见服务（Ollama / LM Studio / llama.cpp）。
    """
    from distill.llm.detect import detect_backends, pick_model

    name = model or cfg.llm.model
    if not name:
        picked = None
        try:
            picked = pick_model(make_client(cfg.llm, "").list_models())
        except LLMError as e:
            log.info("配置的大模型后端不可用：%s", e)
        if not picked:
            for d in detect_backends():
                picked = pick_model(d.models)
                if picked:
                    cfg.llm.backend, cfg.llm.base_url = d.backend, d.base_url
                    break
        if not picked:
            raise LLMError(NO_MODEL_MSG)
        name = picked
    return LLMPolisher(make_client(cfg.llm, name), cfg)
