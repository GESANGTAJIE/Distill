import sys
import types

import numpy as np
import pytest

from distill.audio import recorder as rec
from distill.audio.recorder import ChunkBuffer, RecorderError, SoundDeviceRecorder
from distill.interfaces import Recorder


def test_chunkbuffer_concat_and_seconds():
    b = ChunkBuffer(1000)
    b.add(np.ones((100, 1), dtype=np.float32))
    b.add(np.zeros(50, dtype=np.float32))
    assert b.frames == 150 and b.seconds == 0.15
    out = b.concat()
    assert out.shape == (150,) and out[0] == 1 and out[-1] == 0


def test_chunkbuffer_copies_input():
    b = ChunkBuffer(1000)
    blk = np.ones(10, dtype=np.float32)
    b.add(blk)
    blk[:] = 0
    assert b.concat().sum() == 10


def test_chunkbuffer_level_smoothing_and_clamp():
    b = ChunkBuffer(1000)
    assert b.level == 0
    b.add(np.full(100, 0.5, dtype=np.float32))  # rms*8 = 4 -> clamp 1, smoothed 0.5
    assert b.level == pytest.approx(0.5)
    b.add(np.full(100, 0.5, dtype=np.float32))
    assert b.level == pytest.approx(0.75)
    for _ in range(20):
        b.add(np.zeros(100, dtype=np.float32))
    assert b.level < 0.01


def test_chunkbuffer_max_seconds():
    b = ChunkBuffer(100, max_seconds=1)
    b.add(np.ones(80, dtype=np.float32))
    b.add(np.ones(80, dtype=np.float32))
    b.add(np.ones(80, dtype=np.float32))
    assert b.frames == 100


def test_chunkbuffer_clear_and_empty():
    b = ChunkBuffer(1000)
    assert b.concat().size == 0
    b.add(np.ones(10, dtype=np.float32))
    b.clear()
    assert b.frames == 0 and b.level == 0


class FakeStream:
    instances = []

    def __init__(self, **kw):
        self.kw = kw
        self.started = self.stopped = self.closed = False
        FakeStream.instances.append(self)

    def start(self):
        self.started = True

    def stop(self):
        self.stopped = True

    def close(self):
        self.closed = True

    def feed(self, block):
        self.kw["callback"](block.reshape(-1, 1), len(block), None, None)


def make_fake_sd(rate=48000, fail=False):
    sd = types.ModuleType("sounddevice")
    devs = [
        {"name": "Speakers", "max_input_channels": 0, "default_samplerate": 44100.0},
        {"name": "MacBook Pro Microphone", "max_input_channels": 1, "default_samplerate": float(rate)},
        {"name": "USB Mic", "max_input_channels": 2, "default_samplerate": 44100.0},
    ]

    def query_devices(idx=None, kind=None):
        if idx is None and kind is None:
            return devs
        return devs[idx if idx is not None else 1]

    sd.query_devices = query_devices
    sd.default = types.SimpleNamespace(device=(1, 0))

    def InputStream(**kw):
        if fail:
            raise OSError("denied")
        return FakeStream(**kw)

    sd.InputStream = InputStream
    return sd


@pytest.fixture
def fake_sd(monkeypatch):
    FakeStream.instances.clear()
    sd = make_fake_sd()
    monkeypatch.setitem(sys.modules, "sounddevice", sd)
    return sd


def test_protocol_conformance():
    assert isinstance(SoundDeviceRecorder(), Recorder)


def test_record_cycle_resamples_to_16k(fake_sd):
    t = [100.0]
    r = SoundDeviceRecorder(clock=lambda: t[0])
    assert r.elapsed == 0 and r.level == 0
    r.start()
    st = FakeStream.instances[0]
    assert st.started and st.kw["samplerate"] == 48000 and st.kw["channels"] == 1
    assert st.kw["dtype"] == "float32" and st.kw["device"] is None
    tt = np.arange(48000) / 48000
    sig = (0.3 * np.sin(2 * np.pi * 1000 * tt)).astype(np.float32)
    for i in range(0, 48000, 4800):
        st.feed(sig[i : i + 4800])
    t[0] = 101.5
    assert r.elapsed == pytest.approx(1.5)
    assert r.level > 0
    audio, sr = r.stop()
    assert sr == 16000 and audio.dtype == np.float32
    assert abs(audio.size - 16000) <= 1
    assert st.stopped and st.closed
    assert r.elapsed == 0 and r.level == 0


def test_cancel_discards(fake_sd):
    r = SoundDeviceRecorder()
    r.start()
    st = FakeStream.instances[0]
    st.feed(np.ones(100, dtype=np.float32))
    r.cancel()
    assert st.closed
    audio, sr = r.stop()
    assert audio.size == 0 and sr == 16000


def test_start_idempotent(fake_sd):
    r = SoundDeviceRecorder()
    r.start()
    r.start()
    assert len(FakeStream.instances) == 1
    r.cancel()


def test_device_name_match(fake_sd):
    r = SoundDeviceRecorder(device="usb")
    r.start()
    assert FakeStream.instances[0].kw["device"] == 2
    r.cancel()


def test_device_not_found(fake_sd):
    with pytest.raises(RecorderError, match="找不到"):
        SoundDeviceRecorder(device="nope").start()


def test_open_failure_is_recorder_error(monkeypatch):
    monkeypatch.setitem(sys.modules, "sounddevice", make_fake_sd(fail=True))
    with pytest.raises(RecorderError, match="麦克风"):
        SoundDeviceRecorder().start()


def test_missing_sounddevice(monkeypatch):
    monkeypatch.setitem(sys.modules, "sounddevice", None)
    with pytest.raises(RecorderError):
        SoundDeviceRecorder().start()


def test_list_input_devices(fake_sd):
    devs = rec.list_input_devices()
    assert [d["name"] for d in devs] == ["MacBook Pro Microphone", "USB Mic"]
    assert devs[0]["is_default"] and not devs[1]["is_default"]
    assert set(devs[0]) == {"index", "name", "default_samplerate", "is_default"}


def test_record_seconds(fake_sd, monkeypatch):
    def fake_sleep(s):
        FakeStream.instances[0].feed(np.full(4800, 0.1, dtype=np.float32))

    monkeypatch.setattr(rec.time, "sleep", fake_sleep)
    audio, sr = rec.record_seconds(0.1)
    assert sr == 16000 and abs(audio.size - 1600) <= 1
