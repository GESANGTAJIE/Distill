"""输出后处理与守卫（docs/prompt.md §7、§8）。"""

from __future__ import annotations

import re

from distill.cleanup import visible_len

__all__ = ["clean_output", "cjk_ratio", "suspicious", "visible_len"]

_THINK_BLOCK = re.compile(r"<think>.*?</think>", re.S)
_LABELS = ("【原文】", "【整理后】", "整理后：", "润色后：", "输出：")
_QUOTE_PAIRS = [("“", "”"), ('"', '"'), ("「", "」"), ("'", "'")]
_FENCE = re.compile(r"^```[^\n]*\n(.*?)\n?```$", re.S)


def _strip_think(s: str) -> str:
    s = _THINK_BLOCK.sub("", s)
    if "</think>" in s:
        s = s.split("</think>", 1)[1]
    if "<think>" in s:
        s = s.split("<think>", 1)[0]
    return s


def clean_output(text: str, fmt: str = "plain") -> str:
    s = _strip_think(text)
    s = s.replace("/no_think", "")
    s = s.strip()
    m = _FENCE.match(s)
    if m:
        s = m.group(1).strip()
    # 开头标签（可重复出现）
    changed = True
    while changed:
        changed = False
        for lab in _LABELS:
            if s.startswith(lab):
                s = s[len(lab) :].lstrip()
                changed = True
    first, sep, rest = s.partition("\n")
    if sep and first.rstrip().endswith(("：", ":")) and re.search(r"以下|整理|润色|Here|here", first):
        s = rest.strip()
    for left, right in _QUOTE_PAIRS:
        if len(s) >= 2 and s.startswith(left) and s.endswith(right):
            s = s[len(left) : len(s) - len(right)].strip()
            break
    if fmt == "plain":
        s = s.replace("**", "").replace("__", "")
        s = re.sub(r"(?m)^[ \t]*#+[ \t]*", "", s)
    s = "\n".join(line.rstrip() for line in s.split("\n"))
    s = re.sub(r"\n{3,}", "\n\n", s)
    return s.strip()


def _is_cjk(ch: str) -> bool:
    o = ord(ch)
    return (
        0x4E00 <= o <= 0x9FFF
        or 0x3400 <= o <= 0x4DBF
        or 0x3040 <= o <= 0x30FF
        or 0xAC00 <= o <= 0xD7AF
        or 0xF900 <= o <= 0xFAFF
    )


def cjk_ratio(text: str) -> float:
    cjk = sum(1 for c in text if _is_cjk(c))
    latin = sum(1 for c in text if ("a" <= c <= "z") or ("A" <= c <= "Z"))
    total = cjk + latin
    return cjk / total if total else 0.0


def suspicious(source: str, output: str) -> str | None:
    vs, vo = visible_len(source), visible_len(output)
    if vo == 0:
        return "大模型返回为空"
    if vo > 2 * vs + 40:
        return "输出比原文长太多，疑似在回答而不是整理"
    if vs > 30 and vo < 0.2 * vs:
        return "输出比原文短太多，可能丢失了内容"
    cs, co = cjk_ratio(source), cjk_ratio(output)
    if cs >= 0.3 and co < 0.1:
        return "输出语言与原文不一致"
    if cs < 0.05 and vs >= 10 and co > 0.3:
        return "输出语言与原文不一致"
    return None
