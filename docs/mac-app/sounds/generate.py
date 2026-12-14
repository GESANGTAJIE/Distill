"""Renders the three marimba sounds of the Mac app. Run: uv run python docs/mac-app/sounds/generate.py

Each one is built from struck resonances (modes), a short contact noise and a small room.
Files are 48 kHz 16-bit stereo WAV, so the Swift app can bundle them as they are.
"""

import wave
from pathlib import Path

import numpy as np

SR = 48000
HERE = Path(__file__).parent
rng = np.random.default_rng(7)


def seconds(n):
    return np.arange(int(n * SR)) / SR


def attack(x, ms):
    """Raised-cosine fade in, so nothing starts with a click."""
    n = max(2, int(ms / 1000 * SR))
    x[:n] *= 0.5 - 0.5 * np.cos(np.linspace(0, np.pi, n))
    return x


def band(x, low, high):
    """Soft-edged band-pass in the frequency domain."""
    f = np.fft.rfftfreq(len(x), 1 / SR)
    shape = 1 / (1 + (low / np.maximum(f, 1)) ** 4) / (1 + (f / high) ** 4)
    return np.fft.irfft(np.fft.rfft(x) * shape, len(x))


def modes(dur, partials, attack_ms=1.5):
    """Sum of decaying sines. partials: (frequency, gain, time to fall by 60 dB)."""
    t = seconds(dur)
    x = sum(g * np.sin(2 * np.pi * f * t) * np.exp(-6.9 * t / d) for f, g, d in partials)
    return attack(x, attack_ms)


def contact(ms, low, high, gain):
    """The moment two things touch: filtered noise that is gone within a few milliseconds."""
    t = seconds(0.06)
    x = band(rng.standard_normal(len(t)), low, high) * np.exp(-6.9 * t / (ms / 1000))
    return attack(x / np.abs(x).max() * gain, 0.4)


def place(*parts):
    """Mix of (start in seconds, signal)."""
    out = np.zeros(max(int(at * SR) + len(x) for at, x in parts))
    for at, x in parts:
        i = int(at * SR)
        out[i : i + len(x)] += x
    return out


def room(x, length, wet, bright):
    """Small stereo room: left and right get different tails, which gives the sound its size."""
    t = seconds(length)
    dry = np.concatenate([x, np.zeros(len(t))])
    sides = []
    for _ in range(2):
        tail = band(rng.standard_normal(len(t)), 250, bright) * np.exp(-6.9 * t / length)
        tail[: int(0.006 * SR)] = 0
        tail /= np.sqrt(np.sum(tail**2))
        size = len(dry) + len(tail)
        wash = np.fft.irfft(np.fft.rfft(dry, size) * np.fft.rfft(tail, size), size)[: len(dry)]
        sides.append(dry + wet * wash)
    return np.stack(sides, axis=1)


def wood(f, gain=1.0, ring=0.34):
    """Marimba bar under a soft mallet. Real bars are tuned so the overtones sit near 4x and 10x."""
    bar = modes(0.5, [(f, 1, ring), (f * 3.98, 0.2, ring * 0.3), (f * 9.9, 0.05, ring * 0.1)])
    return gain * place((0, bar), (0, contact(5, 300, 2200, 0.16)))


C5, G5 = 523.25, 783.99
SOUNDS = {
    "start": room(place((0, wood(C5, 0.8)), (0.085, wood(G5))), 0.28, 0.22, 5000),
    "stop": room(place((0, wood(G5, 0.8)), (0.085, wood(C5))), 0.28, 0.22, 5000),
    "error": room(place((0, wood(C5 / 2, 0.9, 0.2)), (0.13, wood(C5 / 2, 1, 0.24))), 0.22, 0.18, 2500),
}


def loudness(x):
    """Loudest 100 ms after removing lows the ear and laptop speakers barely reproduce."""
    mono = band(x.mean(axis=1), 220, 9000)
    n = int(0.1 * SR)
    power = np.convolve(mono**2, np.ones(n) / n)
    return np.sqrt(power.max())


def save(path, x):
    # Same perceived level for every file
    x = x * 0.1 / loudness(x)
    peak = np.abs(x).max()
    if peak > 0.8:  # -2 dBFS
        x = x * 0.8 / peak
    last = np.nonzero(np.abs(x).max(axis=1) > 0.0004)[0][-1]
    x = x[: last + 1]
    n = min(len(x), int(0.03 * SR))
    x[-n:] *= np.linspace(1, 0, n)[:, None] ** 2
    with wave.open(str(path), "wb") as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes((x * 32767).round().astype("<i2").tobytes())


if __name__ == "__main__":
    for kind, x in SOUNDS.items():
        save(HERE / f"{kind}.wav", x)
