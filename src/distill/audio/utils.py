"""波形工具：重采样、WAV 读写、音量。仅依赖 numpy 与标准库。"""

from __future__ import annotations

import wave
from pathlib import Path

import numpy as np


def to_mono_float32(audio: np.ndarray) -> np.ndarray:
    """转成一维 float32。多声道取平均；int16 按 /32768 归一化。"""
    a = np.asarray(audio)
    if a.dtype == np.int16:
        a = a.astype(np.float32) / 32768.0
    elif a.dtype == np.int32:
        a = a.astype(np.float32) / 2147483648.0
    else:
        a = a.astype(np.float32, copy=False)
    if a.ndim > 1:
        a = a.mean(axis=1) if a.shape[1] <= a.shape[0] else a.mean(axis=0)
    return np.ascontiguousarray(a, dtype=np.float32)


def resample(audio: np.ndarray, src_rate: int, dst_rate: int = 16000) -> np.ndarray:
    """窗函数 sinc 低通 + 线性插值重采样（仅 numpy）。"""
    a = to_mono_float32(audio)
    if src_rate <= 0 or dst_rate <= 0:
        raise ValueError("采样率必须为正数")
    if src_rate == dst_rate or a.size == 0:
        return a
    if dst_rate < src_rate:
        # 低通截止频率取目标奈奎斯特的 ~0.9 倍，防混叠
        fc = 0.45 * dst_rate / src_rate  # 归一化到 src_rate（cycles/sample）
        ratio = src_rate / dst_rate
        half = max(8, int(np.ceil(8 * ratio)))
        n = np.arange(-half, half + 1, dtype=np.float64)
        h = 2 * fc * np.sinc(2 * fc * n) * np.blackman(2 * half + 1)
        h /= h.sum()
        padded = np.pad(a.astype(np.float64), (half, half), mode="edge")
        a = np.convolve(padded, h, mode="valid").astype(np.float32)
    n_out = int(round(a.size * dst_rate / src_rate))
    if n_out <= 0:
        return np.zeros(0, dtype=np.float32)
    pos = np.arange(n_out, dtype=np.float64) * (src_rate / dst_rate)
    pos = np.minimum(pos, a.size - 1)
    return np.interp(pos, np.arange(a.size), a).astype(np.float32)


def write_wav(path: str | Path, audio: np.ndarray, sample_rate: int) -> None:
    """写 16-bit PCM 单声道 WAV。"""
    a = np.clip(to_mono_float32(audio), -1.0, 1.0)
    pcm = (a * 32767.0).astype("<i2")
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(int(sample_rate))
        w.writeframes(pcm.tobytes())


def read_wav(path: str | Path) -> tuple[np.ndarray, int]:
    """读 PCM WAV（8/16/24/32 位），返回单声道 float32 与采样率。"""
    with wave.open(str(path), "rb") as w:
        n_ch, width, rate, n = w.getnchannels(), w.getsampwidth(), w.getframerate(), w.getnframes()
        raw = w.readframes(n)
    if width == 1:
        a = (np.frombuffer(raw, dtype=np.uint8).astype(np.float32) - 128.0) / 128.0
    elif width == 2:
        a = np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768.0
    elif width == 3:
        b = np.frombuffer(raw, dtype=np.uint8).reshape(-1, 3)
        i = (b[:, 0].astype(np.int32) | (b[:, 1].astype(np.int32) << 8) | (b[:, 2].astype(np.int32) << 16))
        i = np.where(i & 0x800000, i - 0x1000000, i)
        a = i.astype(np.float32) / 8388608.0
    elif width == 4:
        a = np.frombuffer(raw, dtype="<i4").astype(np.float32) / 2147483648.0
    else:
        raise ValueError(f"不支持的 WAV 位宽：{width * 8}")
    if n_ch > 1:
        a = a[: (a.size // n_ch) * n_ch].reshape(-1, n_ch).mean(axis=1)
    return np.ascontiguousarray(a, dtype=np.float32), rate


def peak(audio: np.ndarray) -> float:
    a = np.asarray(audio)
    return float(np.max(np.abs(a))) if a.size else 0.0


def rms(audio: np.ndarray) -> float:
    a = np.asarray(audio, dtype=np.float64)
    return float(np.sqrt(np.mean(a * a))) if a.size else 0.0
