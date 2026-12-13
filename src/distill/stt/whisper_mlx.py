"""可选引擎：mlx-whisper（需额外安装）。"""

from __future__ import annotations

import threading

import numpy as np

from ..audio.utils import resample, to_mono_float32

ZH_PROMPT = "以下是普通话的句子，使用简体中文和标点。"


class MlxWhisperTranscriber:
    name = "whisper"

    def __init__(self, model: str, *, language: str = "auto") -> None:
        self.model = model
        self.language = language
        self._lock = threading.Lock()
        self._mod = None

    def load(self) -> None:
        with self._lock:
            if self._mod is not None:
                return
            try:
                import mlx_whisper
            except ImportError as e:
                raise RuntimeError("未安装 mlx-whisper，请运行：uv pip install mlx-whisper") from e
            self._mod = mlx_whisper

    def transcribe(self, audio: np.ndarray, sample_rate: int) -> str:
        self.load()
        a = resample(to_mono_float32(audio), sample_rate, 16000)
        if a.size == 0:
            return ""
        kwargs: dict = {"path_or_hf_repo": self.model}
        if self.language and self.language != "auto":
            kwargs["language"] = self.language
        if self.language in ("zh", "auto"):
            kwargs["initial_prompt"] = ZH_PROMPT
        with self._lock:
            result = self._mod.transcribe(a, **kwargs)
        return str(result.get("text", "")).strip()
