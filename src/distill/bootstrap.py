"""首次安装：distill setup。下载语音模型、探测本地大模型并写入配置。绝不交互提问。"""

from __future__ import annotations

import sys
import time
from typing import TYPE_CHECKING

from distill import paths

if TYPE_CHECKING:
    from distill.config import Config

BAR_WIDTH = 30


def _mb(n: float) -> str:
    return f"{n / 1024 / 1024:.1f} MB"


class ProgressBar:
    """文本进度条；非终端输出时只在每 10% 打印一行，避免日志刷屏。"""

    def __init__(self, label: str, stream=None) -> None:
        self.label = label
        self.stream = stream or sys.stdout
        self.tty = bool(getattr(self.stream, "isatty", lambda: False)())
        self._last_pct = -1
        self._start = time.monotonic()

    def __call__(self, done: int, total: int) -> None:
        pct = int(done * 100 / total) if total else 0
        if self.tty:
            filled = BAR_WIDTH * pct // 100
            bar = "█" * filled + "░" * (BAR_WIDTH - filled)
            self.stream.write(f"\r  {self.label} [{bar}] {pct:3d}%  {_mb(done)}/{_mb(total)}")
            self.stream.flush()
        elif pct // 10 != self._last_pct // 10 or pct == 100:
            self.stream.write(f"  {self.label} {pct}%  {_mb(done)}/{_mb(total)}\n")
            self.stream.flush()
        self._last_pct = pct

    def finish(self) -> None:
        if self.tty:
            self.stream.write("\n")
            self.stream.flush()


def _download_models(github_proxy: str | None) -> dict[str, str]:
    """返回 {模型名: "已安装" | "已下载" | 错误信息(以 ❌ 开头)}。"""
    from distill.stt import models

    root = paths.models_dir()
    status: dict[str, str] = {}
    for name in ("sensevoice", "silero_vad"):
        spec = models.MODELS[name]
        if models.is_installed(name, root):
            print(f"✅ {spec.description}：已安装，跳过下载")
            status[name] = "已安装"
            continue
        print(f"⬇️  下载 {spec.description}（{_mb(spec.size)}）……")
        bar = ProgressBar(name)
        try:
            models.download(name, root, progress=bar, proxy=github_proxy)
            bar.finish()
            print(f"✅ {spec.description}：下载完成")
            status[name] = "已下载"
        except Exception as e:  # noqa: BLE001  ModelDownloadError / 网络 / 磁盘
            bar.finish()
            print(f"❌ {spec.description} 下载失败：{e}")
            print(f"   手动下载：{spec.url}")
            print(f"   放到：{models.model_path(name, root)}（压缩包需解压成该目录）")
            print("   国内网络可用镜像前缀重试，例如：")
            print("     DISTILL_GITHUB_PROXY=https://ghfast.top/ uv run distill setup")
            print("     或 uv run distill setup --github-proxy https://ghfast.top/")
            status[name] = f"❌ {e}"
    return status


def _configure_llm(cfg: Config) -> str:
    """探测本地大模型并写入配置；返回一行摘要。"""
    from distill.llm.client import LLMError, make_client
    from distill.llm.detect import detect_backends, has_model, pick_model

    llm = cfg.llm
    if llm.model:
        try:
            if has_model(make_client(llm, llm.model).list_models(), llm.model):
                msg = f"本地大模型：沿用配置 {llm.backend} / {llm.model}"
                print(f"✅ {msg}")
                return msg
        except LLMError:
            pass
        print(f"⚠️  配置的模型 {llm.model} 在 {llm.base_url} 上找不到，重新探测……")

    print("🔎 探测本机的大模型服务（Ollama / LM Studio / llama.cpp）……")
    found = detect_backends()
    candidates = sorted(found, key=lambda d: (d.base_url.rstrip("/") != llm.base_url.rstrip("/"),))
    for d in found:
        shown = ", ".join(d.models[:8]) + (" …" if len(d.models) > 8 else "")
        print(f"   · {d.backend} @ {d.base_url}：{shown or '（没有模型）'}")
    for d in candidates:
        picked = pick_model(d.models)
        if picked:
            cfg.update("llm.backend", d.backend)
            cfg.update("llm.base_url", d.base_url)
            cfg.update("llm.model", picked)
            msg = f"本地大模型：已选用 {d.backend} / {picked}（写入 {cfg.path}）"
            print(f"✅ {msg}")
            return msg
    if found:
        msg = "本地大模型：服务在运行，但没有适合的对话模型"
        print(f"⚠️  {msg}。请先 ollama pull qwen2.5:7b，然后重新运行 distill setup")
    else:
        msg = "本地大模型：没有探测到运行中的服务"
        print(f"⚠️  {msg}。请先启动 Ollama（并确认 ollama list 里有千问模型），然后重新运行 distill setup")
    print("   （没有大模型也能用：会退回规则清理，原话直出。）")
    return msg


def run_setup(cfg: Config, github_proxy: str | None = None, yes: bool = False) -> int:
    """yes 仅为兼容 --yes：setup 本来就不会提问，总是自动选择。"""
    print("Distill 安装向导\n")
    paths.ensure_dirs()
    print(f"📁 数据目录：{paths.data_dir()}")
    print(f"⚙️  配置文件：{cfg.path}\n")
    for w in cfg.warnings:
        print(f"⚠️  配置问题：{w}")

    status = _download_models(github_proxy)
    print()
    try:
        llm_msg = _configure_llm(cfg)
    except Exception as e:  # noqa: BLE001 - 大模型探测失败不能让 setup 失败
        llm_msg = f"本地大模型：探测失败（{e}）"
        print(f"⚠️  {llm_msg}")

    stt_ok = status.get("sensevoice", "").startswith(("已安装", "已下载"))
    print("\n—— 小结 ——")
    print(f"  语音识别模型：{'✅ 就绪' if stt_ok else '❌ 不可用'}")
    vad = status.get("silero_vad", "")
    print(f"  VAD 模型：{'✅ 就绪' if vad.startswith('已') else '⚠️  缺失（只影响超过 20 秒的长录音）'}")
    print(f"  {llm_msg}")
    print("\n下一步：")
    if not stt_ok:
        print("  1. 修复上面的下载问题后重新运行：uv run distill setup")
    else:
        print('  1. 测整理：uv run distill polish "嗯那个我觉得这个方案可以然后明天我们开会讨论一下"')
        print("  2. 测录音：uv run distill record --seconds 8")
        print("  3. 自检：uv run distill doctor")
        print("  4. 授权后启动：uv run distill（授权步骤见 docs/python-prototype.md）")
    return 0 if stt_ok else 1
