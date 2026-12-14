"""Controller 状态机测试：假 Recorder / Pipeline / Output / Feedback / History + 假时钟 + sync=True。"""

from __future__ import annotations

import threading
import time
from types import SimpleNamespace

import numpy as np
import pytest

from distill.controller import Controller
from distill.interfaces import (
    AppInfo,
    Cancelled,
    DeliveryStatus,
    Effective,
    Mode,
    Phase,
    PipelineResult,
)


class Clock:
    def __init__(self):
        self.t = 100.0

    def __call__(self):
        return self.t

    def advance(self, dt):
        self.t += dt


class FakeCfg:
    def __init__(self, auto_send=True, keep_audio=False, history=True):
        self.hotkey = SimpleNamespace(tap_threshold_ms=350)
        self.audio = SimpleNamespace(min_seconds=0.5, max_seconds=300)
        self.history = SimpleNamespace(enabled=history, keep_audio=keep_audio)
        self.output = SimpleNamespace(mode="pyramid", auto_send=auto_send, send_key="enter")
        self.auto_send = auto_send
        self.overrides = {}
        self.updates = []
        self.effective_calls = []

    def effective(self, bundle_id):
        self.effective_calls.append(bundle_id)
        if bundle_id in self.overrides:
            return self.overrides[bundle_id]
        return Effective(mode=Mode.PYRAMID, auto_send=self.auto_send, send_key="enter")

    def update(self, key, value):
        self.updates.append((key, value))


class FakeRecorder:
    def __init__(self, seconds=2.0):
        self.seconds = seconds
        self.events = []
        self.elapsed = 0.0
        self.level = 0.3
        self.fail_start = False

    def start(self):
        if self.fail_start:
            raise RuntimeError("没有麦克风")
        self.events.append("start")

    def stop(self):
        self.events.append("stop")
        return np.zeros(int(16000 * self.seconds), dtype=np.float32), 16000

    def cancel(self):
        self.events.append("cancel")


class FakePipeline:
    stt_name = "fake"

    def __init__(self, log):
        self.log = log
        self.calls = []
        self.hook = None
        self.raw = "你好世界"
        self.result = None
        self.exc = None

    def process_audio(self, audio, sample_rate, mode, cancel=None, on_transcript=None):
        self.calls.append((mode, cancel))
        self.log.append("pipeline")
        if on_transcript and self.raw:
            on_transcript(self.raw)
        if self.hook:
            self.hook()
        if self.exc:
            raise self.exc
        if cancel is not None and cancel.is_set() and self.result is None:
            raise Cancelled()
        return self.result or PipelineResult(
            raw_text=self.raw,
            cleaned_text=self.raw,
            final_text="整理后的文字",
            mode=mode,
            used_llm=True,
            llm_model="qwen",
            fallback=False,
            error=None,
            audio_seconds=2.0,
            stt_ms=100,
            llm_ms=200,
            total_ms=300,
        )


class FakeOutput:
    def __init__(self, log):
        self.log = log
        self.delivered = []
        self.copied = []
        self.app = AppInfo("Chat", "com.example.chat", 42)
        self.status = DeliveryStatus.SENT
        self.deliver_exc = None

    def frontmost_app(self):
        return self.app

    def deliver(self, text, *, target, auto_send, send_key):
        self.log.append("deliver")
        if self.deliver_exc:
            raise self.deliver_exc
        self.delivered.append(
            SimpleNamespace(text=text, target=target, auto_send=auto_send, send_key=send_key)
        )
        return self.status

    def copy(self, text):
        self.copied.append(text)


class FakeFeedback:
    def __init__(self):
        self.sounds = []
        self.notes = []

    def play(self, sound):
        self.sounds.append(sound)

    def notify(self, title, message):
        self.notes.append((title, message))


class FakeHistory:
    def __init__(self, log):
        self.log = log
        self.records = {}
        self.next_id = 1
        self.updates = []

    def add(self, record):
        self.log.append(f"history.add:{record.status}")
        rid = self.next_id
        self.next_id += 1
        record.id = rid
        self.records[rid] = record
        return rid

    def update(self, record_id, **fields):
        self.log.append(f"history.update:{fields.get('status')}")
        self.updates.append((record_id, fields))
        for k, v in fields.items():
            setattr(self.records[record_id], k, v)


@pytest.fixture
def env():
    log = []
    clock = Clock()
    cfg = FakeCfg()
    rec = FakeRecorder()
    pipe = FakePipeline(log)
    out = FakeOutput(log)
    fb = FakeFeedback()
    hist = FakeHistory(log)
    saved = []

    def save_audio(audio, sr):
        saved.append(len(audio))
        return "/tmp/x.wav"

    ctl = Controller(cfg, rec, pipe, out, fb, history=hist, save_audio=save_audio, clock=clock, sync=True)
    return SimpleNamespace(
        log=log, clock=clock, cfg=cfg, rec=rec, pipe=pipe, out=out, fb=fb, hist=hist, ctl=ctl, saved=saved
    )


def hold_and_release(e, hold=1.0):
    e.ctl.post("trigger_down")
    e.clock.advance(hold)
    e.ctl.post("trigger_up")


# ---------------------------------------------------------------- 基本流程


def test_hold_release_processes_and_sends(env):
    e = env
    e.ctl.post("trigger_down")
    assert e.ctl.snapshot().phase == Phase.RECORDING
    assert e.ctl.is_busy()
    assert e.fb.sounds == ["start"]
    e.clock.advance(1.0)
    e.ctl.post("trigger_up")
    st = e.ctl.snapshot()
    assert st.phase == Phase.IDLE and not e.ctl.is_busy()
    assert e.out.delivered[0].text == "整理后的文字"
    assert e.out.delivered[0].auto_send is True
    assert e.out.delivered[0].send_key == "enter"
    assert e.out.delivered[0].target == e.out.app
    assert e.cfg.effective_calls == ["com.example.chat"]
    assert e.fb.sounds == ["start", "stop", "done"]
    assert st.flash == "✅ 已发送" and st.flash_kind == "ok"
    assert st.last_text == "整理后的文字"
    assert st.history_version == 1
    assert e.pipe.calls[0][0] == Mode.PYRAMID


def test_tap_goes_hands_free_then_tap_stops(env):
    e = env
    e.ctl.post("trigger_down")
    e.clock.advance(0.1)
    e.ctl.post("trigger_up")
    st = e.ctl.snapshot()
    assert st.phase == Phase.RECORDING and st.locked
    assert not e.out.delivered
    e.clock.advance(5)
    e.ctl.post("trigger_down")  # 再按一次结束
    assert e.out.delivered  # sync：已处理完
    e.ctl.post("trigger_up")  # 对应的 up 被忽略
    assert e.ctl.snapshot().phase == Phase.IDLE
    assert len(e.out.delivered) == 1
    assert e.rec.events == ["start", "stop"]


def test_threshold_boundary(env):
    e = env
    e.ctl.post("trigger_down", t=0.0)
    e.ctl.post("trigger_up", t=0.35)  # 恰为阈值：算按住
    assert e.out.delivered


def test_explicit_event_time_is_used(env):
    e = env
    e.ctl.post("trigger_down", t=10.0)
    e.clock.advance(50)  # 回调延迟不应影响轻点判定
    e.ctl.post("trigger_up", t=10.1)
    assert e.ctl.snapshot().locked


def test_other_key_while_held_cancels_silently(env):
    e = env
    e.ctl.post("trigger_down")
    e.ctl.post("other_key")
    st = e.ctl.snapshot()
    assert st.phase == Phase.IDLE and st.flash is None
    assert e.rec.events == ["start", "cancel"]
    assert e.fb.sounds == ["start"]  # 静默：没有 cancel 提示音
    e.ctl.post("trigger_up")  # 被忽略
    assert e.ctl.snapshot().phase == Phase.IDLE
    assert not e.out.delivered


def test_other_key_ignored_when_locked_or_idle(env):
    e = env
    e.ctl.post("other_key")
    assert e.ctl.snapshot().phase == Phase.IDLE
    hold_and_release(e, 0.1)  # 免提
    e.ctl.post("other_key")
    assert e.ctl.snapshot().phase == Phase.RECORDING


def test_esc_in_recording(env):
    e = env
    hold_and_release(e, 0.1)  # 免提
    e.ctl.post("cancel")
    st = e.ctl.snapshot()
    assert st.phase == Phase.IDLE
    assert st.flash == "已取消" and st.flash_kind == "warn"
    assert e.fb.sounds[-1] == "cancel"
    assert e.rec.events == ["start", "cancel"]
    assert not e.pipe.calls


def test_esc_in_processing_never_delivers(env):
    e = env
    e.pipe.hook = lambda: e.ctl.post("cancel")  # sync：任务运行期间按 Esc
    e.pipe.result = PipelineResult("你好世界", "你好世界", "不该被送达", Mode.PYRAMID, True, "q", False, None)
    hold_and_release(e)
    assert not e.out.delivered
    st = e.ctl.snapshot()
    assert st.phase == Phase.IDLE and st.flash == "已取消"
    assert e.fb.sounds[-1] == "cancel"
    assert e.pipe.calls[0][1].is_set()
    assert e.hist.records[1].status == "cancelled"


def test_cancelled_exception_marks_history(env):
    e = env
    e.pipe.exc = Cancelled()
    hold_and_release(e)
    assert not e.out.delivered
    assert e.hist.records[1].status == "cancelled"
    assert e.ctl.snapshot().phase == Phase.IDLE


def test_superseded_job_never_delivers_even_if_pipeline_ignores_cancel(env):
    e = env
    seen = {}

    def hook():
        e.ctl.post("cancel")
        # 取消后马上开始新一轮录音
        e.ctl.post("trigger_down")
        seen["phase"] = e.ctl.snapshot().phase

    e.pipe.hook = hook
    e.pipe.result = PipelineResult("a", "a", "旧任务文字", Mode.PYRAMID, False, None, False, None)
    hold_and_release(e)
    assert not e.out.delivered
    assert seen["phase"] == Phase.RECORDING
    # 旧任务收尾不能把新的录音状态改回 IDLE
    assert e.ctl.snapshot().phase == Phase.RECORDING


def test_max_seconds_auto_finish_via_tick(env):
    e = env
    e.ctl.post("trigger_down")
    e.rec.elapsed = 10
    e.ctl.post("tick")
    assert e.ctl.snapshot().phase == Phase.RECORDING
    e.rec.elapsed = 300
    e.ctl.post("tick")
    assert e.out.delivered
    assert e.ctl.snapshot().phase == Phase.IDLE
    e.ctl.post("trigger_up")  # 按住时超时结束，之后的松开被忽略
    assert e.ctl.snapshot().phase == Phase.IDLE
    assert len(e.out.delivered) == 1


def test_max_seconds_in_hands_free(env):
    e = env
    hold_and_release(e, 0.1)
    e.rec.elapsed = 301
    e.ctl.post("tick")
    assert len(e.out.delivered) == 1


def test_tick_in_idle_is_noop(env):
    env.ctl.post("tick")
    assert env.ctl.snapshot().phase == Phase.IDLE


def test_trigger_during_processing_ignored_and_matching_up_ignored(env):
    e = env
    seen = {}

    def hook():
        e.ctl.post("trigger_down")
        e.ctl.post("trigger_up")
        seen["state"] = e.ctl.snapshot()

    e.pipe.hook = hook
    hold_and_release(e)
    st = seen["state"]
    assert st.phase == Phase.PROCESSING
    assert st.flash == "上一段还在整理，请稍候" and st.flash_kind == "warn"
    assert e.rec.events == ["start", "stop"]  # 没有开始第二次录音
    assert len(e.out.delivered) == 1
    # 之后一次完整录音仍然正常（旧的 ignore 标志已被消费）
    hold_and_release(e)
    assert len(e.out.delivered) == 2


def test_stale_ignore_flag_reset_on_new_recording(env):
    e = env
    hold_and_release(e, 0.1)
    e.ctl.post("trigger_down")  # 结束免提，设置 ignore_next_up
    # 上一个 up 丢失；直接开始新录音
    e.ctl.post("trigger_down")
    assert e.ctl.snapshot().phase == Phase.RECORDING
    e.clock.advance(1)
    e.ctl.post("trigger_up")
    assert len(e.out.delivered) == 2


# ---------------------------------------------------------------- 历史


def test_history_written_before_deliver_then_updated(env):
    e = env
    e.cfg.history.keep_audio = True
    hold_and_release(e)
    assert e.log == [
        "pipeline",
        "history.add:processing",
        "deliver",
        "history.update:sent",
    ]
    rec = e.hist.records[1]
    assert rec.status == "sent"
    assert rec.raw_text == "你好世界" and rec.final_text == "整理后的文字"
    assert rec.app_bundle_id == "com.example.chat" and rec.app_name == "Chat"
    assert rec.audio_path == "/tmp/x.wav" and e.saved == [32000]
    assert rec.stt_engine == "fake" and rec.stt_ms == 100 and rec.llm_model == "qwen"
    assert rec.mode == "pyramid" and rec.total_ms == 300
    assert e.ctl.snapshot().history_version == 1


def test_audio_not_saved_when_keep_audio_false(env):
    hold_and_release(env)
    assert env.saved == []
    assert env.hist.records[1].audio_path is None


def test_history_disabled(env):
    e = env
    e.cfg.history.enabled = False
    hold_and_release(e)
    assert not e.hist.records
    assert e.out.delivered


def test_history_added_after_deliver_when_no_transcript_callback(env):
    e = env
    e.pipe.raw = ""  # 不触发 on_transcript
    e.pipe.result = PipelineResult("原文", "原文", "最终", Mode.PYRAMID, False, None, False, None)
    hold_and_release(e)
    assert e.log == ["pipeline", "deliver", "history.add:sent"]


def test_history_failure_does_not_block_delivery(env):
    e = env

    def boom(record):
        raise OSError("disk full")

    e.hist.add = boom
    hold_and_release(e)
    assert e.out.delivered


# ---------------------------------------------------------------- 结果分支


def test_fallback_disables_auto_send_and_notifies(env):
    e = env
    e.pipe.result = PipelineResult(
        "你好", "你好", "你好", Mode.PYRAMID, False, None, True, "整理失败：大模型超时"
    )
    e.out.status = DeliveryStatus.PASTED
    hold_and_release(e)
    assert e.out.delivered[0].auto_send is False
    st = e.ctl.snapshot()
    assert st.flash == "整理失败，已粘贴原文（未发送）" and st.flash_kind == "warn"
    assert e.fb.notes and "大模型超时" in e.fb.notes[0][1]
    assert e.fb.sounds[-1] == "error"
    assert e.hist.records[1].status == "pasted"


def test_empty_result_does_not_deliver(env):
    e = env
    e.pipe.raw = ""
    e.pipe.result = PipelineResult("", "", "", Mode.PYRAMID, False, None, False, "没有检测到声音")
    hold_and_release(e)
    assert not e.out.delivered
    st = e.ctl.snapshot()
    assert st.flash == "没有检测到声音" and st.flash_kind == "warn"
    assert st.phase == Phase.IDLE
    assert not e.hist.records


def test_empty_result_marks_existing_record(env):
    e = env
    e.pipe.result = PipelineResult("嗯", "", "", Mode.PYRAMID, False, None, False, None)
    hold_and_release(e)
    assert not e.out.delivered
    assert e.hist.records[1].status == "empty"
    assert e.ctl.snapshot().flash == "没有识别到内容"


def test_exception_in_pipeline_copies_raw_and_notifies(env):
    e = env
    e.pipe.exc = RuntimeError("boom")
    hold_and_release(e)
    assert not e.out.delivered
    assert e.out.copied == ["你好世界"]
    st = e.ctl.snapshot()
    assert st.flash_kind == "error" and "原文已复制到剪贴板" in st.flash
    assert e.fb.notes[0][0] == "Distill 出错"
    assert e.fb.sounds[-1] == "error"
    assert e.hist.records[1].status == "error"
    assert st.phase == Phase.IDLE


def test_exception_before_transcript_does_not_copy(env):
    e = env
    e.pipe.raw = ""
    e.pipe.exc = RuntimeError("stt died")
    hold_and_release(e)
    assert e.out.copied == []
    assert e.ctl.snapshot().flash_kind == "error"


def test_exception_in_deliver(env):
    e = env
    e.out.deliver_exc = RuntimeError("paste broke")
    hold_and_release(e)
    assert e.out.copied == ["你好世界"]
    assert e.ctl.snapshot().phase == Phase.IDLE


def test_terminal_effective_auto_send_false_respected(env):
    e = env
    e.out.app = AppInfo("Terminal", "com.apple.Terminal", 7)
    e.cfg.overrides["com.apple.Terminal"] = Effective(Mode.CLEAN, False, "enter")
    e.out.status = DeliveryStatus.PASTED
    hold_and_release(e)
    d = e.out.delivered[0]
    assert d.auto_send is False
    assert e.pipe.calls[0][0] == Mode.CLEAN
    assert e.ctl.snapshot().flash == "✅ 已粘贴（终端中不自动发送）"
    assert e.hist.records[1].status == "pasted"


def test_pasted_without_terminal_rule_has_no_suffix(env):
    e = env
    e.out.status = DeliveryStatus.PASTED
    hold_and_release(e)
    assert e.ctl.snapshot().flash == "✅ 已粘贴"


def test_copied_and_failed_feedback(env):
    e = env
    e.out.status = DeliveryStatus.COPIED
    hold_and_release(e)
    st = e.ctl.snapshot()
    assert st.flash == "📋 已复制到剪贴板" and st.flash_kind == "warn"
    e.out.status = DeliveryStatus.FAILED
    hold_and_release(e)
    st = e.ctl.snapshot()
    assert st.flash_kind == "error" and e.out.copied == ["整理后的文字"]
    assert e.fb.sounds[-1] == "error"


def test_send_key_passthrough(env):
    e = env
    e.cfg.overrides["com.example.chat"] = Effective(Mode.RAW, True, "cmd_enter")
    hold_and_release(e)
    assert e.out.delivered[0].send_key == "cmd_enter"
    assert e.pipe.calls[0][0] == Mode.RAW


# ---------------------------------------------------------------- 录音边界


def test_short_recording_discarded(env):
    e = env
    e.rec.seconds = 0.2
    hold_and_release(e)
    assert not e.pipe.calls
    st = e.ctl.snapshot()
    assert st.phase == Phase.IDLE and st.flash == "录音太短"


def test_recorder_start_failure(env):
    e = env
    e.rec.fail_start = True
    e.ctl.post("trigger_down")
    st = e.ctl.snapshot()
    assert st.phase == Phase.IDLE
    assert st.flash_kind == "error" and "没有麦克风" in st.flash
    assert e.fb.sounds == ["error"]
    e.ctl.post("trigger_up")
    assert e.ctl.snapshot().phase == Phase.IDLE


def test_warmup_called_on_start(env):
    e = env
    calls = []
    e.ctl.warmup = lambda: calls.append(1)
    e.ctl.post("trigger_down")
    assert calls == [1]
    e.ctl.warmup = lambda: 1 / 0  # 异常被吞掉
    e.ctl.post("cancel")
    e.ctl.post("trigger_down")
    assert e.ctl.snapshot().phase == Phase.RECORDING


def test_idle_events_ignored(env):
    e = env
    for ev in ("trigger_up", "other_key", "cancel", "tick"):
        e.ctl.post(ev)
    st = e.ctl.snapshot()
    assert st.phase == Phase.IDLE and st.flash is None
    assert e.fb.sounds == []


# ---------------------------------------------------------------- UiState / flash / 设置


def test_snapshot_recording_fields_and_flash_expiry(env):
    e = env
    e.ctl.post("trigger_down")
    e.rec.elapsed = 4.5
    st = e.ctl.snapshot()
    assert st.elapsed == 4.5 and st.level == 0.3 and not st.locked
    e.ctl.post("cancel")
    assert e.ctl.snapshot().flash == "已取消"
    e.clock.advance(2.9)
    assert e.ctl.snapshot().flash == "已取消"
    e.clock.advance(0.2)
    st = e.ctl.snapshot()
    assert st.flash is None and st.flash_kind is None


@pytest.mark.parametrize("kind,dur", [("ok", 1.5), ("warn", 3.0), ("error", 4.0)])
def test_flash_durations(env, kind, dur):
    e = env
    e.ctl.flash("x", kind)
    e.clock.advance(dur - 0.01)
    assert e.ctl.snapshot().flash == "x"
    e.clock.advance(0.02)
    assert e.ctl.snapshot().flash is None


def test_new_recording_clears_flash(env):
    e = env
    e.ctl.flash("✅ 已发送", "ok")
    e.ctl.post("trigger_down")
    assert e.ctl.snapshot().flash is None


def test_processing_snapshot(env):
    e = env
    seen = {}

    def hook():
        e.clock.advance(3)
        seen["st"] = e.ctl.snapshot()

    e.pipe.hook = hook
    hold_and_release(e)
    st = seen["st"]
    assert st.phase == Phase.PROCESSING and st.elapsed == pytest.approx(3.0)
    assert st.message == "整理中…"


def test_set_mode_and_auto_send_persist(env):
    e = env
    e.ctl.set_mode(Mode.CLEAN)
    e.ctl.set_auto_send(False)
    assert e.cfg.updates == [("output.mode", "clean"), ("output.auto_send", False)]


def test_is_busy_semantics(env):
    e = env
    assert not e.ctl.is_busy()
    seen = {}
    e.pipe.hook = lambda: seen.setdefault("busy", e.ctl.is_busy())
    e.ctl.post("trigger_down")
    assert e.ctl.is_busy()
    e.clock.advance(1)
    e.ctl.post("trigger_up")
    assert seen["busy"] is True
    assert not e.ctl.is_busy()


# ---------------------------------------------------------------- 线程模式


def test_threaded_mode_end_to_end():
    log = []
    cfg = FakeCfg()
    rec = FakeRecorder()
    pipe = FakePipeline(log)
    out = FakeOutput(log)
    fb = FakeFeedback()
    ctl = Controller(cfg, rec, pipe, out, fb, history=None)
    ctl.start()
    try:
        ctl.post("trigger_down", t=0.0)
        ctl.post("trigger_up", t=1.0)
        for _ in range(200):
            if out.delivered:
                break
            threading.Event().wait(0.01)
        assert out.delivered
        for _ in range(200):
            if not ctl.is_busy():
                break
            threading.Event().wait(0.01)
        assert not ctl.is_busy()
    finally:
        ctl.stop()


def test_threaded_cancel_during_processing_never_delivers():
    log = []
    cfg = FakeCfg()
    rec = FakeRecorder()
    pipe = FakePipeline(log)
    out = FakeOutput(log)
    fb = FakeFeedback()
    entered = threading.Event()
    release = threading.Event()

    def hook():
        entered.set()
        release.wait(2)

    pipe.hook = hook
    pipe.result = PipelineResult("a", "a", "不该送达", Mode.PYRAMID, False, None, False, None)
    ctl = Controller(cfg, rec, pipe, out, fb)
    ctl.start()
    try:
        ctl.post("trigger_down", t=0.0)
        ctl.post("trigger_up", t=1.0)
        assert entered.wait(2)
        ctl.post("cancel")
        for _ in range(200):
            if not ctl.is_busy():
                break
            threading.Event().wait(0.01)
        assert not ctl.is_busy()
        release.set()
        threading.Event().wait(0.1)
        assert not out.delivered
    finally:
        release.set()
        ctl.stop()


def test_is_busy_does_not_wait_for_lock(env):
    ctl = env.ctl
    acquired = threading.Event()
    release = threading.Event()

    def hold_lock():
        with ctl._lock:
            acquired.set()
            release.wait(timeout=5)

    t = threading.Thread(target=hold_lock, daemon=True)
    t.start()
    try:
        assert acquired.wait(timeout=5)
        start = time.perf_counter()
        busy = ctl.is_busy()
        elapsed = time.perf_counter() - start
        assert busy is False
        assert elapsed < 0.5
    finally:
        release.set()
        t.join()


# ---------------- toggle 模式（计划 0002 D1）与录音日志（D2） ----------------


@pytest.fixture
def tenv(env):
    env.cfg.hotkey.mode = "toggle"
    return env


def test_toggle_down_starts_and_second_down_finishes(tenv):
    e = tenv
    e.ctl.post("trigger_down")
    assert e.ctl.snapshot().phase is Phase.RECORDING
    assert e.ctl.snapshot().locked is True
    e.clock.advance(0.05)
    e.ctl.post("trigger_up")  # 轻点后松开：不得结束，也不论多快
    assert e.ctl.snapshot().phase is Phase.RECORDING
    e.clock.advance(5)
    e.ctl.post("trigger_down")
    assert e.rec.events == ["start", "stop"]
    assert e.pipe.calls and len(e.out.delivered) == 1
    assert e.ctl.snapshot().phase is Phase.IDLE


def test_toggle_trigger_up_never_ends_even_when_held_long(tenv):
    e = tenv
    e.ctl.post("trigger_down")
    e.clock.advance(10)
    e.ctl.post("trigger_up")
    e.ctl.post("trigger_up")
    assert e.ctl.snapshot().phase is Phase.RECORDING
    assert "stop" not in e.rec.events


def test_toggle_other_key_ignored(tenv):
    e = tenv
    e.ctl.post("trigger_down")
    e.ctl.post("other_key")
    assert e.ctl.snapshot().phase is Phase.RECORDING
    assert "cancel" not in e.rec.events


def test_toggle_esc_cancels(tenv):
    e = tenv
    e.ctl.post("trigger_down")
    e.ctl.post("cancel")
    assert e.ctl.snapshot().phase is Phase.IDLE
    assert e.rec.events == ["start", "cancel"]
    assert e.ctl.snapshot().flash == "已取消"


def test_toggle_max_seconds_finishes(tenv):
    e = tenv
    e.ctl.post("trigger_down")
    e.rec.elapsed = 301
    e.ctl.post("tick")
    assert e.rec.events == ["start", "stop"]
    assert len(e.out.delivered) == 1


def test_toggle_down_while_processing_warns(tenv):
    e = tenv
    seen = {}

    def hook():
        e.ctl.post("trigger_down")  # 处理中再按一次
        seen["flash"] = e.ctl.snapshot().flash

    e.pipe.hook = hook
    e.ctl.post("trigger_down")
    e.clock.advance(1)
    e.ctl.post("trigger_down")
    assert seen["flash"] == "上一段还在整理，请稍候"
    assert e.rec.events == ["start", "stop"]  # 处理中的按键没有开始新录音


def test_toggle_mode_read_per_event(tenv):
    e = tenv
    e.ctl.post("trigger_down")
    e.cfg.hotkey.mode = "hold"  # 运行中改配置：下一个事件按新模式处理
    e.ctl.post("trigger_up")  # 已锁定 + hold：松开被忽略
    assert e.ctl.snapshot().phase is Phase.RECORDING
    e.ctl.post("trigger_down")  # hold 且已锁定：结束
    assert e.rec.events == ["start", "stop"]


def test_hold_mode_explicit_unchanged(env):
    env.cfg.hotkey.mode = "hold"
    hold_and_release(env, hold=1.0)
    assert env.rec.events == ["start", "stop"]
    env.ctl.post("trigger_down")
    env.ctl.post("other_key")
    assert env.rec.events[-1] == "cancel"


def _msgs(caplog):
    return [r.getMessage() for r in caplog.records if r.name == "distill.controller"]


def test_logs_toggle_start_and_stop(tenv, caplog):
    caplog.set_level("INFO", logger="distill.controller")
    e = tenv
    e.ctl.post("trigger_down")
    e.ctl.post("trigger_down")
    msgs = _msgs(caplog)
    assert any("开始录音" in m and "toggle" in m and "Chat" in m for m in msgs)
    assert any("结束录音" in m and "原因=toggle" in m and "时长" in m and "峰值" in m for m in msgs)


def test_logs_release(env, caplog):
    caplog.set_level("INFO", logger="distill.controller")
    env.cfg.hotkey.mode = "hold"
    hold_and_release(env, hold=1.0)
    assert any("原因=release" in m for m in _msgs(caplog))


def test_logs_esc_and_other_key_and_max_and_too_short(env, caplog):
    caplog.set_level("INFO", logger="distill.controller")
    env.cfg.hotkey.mode = "hold"
    env.ctl.post("trigger_down")
    env.ctl.post("cancel")
    env.ctl.post("trigger_down")
    env.ctl.post("other_key")
    env.ctl.post("trigger_up")
    env.ctl.post("trigger_down")
    env.rec.elapsed = 400
    env.ctl.post("tick")
    msgs = " | ".join(_msgs(caplog))
    assert "原因=esc" in msgs
    assert "原因=other_key" in msgs
    assert "原因=max_seconds" in msgs


def test_logs_too_short(tenv, caplog):
    caplog.set_level("INFO", logger="distill.controller")
    tenv.rec.seconds = 0.1
    tenv.ctl.post("trigger_down")
    tenv.ctl.post("trigger_down")
    assert any("原因=too_short" in m for m in _msgs(caplog))
