"""配置：TOML（tomlkit 读写以保留注释）。见 docs/design.md §5。"""

from __future__ import annotations

import logging
import threading
from dataclasses import dataclass, field, fields
from pathlib import Path
from typing import Any

import tomlkit

from distill import paths
from distill.interfaces import Effective, Mode

log = logging.getLogger(__name__)

DEFAULT_CONFIG_TOML = """# Distill 配置文件（修改后在菜单栏点「重新加载配置」或重启 Distill 生效）

[hotkey]
# 触发键：right_option（右⌥，默认）| right_command | right_control | right_shift | fn | f13 ~ f19
# 用 fn 时需在「系统设置 → 键盘 → 按下 🌐 键时」选「不执行任何操作」
trigger = "right_option"
# 快捷键模式：toggle（默认，按一下开始、再按一下结束）| hold（按住说话，松开结束；轻点 = 免提）
mode = "toggle"
# 仅 hold 模式有效：按住超过这个毫秒数再松开 = 按住说话；更短的轻点 = 免提录音（再按一次结束）
tap_threshold_ms = 350

[audio]
# 麦克风设备名（包含即可），留空 = 系统默认输入设备
input_device = ""
# 单次录音最长秒数，到时自动结束并整理
max_seconds = 300
# 短于该秒数的录音直接丢弃
min_seconds = 0.5

[stt]
# 语音识别引擎：sensevoice（默认，中文快且准）| whisper（需额外安装 mlx-whisper）
engine = "sensevoice"
# 语言：auto | zh | en | ja | ko | yue
language = "auto"
num_threads = 4
whisper_model = "mlx-community/whisper-large-v3-turbo"
# 只要 VAD 模型存在，所有录音都先切出人声片段再识别（false = 只对超过 20 秒的录音切分）
vad_always = true
# 丢弃被识别为背景音乐（BGM）的片段，例如手机在放歌
# 默认关闭：SenseVoice 也会把背景有音乐的正常说话标为 BGM，开启会丢掉你自己的话
drop_bgm = false
# language = "auto" 时，丢弃识别语言不在这个列表里的片段；留空 [] 表示不过滤
allowed_languages = ["zh", "en", "yue"]
# 丢弃比本次最响片段低这么多 dB 以上的片段（远处的手机、电视）；0 = 关闭（默认）
min_relative_level_db = 0
# 内容密度守卫：录音不短于 density_check_min_seconds 秒、但识别出的字数/秒低于该值时，
# 判定为背景声，不粘贴不发送（原文仍存入历史）
min_chars_per_second = 0.2
density_check_min_seconds = 8

[llm]
enabled = true
# 后端：ollama | openai（任何 OpenAI 兼容接口：LM Studio / llama.cpp server / mlx_lm.server）
backend = "ollama"
base_url = "http://127.0.0.1:11434"
# 模型名；留空 = 自动挑选已安装的千问模型（distill setup 会写入）
model = ""
api_key = ""
temperature = 0.2
num_ctx = 8192
keep_alive = "30m"
timeout_seconds = 60
# 少于这么多字的短句不调用大模型，直接规则清理（更快）
min_chars = 12

[output]
# 整理模式：pyramid（金字塔整理）| clean（仅润色）| raw（原话直出）
mode = "pyramid"
# 粘贴后自动按发送键（终端类 App 默认不自动发送，见文末 [apps]）
auto_send = true
# 发送键：enter | cmd_enter
send_key = "enter"
# 输出格式：plain（纯文本，默认）| markdown
format = "plain"
# ⌘V 之后等待多少毫秒再按发送键
paste_delay_ms = 250
restore_clipboard = true
restore_delay_ms = 1000

[dictionary]
# 常用专有名词，帮助大模型纠正识别错误
terms = ["Distill", "Typeless", "Claude", "Ollama", "Qwen"]

[dictionary.replace]
# 识别结果中的固定替换："错误写法" = "正确写法"
"克劳德" = "Claude"

[history]
enabled = true
# 保留录音文件（方便排查识别问题），超过天数自动清理；0 = 永久保留
keep_audio = true
audio_retention_days = 7

[ui]
hud = true
sounds = true

# 每个 App 的单独设置（键为 bundle id），可设置 mode / auto_send / send_key。
# 内置安全规则：终端类 App（Terminal、iTerm2、Warp、Ghostty 等）默认不自动发送。
# 如需在终端里（例如 Claude Code）也自动回车，取消下面两行的注释：
# [apps."com.apple.Terminal"]
# auto_send = true
#
# [apps."com.tencent.xinWeChat"]
# mode = "clean"
"""

TERMINAL_BUNDLE_IDS = {
    "com.apple.Terminal",
    "com.googlecode.iterm2",
    "dev.warp.Warp-Stable",
    "dev.warp.Warp",
    "com.mitchellh.ghostty",
    "org.alacritty",
    "io.alacritty",
    "net.kovidgoyal.kitty",
    "com.github.wez.wezterm",
    "co.zeit.hyper",
    "org.tabby",
    "com.raphaelamorim.rio",
}

_TRIGGERS = {"right_option", "right_command", "right_control", "right_shift", "fn"} | {
    f"f{i}" for i in range(13, 20)
}


@dataclass
class HotkeyConfig:
    trigger: str = "right_option"
    mode: str = "toggle"
    tap_threshold_ms: int = 350


@dataclass
class AudioConfig:
    input_device: str = ""
    max_seconds: float = 300
    min_seconds: float = 0.5


@dataclass
class SttConfig:
    engine: str = "sensevoice"
    language: str = "auto"
    num_threads: int = 4
    whisper_model: str = "mlx-community/whisper-large-v3-turbo"
    vad_always: bool = True
    drop_bgm: bool = False
    allowed_languages: list[str] = field(default_factory=lambda: ["zh", "en", "yue"])
    min_relative_level_db: float = 0.0
    min_chars_per_second: float = 0.2
    density_check_min_seconds: float = 8.0


@dataclass
class LlmConfig:
    enabled: bool = True
    backend: str = "ollama"
    base_url: str = "http://127.0.0.1:11434"
    model: str = ""
    api_key: str = ""
    temperature: float = 0.2
    num_ctx: int = 8192
    keep_alive: str = "30m"
    timeout_seconds: float = 60
    min_chars: int = 12


@dataclass
class OutputConfig:
    mode: str = "pyramid"
    auto_send: bool = True
    send_key: str = "enter"
    format: str = "plain"
    paste_delay_ms: int = 250
    restore_clipboard: bool = True
    restore_delay_ms: int = 1000


@dataclass
class DictionaryConfig:
    terms: list[str] = field(default_factory=lambda: ["Distill", "Typeless", "Claude", "Ollama", "Qwen"])
    replace: dict[str, str] = field(default_factory=lambda: {"克劳德": "Claude"})


@dataclass
class HistoryConfig:
    enabled: bool = True
    keep_audio: bool = True
    audio_retention_days: int = 7


@dataclass
class UiConfig:
    hud: bool = True
    sounds: bool = True


@dataclass
class AppOverride:
    mode: str | None = None
    auto_send: bool | None = None
    send_key: str | None = None


_ENUMS: dict[str, set[str]] = {
    "hotkey.trigger": _TRIGGERS,
    "hotkey.mode": {"toggle", "hold"},
    "stt.engine": {"sensevoice", "whisper"},
    "llm.backend": {"ollama", "openai"},
    "output.mode": {m.value for m in Mode},
    "output.send_key": {"enter", "cmd_enter"},
    "output.format": {"plain", "markdown"},
    "stt.language": {"auto", "zh", "en", "ja", "ko", "yue"},
}

_ALLOW_NEGATIVE = {"stt.min_relative_level_db"}

_SECTIONS: dict[str, type] = {
    "hotkey": HotkeyConfig,
    "audio": AudioConfig,
    "stt": SttConfig,
    "llm": LlmConfig,
    "output": OutputConfig,
    "history": HistoryConfig,
    "ui": UiConfig,
}


def _plain(v: Any) -> Any:
    """tomlkit 值 -> 原生 Python 值。"""
    if hasattr(v, "unwrap"):
        return v.unwrap()
    return v


def _coerce(default: Any, value: Any) -> Any:
    """按默认值的类型校验 value；不合法抛 ValueError。"""
    if isinstance(default, bool):
        if isinstance(value, bool):
            return value
        raise ValueError("需要 true/false")
    if isinstance(default, int):
        if isinstance(value, int) and not isinstance(value, bool):
            return value
        raise ValueError("需要整数")
    if isinstance(default, float):
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            return float(value)
        raise ValueError("需要数字")
    if isinstance(default, str):
        if isinstance(value, str):
            return value
        raise ValueError("需要字符串")
    if isinstance(default, list):
        if isinstance(value, list) and all(isinstance(x, str) for x in value):
            return list(value)
        raise ValueError("需要字符串列表")
    return value


def _fill_section(obj: Any, section: str, data: Any, warnings: list[str]) -> None:
    if data is None:
        return
    if not isinstance(data, dict):
        warnings.append(f"[{section}] 应该是一个表，已使用默认值")
        return
    for f in fields(obj):
        if f.name not in data:
            continue
        default = getattr(obj, f.name)
        key = f"{section}.{f.name}"
        try:
            val = _coerce(default, data[f.name])
            if key in _ENUMS and val not in _ENUMS[key]:
                raise ValueError("取值必须是 " + " | ".join(sorted(_ENUMS[key])))
            if (
                isinstance(val, (int, float))
                and not isinstance(val, bool)
                and val < 0
                and key not in _ALLOW_NEGATIVE
            ):
                raise ValueError("不能为负数")
        except ValueError as e:
            msg = f"配置项 {key} 非法（{e}），已使用默认值 {default!r}"
            log.warning(msg)
            warnings.append(msg)
            continue
        setattr(obj, f.name, val)


@dataclass
class Config:
    hotkey: HotkeyConfig = field(default_factory=HotkeyConfig)
    audio: AudioConfig = field(default_factory=AudioConfig)
    stt: SttConfig = field(default_factory=SttConfig)
    llm: LlmConfig = field(default_factory=LlmConfig)
    output: OutputConfig = field(default_factory=OutputConfig)
    dictionary: DictionaryConfig = field(default_factory=DictionaryConfig)
    history: HistoryConfig = field(default_factory=HistoryConfig)
    ui: UiConfig = field(default_factory=UiConfig)
    apps: dict[str, AppOverride] = field(default_factory=dict)
    path: Path = field(default_factory=paths.config_path)
    warnings: list[str] = field(default_factory=list)
    _lock: threading.RLock = field(default_factory=threading.RLock, repr=False, compare=False)

    # ---- 生效设置 ----
    def effective(self, bundle_id: str | None) -> Effective:
        try:
            mode = Mode(self.output.mode)
        except ValueError:
            mode = Mode.PYRAMID
        auto_send = self.output.auto_send
        send_key = self.output.send_key
        if bundle_id and bundle_id in TERMINAL_BUNDLE_IDS:
            auto_send = False
        ov = self.apps.get(bundle_id) if bundle_id else None
        if ov is not None:
            if ov.mode is not None:
                try:
                    mode = Mode(ov.mode)
                except ValueError:
                    pass
            if ov.auto_send is not None:
                auto_send = ov.auto_send
            if ov.send_key is not None:
                send_key = ov.send_key
        return Effective(mode=mode, auto_send=auto_send, send_key=send_key)

    # ---- 读写 ----
    def reload(self) -> None:
        with self._lock:
            fresh = load_config(self.path)
            for name in (*_SECTIONS, "dictionary"):
                setattr(self, name, getattr(fresh, name))
            self.apps = fresh.apps
            self.warnings = fresh.warnings

    def update(self, dotted_key: str, value: Any) -> None:
        """更新内存中的值并写回 TOML（保留注释）。键必须是 section.name。"""
        section, _, name = dotted_key.partition(".")
        obj = getattr(self, section, None)
        if not name or obj is None or not hasattr(obj, name) or isinstance(obj, dict):
            raise KeyError(f"未知配置项：{dotted_key}")
        with self._lock:
            default = getattr(obj, name)
            if not isinstance(default, (list, dict)):
                value = _coerce(default, value)
            if dotted_key in _ENUMS and value not in _ENUMS[dotted_key]:
                raise ValueError(f"{dotted_key} 取值必须是 " + " | ".join(sorted(_ENUMS[dotted_key])))
            setattr(obj, name, value)
            try:
                if self.path.exists():
                    doc = tomlkit.parse(self.path.read_text(encoding="utf-8"))
                else:
                    doc = tomlkit.parse(DEFAULT_CONFIG_TOML)
                if section not in doc:
                    doc[section] = tomlkit.table()
                doc[section][name] = value  # type: ignore[index]
                self.path.parent.mkdir(parents=True, exist_ok=True)
                self.path.write_text(tomlkit.dumps(doc), encoding="utf-8")
            except Exception as e:  # noqa: BLE001 - 写盘失败不应让程序崩溃
                log.warning("写入配置失败：%s", e)
                self.warnings.append(f"写入配置失败：{e}")


def _build(doc: dict[str, Any], path: Path) -> Config:
    cfg = Config(path=path)
    w = cfg.warnings
    for name, cls in _SECTIONS.items():
        sec = cls()
        _fill_section(sec, name, doc.get(name), w)
        setattr(cfg, name, sec)

    dic = doc.get("dictionary")
    if isinstance(dic, dict):
        terms = dic.get("terms")
        if terms is not None:
            if isinstance(terms, list) and all(isinstance(t, str) for t in terms):
                cfg.dictionary.terms = list(terms)
            else:
                w.append("配置项 dictionary.terms 非法（需要字符串列表），已使用默认值")
        rep = dic.get("replace")
        if rep is not None:
            if isinstance(rep, dict) and all(isinstance(v, str) for v in rep.values()):
                cfg.dictionary.replace = {str(k): v for k, v in rep.items()}
            else:
                w.append('配置项 dictionary.replace 非法（需要 "错误" = "正确"），已使用默认值')
    elif dic is not None:
        w.append("[dictionary] 应该是一个表，已使用默认值")

    apps = doc.get("apps")
    if isinstance(apps, dict):
        for bid, raw in apps.items():
            if not isinstance(raw, dict):
                w.append(f"[apps.{bid}] 应该是一个表，已忽略")
                continue
            ov = AppOverride()
            tmp = {"mode": "", "auto_send": False, "send_key": ""}

            ok: dict[str, Any] = {}
            for k, dv in tmp.items():
                if k not in raw:
                    continue
                try:
                    val = _coerce(dv, raw[k])
                    enum_key = {"mode": "output.mode", "send_key": "output.send_key"}.get(k)
                    if enum_key and val not in _ENUMS[enum_key]:
                        raise ValueError("取值必须是 " + " | ".join(sorted(_ENUMS[enum_key])))
                    ok[k] = val
                except ValueError as e:
                    w.append(f"配置项 apps.{bid}.{k} 非法（{e}），已忽略")
            for k, v in ok.items():
                setattr(ov, k, v)
            cfg.apps[str(bid)] = ov
    elif apps is not None:
        w.append("[apps] 应该是一个表，已忽略")
    return cfg


def load_config(path: Path | None = None) -> Config:
    """读取配置；文件不存在则写入模板。绝不因配置错误崩溃。"""
    path = Path(path) if path is not None else paths.config_path()
    warnings: list[str] = []
    text: str | None = None
    try:
        if not path.exists():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(DEFAULT_CONFIG_TOML, encoding="utf-8")
        text = path.read_text(encoding="utf-8")
    except OSError as e:
        msg = f"无法读取/创建配置文件 {path}：{e}，已使用默认配置"
        log.warning(msg)
        warnings.append(msg)

    doc: dict[str, Any] = {}
    if text is not None:
        try:
            doc = tomlkit.parse(text).unwrap()
        except Exception as e:  # noqa: BLE001
            msg = f"配置文件格式错误（{e}），已使用默认配置"
            log.warning(msg)
            warnings.append(msg)
    cfg = _build(doc, path)
    cfg.warnings[:0] = warnings
    return cfg
