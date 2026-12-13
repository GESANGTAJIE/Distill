"""macos/keys.py 纯逻辑测试：每个触发键的按下 / 松开判断、去重、Esc、组合键。"""

from __future__ import annotations

import pytest

from distill.macos import keys as K

MODIFIERS = {
    "right_option": (61, 0x40, "右⌥"),
    "right_command": (54, 0x10, "右⌘"),
    "right_control": (62, 0x2000, "右⌃"),
    "right_shift": (60, 0x04, "右⇧"),
    "fn": (63, 0x800000, "🌐 Fn"),
}
FKEYS = {"f13": 105, "f14": 107, "f15": 113, "f16": 106, "f17": 64, "f18": 79, "f19": 80}


def test_constants():
    assert (K.KEYCODE_ESC, K.KEYCODE_RETURN, K.KEYCODE_V) == (53, 36, 9)
    assert (K.EVENT_KEY_DOWN, K.EVENT_KEY_UP, K.EVENT_FLAGS_CHANGED) == (10, 11, 12)
    assert K.DISTILL_EVENT_MARKER == 0x44535431
    assert K.FLAG_MASK_COMMAND == 0x100000


@pytest.mark.parametrize("name,spec", MODIFIERS.items())
def test_modifier_triggers(name, spec):
    code, mask, label = spec
    s = K.parse_trigger(name)
    assert (s.keycode, s.mask, s.kind) == (code, mask, "modifier")
    assert K.trigger_label(name) == label
    t = K.KeyTracker(s)
    assert t.feed(K.EVENT_FLAGS_CHANGED, code, mask | 0x100) == "trigger_down"
    # 去重：重复的 flagsChanged（例如又按了别的修饰键，我们的位仍在）不再上报
    assert t.feed(K.EVENT_FLAGS_CHANGED, code, mask | 0x20102) is None
    assert t.feed(K.EVENT_FLAGS_CHANGED, code, 0) == "trigger_up"
    assert t.feed(K.EVENT_FLAGS_CHANGED, code, 0) is None  # 重复 up


@pytest.mark.parametrize("name,spec", MODIFIERS.items())
def test_modifier_ignores_other_modifier_keycodes(name, spec):
    code, mask, _ = spec
    t = K.KeyTracker(K.parse_trigger(name))
    other = 58 if code != 58 else 59  # 左 Option / 左 Control
    # 另一个键的 flagsChanged 即使带着我们的掩码也不触发
    assert t.feed(K.EVENT_FLAGS_CHANGED, other, mask) is None
    assert t.feed(K.EVENT_FLAGS_CHANGED, other, 0) is None


def test_left_option_does_not_trigger_right_option():
    t = K.KeyTracker(K.parse_trigger("right_option"))
    # 左 Option：keycode 58，设备掩码 0x20（NX_DEVICELALTKEYMASK）
    assert t.feed(K.EVENT_FLAGS_CHANGED, 58, 0x80000 | 0x20) is None
    assert t.feed(K.EVENT_FLAGS_CHANGED, 58, 0) is None


def test_right_option_pressed_while_left_held():
    t = K.KeyTracker(K.parse_trigger("right_option"))
    assert t.feed(K.EVENT_FLAGS_CHANGED, 58, 0x80000 | 0x20) is None
    assert t.feed(K.EVENT_FLAGS_CHANGED, 61, 0x80000 | 0x20 | 0x40) == "trigger_down"
    # 松开右 Option，左 Option 仍按着：设备位 0x40 已清除
    assert t.feed(K.EVENT_FLAGS_CHANGED, 61, 0x80000 | 0x20) == "trigger_up"


@pytest.mark.parametrize("name,code", FKEYS.items())
def test_function_key_triggers(name, code):
    s = K.parse_trigger(name)
    assert (s.keycode, s.kind) == (code, "key")
    assert K.trigger_label(name) == name.upper()
    t = K.KeyTracker(s)
    assert t.feed(K.EVENT_KEY_DOWN, code, 0) == "trigger_down"
    assert t.feed(K.EVENT_KEY_DOWN, code, 0, autorepeat=True) is None
    assert t.feed(K.EVENT_KEY_DOWN, code, 0) is None  # 即使没有标记为自动重复也去重
    assert t.feed(K.EVENT_KEY_UP, code, 0) == "trigger_up"
    assert t.feed(K.EVENT_KEY_UP, code, 0) is None
    assert t.feed(K.EVENT_FLAGS_CHANGED, code, 0x40) is None  # 功能键不看 flagsChanged


def test_all_names_parse():
    assert set(K.TRIGGER_NAMES) == set(MODIFIERS) | set(FKEYS)
    for n in K.TRIGGER_NAMES:
        assert K.parse_trigger(n).name == n
    assert K.parse_trigger("  Right_Option ").name == "right_option"


@pytest.mark.parametrize("bad", ["", "left_option", "f12", "f20", "option", "caps_lock"])
def test_parse_trigger_invalid(bad):
    with pytest.raises(ValueError) as ei:
        K.parse_trigger(bad)
    assert "触发键" in str(ei.value)


def test_trigger_label_unknown_falls_back():
    assert K.trigger_label("whatever") == "whatever"


def test_esc():
    t = K.KeyTracker(K.parse_trigger("right_option"))
    assert t.feed(K.EVENT_KEY_DOWN, 53, 0) == "esc_down"
    assert t.feed(K.EVENT_KEY_UP, 53, 0) == "esc_up"
    t.feed(K.EVENT_FLAGS_CHANGED, 61, 0x40)
    assert t.feed(K.EVENT_KEY_DOWN, 53, 0x40) == "esc_down"  # 按住触发键时 Esc 仍是 Esc


def test_other_key_only_reported_while_trigger_held():
    t = K.KeyTracker(K.parse_trigger("right_option"))
    assert t.feed(K.EVENT_KEY_DOWN, 0, 0) is None
    assert t.feed(K.EVENT_KEY_UP, 0, 0) is None
    t.feed(K.EVENT_FLAGS_CHANGED, 61, 0x40)
    assert t.feed(K.EVENT_KEY_DOWN, 0, 0x40) == "other_key"
    assert t.feed(K.EVENT_KEY_DOWN, 0, 0x40, autorepeat=True) == "other_key"
    assert t.feed(K.EVENT_KEY_UP, 0, 0x40) is None
    t.feed(K.EVENT_FLAGS_CHANGED, 61, 0)
    assert t.feed(K.EVENT_KEY_DOWN, 0, 0) is None


def test_other_key_with_function_key_trigger():
    t = K.KeyTracker(K.parse_trigger("f13"))
    assert t.feed(K.EVENT_KEY_DOWN, 0, 0) is None
    t.feed(K.EVENT_KEY_DOWN, 105, 0)
    assert t.feed(K.EVENT_KEY_DOWN, 0, 0) == "other_key"


def test_unknown_event_type_and_reset():
    t = K.KeyTracker(K.parse_trigger("fn"))
    assert t.feed(99, 63, 0x800000) is None
    t.feed(K.EVENT_FLAGS_CHANGED, 63, 0x800000)
    assert t.down
    t.reset()
    assert not t.down
    assert t.feed(K.EVENT_FLAGS_CHANGED, 63, 0x800000) == "trigger_down"
