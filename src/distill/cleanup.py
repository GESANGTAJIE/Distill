"""规则清理（保守，宁可少删）。见 docs/design.md §7。"""

from __future__ import annotations

import re
from collections.abc import Mapping

_PUNCT = "，。！？、；：,.!?;:"
_FILLER = "嗯呃额啊唔"

# 开头的口头禅：嗯/呃/额/啊/唔/那个/就是 + 紧随的逗号或空白（可重复）
_SEP = r"[，,、\s]"
_LEADING_RE = re.compile(rf"^(?:\s*(?:[{_FILLER}]+{_SEP}*|(?:那个|就是){_SEP}+))+")
# 标点之间独立的 嗯/呃/额
_MID_FILLER_RE = re.compile(rf"(?<=[{_PUNCT}])\s*[嗯呃额]+\s*[，,]")
_DUP_PUNCT_RE = re.compile(r"([，。！？、；：,.!?;:])\1+")


def rule_clean(text: str) -> str:
    s = text.strip()
    if not s:
        return ""
    s = _LEADING_RE.sub("", s)
    s = _MID_FILLER_RE.sub("", s)
    s = _DUP_PUNCT_RE.sub(r"\1", s)
    return s.strip()


def apply_replacements(text: str, mapping: Mapping[str, str]) -> str:
    for src, dst in mapping.items():
        if src:
            text = text.replace(src, dst)
    return text


def visible_len(text: str) -> int:
    return sum(1 for ch in text if not ch.isspace())
