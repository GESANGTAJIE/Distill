import numpy as np
import pytest

from distill.audio.utils import peak, read_wav, resample, rms, to_mono_float32, write_wav


def sine(freq, rate, secs=1.0, amp=0.5):
    t = np.arange(int(rate * secs)) / rate
    return (amp * np.sin(2 * np.pi * freq * t)).astype(np.float32)


def dominant_freq(x, rate):
    spec = np.abs(np.fft.rfft(x * np.hanning(x.size)))
    return np.fft.rfftfreq(x.size, 1 / rate)[int(np.argmax(spec))]


def test_resample_identity():
    x = sine(440, 16000)
    y = resample(x, 16000, 16000)
    assert y.dtype == np.float32
    np.testing.assert_array_equal(x, y)


@pytest.mark.parametrize("src", [48000, 44100, 32000])
def test_resample_down_keeps_frequency_and_length(src):
    x = sine(1000, src, 1.0)
    y = resample(x, src, 16000)
    assert abs(y.size - 16000) <= 1
    assert abs(dominant_freq(y, 16000) - 1000) < 5
    assert abs(rms(y[500:-500]) - 0.5 / np.sqrt(2)) < 0.03


def test_resample_removes_aliasing():
    x = sine(15000, 48000)  # 超过 16k 的奈奎斯特 8k
    y = resample(x, 48000, 16000)
    assert rms(y[500:-500]) < 0.02


def test_resample_up():
    x = sine(500, 8000)
    y = resample(x, 8000, 16000)
    assert abs(y.size - 16000) <= 1
    assert abs(dominant_freq(y, 16000) - 500) < 5


def test_resample_empty_and_bad_rate():
    assert resample(np.zeros(0, dtype=np.float32), 48000).size == 0
    with pytest.raises(ValueError):
        resample(sine(100, 8000), 0)


def test_to_mono_float32():
    st = np.stack([np.ones(10), -np.ones(10)], axis=1)
    m = to_mono_float32(st)
    assert m.shape == (10,) and m.dtype == np.float32 and np.allclose(m, 0)
    i16 = np.array([0, 16384, -32768], dtype=np.int16)
    np.testing.assert_allclose(to_mono_float32(i16), [0, 0.5, -1.0])


def test_wav_roundtrip(tmp_path):
    x = sine(300, 16000, 0.5)
    p = tmp_path / "a.wav"
    write_wav(p, x, 16000)
    y, sr = read_wav(p)
    assert sr == 16000 and y.size == x.size
    assert np.max(np.abs(x - y)) < 1e-3


def test_wav_clips(tmp_path):
    p = tmp_path / "c.wav"
    write_wav(p, np.array([2.0, -2.0], dtype=np.float32), 8000)
    y, _ = read_wav(p)
    assert y[0] > 0.99 and y[1] < -0.99


def test_peak_rms():
    x = np.array([0.5, -1.0, 0.5, 0.0], dtype=np.float32)
    assert peak(x) == 1.0
    assert rms(x) == pytest.approx(np.sqrt((0.25 + 1 + 0.25) / 4))
    assert peak(np.zeros(0)) == 0.0 and rms(np.zeros(0)) == 0.0
