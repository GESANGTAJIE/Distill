"""SenseVoice-Small（sherpa-onnx）识别器。sherpa_onnx 在 load() 内延迟导入。"""

from __future__ import annotations

import re
import threading
from pathlib import Path

import numpy as np

from ..audio.utils import peak, resample, to_mono_float32

SAMPLE_RATE = 16000
VAD_THRESHOLD_SECONDS = 20.0
_LATIN_END = re.compile(r"[A-Za-z0-9]$")
_LATIN_START = re.compile(r"^[A-Za-z0-9]")


def join_segments(texts: list[str]) -> str:
    """拼接分段文本：中文段之间不加空格，拉丁字母/数字相接处加一个空格。"""
    out = ""
    for t in texts:
        t = t.strip()
        if not t:
            continue
        if out and _LATIN_END.search(out) and _LATIN_START.match(t):
            out += " "
        out += t
    return out


class SenseVoiceTranscriber:
    name = "sensevoice"

    def __init__(
        self,
        model_dir: str | Path,
        *,
        language: str = "auto",
        num_threads: int = 4,
        vad_model: str | Path | None = None,
    ) -> None:
        self.model_dir = Path(model_dir)
        self.language = language
        self.num_threads = num_threads
        self.vad_model = Path(vad_model) if vad_model else None
        self._lock = threading.Lock()  # 保护 load
        self._run_lock = threading.Lock()  # sherpa 识别器/VAD 非线程安全，串行化
        self._recognizer = None
        self._sherpa = None

    def load(self) -> None:
        with self._lock:
            if self._recognizer is not None:
                return
            import sherpa_onnx

            model = self.model_dir / "model.int8.onnx"
            if not model.is_file():
                model = self.model_dir / "model.onnx"
            self._recognizer = sherpa_onnx.OfflineRecognizer.from_sense_voice(
                model=str(model),
                tokens=str(self.model_dir / "tokens.txt"),
                num_threads=self.num_threads,
                language="" if self.language == "auto" else self.language,
                use_itn=True,
            )
            self._sherpa = sherpa_onnx

    def _decode(self, chunks: list[np.ndarray]) -> list[str]:
        streams = []
        for c in chunks:
            s = self._recognizer.create_stream()
            s.accept_waveform(SAMPLE_RATE, c)
            streams.append(s)
        if len(streams) == 1:
            self._recognizer.decode_stream(streams[0])
        else:
            self._recognizer.decode_streams(streams)
        return [s.result.text for s in streams]

    def _vad_segments(self, audio: np.ndarray) -> list[np.ndarray]:
        sh = self._sherpa
        cfg = sh.VadModelConfig(
            silero_vad=sh.SileroVadModelConfig(
                model=str(self.vad_model),
                threshold=0.5,
                min_silence_duration=0.4,
                min_speech_duration=0.15,
                window_size=512,
                max_speech_duration=15.0,
            ),
            sample_rate=SAMPLE_RATE,
            num_threads=1,
        )
        vad = sh.VoiceActivityDetector(cfg, buffer_size_in_seconds=60)
        segs: list[np.ndarray] = []
        win = 512
        for i in range(0, audio.size, win):
            vad.accept_waveform(audio[i : i + win])
            while not vad.empty():
                segs.append(np.asarray(vad.front.samples, dtype=np.float32))
                vad.pop()
        vad.flush()
        while not vad.empty():
            segs.append(np.asarray(vad.front.samples, dtype=np.float32))
            vad.pop()
        return segs

    def transcribe(self, audio: np.ndarray, sample_rate: int) -> str:
        self.load()
        a = resample(to_mono_float32(audio), sample_rate, SAMPLE_RATE)
        if a.size < SAMPLE_RATE // 10:  # < 0.1 s
            return ""
        if peak(a) < 1e-3:  # 近乎数字静音：模型会幻觉出语气词，直接丢弃
            return ""
        with self._run_lock:
            if a.size > VAD_THRESHOLD_SECONDS * SAMPLE_RATE and self.vad_model and self.vad_model.is_file():
                segs = [s for s in self._vad_segments(a) if s.size >= SAMPLE_RATE // 10]
                if not segs:
                    return ""
                return join_segments(self._decode(segs))
            return self._decode([a])[0].strip()
