"""S5: compare Python SenseVoiceTranscriber with the Swift distill-transcribe on the same wav files.

Usage: uv run python mac/Tools/s5_compare.py [--user-audio] 
Prints aggregates only (counts, durations, timings, difference types). Never prints file names or text.
"""

from __future__ import annotations

import json
import statistics
import subprocess
import sys
import time
from pathlib import Path

from distill.audio.utils import read_wav
from distill.paths import audio_dir, models_dir
from distill.stt.sensevoice import SenseVoiceTranscriber

REPEAT = 3
CLI = Path(__file__).resolve().parents[1] / "DistillKit/.build/release/distill-transcribe"


def diff_kind(a: str, b: str) -> str:
    strip = lambda s: "".join(ch for ch in s if ch.isalnum())  # noqa: E731
    if strip(a) == strip(b):
        return "仅标点或空白不同"
    return "文字内容不同"


def py_pass(tr: SenseVoiceTranscriber, files: list[Path]) -> tuple[list[str], list[float]]:
    texts, medians = [], []
    for f in files:
        audio, sr = read_wav(f)
        times = []
        for _ in range(REPEAT):
            t = time.perf_counter()
            text = tr.transcribe(audio, sr)
            times.append(time.perf_counter() - t)
        texts.append(text)
        medians.append(statistics.median(times))
    return texts, medians


def run_set(name: str, files: list[Path]) -> None:
    if not files:
        print(f"[{name}] 没有文件")
        return
    root = models_dir()
    tr = SenseVoiceTranscriber(root / "sensevoice", vad_model=root / "silero_vad.onnx")
    tr.load()
    batch_text, batch_time = py_pass(tr, files)  # Python default: all VAD segments decoded as one batch
    original = tr._decode

    def decode_single(chunks):  # one stream per call, like the Swift port
        out = []
        for c in chunks:
            out += original([c])
        return out

    tr._decode = decode_single
    single_text, single_time = py_pass(tr, files)
    out = subprocess.run(
        [str(CLI), "--repeat", str(REPEAT), *map(str, files)], capture_output=True, text=True, check=True
    )
    sw = json.loads(out.stdout)
    sw_time = [statistics.median(r["recognizeSeconds"]) for r in sw["results"]]
    secs = sum(r["audioSeconds"] for r in sw["results"])
    unstable = sum(not r["stableAcrossRuns"] for r in sw["results"])
    print(f"[{name}] 条数 {len(files)}，总时长 {secs:.1f}s，Swift 多次结果不稳定 {unstable} 条，加载耗时 Swift {sw['loadSeconds']:.2f}s")
    for label, texts, times in (("Python 批量解码（默认）", batch_text, batch_time), ("Python 逐段解码", single_text, single_time)):
        kinds = [diff_kind(p, r["text"]) for p, r in zip(texts, sw["results"], strict=True) if p != r["text"]]
        print(f"  对比 {label}：逐字一致 {len(files) - len(kinds)}/{len(files)}，差异类型 {sorted(set(kinds))}；"
              f"识别耗时 Python {sum(times):.2f}s / Swift {sum(sw_time):.2f}s = {sum(sw_time) / sum(times):.2f}")


if __name__ == "__main__":
    test = sorted((models_dir() / "sensevoice" / "test_wavs").glob("*.wav"))
    run_set("官方测试音频", test)
    if "--user-audio" in sys.argv:
        run_set("用户录音", sorted(audio_dir().glob("*.wav")))
