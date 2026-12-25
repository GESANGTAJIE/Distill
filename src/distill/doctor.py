"""环境自检：distill doctor。每一节相互隔离，任何异常只会变成一条 ❌，不会让自检本身崩溃。"""

from __future__ import annotations

import importlib
import platform
import sys
import time
from collections.abc import Callable
from pathlib import Path
from typing import TYPE_CHECKING

from distill import paths

if TYPE_CHECKING:
    from distill.config import Config

IS_MAC = sys.platform == "darwin"
SKIP_MSG = "非 macOS，跳过"

PANE_URLS = {
    "麦克风": "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
    "辅助功能": "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
    "输入监控": "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent",
}


class Report:
    """收集并即时打印检查结果。"""

    def __init__(self) -> None:
        self.ok_n = 0
        self.warn_n = 0
        self.fail_n = 0
        self.fixes: list[str] = []

    def section(self, title: str) -> None:
        print(f"\n【{title}】", flush=True)

    def _line(self, mark: str, msg: str, fix: str | None) -> None:
        print(f"  {mark} {msg}", flush=True)
        if fix:
            print(f"     → {fix}", flush=True)

    def ok(self, msg: str) -> None:
        self.ok_n += 1
        self._line("✅", msg, None)

    def info(self, msg: str) -> None:
        print(f"     {msg}", flush=True)

    def warn(self, msg: str, fix: str | None = None) -> None:
        self.warn_n += 1
        self._line("⚠️ ", msg, fix)

    def fail(self, msg: str, fix: str | None = None) -> None:
        self.fail_n += 1
        self._line("❌", msg, fix)
        if fix:
            self.fixes.append(fix)


def _human(n: float) -> str:
    for unit in ("B", "KB", "MB", "GB"):
        if n < 1024 or unit == "GB":
            return f"{n:.0f} {unit}" if unit == "B" else f"{n:.1f} {unit}"
        n /= 1024
    return f"{n:.1f} GB"


def _dir_size(p: Path) -> int:
    if p.is_file():
        return p.stat().st_size
    return sum(f.stat().st_size for f in p.rglob("*") if f.is_file())


# ------------------------------------------------------------------ 1 系统
def check_system(r: Report) -> None:
    py = platform.python_version()
    if tuple(sys.version_info[:2]) >= (3, 11):
        r.ok(f"Python {py}")
    else:
        r.fail(f"Python {py} 太旧（需要 3.11+）", "用 uv 安装：uv python install 3.12，然后重新 uv sync")
    arch = platform.machine()
    if IS_MAC:
        r.ok(f"macOS {platform.mac_ver()[0]}（{arch}）")
        if arch != "arm64":
            r.warn(
                f"当前是 {arch} 架构（Intel 或 Rosetta）：能运行，但本地大模型会慢很多",
                "确认终端不是 Rosetta 模式（终端 → 显示简介 → 取消勾选“使用 Rosetta 打开”）",
            )
    else:
        r.warn(
            f"{platform.system()}（{arch}）：非 macOS，只能测试 polish / transcribe / bench",
            "完整功能（录音、快捷键、粘贴）需要在 Mac 上运行",
        )
    d = paths.data_dir()
    try:
        d.mkdir(parents=True, exist_ok=True)
        probe = d / ".doctor-write-test"
        probe.write_text("ok", encoding="utf-8")
        probe.unlink()
        r.ok(f"数据目录可写：{d}")
    except OSError as e:
        r.fail(f"数据目录不可写：{d}（{e}）", "检查该目录的权限，或设置环境变量 DISTILL_HOME 指向另一个目录")


# ------------------------------------------------------------------ 2 依赖
CORE_DEPS = ["numpy", "sounddevice", "sherpa_onnx", "httpx", "tomlkit"]
MAC_DEPS = ["rumps", "Quartz", "AppKit", "ApplicationServices", "AVFoundation"]


def _try_import(name: str) -> tuple[bool, str]:
    try:
        mod = importlib.import_module(name)
    except Exception as e:  # noqa: BLE001  ImportError / PortAudio 缺失的 OSError 等
        return False, f"{type(e).__name__}: {e}"
    return True, str(getattr(mod, "__version__", "") or "")


def check_dependencies(r: Report) -> None:
    for name in CORE_DEPS:
        ok, detail = _try_import(name)
        if ok:
            r.ok(f"{name}" + (f" {detail}" if detail else ""))
        elif name == "sounddevice" and not IS_MAC:
            r.warn(f"{name} 无法加载（{detail}）：云端通常没有 PortAudio，不影响 macOS", None)
        else:
            r.fail(f"{name} 无法导入（{detail}）", "运行 uv sync 重新安装依赖")
    for name in MAC_DEPS:
        if not IS_MAC:
            r.warn(f"{name}：{SKIP_MSG}")
            continue
        ok, detail = _try_import(name)
        if ok:
            r.ok(name)
        else:
            r.fail(f"{name} 无法导入（{detail}）", "运行 uv sync；若仍失败，把这段输出发给 Claude")


# ------------------------------------------------------------------ 3 配置
def check_config(r: Report, cfg: Config) -> None:
    exists = cfg.path.exists()
    if exists:
        r.ok(f"配置文件：{cfg.path}")
    else:
        r.warn(f"配置文件还不存在：{cfg.path}", "运行任意 distill 命令会自动生成默认配置")
    for w in cfg.warnings:
        r.warn(f"配置问题：{w}", "运行 distill config --edit 修正后重试")
    auto = "开" if cfg.output.auto_send else "关"
    r.ok(f"触发键 {cfg.hotkey.trigger} · 整理模式 {cfg.output.mode} · 自动发送 {auto}")
    r.ok(f"大模型后端 {cfg.llm.backend} @ {cfg.llm.base_url}")
    if cfg.llm.model:
        r.ok(f"大模型：{cfg.llm.model}")
    else:
        r.warn("大模型名为空（启动时会自动挑选）", "运行 distill setup 会探测并写入配置")
    if not cfg.llm.enabled:
        r.warn("llm.enabled = false：所有输入都只做规则清理", "在 config.toml 里把 [llm] enabled 改为 true")


# ------------------------------------------------------------------ 4 权限
def check_permissions(r: Report) -> None:
    if not IS_MAC:
        r.warn(f"权限检查：{SKIP_MSG}")
        return
    from distill.macos import permissions

    r.info("注意：权限属于“正在运行本命令的终端 App”（终端 / iTerm2 / Warp…），不是 Distill 本身。")
    r.info("给终端授权后，必须 ⌘Q 完全退出并重新打开终端才会生效。")
    mic = permissions.microphone_status()
    if mic == "authorized":
        r.ok("麦克风：已授权")
    elif mic == "not_determined":
        r.warn("麦克风：尚未询问", "运行 uv run distill record --seconds 5，系统会弹出授权窗口，点“好”")
    elif mic == "unknown":
        r.warn("麦克风：无法判断状态", f"手动检查：{PANE_URLS['麦克风']}")
    else:
        r.fail(
            f"麦克风：{'被限制' if mic == 'restricted' else '被拒绝'}",
            "系统设置 → 隐私与安全性 → 麦克风，打开你正在用的终端，然后重开终端",
        )
    for label, func in (
        ("辅助功能（粘贴、监听按键）", permissions.accessibility),
        ("输入监控（全局快捷键）", permissions.listen_events),
        ("发送按键事件（⌘V / 回车）", permissions.post_events),
    ):
        try:
            granted = bool(func())
        except Exception as e:  # noqa: BLE001
            r.warn(f"{label}：检查失败（{e}）")
            continue
        if granted:
            r.ok(f"{label}：已授权")
        else:
            key = "输入监控" if "输入监控" in label else "辅助功能"
            r.fail(
                f"{label}：未授权",
                f"系统设置 → 隐私与安全性 → {key}，打开你的终端，然后 ⌘Q 重开终端",
            )
    for name, url in PANE_URLS.items():
        r.info(f"{name}：open '{url}'")


# ------------------------------------------------------------------ 5 麦克风
def check_microphone(r: Report, cfg: Config, mic: bool) -> None:
    from distill.audio.recorder import RecorderError, list_input_devices

    try:
        devices = list_input_devices()
    except RecorderError as e:
        if IS_MAC:
            r.fail(f"无法列出麦克风：{e}", "运行 uv sync 重装依赖；仍失败请把本输出发给 Claude")
        else:
            r.warn(f"无法列出麦克风：{e}（非 macOS，可忽略）")
        return
    if not devices:
        r.fail("没有找到任何输入设备", "检查麦克风是否连接 / 系统设置 → 声音 → 输入")
        return
    default = next((d for d in devices if d["is_default"]), None)
    for d in devices:
        star = "（默认）" if d["is_default"] else ""
        r.info(f"· {d['name']} {d['default_samplerate']:.0f} Hz {star}")
    if default:
        r.ok(f"找到 {len(devices)} 个输入设备，默认：{default['name']}")
    else:
        r.warn(f"找到 {len(devices)} 个输入设备，但没有默认输入设备", "系统设置 → 声音 → 输入 里选一个")
    if cfg.audio.input_device:
        r.info(f"配置指定的麦克风：{cfg.audio.input_device}")
    if not mic:
        r.info("加 --mic 可实际录 1 秒检测电平")
        return
    from distill.audio.recorder import record_seconds
    from distill.audio.utils import peak

    r.info("正在录音 1 秒，请随便说几个字……")
    try:
        audio, sr = record_seconds(1.0, cfg.audio.input_device or None)
    except Exception as e:  # noqa: BLE001
        r.fail(f"录音失败：{e}", "检查麦克风权限（见上一节）和输入设备")
        return
    p = peak(audio)
    if p == 0.0 or p < 1e-4:
        r.fail(
            f"录到的全是静音（峰值 {p:.5f}）：几乎一定是麦克风权限问题",
            "系统设置 → 隐私与安全性 → 麦克风 打开终端，⌘Q 重开终端；或检查输入设备是否被静音",
        )
    elif p < 0.02:
        r.warn(f"音量很低（峰值 {p:.4f}）", "靠近麦克风，或在 系统设置 → 声音 → 输入 里调高输入音量")
    else:
        r.ok(f"录音正常：{len(audio) / sr:.1f} 秒，峰值 {p:.3f}")


# ------------------------------------------------------------------ 6 语音模型
def check_stt_models(r: Report, cfg: Config, quick: bool) -> None:
    from distill.stt import models

    root = paths.models_dir()
    missing = False
    for name in ("sensevoice", "silero_vad"):
        spec = models.MODELS[name]
        if models.is_installed(name, root):
            size = _dir_size(models.model_path(name, root))
            r.ok(f"{spec.description}：已安装（{_human(size)}）")
        else:
            missing = True
            r.fail(
                f"{spec.description}：未安装",
                "运行 uv run distill setup（国内网络见 docs/python-prototype.md 的「下载失败」）",
            )
    if missing or quick:
        if quick and not missing:
            r.info("（--quick：跳过试识别）")
        return
    wav = models.model_path("sensevoice", root) / "test_wavs" / "zh.wav"
    if not wav.is_file():
        r.warn(
            f"找不到自带的测试音频：{wav}，跳过试识别", "可删除 models/sensevoice 后重新运行 distill setup"
        )
        return
    from distill.audio.utils import read_wav
    from distill.stt import make_transcriber

    t0 = time.monotonic()
    tr = make_transcriber(cfg.stt, root)
    tr.load()
    load_ms = int((time.monotonic() - t0) * 1000)
    audio, sr = read_wav(wav)
    t1 = time.monotonic()
    text = tr.transcribe(audio, sr)
    ms = int((time.monotonic() - t1) * 1000)
    if text.strip():
        r.ok(f"试识别 zh.wav：「{text}」（{ms} ms，模型加载 {load_ms} ms）")
    else:
        r.fail("试识别 zh.wav 没有得到文字", "删除 models/sensevoice 后重新运行 distill setup")


# ------------------------------------------------------------------ 7 本地大模型
def check_llm(r: Report, cfg: Config, quick: bool) -> None:
    from distill.llm.client import LLMError, make_client
    from distill.llm.detect import detect_backends, has_model, pick_model

    llm = cfg.llm
    client = make_client(llm, llm.model)
    models: list[str] = []
    reachable = False
    try:
        models = client.list_models()
        reachable = True
        r.ok(f"{llm.backend} 服务可连接（{llm.base_url}），共 {len(models)} 个模型")
    except LLMError as e:
        fix = (
            "启动 Ollama：打开 Ollama 应用，或运行 ollama serve"
            if llm.backend == "ollama"
            else "启动 LM Studio / llama.cpp / mlx_lm.server，并确认 base_url 与端口正确"
        )
        r.fail(f"连不上大模型服务：{e}", fix)
    chosen = llm.model
    if reachable:
        if chosen:
            if has_model(models, chosen):
                r.ok(f"模型 {chosen} 存在")
            else:
                r.fail(
                    f"服务里没有模型 {chosen}",
                    "ollama list 查看已有模型，然后 distill setup 重新挑选，或改 config.toml 的 [llm] model",
                )
                chosen = ""
        else:
            picked = pick_model(models)
            if picked:
                r.ok(f"未指定模型，启动时会自动选用：{picked}")
                chosen = picked
            else:
                r.fail("服务里没有合适的对话模型", "ollama pull qwen2.5:7b，然后运行 distill setup")
    if reachable and chosen and not quick:
        c2 = make_client(llm, chosen)
        t0 = time.monotonic()
        try:
            c2.chat([{"role": "user", "content": "你好"}], max_tokens=1)
            ms = int((time.monotonic() - t0) * 1000)
            tip = "（首次包含加载模型的时间，再跑一次会快很多）" if ms > 3000 else ""
            r.ok(f"生成 1 个 token：{ms} ms{tip}")
        except LLMError as e:
            r.fail(f"试生成失败：{e}", "确认模型已下载且内存足够；ollama run 该模型试试")
    elif quick and reachable:
        r.info("（--quick：跳过试生成）")
    try:
        found = detect_backends()
    except Exception as e:  # noqa: BLE001
        r.warn(f"探测其他后端失败：{e}")
        found = []
    for d in found:
        if d.base_url.rstrip("/") == llm.base_url.rstrip("/"):
            continue
        shown = ", ".join(d.models[:6]) + (" …" if len(d.models) > 6 else "")
        r.info(f"另外探测到 {d.backend} @ {d.base_url}：{shown or '（无模型）'}")


# ------------------------------------------------------------------ 主入口
def run_doctor(cfg: Config, quick: bool = False, mic: bool = False) -> int:
    r = Report()
    print("Distill 环境自检" + ("（快速）" if quick else ""), flush=True)

    steps: list[tuple[str, Callable[[], None]]] = [
        ("1 系统", lambda: check_system(r)),
        ("2 依赖", lambda: check_dependencies(r)),
        ("3 配置", lambda: check_config(r, cfg)),
        ("4 权限", lambda: check_permissions(r)),
        ("5 麦克风", lambda: check_microphone(r, cfg, mic)),
        ("6 语音模型", lambda: check_stt_models(r, cfg, quick)),
        ("7 本地大模型", lambda: check_llm(r, cfg, quick)),
    ]
    for title, fn in steps:
        r.section(title)
        try:
            fn()
        except Exception as e:  # noqa: BLE001
            r.fail(f"这一项自检本身出错了：{type(e).__name__}: {e}", "把本输出发给 Claude")

    r.section("8 总结")
    print(f"  ✅ {r.ok_n} 项正常 · ⚠️  {r.warn_n} 项提醒 · ❌ {r.fail_n} 项问题", flush=True)
    if r.fail_n:
        print("  需要先解决的问题：", flush=True)
        for i, fix in enumerate(dict.fromkeys(r.fixes), 1):
            print(f"   {i}. {fix}", flush=True)
        print("  解决后再运行 uv run distill doctor 确认。", flush=True)
    else:
        print(
            '  下一步：uv run distill polish "…" 测大脑，uv run distill record --seconds 8 测耳朵，',
            flush=True,
        )
        print("  然后 uv run distill 启动。完整步骤见 docs/python-prototype.md。", flush=True)
    return 1 if r.fail_n else 0
