# ruff: noqa: E501
"""Export cross-language fixtures for the native app (plan 0005).

Every expected value comes from the real Python functions, never hand-written. Inputs are synthetic.
Run: uv run python scripts/export_fixtures.py
tests/test_fixtures.py regenerates in memory and compares with the files on disk.
"""

from __future__ import annotations

import json
import logging
import tempfile
import tomllib
from contextlib import contextmanager
from dataclasses import asdict, fields
from pathlib import Path
from typing import Any
from unittest import mock

import numpy as np

from distill.cleanup import apply_replacements, has_word_chars, rule_clean, visible_len
from distill.config import DEFAULT_CONFIG_TOML, TERMINAL_BUNDLE_IDS, Config, load_config
from distill.interfaces import Cancelled, Mode
from distill.llm import prompts
from distill.llm.client import OllamaClient, OpenAICompatClient, is_local_url
from distill.llm.detect import has_model, pick_model
from distill.llm.polisher import PolishError, max_tokens_for
from distill.llm.postprocess import cjk_ratio, clean_output, suspicious
from distill.pipeline import Pipeline

ROOT = Path(__file__).resolve().parent.parent
RESOURCES = "mac/DistillKit/Sources/DistillCore/Resources/"
FIXTURES = "mac/DistillKit/Tests/DistillCoreTests/Fixtures/"
NOPATH = Path("/nonexistent/distill-fixtures/config.toml")
SR = 16000

# Keys the native app does not use.
DROPPED = {"stt.engine", "stt.whisper_model", "ui.hud"}
SECTIONS = ("hotkey", "audio", "stt", "llm", "output", "history", "ui")


def dumps(obj: Any) -> str:
    """Deterministic JSON; invisible non-ASCII characters are written as \\u escapes so diffs are readable."""
    text = json.dumps(obj, ensure_ascii=False, indent=2)
    text = "".join(
        json.dumps(c)[1:-1] if ord(c) > 0x7F and not c.isprintable() else c for c in text
    )
    return text + "\n"


# ---------------------------------------------------------------- shared edge inputs

EDGE = [
    "", " ", "a", "好", "。", "，。！", "...", "一二三", "½", "②", "²", "٣", "Ⅷ", "ǅ", "ʰ",
    "\r\n", "你好\r\n世界", "a\u3000b", "a\u0085b", "a\u2028b", "a\u2029b", "a\u001cb", "a\x0bb",
    "a\x0cb", "a\u00a0b", "a\u200bb", "a\ufeffb", "a\u180eb",
    "😀", "😀 ok", "👨\u200d👩\u200d👧", "👨\u200d👩\u200d👧好", "🇨🇳", "e\u0301", "\u0301", "é",
    "é好", "\u0301好",
    "他说“我说“好””", '"a"', "“a”", "「「a」」", "<think>a</think>b", "【原文】【原文】a",
]

# One char per entry around the whitespace and alphanumeric boundaries.
BOUNDARY_CHARS = [
    chr(c)
    for c in [
        0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x1B, 0x1C, 0x1D, 0x1E, 0x1F, 0x20, 0x21, 0x84, 0x85,
        0x86, 0xA0, 0xA1, 0xAA, 0xB2, 0xB7, 0xBC, 0x1680, 0x1681, 0x180E, 0x1FFF, 0x2000, 0x200A, 0x200B,
        0x200D, 0x2027, 0x2028, 0x2029, 0x202A, 0x202F, 0x2030, 0x205F, 0x2060, 0x3000, 0x3001, 0x3007,
        0x3280, 0xFEFF, 0xFF10, 0xFF41, 0x1D7D8, 0x1F100, 0x4E00, 0x96F6, 0x5104, 0x30FC, 0x309D,
        0x0661, 0x0BE7, 0x2460, 0x24B6, 0x00DF, 0x0130, 0x03A3, 0x005F, 0x0024, 0x20AC,
    ]
]


def _text() -> dict:
    rc = [
        "嗯，我觉得可以", "呃 我们开会", "嗯嗯，好的", "那个，我想问一下", "就是，这个方案可以",
        "好的，嗯，我们开始", "你好！！！真的？？", "  已经干净了  ", "就是说这个没问题", "那个人是谁",
        "额度用完了", "额，额度用完了", "嗯我觉得可以", "呃我们开会", "啊对了", "啊，对了", "唔好的",
        # each rule just triggers / just does not trigger
        "嗯", "嗯，", "嗯嗯嗯", "那个", "那个，", "就是", "额", "额，", "额 ", "啊 好", "唔，好", "唔好",
        "那个好", "那个 好", "就是好", "就是，好", "那个，就是，嗯，啊，好",
        "嗯，那个，就是，好", "那个 就是 嗯 啊，对", "嗯 , 、 好", "嗯、、好", "嗯,,好",
        "\u3000嗯，好", "\u0085嗯 好", "\x1c嗯，好", "嗯\u3000好", "嗯\x1c好", "嗯\u0085好", "嗯\u2028好",
        "那个\u3000好", "那个\x1d好", "啊\u0085好", "额\u2029好", "\r\n嗯，好", "嗯\r\n好", "嗯，\r\n好",
        "好的，嗯，我们", "好的,呃,我们", "好的。 额 ，我们", "好的 嗯，我们", "好的，嗯嗯 ，我们",
        "好的，啊，我们", "好的，那个，我们", "好的，嗯。我们", "，嗯，我们", "好的；嗯，我们", "好的,嗯,",
        "好的，\u3000嗯\u3000，我们", "好的，嗯，嗯，我们", "好的，额额，我们", "好的，唔，我们",
        "。。。", "，，", "..", ",,", "、、", "!!", "??", "?!", "！？！", "。，。，", "；；；", "：：",
        "a..b", "3.14", "好的，，，对", "好。。。", "，，好", "。。", ".",
        "  ，，  ", "\t好\n", "\u3000好\u3000", "好\u0085", "\x1c好\x1f", "😀嗯，", "嗯，😀", "嗯，e\u0301",
        "👨\u200d👩\u200d👧，，", "嗯，\u200d好", "\u200d嗯，好", "嗯\u0301，好", "额度\u0301",
    ] + EDGE
    pairs_sets: list[tuple[str, list[tuple[str, str]]]] = [
        ("single", [("克劳德", "Claude")]),
        ("empty", []),
        ("empty-src", [("", "x")]),
        ("order-chain", [("a", "b"), ("b", "c")]),
        ("order-chain-reversed", [("b", "c"), ("a", "b")]),
        ("grow", [("a", "aa")]),
        ("overlap", [("aa", "b")]),
        ("cjk", [("克劳德", "Claude"), ("Claude", "克劳德")]),
        ("newline", [("\n", "X")]),
        ("crlf", [("\r\n", "X")]),
        ("cr-only", [("\r", "X")]),
        ("combining", [("e", "E")]),
        ("combining-seq", [("e\u0301", "E")]),
        ("emoji", [("😀", "[smile]")]),
        ("zwj-part", [("👩", "W")]),
        ("zwj-all", [("👨\u200d👩\u200d👧", "F")]),
        ("delete", [("好", "")]),
        ("case", [("abc", "X")]),
        ("space", [(" ", "_")]),
    ]
    inputs = [
        "克劳德很强", "abc", "aaa", "aaaa", "a", "b", "", "aabb", "ABC abc", "x\r\ny\nz\rw",
        "caf\u00e9 cafe\u0301 e", "e\u0301e", "😀好😀", "👨\u200d👩\u200d👧 和 👩", "你好 好好", "a b  c",
    ]
    replacements = [
        {"name": name, "input": text, "pairs": [{"from": s, "to": d} for s, d in pairs],
         "expected": apply_replacements(text, dict(pairs))}
        for name, pairs in pairs_sets
        for text in inputs
    ]
    return {
        "rule_clean": [{"input": s, "expected": rule_clean(s)} for s in rc],
        "replacements": replacements,
        "has_word_chars": [{"input": s, "expected": has_word_chars(s)} for s in EDGE + BOUNDARY_CHARS],
        "visible_len": [{"input": s, "expected": visible_len(s)} for s in EDGE + BOUNDARY_CHARS],
    }


# ---------------------------------------------------------------- output post-processing


def _cjk_chars() -> list[str]:
    edges = [0x4E00, 0x9FFF, 0x4DFF, 0xA000, 0x3400, 0x4DBF, 0x33FF, 0x3040, 0x30FF, 0x3100, 0xAC00, 0xD7AF,
             0xD7B0, 0xF900, 0xFAFF, 0xFB00, 0x303F, 0x3000, 0xFF71, 0x20000]
    return [chr(c) for c in edges]


def _suspicious_cases() -> list[tuple[str, str]]:
    cases: list[tuple[str, str]] = [
        ("这是一个普通的句子", "这是一个普通的句子。"),
        ("你好", "  "),
        ("你好", ""),
        ("", ""),
        ("", "x"),
        ("你好", "\u3000\n\u0085"),
        ("你好", "\u200d"),
        ("今天我们讨论一下这个方案", "Today we discuss it"),
        ("um so I was thinking we should push the launch", "我们应该推迟发布这个版本吧大家"),
        ("um so hi", "你好你好你好你好"),
        ("今天 meeting 在 Zoom 上开", "今天 meeting 在 Zoom 上开。"),
    ]
    # too long: vo > 2 * vs + 40
    cases += [("你好吗", "好" * 46), ("你好吗", "好" * 47), ("", "好" * 40), ("", "好" * 41)]
    cases += [("你好吗", "好 " * 46), ("你好吗", "好 " * 47), ("你好吗", "好\u3000" * 47)]
    # too short: vs > 30 and vo < 0.2 * vs
    for vs, vo in [(30, 1), (31, 6), (31, 7), (35, 7), (35, 8), (40, 7), (40, 8), (100, 19), (100, 20)]:
        cases.append(("字" * vs, "字" * vo))
    cases.append(("字 " * 31, "字" * 6))
    # language rule 1: cs >= 0.3 and co < 0.1
    cases += [
        ("你好吗abcdefg", "hello world"),
        ("你好abcde", "hello world"),
        ("你好吗abcdefg", "好" + "a" * 9),
        ("你好吗abcdefg", "好" + "a" * 10),
        ("你好吗abcdefg", "a" * 10),
        ("你好吗", "12345"),
    ]
    # language rule 2: cs < 0.05 and vs >= 10 and co > 0.3
    cases += [
        ("abcdefghij", "你好你好你好你好"),
        ("abcdefghi", "你好你好你好你好"),
        ("好" + "a" * 19, "你好你好你好你好"),
        ("好" + "a" * 20, "你好你好你好你好"),
        ("abcdefghij", "好好好" + "a" * 7),
        ("abcdefghij", "好好好好" + "a" * 6),
        ("1234567890", "你好你好你好你好"),
        ("a b c d e f g h i j", "你好 你好 你好 你好"),
    ]
    # first matching rule wins
    cases += [("你好", "a" * 200), ("字" * 40, "abcdefgh")]
    cases += [(s, s) for s in EDGE]
    return cases


def _output() -> dict:
    co = [
        "<think>想想</think>你好", "<think>\n多行\n思考\n</think>\n\n你好", "思考内容</think>你好",
        "你好<think>没闭合", "你好 /no_think", "```\n你好\n```", "```text\n你好\n第二行\n```",
        "【整理后】你好", "整理后：你好", "润色后： 你好", "输出：你好", "【原文】你好",
        "以下是整理后的内容：\n你好", "Here is the result:\nhello", "“你好”", '"你好"', "「你好」", "'hi'",
        "**重点**说一下", "__a__ b", "# 标题\n正文", "a   \nb  ", "a\n\n\n\n\nb", "  \n你好\n ", "说明：这是对的",
        "结论如下：\n1. a",
        # think
        "<think>a</think><think>b</think>c", "<think>a</think>", "</think>", "<think>", "<think></think>x",
        "a</think>b</think>c", "<think>x</think>y</think>z", "<THINK>a</THINK>b", "<think>a<think>b</think>c",
        "x<think>a</think>y<think>b", "<think>\u3000</think>\u3000a", "a/no_think/no_think b", "/no_think",
        # fence
        "```\n```", "```\n\n```", "```json\n{}\n```", "```\na\n```\nb\n```", "```a```", "``` \nx\n```",
        "```\nx\n``` ", "```\r\nx\r\n```", "```\nx", "x\n```", "```\n\nx\n\n```", "````\nx\n````",
        "```\n  x  \n```", "```x\n```", "```\n```x```",
        # labels
        "【整理后】【原文】你好", "整理后：\n你好", "输出：  输出：x", "x输出：y", "【整理后】", "输出：整理后：【原文】",
        "【整理后】\u3000你好", "润色后：\u0085你好",
        # preamble
        "以下是结果:\nx", "以下是结果：", "Here is:  \nx", "这里是：\n你好", "整理如下：\n\n\nx", "Here: \r\nx",
        "以下是：\n", "here:\nx", "润色:\nx", "输出如下：\nx", "以下是整理结果\nx", "Here is the result\nx",
        # quotes
        '""', '"', "“”", "“", '“a"', "「“a”」", "'a'", '"“a”"', '" a "', "“ a ”", "'", "''", "“a”b", "a“b”",
        '"a" "b"', "“a”“b”", '"👨\u200d👩\u200d👧"',
        # markdown
        "**a** __b__ ** __", "#标题", "  ## 标题  ", "a\n# b\n##c", "a # b", "\t#\tx", "###", "#\n#\nx",
        "**", "****", "__", "___a___", "a\n  #  b", "a\r\n# b", "a\u3000# b", "\u3000# a", "# # a", "#a#",
        "# a\n\n# b", " \t# a", "**# a**", "# **a**",
        # whitespace
        "a \u3000\nb\u0085", "a\r\nb", "\n\n\n\n", "a\n \n \n\nb", "a\n\n\nb", "a\n\nb", "a\n\n\n\n\n\nb\n\n\n\nc",
        "a\u2028\u2028b", "a\x1c\nb", "a\n\u0085\n\u0085\nb", "\u3000a\u3000", "a\x0b\nb",
        "a\r\n\r\n\r\nb",
        # unicode
        "👨\u200d👩\u200d👧**x**", "e\u0301**", "**e\u0301**", "“e\u0301”", "“👨\u200d👩\u200d👧”",
        "e\u0301\n\n\n\ne\u0301", "\u0301# a",
    ] + EDGE
    clean = [
        {"input": s, "format": fmt, "expected": clean_output(s, fmt)}
        for s in co
        for fmt in ("plain", "markdown")
    ]
    clean += [{"input": s, "format": "other", "expected": clean_output(s, "other")} for s in ("**a**", "# a")]
    ratio_in = [
        "", "123 !!", "你好", "abcd", "你好ab", "ABCabc", "azAZ", "ａｂｃ", "éß", "[]`{}@", "a-z",
        "你好吗abcdefg", "你好abcde",
    ] + EDGE + BOUNDARY_CHARS
    for ch in _cjk_chars():
        ratio_in += [ch, ch + "a", ch + "aa"]
    mt = [
        "", " ", "a", "字" * 127, "字" * 128, "字" * 129, "字" * 1023, "字" * 1024, "字" * 1025, "字" * 5000,
        "字 " * 200, "a b\u3000c\u0085d", "😀" * 130, "👨\u200d👩\u200d👧" * 50, "e\u0301" * 100,
    ]
    return {
        "clean_output": clean,
        "cjk_ratio": [{"input": s, "expected": cjk_ratio(s)} for s in ratio_in],
        "suspicious": [
            {"source": s, "output": o, "expected": suspicious(s, o)} for s, o in _suspicious_cases()
        ],
        "max_tokens": [{"input": s, "expected": max_tokens_for(s)} for s in mt],
    }


# ---------------------------------------------------------------- prompts and requests


def _prompts() -> dict:
    def shots(items: list[tuple[str, str]]) -> list[dict[str, str]]:
        return [{"user": u, "assistant": a} for u, a in items]

    return {
        "user_prefix": prompts.USER_PREFIX,
        "pyramid": {"system": prompts.PYRAMID_SYSTEM, "examples": shots(prompts.FEW_SHOT_PYRAMID)},
        "clean": {"system": prompts.CLEAN_SYSTEM, "examples": shots(prompts.FEW_SHOT_CLEAN)},
    }


class _Resp:
    def __init__(self, status: int, lines: list[str], content: bytes = b"") -> None:
        self.status_code = status
        self._lines = lines
        self.content = content

    def read(self) -> bytes:
        return self.content

    def iter_lines(self) -> list[str]:
        return self._lines


def _capture(client: Any, kind: str, messages: list[dict[str, str]], temperature: float, max_tokens: int):
    """Run the real chat() against a fake transport and return the requests it sent."""
    sent: list[dict[str, Any]] = []
    ok = ['{"done": true}'] if kind == "ollama" else ["data: [DONE]"]
    # For Ollama the first call is rejected over `think` so the real retry path produces the second body.
    plan = [_Resp(400, [], b'{"error": "think not supported"}'), _Resp(200, ok)] if kind == "ollama" else [
        _Resp(200, ok)
    ]

    @contextmanager
    def fake_stream(method, url, **kw):
        sent.append({"url": url, "headers": kw["headers"], "body": kw["json"]})
        yield plan[len(sent) - 1]

    with mock.patch("distill.llm.client.httpx.stream", fake_stream):
        client.chat(messages, temperature=temperature, max_tokens=max_tokens)
    return sent


def _messages() -> dict:
    texts = ["你好吗", "", "第一行\n第二行", "a\r\nb", "😀 emoji 👨\u200d👩\u200d👧", "e\u0301", "【原文】已有前缀", "很长" * 50]
    terms_sets = [[], ["Distill"], ["Distill", "Qwen"], ["", "A", "", "B"], [""], ["a、b", "c"], ["克劳德", "😀"]]
    models = ["", "qwen2.5:7b", "qwen3:8b", "Qwen3:8B", "QWEN3-instruct", "qwen-3", "myqwen3x", "llama3"]
    build = []
    for mode in ("pyramid", "clean"):
        for text in texts:
            build.append(_build_case(text, mode, [], ""))
        for terms in terms_sets:
            build.append(_build_case("你好吗", mode, terms, ""))
        for model in models:
            build.append(_build_case("你好吗", mode, [], model))
    build.append(_build_case("你好", "pyramid", ["Distill", "Qwen"], "qwen3:8b"))

    sample = prompts.build_messages("你好吗，帮我看一下", Mode.PYRAMID, terms=["Distill"], model_name="qwen3:8b")
    sample_clean = prompts.build_messages("你好", "clean")
    requests = []
    for label, msgs in ("pyramid", sample), ("clean", sample_clean):
        for base in ("http://127.0.0.1:11434", "http://127.0.0.1:11434/", "http://host:11434"):
            for keep_alive, num_ctx, temp, mt in [("30m", 8192, 0.2, 256), ("5m", 4096, 0, 2048), ("-1", 2048, 0.7, 1)]:
                c = OllamaClient(base, "qwen2.5:7b", keep_alive=keep_alive, num_ctx=num_ctx)
                sent = _capture(c, "ollama", msgs, temp, mt)
                requests.append({
                    "backend": "ollama", "base_url": base, "model": "qwen2.5:7b", "keep_alive": keep_alive,
                    "num_ctx": num_ctx, "api_key": "", "temperature": temp, "max_tokens": mt,
                    "messages": label, "requests": sent,
                })
        for base in ("http://127.0.0.1:1234", "http://127.0.0.1:1234/", "http://host:1234/v1", "http://host:1234/v1/"):
            for key in ("", "sk-test"):
                for temp, mt in [(0.2, 256), (0, 2048)]:
                    c = OpenAICompatClient(base, "m", api_key=key)
                    sent = _capture(c, "openai", msgs, temp, mt)
                    requests.append({
                        "backend": "openai", "base_url": base, "model": "m", "keep_alive": "30m",
                        "num_ctx": 8192, "api_key": key, "temperature": temp, "max_tokens": mt,
                        "messages": label, "requests": sent,
                    })
    return {"request_messages": {"pyramid": sample, "clean": sample_clean}, "build": build, "requests": requests}


def _build_case(text: str, mode: str, terms: list[str], model: str) -> dict:
    return {
        "text": text, "mode": mode, "terms": terms, "model_name": model,
        "expected": prompts.build_messages(text, mode, terms=terms, model_name=model),
    }


# ---------------------------------------------------------------- settings


def settings_json(cfg: Config) -> dict:
    out: dict[str, Any] = {}
    for name in SECTIONS:
        sec = getattr(cfg, name)
        out[name] = {f.name: getattr(sec, f.name) for f in fields(sec) if f"{name}.{f.name}" not in DROPPED}
    out["dictionary"] = {
        "terms": list(cfg.dictionary.terms),
        "replace": [{"from": k, "to": v} for k, v in cfg.dictionary.replace.items()],
    }
    out["apps"] = {
        bid: {k: v for k, v in asdict(ov).items() if v is not None} for bid, ov in cfg.apps.items()
    }
    return out


def _load(text: str) -> Config:
    tomllib.loads(text)  # Only legal TOML belongs in the fixtures.
    with tempfile.TemporaryDirectory() as d:
        p = Path(d) / "config.toml"
        p.write_text(text, encoding="utf-8")
        return load_config(p)


def _updated_template() -> str:
    with tempfile.TemporaryDirectory() as d:
        p = Path(d) / "config.toml"
        p.write_text(DEFAULT_CONFIG_TOML, encoding="utf-8")
        cfg = load_config(p)
        cfg.update("output.mode", "clean")
        cfg.update("output.auto_send", False)
        cfg.update("llm.model", "qwen2.5:7b")
        cfg.update("llm.temperature", 0.35)
        cfg.update("hotkey.mode", "hold")
        cfg.update("hotkey.trigger", "f18")
        cfg.update("stt.language", "zh")
        cfg.update("audio.input_device", "外接麦克风 \"A\"")
        cfg.update("dictionary.terms", ["Distill", "千问", "a\\b"])
        cfg.update("history.audio_retention_days", 0)
        return p.read_text(encoding="utf-8")


OLD_TEMPLATE = """# Distill 配置文件（旧版：没有 hotkey.mode、vad_always 等）

[hotkey]
trigger = "right_command"

[audio]
input_device = "MacBook Pro 麦克风"
max_seconds = 120

[stt]
engine = "sensevoice"
language = "zh"

[llm]
backend = "openai"
base_url = "http://127.0.0.1:1234"
model = "qwen2.5-7b-instruct"
temperature = 0.3

[output]
mode = "clean"
auto_send = false

[dictionary]
terms = ["Distill"]

[history]
enabled = false
"""

BAD_TYPES = """[hotkey]
trigger = "caps"
mode = "sideways"
tap_threshold_ms = "abc"

[audio]
max_seconds = -5
min_seconds = -0.5

[stt]
language = "xx"
num_threads = 4.5
vad_always = "yes"
drop_bgm = 1
allowed_languages = "zh"
min_relative_level_db = -12
min_chars_per_second = -1
density_check_min_seconds = true

[llm]
enabled = "true"
backend = "grpc"
base_url = 5
temperature = "hot"
num_ctx = -1
keep_alive = 30
min_chars = 1.5

[output]
mode = "weird"
auto_send = 3
send_key = "alt_enter"
format = "html"
paste_delay_ms = -1
restore_clipboard = "no"

[history]
audio_retention_days = -7
keep_audio = []

[ui]
sounds = "loud"

[dictionary]
terms = [1, 2]

[dictionary.replace]
"a" = 1
"""

APPS_CASE = """[apps."com.apple.Terminal"]
auto_send = true

[apps."com.tencent.xinWeChat"]
mode = "clean"
send_key = "cmd_enter"

[apps."com.foo_bar.Baz"] # underscore and capitals must survive
mode = "raw"
auto_send = false

[apps."bad.values"]
mode = "nope"
auto_send = "yes"
send_key = "tab"

[apps.'single.quoted']
auto_send = false

[apps."文档.应用"]
mode = "pyramid"

[apps."weird \\" quote"]
send_key = "enter"

[apps."com.apple.Terminal".ignored]
x = 1
"""

APPS_BARE_DOTTED = """[apps.com.apple.Terminal]
auto_send = true
"""

APPS_NOT_TABLE = """[apps]
plain = 1
"x.y" = "z"

[apps."ok.app"]
auto_send = true
"""

MULTILINE_ARRAYS = """[dictionary]
terms = [
  "Distill", # trailing comment
  # a comment line
  "Qwen",

  "千问",
]
[stt]
allowed_languages = ["zh",
  "en"]
"""

STRINGS = """[audio]
input_device = "a\\"b\\\\c\\nd\\te\\u4e00\\U0001F600f"

[llm]
model = 'C:\\path\\to "x"'
base_url = "http://127.0.0.1:11434/#fragment" # comment with "quotes" and # hash
api_key = ''

[dictionary]
terms = ["a#b", 'c#d', "e\\\\", "\\\\", "\\u00e9"]

[dictionary.replace]
"a\\"b" = "c\\\\d"
'lit\\eral' = 'x"y'
"克劳德" = "Claude # not a comment"
"""

COMMENTS = """# header comment
  # indented comment
[hotkey]   # after header
trigger = "fn"   # after value
   mode   =   "hold"
tap_threshold_ms=500#glued comment
"""

CRLF = (
    '# comment\r\n[hotkey]\r\ntrigger = "f13"\r\n\r\n[dictionary]\r\nterms = [\r\n  "a",\r\n  "b",\r\n]\r\n'
    '[dictionary.replace]\r\n"x" = "y"\r\n[llm]\r\nmodel = "m"\r\n'
)

REPLACE_ORDER = """[dictionary.replace]
"a" = "b"
"b" = "c"
"克劳德" = "Claude"
"Claude" = "克劳德2"
"" = "empty source"
"😀" = "[smile]"
"""

REPLACE_EMPTY = """[dictionary]
terms = []

[dictionary.replace]
"""

REPLACE_BAD = """[dictionary.replace]
"a" = "b"
"c" = 3
"""

TERMS_BAD = """[dictionary]
terms = "Distill"
replace = 5
"""

TERMS_MIXED = """[dictionary]
terms = ["a", "", "b", "a"]
"""

NUMBERS = """[llm]
temperature = 1
num_ctx = 4096
timeout_seconds = 30
min_chars = 0

[audio]
min_seconds = 1
max_seconds = 600

[stt]
min_relative_level_db = -12
min_chars_per_second = 0
density_check_min_seconds = 5
num_threads = 0

[output]
paste_delay_ms = 0
restore_delay_ms = 2000
"""

# Python quirk: dataclass defaults 300 and 60 are ints, so a fractional value is rejected as "not an integer".
INT_TYPED_FLOATS = """[audio]
max_seconds = 300.5

[llm]
timeout_seconds = 0.5
"""

UNICODE_VALUES = """[audio]
input_device = "MacBook 麦克风 🎙 e\u0301"

[dictionary]
terms = ["👨\u200d👩\u200d👧", "é", "😀"]

[dictionary.replace]
"👨\u200d👩\u200d👧" = "family"
"e\u0301" = "E"
"""

ROOT_AND_UNKNOWN = """top = 1
hotkey = 3

[unknown]
a = 1

[stt]
engine = "whisper"
whisper_model = "x"

[ui]
hud = false
sounds = false

[history]
audio_retention_days = 30
"""

ROOT_DICT = """dictionary = 3
apps = "x"
"""

NOT_TABLE_SECTIONS = """llm = "x"
"""

TABLE_ORDER = """[llm]
model = "late"

[hotkey]
trigger = "f19"

[llm.sub]
x = 1
"""


def _import_cases() -> list[tuple[str, str]]:
    return [
        ("default template", DEFAULT_CONFIG_TOML),
        ("template rewritten by cfg.update()", _updated_template()),
        ("old template without newer keys", OLD_TEMPLATE),
        ("wrong types, unknown enums, negatives", BAD_TYPES),
        ("quoted app headers", APPS_CASE),
        ("bare dotted app header", APPS_BARE_DOTTED),
        ("apps with non-table entries", APPS_NOT_TABLE),
        ("multi-line arrays", MULTILINE_ARRAYS),
        ("string escapes and literals", STRINGS),
        ("comments and spacing", COMMENTS),
        ("CRLF", CRLF),
        ("replace order matters", REPLACE_ORDER),
        ("empty replace table", REPLACE_EMPTY),
        ("bad replace value", REPLACE_BAD),
        ("bad terms and replace", TERMS_BAD),
        ("terms with empties and duplicates", TERMS_MIXED),
        ("numbers", NUMBERS),
        ("int-typed float fields (Python quirk)", INT_TYPED_FLOATS),
        ("unicode values", UNICODE_VALUES),
        ("root keys and unknown sections", ROOT_AND_UNKNOWN),
        ("root dictionary and apps", ROOT_DICT),
        ("section is not a table", NOT_TABLE_SECTIONS),
        ("table order", TABLE_ORDER),
        ("empty file", ""),
        ("only comments and blank lines", "\n# nothing\n\n   \n"),
    ]


def _effective_cases() -> list[dict]:
    toml_cases = [
        ("defaults", DEFAULT_CONFIG_TOML),
        ("global overrides", '[output]\nmode = "raw"\nauto_send = false\nsend_key = "cmd_enter"\n'),
        ("override beats terminal", APPS_CASE),
        ("clean mode global", '[output]\nmode = "clean"\n'),
        ("terminal explicit false", '[apps."com.apple.Terminal"]\nauto_send = false\nmode = "raw"\n'),
        ("send_key only", '[apps."x.y"]\nsend_key = "cmd_enter"\n[apps."dev.warp.Warp"]\nsend_key = "cmd_enter"\n'),
        ("case sensitive ids", '[apps."COM.APPLE.TERMINAL"]\nauto_send = true\n'),
    ]
    ids: list[str | None] = [None, "", "com.apple.Terminal", "com.tencent.xinWeChat", "x.y", "COM.APPLE.TERMINAL",
                             "com.foo_bar.Baz", "bad.values", "single.quoted", "文档.应用", "unknown.app"]
    ids += sorted(TERMINAL_BUNDLE_IDS)
    out = []
    for name, text in toml_cases:
        cfg = _load(text)
        out.append({
            "name": name,
            "settings": settings_json(cfg),
            "checks": [
                {"bundle_id": b, "expected": _eff(cfg.effective(b))} for b in ids
            ],
        })
    return out


def _eff(e) -> dict:
    return {"mode": e.mode.value, "auto_send": e.auto_send, "send_key": e.send_key}


def _settings() -> dict:
    imports = []
    for name, text in _import_cases():
        cfg = _load(text)
        imports.append({
            "name": name, "toml": text, "settings": settings_json(cfg), "warnings": len(cfg.warnings),
        })
    return {
        "defaults": settings_json(Config(path=NOPATH)),
        "terminal_bundle_ids": sorted(TERMINAL_BUNDLE_IDS),
        "effective": _effective_cases(),
        "import": imports,
    }


# ---------------------------------------------------------------- pipeline


class _Stt:
    name = "fake"

    def __init__(self, text: str) -> None:
        self.text = text

    def load(self) -> None:
        pass

    def transcribe(self, audio, sample_rate) -> str:
        return self.text


class _Polisher:
    model_name = "fake-llm"

    def __init__(self, spec: dict) -> None:
        self.spec = spec
        self.calls: list[list[str]] = []

    def polish(self, text, mode, cancel=None) -> str:
        self.calls.append([text, mode.value])
        if self.spec.get("cancel"):
            raise Cancelled()
        if "error" in self.spec:
            exc = PolishError if self.spec.get("kind") == "polish" else RuntimeError
            raise exc(self.spec["error"])
        return self.spec["result"]


def _tone(n: int) -> np.ndarray:
    t = np.arange(n) / SR
    return (0.3 * np.sin(2 * np.pi * 220 * t)).astype(np.float32)


def _transcribe_case(samples: int, raw: str, min_cps: float = 0.2, min_secs: float = 8.0) -> dict:
    cfg = Config(path=NOPATH)
    cfg.stt.min_chars_per_second = min_cps
    cfg.stt.density_check_min_seconds = min_secs
    res = Pipeline(cfg, _Stt(raw), None).process_audio(_tone(samples), SR, Mode.RAW)
    return {
        "samples": samples, "raw": raw, "min_chars_per_second": min_cps, "density_check_min_seconds": min_secs,
        "expected": {"error": res.error, "raw_text": res.raw_text},
    }


def _organize_case(
    raw: str, mode: str, *, enabled: bool = True, min_chars: int = 12,
    replace: list[tuple[str, str]] | None = None, polisher: dict | None = None,
) -> dict:
    cfg = Config(path=NOPATH)
    cfg.llm.enabled = enabled
    cfg.llm.min_chars = min_chars
    if replace is not None:
        cfg.dictionary.replace = dict(replace)
    pol = _Polisher(polisher) if polisher is not None else None
    try:
        res = Pipeline(cfg, None, pol).process_text(raw, Mode(mode))
        expected: dict[str, Any] = {
            "cleaned_text": res.cleaned_text, "final_text": res.final_text, "used_llm": res.used_llm,
            "fallback": res.fallback, "error": res.error, "llm_model": res.llm_model,
        }
    except Cancelled:
        expected = {"cancelled": True}
    expected["polisher_calls"] = pol.calls if pol else []
    return {
        "raw": raw, "mode": mode, "llm_enabled": enabled, "min_chars": min_chars,
        "replace": [{"from": k, "to": v} for k, v in cfg.dictionary.replace.items()],
        "polisher": polisher, "expected": expected,
    }


LONG = "这是一段足够长的话用来测试整理流程"


def _pipeline() -> dict:
    ok = {"result": "整理后的结果。"}
    transcribe = [
        # density guard: 8 s exactly is checked, 1 sample less is not
        _transcribe_case(8 * SR, "好", 0.25), _transcribe_case(8 * SR, "好好", 0.25),
        _transcribe_case(8 * SR, "好 好", 0.25), _transcribe_case(8 * SR, "好\u3000好", 0.25),
        _transcribe_case(8 * SR - 1, "好", 0.25), _transcribe_case(8 * SR - 1, "好", 0.25, 8.0),
        _transcribe_case(10 * SR, "好好", 0.2), _transcribe_case(10 * SR, "好", 0.2),
        _transcribe_case(15 * SR, "好好好", 0.2), _transcribe_case(15 * SR, "好好", 0.2),
        _transcribe_case(29 * SR, "只恨一"), _transcribe_case(29 * SR, "只恨一", 0),
        _transcribe_case(12 * SR, "这是一段正常语速的话" * 4),
        _transcribe_case(7 * SR, "好"), _transcribe_case(8 * SR, "好", 0.2, 9.0),
        _transcribe_case(9 * SR, "好", 0.2, 9.0), _transcribe_case(9 * SR, "好", 0.2, 10.0),
        _transcribe_case(8 * SR, "好" * 2, 1.0), _transcribe_case(8 * SR, "好" * 8, 1.0),
        _transcribe_case(8 * SR, "好" * 7 + "\n", 1.0), _transcribe_case(8 * SR, "\u3000" + "好" * 8, 1.0),
        # no words: nothing, whitespace only, punctuation only
        _transcribe_case(SR, ""), _transcribe_case(SR, "  "), _transcribe_case(SR, "\u3000\u0085\x1c"),
        _transcribe_case(SR, "。"), _transcribe_case(SR, "，。！"), _transcribe_case(SR, " . "),
        _transcribe_case(SR, "..."), _transcribe_case(SR, "😀"), _transcribe_case(SR, "\u200d"),
        _transcribe_case(SR, "👨\u200d👩\u200d👧"), _transcribe_case(SR, "e\u0301"), _transcribe_case(SR, "\u0301"),
        _transcribe_case(SR, "一二三"), _transcribe_case(SR, "½"), _transcribe_case(SR, "②"),
        _transcribe_case(SR, "  好  "), _transcribe_case(SR, "\u0085好\x1c"),
        _transcribe_case(SR, "好", 0.2, 0.0), _transcribe_case(SR, "好", 5.0, 0.0),
    ]
    organize = [
        _organize_case(LONG, "pyramid", polisher=ok),
        _organize_case(LONG, "clean", polisher=ok),
        _organize_case(LONG, "raw", polisher=ok),
        _organize_case(LONG, "pyramid", enabled=False, polisher=ok),
        _organize_case(LONG, "pyramid"),
        _organize_case("嗯，" + LONG, "pyramid", polisher={"result": "嗯，整理后的结果。"}),
        # min_chars boundary on visible characters of the cleaned text
        _organize_case("字" * 12, "pyramid", polisher=ok),
        _organize_case("字" * 11, "pyramid", polisher=ok),
        _organize_case("字 " * 12, "pyramid", polisher=ok),
        _organize_case("字 " * 11, "pyramid", polisher=ok),
        _organize_case("字\u3000" * 11 + "字", "pyramid", polisher=ok),
        _organize_case("字" * 6, "pyramid", min_chars=6, polisher=ok),
        _organize_case("字" * 5, "pyramid", min_chars=6, polisher=ok),
        _organize_case("字", "pyramid", min_chars=0, polisher=ok),
        _organize_case("好的", "pyramid", polisher=ok),
        # replacements before and after the model
        _organize_case("我想问克劳德这个问题可以吗我想知道", "pyramid", polisher={"result": "问克劳德这个问题可以吗，我想知道"}),
        _organize_case("克劳德", "raw"),
        _organize_case("克劳德" + "字" * 12, "raw"),
        _organize_case("aaaa" + "字" * 12, "pyramid", replace=[("a", "b"), ("b", "c")], polisher={"result": "abab。"}),
        _organize_case("aaaa" + "字" * 12, "pyramid", replace=[("b", "c"), ("a", "b")], polisher={"result": "abab。"}),
        _organize_case("好", "raw", replace=[("好", "")]),
        _organize_case(LONG, "pyramid", replace=[], polisher={"result": "克劳德"}),
        # fallback
        _organize_case(LONG, "pyramid", polisher={"error": "输出比原文长太多，疑似在回答而不是整理", "kind": "polish"}),
        _organize_case(LONG, "pyramid", polisher={"error": "连不上", "kind": "runtime"}),
        _organize_case(LONG, "clean", polisher={"error": "", "kind": "runtime"}),
        _organize_case(LONG, "pyramid", replace=[("克劳德", "Claude")], polisher={"error": "x"}),
        _organize_case("克劳德" + LONG, "pyramid", polisher={"error": "x"}),
        # cancel propagates
        _organize_case(LONG, "pyramid", polisher={"cancel": True}),
        # nothing left after cleaning
        _organize_case("嗯，。", "pyramid", polisher=ok),
        _organize_case("？！", "raw"),
        _organize_case("", "pyramid", polisher=ok),
        _organize_case("   ", "raw"),
        _organize_case("嗯", "pyramid", polisher=ok),
        _organize_case("。。。", "pyramid", polisher=ok),
        _organize_case("😀", "pyramid", polisher=ok),
        _organize_case("一二三", "pyramid", polisher=ok),
        _organize_case("嗯，一二三", "raw"),
        _organize_case("\r\n" + LONG + "\r\n", "raw"),
        _organize_case("👨\u200d👩\u200d👧" + LONG, "pyramid", polisher=ok),
    ]
    models = [
        [], ["nomic-embed-text", "qwen2.5-vl:7b", "whisper-large", "qwen2.5-coder:7b", "llava"],
        ["llama3.1:8b", "qwen2.5:7b"], ["qwen2.5:7b", "qwen3:8b"], ["qwen2.5:3b", "qwen2.5:7b"],
        ["qwen3:4b", "qwen2.5:7b"], ["mistral:7b", "llama3:8b"], ["llama2:7b", "llama3.2:3b"],
        ["gemma2:9b", "qwen:14b"], ["gemma2:9b"], ["qwen2.5:14b", "Qwen2.5:7B-instruct"],
        ["devlin:7b", "foo"], ["devlin:7b"], ["qwen3:8b", "qwen3:7b"], ["qwen3:7b", "qwen3:8b"],
        ["a", "b"], ["b", "a"], ["Qwen3:14B", "qwen2.5:7b"], ["llama3:70b", "llama:7b", "llama3:8b"],
        ["qwen2.5:7b-embedding"], ["LLAVA:7b", "QWEN:7b"], ["qwen2.5:7b", "qwen2.5:7b"], [""],
        ["\u0130qwen3"], ["qwen3\u0301:8b"], ["QWEN3:8B", "qwen2.5:8b"],
    ]
    has = [
        ([], "x"), (["qwen2.5:7b"], "qwen2.5:7b"), (["qwen2.5:7b"], "qwen2.5"), (["qwen2.5:latest"], "qwen2.5"),
        (["qwen2.5"], "qwen2.5:latest"), (["qwen2.5:latest"], "qwen2.5:latest"), (["a"], ""), ([""], ""),
        (["qwen2.5:7b"], "QWEN2.5:7B"), (["x:latest:latest"], "x:latest"), (["x:latest"], "x:latest:latest"),
        (["x"], "x:latest:latest"), (["e\u0301"], "é"), (["é"], "e\u0301"), ([":latest"], ""), (["a", "b"], "b"),
    ]
    urls = [
        "http://127.0.0.1:11434", "127.0.0.1", "localhost:11434", "http://localhost", "http://LOCALHOST:1/",
        "http://[::1]:8080", "http://[::1]", "[::1]:80", "http://0.0.0.0:80", "http://192.168.1.2",
        "http://127.0.0.2", "https://api.openai.com", "https://api.openai.com/v1", "", "http://",
        "http://127.0.0.1.evil.com", "http://evil.com/127.0.0.1", "http://user:pw@localhost:1/",
        "http://localhost.:1", "http://[::1", "//localhost", "http:////localhost", "ftp://localhost",
        "HTTP://127.0.0.1", "localhost", "foo://localhost:1", "http://localhost#x", "http://localhost?x",
        "http://127.0.0.1\\evil", "http://LocalHost:80/path?x=1#y", " http://localhost", "http://localhost ",
        "http://локалhost", "http://ＬＯＣＡＬＨＯＳＴ",
    ]
    return {
        "transcribe": transcribe,
        "organize": organize,
        "pick_model": [{"models": m, "expected": pick_model(m)} for m in models],
        "has_model": [{"models": m, "name": n, "expected": has_model(m, n)} for m, n in has],
        "is_local_url": [{"url": u, "expected": is_local_url(u)} for u in urls],
    }


# ---------------------------------------------------------------- entry points


def build() -> dict[str, str]:
    """Relative path (from the repo root) -> file content."""
    logging.disable(logging.CRITICAL)  # The real code logs warnings for the bad inputs on purpose.
    try:
        return {
            RESOURCES + "prompts.json": dumps(_prompts()),
            FIXTURES + "text.json": dumps(_text()),
            FIXTURES + "output.json": dumps(_output()),
            FIXTURES + "messages.json": dumps(_messages()),
            FIXTURES + "settings.json": dumps(_settings()),
            FIXTURES + "pipeline.json": dumps(_pipeline()),
        }
    finally:
        logging.disable(logging.NOTSET)


def main() -> None:
    for rel, content in build().items():
        path = ROOT / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        print(f"wrote {rel} ({len(content)} bytes)")


if __name__ == "__main__":
    main()
