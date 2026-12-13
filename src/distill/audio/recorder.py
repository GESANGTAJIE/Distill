"""麦克风录音。sounddevice 在函数内延迟导入（Linux 云端没有 PortAudio）。"""

from __future__ import annotations

import threading
import time
from collections.abc import Callable
from typing import Any

import numpy as np

from .utils import resample, rms, to_mono_float32

TARGET_RATE = 16000
LEVEL_GAIN = 8.0
LEVEL_SMOOTH = 0.5  # 新块权重


class RecorderError(Exception):
    """录音失败（消息为面向用户的中文）。"""


def _import_sounddevice() -> Any:
    try:
        import sounddevice as sd
    except Exception as e:  # ImportError 或 PortAudio 缺失 OSError
        raise RecorderError(f"无法加载录音组件（sounddevice / PortAudio）：{e}") from e
    return sd


class ChunkBuffer:
    """纯逻辑：累积音频块、平滑音量、拼接与上限控制（线程安全）。"""

    def __init__(self, sample_rate: int, max_seconds: float = 300) -> None:
        self.sample_rate = sample_rate
        self.max_seconds = max_seconds
        self._chunks: list[np.ndarray] = []
        self._frames = 0
        self._level = 0.0
        self._lock = threading.Lock()

    def add(self, block: np.ndarray) -> None:
        mono = to_mono_float32(block).copy()
        if mono.size == 0:
            return
        with self._lock:
            limit = int(self.max_seconds * self.sample_rate)
            room = limit - self._frames
            if room > 0:
                part = mono[:room]
                self._chunks.append(part)
                self._frames += part.size
            inst = min(1.0, rms(mono) * LEVEL_GAIN)
            self._level = LEVEL_SMOOTH * inst + (1 - LEVEL_SMOOTH) * self._level

    @property
    def level(self) -> float:
        with self._lock:
            return float(min(1.0, max(0.0, self._level)))

    @property
    def frames(self) -> int:
        with self._lock:
            return self._frames

    @property
    def seconds(self) -> float:
        return self.frames / self.sample_rate if self.sample_rate else 0.0

    def concat(self) -> np.ndarray:
        with self._lock:
            if not self._chunks:
                return np.zeros(0, dtype=np.float32)
            return np.concatenate(self._chunks).astype(np.float32, copy=False)

    def clear(self) -> None:
        with self._lock:
            self._chunks = []
            self._frames = 0
            self._level = 0.0


def list_input_devices() -> list[dict]:
    sd = _import_sounddevice()
    try:
        devices = sd.query_devices()
        default_in = sd.default.device[0]
    except Exception as e:
        raise RecorderError(f"无法枚举音频设备：{e}") from e
    out = []
    for i, d in enumerate(devices):
        if d.get("max_input_channels", 0) > 0:
            out.append(
                {
                    "index": i,
                    "name": d["name"],
                    "default_samplerate": float(d.get("default_samplerate", 0)),
                    "is_default": i == default_in,
                }
            )
    return out


def _resolve_device(sd: Any, device: str | None) -> int | None:
    if not device:
        return None
    wanted = device.lower()
    for d in list_input_devices():
        if wanted in d["name"].lower():
            return d["index"]
    raise RecorderError(f"找不到名称包含「{device}」的麦克风，请检查配置里的 input_device")


class SoundDeviceRecorder:
    def __init__(
        self,
        device: str | None = None,
        max_seconds: float = 300,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self.device = device or None
        self.max_seconds = max_seconds
        self._clock = clock
        self._stream: Any = None
        self._buf: ChunkBuffer | None = None
        self._rate = TARGET_RATE
        self._t0: float | None = None
        self._lock = threading.Lock()

    def start(self) -> None:
        with self._lock:
            if self._stream is not None:
                return
            sd = _import_sounddevice()
            idx = _resolve_device(sd, self.device)
            try:
                info = sd.query_devices(idx, "input")
                rate = int(info["default_samplerate"]) or TARGET_RATE
                buf = ChunkBuffer(rate, self.max_seconds)

                def callback(indata, frames, time_info, status):  # noqa: ANN001
                    buf.add(indata)

                stream = sd.InputStream(
                    device=idx,
                    channels=1,
                    samplerate=rate,
                    dtype="float32",
                    callback=callback,
                )
                stream.start()
            except RecorderError:
                raise
            except Exception as e:
                raise RecorderError(
                    f"无法打开麦克风：{e}。请检查系统设置 → 隐私与安全性 → 麦克风 是否允许本程序"
                ) from e
            self._stream, self._buf, self._rate = stream, buf, rate
            self._t0 = self._clock()

    def _close(self) -> ChunkBuffer | None:
        with self._lock:
            stream, buf = self._stream, self._buf
            self._stream = self._buf = self._t0 = None
        if stream is not None:
            try:
                stream.stop()
            finally:
                try:
                    stream.close()
                except Exception:
                    pass
        return buf

    def stop(self) -> tuple[np.ndarray, int]:
        buf = self._close()
        if buf is None:
            return np.zeros(0, dtype=np.float32), TARGET_RATE
        return resample(buf.concat(), buf.sample_rate, TARGET_RATE), TARGET_RATE

    def cancel(self) -> None:
        self._close()

    @property
    def level(self) -> float:
        buf = self._buf
        return buf.level if buf is not None else 0.0

    @property
    def elapsed(self) -> float:
        t0 = self._t0
        return max(0.0, self._clock() - t0) if t0 is not None else 0.0


def record_seconds(seconds: float, device: str | None = None) -> tuple[np.ndarray, int]:
    rec = SoundDeviceRecorder(device=device, max_seconds=seconds)
    rec.start()
    try:
        time.sleep(seconds)
    except BaseException:
        rec.cancel()
        raise
    return rec.stop()
