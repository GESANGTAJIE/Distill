"""快捷键纯逻辑：键码、设备修饰键掩码、触发键解析、按键状态跟踪（不依赖 pyobjc，可在任何平台测试）。"""

from __future__ import annotations

from dataclasses import dataclass

# 键码（kVK_*）
KEYCODE_ESC = 53
KEYCODE_RETURN = 36
KEYCODE_V = 9

# CGEventType
EVENT_KEY_DOWN = 10
EVENT_KEY_UP = 11
EVENT_FLAGS_CHANGED = 12

# 写入我们自己合成事件的 kCGEventSourceUserData，事件回调遇到则直接放行（"DST1"）
DISTILL_EVENT_MARKER = 0x44535431

# 设备相关的修饰键掩码（IOKit NX_DEVICE*KEYMASK），只在对应的物理键按下时置位
FLAG_RIGHT_OPTION = 0x40  # NX_DEVICERALTKEYMASK
FLAG_RIGHT_COMMAND = 0x10  # NX_DEVICERCMDKEYMASK
FLAG_RIGHT_CONTROL = 0x2000  # NX_DEVICERCTLKEYMASK
FLAG_RIGHT_SHIFT = 0x04  # NX_DEVICERSHIFTKEYMASK
FLAG_FN = 0x800000  # kCGEventFlagMaskSecondaryFn

# 通用修饰键掩码（kCGEventFlagMask*），合成事件时显式设置
FLAG_MASK_SHIFT = 0x20000
FLAG_MASK_CONTROL = 0x40000
FLAG_MASK_ALTERNATE = 0x80000
FLAG_MASK_COMMAND = 0x100000


@dataclass(frozen=True)
class TriggerSpec:
    name: str
    keycode: int
    kind: str  # "modifier"：靠 flagsChanged + 设备掩码判断；"key"：普通键 keyDown / keyUp
    mask: int = 0  # kind == "modifier" 时的设备掩码
    label: str = ""


_SPECS: dict[str, TriggerSpec] = {
    "right_option": TriggerSpec("right_option", 61, "modifier", FLAG_RIGHT_OPTION, "右⌥"),
    "right_command": TriggerSpec("right_command", 54, "modifier", FLAG_RIGHT_COMMAND, "右⌘"),
    "right_control": TriggerSpec("right_control", 62, "modifier", FLAG_RIGHT_CONTROL, "右⌃"),
    "right_shift": TriggerSpec("right_shift", 60, "modifier", FLAG_RIGHT_SHIFT, "右⇧"),
    "fn": TriggerSpec("fn", 63, "modifier", FLAG_FN, "🌐 Fn"),
}
for _n, _code in zip(range(13, 20), (105, 107, 113, 106, 64, 79, 80), strict=True):
    _SPECS[f"f{_n}"] = TriggerSpec(f"f{_n}", _code, "key", 0, f"F{_n}")

TRIGGER_NAMES = tuple(_SPECS)


def parse_trigger(name: str) -> TriggerSpec:
    key = str(name).strip().lower().replace("-", "_").replace(" ", "_")
    try:
        return _SPECS[key]
    except KeyError:
        raise ValueError(f"不支持的触发键「{name}」，可选：{' | '.join(TRIGGER_NAMES)}") from None


def trigger_label(name: str) -> str:
    try:
        return parse_trigger(name).label
    except ValueError:
        return str(name)


class KeyTracker:
    """把底层键盘事件翻译成语义事件，并对触发键去重。

    feed() 返回 "trigger_down" / "trigger_up" / "esc_down" / "esc_up" / "other_key" / None。
    "other_key" 只在触发键正被按住时上报（用于判断组合键），否则普通打字不产生噪音。
    """

    def __init__(self, spec: TriggerSpec):
        self.spec = spec
        self.down = False

    def reset(self) -> None:
        self.down = False

    def feed(self, event_type: int, keycode: int, flags: int, autorepeat: bool = False) -> str | None:
        spec = self.spec
        if event_type == EVENT_FLAGS_CHANGED:
            if spec.kind == "modifier" and keycode == spec.keycode:
                pressed = bool(flags & spec.mask)
                if pressed and not self.down:
                    self.down = True
                    return "trigger_down"
                if not pressed and self.down:
                    self.down = False
                    return "trigger_up"
            return None

        if event_type == EVENT_KEY_DOWN:
            if keycode == KEYCODE_ESC:
                return "esc_down"
            if spec.kind == "key" and keycode == spec.keycode:
                if autorepeat or self.down:
                    return None
                self.down = True
                return "trigger_down"
            return "other_key" if self.down else None

        if event_type == EVENT_KEY_UP:
            if keycode == KEYCODE_ESC:
                return "esc_up"
            if spec.kind == "key" and keycode == spec.keycode and self.down:
                self.down = False
                return "trigger_up"
            return None

        return None
