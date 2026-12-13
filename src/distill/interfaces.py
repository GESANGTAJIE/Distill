"""Distill 模块间契约（顶层设计定义，所有实现必须遵守，修改前须经设计评审）。

这里只放 dataclass / Enum / Protocol，不放任何实现。各模块只通过这些类型协作，
因此可以独立开发、用假对象（fake）独立测试。详见 docs/design.md。
"""

from __future__ import annotations

import threading
from collections.abc import Callable
from dataclasses import dataclass
from enum import StrEnum
from typing import TYPE_CHECKING, Protocol, runtime_checkable

if TYPE_CHECKING:  # numpy 只在类型标注中使用，避免纯逻辑模块强依赖
    import numpy as np


class Mode(StrEnum):
    """整理模式。"""

    PYRAMID = "pyramid"  # 金字塔整理（默认）：多要点时结论先行 + 分点；单要点时只润色
    CLEAN = "clean"  # 仅润色：去口头禅/纠错/加标点，不重组结构
    RAW = "raw"  # 原话直出：只做规则清理，不调用大模型

    @property
    def label(self) -> str:
        return _MODE_LABELS[self.value]


_MODE_LABELS = {"pyramid": "金字塔整理", "clean": "仅润色", "raw": "原话直出"}


class Phase(StrEnum):
    IDLE = "idle"
    RECORDING = "recording"
    PROCESSING = "processing"


class DeliveryStatus(StrEnum):
    SENT = "sent"  # 已粘贴并按下发送键
    PASTED = "pasted"  # 已粘贴，未发送
    COPIED = "copied"  # 只复制到剪贴板（目标窗口已切换 / 焦点在密码框 / 无法粘贴）
    FAILED = "failed"


@dataclass(frozen=True)
class AppInfo:
    """录音开始时位于前台的 App（即文字最终要送达的目标）。"""

    name: str
    bundle_id: str
    pid: int


@dataclass(frozen=True)
class Effective:
    """某个目标 App 下实际生效的输出设置 = 全局配置 + 内置安全规则 + 每 App 覆盖。"""

    mode: Mode
    auto_send: bool
    send_key: str  # "enter" | "cmd_enter"


@dataclass
class PipelineResult:
    raw_text: str  # 语音识别原文（文本输入时 = 输入文本）
    cleaned_text: str  # 规则清理 + 词典替换后的文本
    final_text: str  # 最终要交付的文本；为空表示没有可交付内容（原因见 error）
    mode: Mode  # 请求的整理模式
    used_llm: bool
    llm_model: str | None
    fallback: bool  # 大模型失败或结果可疑，已退回 cleaned_text（此时不得自动发送）
    error: str | None  # 面向用户的中文提示；None 表示一切正常
    audio_seconds: float = 0.0
    stt_ms: int = 0
    llm_ms: int = 0
    total_ms: int = 0


@dataclass
class HistoryRecord:
    created_at: str  # ISO 8601 本地时间（带时区），精确到秒
    mode: str  # Mode 的值
    status: str  # DeliveryStatus 的值，或 "processing" / "cancelled" / "empty" / "error"
    raw_text: str = ""
    final_text: str = ""
    app_name: str | None = None
    app_bundle_id: str | None = None
    audio_seconds: float | None = None
    error: str | None = None
    stt_engine: str | None = None
    stt_ms: int | None = None
    llm_model: str | None = None
    llm_ms: int | None = None
    total_ms: int | None = None
    audio_path: str | None = None
    id: int | None = None


class Cancelled(Exception):
    """用户按 Esc 取消了正在进行的处理。"""


@runtime_checkable
class Transcriber(Protocol):
    """语音识别引擎。load() 幂等且线程安全；transcribe() 会在需要时自动 load()。"""

    name: str

    def load(self) -> None: ...

    def transcribe(self, audio: np.ndarray, sample_rate: int) -> str: ...


@runtime_checkable
class Recorder(Protocol):
    """麦克风录音器。stop() 一律返回 16 kHz 单声道 float32（[-1, 1]）。"""

    def start(self) -> None: ...

    def stop(self) -> tuple[np.ndarray, int]: ...

    def cancel(self) -> None: ...

    @property
    def level(self) -> float: ...  # 0..1，最近的音量，用于界面

    @property
    def elapsed(self) -> float: ...  # 本次录音已进行的秒数；未录音时为 0


@runtime_checkable
class Polisher(Protocol):
    """大模型整理器。polish() 失败抛异常（Cancelled 表示被取消），由 Pipeline 负责兜底。"""

    model_name: str

    def polish(self, text: str, mode: Mode, cancel: threading.Event | None = None) -> str: ...

    def warmup(self) -> None: ...


@runtime_checkable
class PipelineLike(Protocol):
    stt_name: str

    def process_audio(
        self,
        audio: np.ndarray,
        sample_rate: int,
        mode: Mode,
        cancel: threading.Event | None = None,
        on_transcript: Callable[[str], None] | None = None,
    ) -> PipelineResult: ...


@runtime_checkable
class Output(Protocol):
    """把文字送达目标 App。"""

    def frontmost_app(self) -> AppInfo | None: ...

    def deliver(
        self, text: str, *, target: AppInfo | None, auto_send: bool, send_key: str
    ) -> DeliveryStatus: ...

    def copy(self, text: str) -> None: ...


@runtime_checkable
class Feedback(Protocol):
    """声音与系统通知。sound ∈ {"start", "stop", "done", "error", "cancel"}。"""

    def play(self, sound: str) -> None: ...

    def notify(self, title: str, message: str) -> None: ...


@runtime_checkable
class HistorySink(Protocol):
    def add(self, record: HistoryRecord) -> int: ...

    def update(self, record_id: int, **fields: object) -> None: ...
