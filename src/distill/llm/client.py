"""本地大模型 HTTP 客户端：Ollama 原生 API 与 OpenAI 兼容接口（流式）。"""

from __future__ import annotations

import json
import logging
import threading
import time
from collections.abc import Iterator
from dataclasses import dataclass
from typing import TYPE_CHECKING, Any
from urllib.parse import urlparse

import httpx

from distill.interfaces import Cancelled

if TYPE_CHECKING:
    from distill.config import LlmConfig

log = logging.getLogger(__name__)

TOP_P = 0.9

_LOCAL_HOSTS = {"127.0.0.1", "localhost", "::1", "0.0.0.0"}


def is_local_url(url: str) -> bool:
    """本机地址：不得走环境/系统代理（Clash 等会截获 127.0.0.1 并破坏流式响应）。"""
    try:
        host = urlparse(url if "://" in url else "http://" + url).hostname
    except ValueError:
        return False
    return (host or "").lower() in _LOCAL_HOSTS


class LLMError(Exception):
    """大模型调用失败；消息为中文，可直接展示。"""


@dataclass
class ChatResult:
    text: str
    model: str
    prompt_tokens: int | None
    completion_tokens: int | None
    elapsed_ms: int


def _error_text(body: bytes) -> str:
    raw = body.decode("utf-8", "replace").strip()
    try:
        data = json.loads(raw)
    except ValueError:
        return raw[:300]
    if isinstance(data, dict):
        err = data.get("error")
        if isinstance(err, dict):
            return str(err.get("message") or err)[:300]
        if err:
            return str(err)[:300]
    return raw[:300]


class _BaseClient:
    kind = "base"

    def __init__(self, base_url: str, model: str, *, timeout: float = 60.0) -> None:
        self.base_url = base_url.rstrip("/")
        self.model = model
        self.timeout = timeout

    # 子类实现
    def _connect_error(self) -> LLMError:
        return LLMError(f"连不上大模型服务（{self.base_url}），请先启动它")

    def _headers(self) -> dict[str, str]:
        return {}

    @property
    def trust_env(self) -> bool:
        return not is_local_url(self.base_url)

    def _http_timeout(self) -> httpx.Timeout:
        return httpx.Timeout(self.timeout, connect=3.0)

    def _get_json(self, url: str, timeout: float = 3.0) -> Any:
        try:
            r = httpx.get(
                url,
                headers=self._headers(),
                timeout=httpx.Timeout(timeout, connect=min(3.0, timeout)),
                trust_env=self.trust_env,
            )
        except httpx.TransportError as e:
            raise self._connect_error() from e
        if r.status_code >= 400:
            raise LLMError(f"大模型服务返回错误（HTTP {r.status_code}）：{_error_text(r.content)}")
        try:
            return r.json()
        except ValueError as e:
            raise LLMError("大模型服务返回了无法解析的内容") from e

    def _stream(
        self,
        url: str,
        payload: dict[str, Any],
        cancel: threading.Event | None,
        deadline: float,
    ) -> Iterator[str]:
        """逐行产出响应文本；HTTP 错误抛 _HttpError。"""
        if cancel is not None and cancel.is_set():
            raise Cancelled()
        try:
            with httpx.stream(
                "POST",
                url,
                json=payload,
                headers=self._headers(),
                timeout=self._http_timeout(),
                trust_env=self.trust_env,
            ) as resp:
                if resp.status_code >= 400:
                    resp.read()
                    raise _HttpError(resp.status_code, _error_text(resp.content))
                for line in resp.iter_lines():
                    if cancel is not None and cancel.is_set():
                        raise Cancelled()
                    if time.monotonic() > deadline:
                        raise LLMError("大模型超时")
                    yield line
        except httpx.TimeoutException as e:
            if isinstance(e, httpx.ConnectTimeout):
                raise self._connect_error() from e
            raise LLMError("大模型超时") from e
        except httpx.TransportError as e:
            raise self._connect_error() from e

    def chat(
        self,
        messages: list[dict[str, str]],
        *,
        temperature: float = 0.2,
        max_tokens: int = 512,
        cancel: threading.Event | None = None,
    ) -> ChatResult:
        raise NotImplementedError

    def list_models(self) -> list[str]:
        raise NotImplementedError

    def ping(self) -> bool:
        try:
            self.list_models()
            return True
        except LLMError:
            return False


class _HttpError(Exception):
    def __init__(self, status: int, text: str) -> None:
        super().__init__(f"HTTP {status}: {text}")
        self.status = status
        self.text = text


class OllamaClient(_BaseClient):
    kind = "ollama"

    def __init__(
        self,
        base_url: str,
        model: str,
        *,
        keep_alive: str = "30m",
        num_ctx: int = 8192,
        timeout: float = 60.0,
    ) -> None:
        super().__init__(base_url, model, timeout=timeout)
        self.keep_alive = keep_alive
        self.num_ctx = num_ctx

    def _connect_error(self) -> LLMError:
        return LLMError(f"连不上 Ollama（{self.base_url}），请先启动 Ollama")

    def list_models(self) -> list[str]:
        data = self._get_json(f"{self.base_url}/api/tags")
        return [str(m.get("name") or m.get("model")) for m in data.get("models", []) if isinstance(m, dict)]

    def _payload(
        self, messages: list[dict[str, str]], temperature: float, max_tokens: int, think: bool
    ) -> dict[str, Any]:
        body: dict[str, Any] = {
            "model": self.model,
            "messages": messages,
            "stream": True,
            "keep_alive": self.keep_alive,
            "options": {
                "temperature": temperature,
                "top_p": TOP_P,
                "num_ctx": self.num_ctx,
                "num_predict": max_tokens,
            },
        }
        if think:
            body["think"] = False
        return body

    def chat(
        self,
        messages: list[dict[str, str]],
        *,
        temperature: float = 0.2,
        max_tokens: int = 512,
        cancel: threading.Event | None = None,
    ) -> ChatResult:
        start = time.monotonic()
        deadline = start + self.timeout
        url = f"{self.base_url}/api/chat"
        try:
            return self._chat_once(url, messages, temperature, max_tokens, cancel, deadline, True, start)
        except _HttpError as e:
            if e.status == 400 and "think" in e.text.lower():
                log.info("模型不支持 think 参数，去掉后重试")
                try:
                    return self._chat_once(
                        url, messages, temperature, max_tokens, cancel, deadline, False, start
                    )
                except _HttpError as e2:
                    raise self._map_http(e2) from e2
            raise self._map_http(e) from e

    def _map_http(self, e: _HttpError) -> LLMError:
        if e.status == 404 or "not found" in e.text.lower():
            return LLMError(f"Ollama 里找不到模型 {self.model}，请用 ollama list 查看，或运行 distill setup")
        return LLMError(f"Ollama 返回错误（HTTP {e.status}）：{e.text}")

    def _chat_once(
        self,
        url: str,
        messages: list[dict[str, str]],
        temperature: float,
        max_tokens: int,
        cancel: threading.Event | None,
        deadline: float,
        think: bool,
        start: float,
    ) -> ChatResult:
        parts: list[str] = []
        ptok: int | None = None
        ctok: int | None = None
        payload = self._payload(messages, temperature, max_tokens, think)
        for line in self._stream(url, payload, cancel, deadline):
            line = line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except ValueError:
                continue
            if not isinstance(obj, dict):
                continue
            if obj.get("error"):
                text = str(obj["error"])
                if "not found" in text.lower():
                    raise _HttpError(404, text)
                raise LLMError(f"Ollama 返回错误：{text}")
            msg = obj.get("message") or {}
            content = msg.get("content") if isinstance(msg, dict) else None
            if content:
                parts.append(content)
            if obj.get("done"):
                ptok = obj.get("prompt_eval_count")
                ctok = obj.get("eval_count")
                break
        return ChatResult("".join(parts), self.model, ptok, ctok, int((time.monotonic() - start) * 1000))


class OpenAICompatClient(_BaseClient):
    kind = "openai"

    def __init__(self, base_url: str, model: str, *, api_key: str = "", timeout: float = 60.0) -> None:
        super().__init__(base_url, model, timeout=timeout)
        self.api_key = api_key

    def _headers(self) -> dict[str, str]:
        return {"Authorization": f"Bearer {self.api_key}"} if self.api_key else {}

    def _v1(self, path: str) -> str:
        base = self.base_url
        if not base.endswith("/v1"):
            base += "/v1"
        return f"{base}/{path}"

    def _connect_error(self) -> LLMError:
        return LLMError(
            f"连不上大模型服务（{self.base_url}），请先启动 LM Studio / llama.cpp / mlx_lm.server"
        )

    def list_models(self) -> list[str]:
        data = self._get_json(self._v1("models"))
        return [str(m.get("id")) for m in data.get("data", []) if isinstance(m, dict) and m.get("id")]

    def chat(
        self,
        messages: list[dict[str, str]],
        *,
        temperature: float = 0.2,
        max_tokens: int = 512,
        cancel: threading.Event | None = None,
    ) -> ChatResult:
        start = time.monotonic()
        deadline = start + self.timeout
        payload = {
            "model": self.model,
            "messages": messages,
            "stream": True,
            "temperature": temperature,
            "top_p": TOP_P,
            "max_tokens": max_tokens,
        }
        parts: list[str] = []
        ptok: int | None = None
        ctok: int | None = None
        try:
            for line in self._stream(self._v1("chat/completions"), payload, cancel, deadline):
                line = line.strip()
                if not line.startswith("data:"):
                    continue
                data = line[5:].strip()
                if data == "[DONE]":
                    break
                try:
                    obj = json.loads(data)
                except ValueError:
                    continue
                if not isinstance(obj, dict):
                    continue
                if obj.get("error"):
                    err = obj["error"]
                    raise LLMError(f"大模型返回错误：{err.get('message') if isinstance(err, dict) else err}")
                usage = obj.get("usage")
                if isinstance(usage, dict):
                    ptok = usage.get("prompt_tokens", ptok)
                    ctok = usage.get("completion_tokens", ctok)
                choices = obj.get("choices") or []
                if choices:
                    delta = choices[0].get("delta") or {}
                    content = delta.get("content")
                    if content:
                        parts.append(content)
        except _HttpError as e:
            if e.status == 404:
                raise LLMError(f"服务里找不到模型 {self.model}，请检查模型名或运行 distill setup") from e
            raise LLMError(f"大模型服务返回错误（HTTP {e.status}）：{e.text}") from e
        return ChatResult("".join(parts), self.model, ptok, ctok, int((time.monotonic() - start) * 1000))


def make_client(llm_cfg: LlmConfig, model: str | None = None) -> OllamaClient | OpenAICompatClient:
    name = model if model is not None else llm_cfg.model
    if llm_cfg.backend == "openai":
        return OpenAICompatClient(
            llm_cfg.base_url, name, api_key=llm_cfg.api_key, timeout=float(llm_cfg.timeout_seconds)
        )
    return OllamaClient(
        llm_cfg.base_url,
        name,
        keep_alive=llm_cfg.keep_alive,
        num_ctx=llm_cfg.num_ctx,
        timeout=float(llm_cfg.timeout_seconds),
    )
