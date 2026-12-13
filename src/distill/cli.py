"""命令行入口。见 docs/design.md §13。依赖其他模块的子命令在函数内延迟 import。"""

from __future__ import annotations

import argparse
import os
import shlex
import subprocess
import sys
import time
from pathlib import Path

from distill import __version__, paths
from distill.config import Config, load_config
from distill.interfaces import Mode
from distill.llm.polisher import build_polisher

MODES = [m.value for m in Mode]


def _err(msg: str) -> None:
    print(msg, file=sys.stderr)


def _mode_of(args: argparse.Namespace, cfg: Config) -> Mode:
    return Mode(getattr(args, "mode", None) or cfg.output.mode)


def _print_result(res, mode: Mode) -> None:
    print(res.final_text or f"（无内容：{res.error}）")
    parts = [f"模式 {mode.label}"]
    if res.stt_ms:
        parts.append(f"识别 {res.stt_ms} ms")
    if res.used_llm or res.fallback:
        parts.append(f"整理 {res.llm_ms} ms")
        parts.append(f"模型 {res.llm_model}")
    else:
        parts.append("未调用大模型")
    parts.append(f"总计 {res.total_ms} ms")
    _err("— " + " · ".join(parts))
    if res.error and res.final_text:
        _err(f"⚠️ {res.error}")


# ---------------------------------------------------------------- handlers
def cmd_run(args: argparse.Namespace, cfg: Config) -> int:
    from distill.app import run_app

    return int(run_app(cfg) or 0)


def cmd_setup(args: argparse.Namespace, cfg: Config) -> int:
    from distill.bootstrap import run_setup

    return int(run_setup(cfg, github_proxy=args.github_proxy, yes=args.yes) or 0)


def cmd_doctor(args: argparse.Namespace, cfg: Config) -> int:
    from distill.doctor import run_doctor

    return int(run_doctor(cfg, quick=args.quick, mic=args.mic) or 0)


def cmd_polish(args: argparse.Namespace, cfg: Config) -> int:
    from distill.llm.client import LLMError
    from distill.pipeline import Pipeline

    text = args.text if args.text is not None else sys.stdin.read()
    text = text.strip()
    if not text:
        _err("没有输入文字：请提供 TEXT 参数，或通过 stdin 传入。")
        return 1
    mode = _mode_of(args, cfg)
    cfg.llm.min_chars = 0  # 显式调用时总是走大模型
    polisher = None
    if mode is not Mode.RAW:
        try:
            polisher = build_polisher(cfg, args.model)
        except LLMError as e:
            _err(f"❌ {e}")
            return 1
    res = Pipeline(cfg, None, polisher).process_text(text, mode)
    _print_result(res, mode)
    return 1 if res.fallback else 0


def _make_pipeline(cfg: Config, polish: bool, mode: Mode):
    from distill.llm.client import LLMError
    from distill.pipeline import Pipeline
    from distill.stt import SttUnavailable, make_transcriber

    try:
        transcriber = make_transcriber(cfg.stt, paths.models_dir())
    except SttUnavailable as e:
        _err(f"❌ {e}")
        return None
    polisher = None
    if polish and mode is not Mode.RAW:
        try:
            polisher = build_polisher(cfg)
        except LLMError as e:
            _err(f"⚠️ {e}（将只做规则清理）")
    return Pipeline(cfg, transcriber, polisher)


def cmd_transcribe(args: argparse.Namespace, cfg: Config) -> int:
    from distill.audio.utils import read_wav

    wav = Path(args.wav)
    if not wav.exists():
        _err(f"找不到音频文件：{wav}")
        return 1
    mode = _mode_of(args, cfg)
    pipe = _make_pipeline(cfg, args.polish, mode)
    if pipe is None:
        return 1
    audio, sr = read_wav(wav)
    res = pipe.process_audio(audio, sr, mode if args.polish else Mode.RAW)
    _print_result(res, mode if args.polish else Mode.RAW)
    return 0 if res.final_text else 1


def cmd_record(args: argparse.Namespace, cfg: Config) -> int:
    from distill.audio.recorder import record_seconds
    from distill.audio.utils import write_wav

    mode = _mode_of(args, cfg)
    pipe = _make_pipeline(cfg, True, mode)
    if pipe is None:
        return 1
    print(f"🔴 开始录音 {args.seconds:g} 秒，请说话……", file=sys.stderr)
    audio, sr = record_seconds(args.seconds, cfg.audio.input_device or None)
    print("录音结束，正在处理……", file=sys.stderr)
    paths.audio_dir().mkdir(parents=True, exist_ok=True)
    wav = paths.audio_dir() / time.strftime("%Y%m%d-%H%M%S.wav")
    try:
        write_wav(wav, audio, sr)
        _err(f"录音已保存：{wav}")
    except Exception as e:  # noqa: BLE001
        _err(f"录音保存失败：{e}")
    res = pipe.process_audio(audio, sr, mode)
    _print_result(res, mode)
    return 0 if res.final_text else 1


def cmd_bench(args: argparse.Namespace, cfg: Config) -> int:
    from distill.bench import run_bench
    from distill.llm.client import LLMError

    mode = _mode_of(args, cfg)
    if mode is Mode.RAW:
        _err("raw 模式不调用大模型，无需评测。")
        return 1
    if args.models:
        models = [m.strip() for m in args.models.split(",") if m.strip()]
    else:
        try:
            models = [build_polisher(cfg).model_name]
        except LLMError as e:
            _err(f"❌ {e}")
            return 1
    try:
        results = run_bench(cfg, models, mode, args.samples)
    except (OSError, ValueError) as e:
        _err(f"❌ {e}")
        return 1
    return 0 if all(r.n_pass == len(r.results) for r in results) else 1


def cmd_history(args: argparse.Namespace, cfg: Config) -> int:
    from distill.history import HistoryStore

    store = HistoryStore(paths.history_db_path())
    try:
        records = store.search(args.search, args.limit) if args.search else store.recent(args.limit)
        if args.export:
            try:
                n = store.export(args.export, records)
            except ValueError as e:
                _err(f"❌ {e}")
                return 1
            print(f"已导出 {n} 条到 {args.export}")
            return 0
        if not records:
            print("（没有历史记录）")
            return 0
        for r in records:
            head = f"#{r.id}  {r.created_at}  [{r.mode}/{r.status}]"
            if r.app_name:
                head += f"  {r.app_name}"
            print(head)
            final = r.final_text or "（空）"
            if args.full:
                print(f"  整理后：{final}")
                print(f"  原文：{r.raw_text}")
                if r.error:
                    print(f"  错误：{r.error}")
            else:
                line = final.replace("\n", " ")
                print("  " + (line if len(line) <= 80 else line[:80] + "…"))
        return 0
    finally:
        store.close()


def cmd_config(args: argparse.Namespace, cfg: Config) -> int:
    if args.edit:
        editor = os.environ.get("VISUAL") or os.environ.get("EDITOR")
        if editor:
            cmd = [*shlex.split(editor), str(cfg.path)]
        elif sys.platform == "darwin":
            cmd = ["open", "-t", str(cfg.path)]
        else:
            cmd = ["xdg-open", str(cfg.path)]
        try:
            subprocess.run(cmd, check=False)
        except OSError as e:
            _err(f"无法打开编辑器：{e}")
            return 1
        return 0
    print(cfg.path)
    if not args.path:
        for w in cfg.warnings:
            _err(f"⚠️ {w}")
    return 0


def cmd_version(args: argparse.Namespace, cfg: Config) -> int:
    print(f"distill {__version__}")
    return 0


# ---------------------------------------------------------------- parser
def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="distill", description="Distill：本地语音输入 + 金字塔整理")
    p.add_argument("--config", metavar="PATH", help="配置文件路径")
    p.add_argument("-v", "--verbose", action="store_true", help="输出调试日志")
    sub = p.add_subparsers(dest="command")

    def add(name: str, fn, help_: str) -> argparse.ArgumentParser:
        sp = sub.add_parser(name, help=help_)
        sp.set_defaults(func=fn)
        return sp

    add("run", cmd_run, "启动菜单栏程序（默认）")
    sp = add("setup", cmd_setup, "下载语音模型并配置大模型")
    sp.add_argument("--github-proxy", metavar="URL", help="GitHub 下载镜像前缀")
    sp.add_argument("--yes", action="store_true", help="全部使用默认选择")
    sp = add("doctor", cmd_doctor, "环境自检")
    sp.add_argument("--quick", action="store_true")
    sp.add_argument("--mic", action="store_true", help="测试麦克风")
    sp = add("polish", cmd_polish, "只跑整理")
    sp.add_argument("text", nargs="?", metavar="TEXT")
    sp.add_argument("--mode", choices=MODES)
    sp.add_argument("--model", metavar="NAME")
    sp = add("transcribe", cmd_transcribe, "识别一个 wav 文件")
    sp.add_argument("wav")
    sp.add_argument("--polish", action="store_true", help="识别后再整理")
    sp.add_argument("--mode", choices=MODES)
    sp = add("record", cmd_record, "录音 → 识别 → 整理 → 打印")
    sp.add_argument("--seconds", type=float, default=8.0)
    sp.add_argument("--mode", choices=MODES)
    sp = add("bench", cmd_bench, "跑评测样例")
    sp.add_argument("--models", metavar="a,b")
    sp.add_argument("--mode", choices=MODES)
    sp.add_argument("--samples", metavar="PATH")
    sp = add("history", cmd_history, "查看 / 搜索 / 导出历史")
    sp.add_argument("--limit", type=int, default=20)
    sp.add_argument("--search", metavar="KW")
    sp.add_argument("--full", action="store_true")
    sp.add_argument("--export", metavar="PATH")
    sp = add("config", cmd_config, "配置文件路径 / 编辑")
    sp.add_argument("--path", action="store_true", help="只打印路径")
    sp.add_argument("--edit", action="store_true")
    add("version", cmd_version, "显示版本")
    return p


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    from distill.logging_setup import setup_logging

    try:
        cfg = load_config(Path(args.config) if args.config else None)
    except Exception as e:  # noqa: BLE001
        _err(f"❌ 读取配置失败：{e}")
        return 1
    if args.command != "version":
        setup_logging(args.verbose, console=args.command != "run")
    func = getattr(args, "func", None) or cmd_run
    try:
        return int(func(args, cfg))
    except KeyboardInterrupt:
        _err("已中断")
        return 130
    except ModuleNotFoundError as e:
        if (e.name or "").startswith("distill"):
            _err(f"❌ 该功能尚未就绪（缺少模块 {e.name}）")
            return 1
        raise


if __name__ == "__main__":
    raise SystemExit(main())
