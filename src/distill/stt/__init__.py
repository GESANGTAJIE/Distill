"""语音识别引擎。重型依赖（sherpa_onnx / mlx_whisper）只在引擎内部延迟导入。"""

from __future__ import annotations

from pathlib import Path
from typing import Any

from . import models


class SttUnavailable(Exception):
    """识别引擎不可用（模型缺失等），消息为面向用户的中文。"""


def make_transcriber(stt_cfg: Any, models_root: str | Path):
    engine = getattr(stt_cfg, "engine", "sensevoice")
    language = getattr(stt_cfg, "language", "auto")
    if engine == "sensevoice":
        if not models.is_installed("sensevoice", models_root):
            raise SttUnavailable("语音模型还没下载，请先运行 distill setup")
        from .sensevoice import SenseVoiceTranscriber

        vad = models.model_path("silero_vad", models_root)
        return SenseVoiceTranscriber(
            models.model_path("sensevoice", models_root),
            language=language,
            num_threads=int(getattr(stt_cfg, "num_threads", 4)),
            vad_model=vad if models.is_installed("silero_vad", models_root) else None,
            vad_always=bool(getattr(stt_cfg, "vad_always", True)),
            drop_bgm=bool(getattr(stt_cfg, "drop_bgm", True)),
            allowed_languages=tuple(getattr(stt_cfg, "allowed_languages", ("zh", "en", "yue"))),
            min_relative_level_db=float(getattr(stt_cfg, "min_relative_level_db", -20.0)),
        )
    if engine == "whisper":
        from .whisper_mlx import MlxWhisperTranscriber

        return MlxWhisperTranscriber(
            getattr(stt_cfg, "whisper_model", "mlx-community/whisper-large-v3-turbo"),
            language=language,
        )
    raise SttUnavailable(f"未知的语音识别引擎：{engine}")
