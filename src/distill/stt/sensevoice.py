"""SenseVoice-Small（sherpa-onnx）识别器。sherpa_onnx 在 load() 内延迟导入。"""

from __future__ import annotations

import logging
import math
import re
import threading
from dataclasses import dataclass
from pathlib import Path

import numpy as np

from ..audio.utils import peak, resample, to_mono_float32

log = logging.getLogger("distill.stt")

SAMPLE_RATE = 16000
VAD_THRESHOLD_SECONDS = 20.0
_LATIN_END = re.compile(r"[A-Za-z0-9]$")
_LATIN_START = re.compile(r"^[A-Za-z0-9]")


@dataclass
class Segment:
    """一个已解码的人声片段。lang / event 已去掉 <| |> 并转小写（如 "zh"、"bgm"、"speech"）。"""

    text: str
    lang: str = ""
    event: str = ""
    rms: float = 0.0
    seconds: float = 0.0


def _norm_tag(tag: object) -> str:
    """"<|zh|>" -> "zh"；None / 空 -> ""。"""
    return str(tag or "").replace("<|", "").replace("|>", "").strip().lower()


def _rms(x: np.ndarray) -> float:
    return float(np.sqrt(np.mean(np.square(x, dtype=np.float64)))) if x.size else 0.0


def select_segments(
    segs: list[Segment],
    *,
    language: str = "auto",
    drop_bgm: bool = False,
    allowed_languages: tuple[str, ...] | list[str] = (),
    min_relative_level_db: float = 0.0,
) -> tuple[list[Segment], list[tuple[Segment, str]]]:
    """按 quiet → bgm → language 的顺序过滤片段，返回（保留, [(丢弃, 原因)]）。"""
    allowed = {_norm_tag(x) for x in allowed_languages if _norm_tag(x)}
    loudest = max((g.rms for g in segs), default=0.0)
    check_quiet = min_relative_level_db < 0 and len(segs) >= 2 and loudest > 0
    kept: list[Segment] = []
    dropped: list[tuple[Segment, str]] = []
    for g in segs:
        reason = ""
        if check_quiet and 20.0 * math.log10(max(g.rms, 1e-9) / loudest) < min_relative_level_db:
            reason = "quiet"
        elif drop_bgm and g.event == "bgm":
            reason = "bgm"
        elif language == "auto" and allowed and g.lang and g.lang not in ("unknown", "nospeech"):
            if not any(part in allowed for part in g.lang.split("/")):
                reason = "language"
        if reason:
            dropped.append((g, reason))
        else:
            kept.append(g)
    return kept, dropped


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
        vad_always: bool = True,
        drop_bgm: bool = False,
        allowed_languages: tuple[str, ...] | list[str] = ("zh", "en", "yue"),
        min_relative_level_db: float = 0.0,
    ) -> None:
        self.model_dir = Path(model_dir)
        self.language = language
        self.num_threads = num_threads
        self.vad_model = Path(vad_model) if vad_model else None
        self.vad_always = vad_always
        self.drop_bgm = drop_bgm
        self.allowed_languages = tuple(allowed_languages)
        self.min_relative_level_db = min_relative_level_db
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

    def _decode(self, chunks: list[np.ndarray]) -> list[Segment]:
        streams = []
        for c in chunks:
            s = self._recognizer.create_stream()
            s.accept_waveform(SAMPLE_RATE, c)
            streams.append(s)
        if len(streams) == 1:
            self._recognizer.decode_stream(streams[0])
        else:
            self._recognizer.decode_streams(streams)
        out: list[Segment] = []
        for c, s in zip(chunks, streams, strict=True):
            r = s.result
            out.append(
                Segment(
                    text=(r.text or "").strip(),
                    lang=_norm_tag(getattr(r, "lang", "")),
                    event=_norm_tag(getattr(r, "event", "")),
                    rms=_rms(c),
                    seconds=c.size / SAMPLE_RATE,
                )
            )
        return out

    def _filter_and_join(self, decoded: list[Segment]) -> str:
        kept, dropped = select_segments(
            decoded,
            language=self.language,
            drop_bgm=self.drop_bgm,
            allowed_languages=self.allowed_languages,
            min_relative_level_db=self.min_relative_level_db,
        )
        log.info("识别片段：共 %d，保留 %d，丢弃 %d", len(decoded), len(kept), len(dropped))
        for g, reason in dropped:
            log.info(
                "丢弃片段：原因=%s 时长=%.1fs rms=%.4f 语言=%s 事件=%s 文字=%r",
                reason,
                g.seconds,
                g.rms,
                g.lang or "-",
                g.event or "-",
                g.text,
            )
        return join_segments([g.text for g in kept])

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
            have_vad = bool(self.vad_model and self.vad_model.is_file())
            if have_vad and (self.vad_always or a.size > VAD_THRESHOLD_SECONDS * SAMPLE_RATE):
                segs = [s for s in self._vad_segments(a) if s.size >= SAMPLE_RATE // 10]
                if not segs:
                    log.info("识别片段：VAD 未切出人声，返回空")
                    return ""
                return self._filter_and_join(self._decode(segs))
            return self._filter_and_join(self._decode([a]))
