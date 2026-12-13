from __future__ import annotations

import json
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

from distill.config import Config, load_config


@pytest.fixture(autouse=True)
def distill_home(tmp_path, monkeypatch):
    home = tmp_path / "home"
    monkeypatch.setenv("DISTILL_HOME", str(home))
    return home


@pytest.fixture
def cfg(distill_home) -> Config:
    return load_config()


class FakeLLMServer:
    """本地假大模型服务：模拟 Ollama NDJSON、OpenAI SSE、错误与慢速流。"""

    def __init__(self) -> None:
        self.requests: list[dict] = []  # {path, body}
        self.chunks = ["你", "好", "世界"]
        self.chunk_delay = 0.0
        self.models = ["qwen2.5:7b", "nomic-embed-text"]
        self.error_status: int | None = None
        self.error_body: dict | None = None
        self.reject_think = False  # 带 think 的请求返回 400
        self.inline_error: str | None = None  # 流内 {"error": ...}
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), self._make_handler())
        self.server.daemon_threads = True
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self.server.server_address[1]}"

    def close(self) -> None:
        self.server.shutdown()
        self.server.server_close()

    def _make_handler(self):
        outer = self

        class H(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *a):  # noqa: D401
                pass

            def _send(self, status: int, body: dict | list) -> None:
                data = json.dumps(body, ensure_ascii=False).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def do_GET(self):
                if self.path == "/api/tags":
                    self._send(200, {"models": [{"name": m} for m in outer.models]})
                elif self.path == "/v1/models":
                    self._send(200, {"data": [{"id": m} for m in outer.models]})
                else:
                    self._send(404, {"error": "nope"})

            def do_POST(self):
                n = int(self.headers.get("Content-Length", 0))
                body = json.loads(self.rfile.read(n) or b"{}")
                outer.requests.append(
                    {"path": self.path, "body": body, "auth": self.headers.get("Authorization")}
                )
                if outer.reject_think and "think" in body:
                    self._send(400, {"error": '"qwen" does not support think'})
                    return
                if outer.error_status:
                    self._send(outer.error_status, outer.error_body or {"error": "boom"})
                    return
                try:
                    if self.path == "/api/chat":
                        self._ollama()
                    elif self.path.endswith("/chat/completions"):
                        self._openai()
                    else:
                        self._send(404, {"error": "nope"})
                except (BrokenPipeError, ConnectionResetError):
                    pass

            def _stream_headers(self, ctype: str) -> None:
                self.send_response(200)
                self.send_header("Content-Type", ctype)
                self.send_header("Connection", "close")
                self.end_headers()
                self.close_connection = True

            def _ollama(self):
                self._stream_headers("application/x-ndjson")
                if outer.inline_error:
                    self.wfile.write(json.dumps({"error": outer.inline_error}).encode() + b"\n")
                    self.wfile.flush()
                    return
                self.wfile.write(
                    json.dumps({"message": {"role": "assistant", "thinking": "hmm", "content": ""}}).encode()
                    + b"\n"
                )
                for c in outer.chunks:
                    time.sleep(outer.chunk_delay)
                    line = json.dumps({"message": {"role": "assistant", "content": c}, "done": False})
                    self.wfile.write(line.encode() + b"\n")
                    self.wfile.flush()
                done = {
                    "message": {"role": "assistant", "content": ""},
                    "done": True,
                    "prompt_eval_count": 11,
                    "eval_count": 7,
                }
                self.wfile.write(json.dumps(done).encode() + b"\n")
                self.wfile.flush()

            def _openai(self):
                self._stream_headers("text/event-stream")
                for c in outer.chunks:
                    time.sleep(outer.chunk_delay)
                    obj = {"choices": [{"delta": {"content": c}}]}
                    self.wfile.write(b"data: " + json.dumps(obj).encode() + b"\n\n")
                    self.wfile.flush()
                self.wfile.write(b"data: [DONE]\n\n")
                self.wfile.flush()

        return H


@pytest.fixture
def llm_server():
    s = FakeLLMServer()
    yield s
    s.close()
