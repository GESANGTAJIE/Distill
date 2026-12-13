from __future__ import annotations

import re
from pathlib import Path

from distill.interfaces import Mode
from distill.llm import prompts
from distill.llm.prompts import (
    CLEAN_SYSTEM,
    FEW_SHOT_CLEAN,
    FEW_SHOT_PYRAMID,
    PYRAMID_SYSTEM,
    build_messages,
)

DOC = (Path(__file__).parent.parent / "docs" / "prompt.md").read_text(encoding="utf-8")


def _text_blocks() -> list[str]:
    return re.findall(r"```text\n(.*?)\n```", DOC, re.S)


def test_system_prompts_match_doc():
    blocks = _text_blocks()
    assert blocks[0] == PYRAMID_SYSTEM
    assert blocks[1] == CLEAN_SYSTEM


def test_few_shot_match_doc():
    ex2_out = _text_blocks()[2]
    assert FEW_SHOT_PYRAMID[1][1] == ex2_out
    for user, _ in FEW_SHOT_PYRAMID:
        assert user.startswith("【原文】")
        assert user.removeprefix("【原文】") in DOC
    for _, assistant in (FEW_SHOT_PYRAMID[0], FEW_SHOT_PYRAMID[2]):
        assert assistant in DOC
    assert FEW_SHOT_CLEAN == [FEW_SHOT_PYRAMID[0], FEW_SHOT_PYRAMID[2]]
    assert len(FEW_SHOT_PYRAMID) == 3


def test_build_messages_pyramid():
    msgs = build_messages("你好吗", Mode.PYRAMID)
    assert msgs[0] == {"role": "system", "content": PYRAMID_SYSTEM}
    assert [m["role"] for m in msgs] == ["system"] + ["user", "assistant"] * 3 + ["user"]
    assert msgs[-1]["content"] == "【原文】你好吗"
    assert msgs[1]["content"] == FEW_SHOT_PYRAMID[0][0]


def test_build_messages_clean_and_terms():
    msgs = build_messages("x", "clean", terms=["Distill", "Qwen"])
    assert msgs[0]["content"] == CLEAN_SYSTEM + "\n\n【术语表】Distill、Qwen"
    assert len(msgs) == 1 + 4 + 1


def test_qwen3_suffix_only_on_last():
    msgs = build_messages("你好", Mode.PYRAMID, model_name="Qwen3:8B")
    assert msgs[-1]["content"] == "【原文】你好\n/no_think"
    assert all("/no_think" not in m["content"] for m in msgs[:-1])
    assert "no_think" not in build_messages("你好", Mode.PYRAMID, model_name="qwen2.5:7b")[-1]["content"]


def test_raw_rejected():
    import pytest

    with pytest.raises(ValueError):
        build_messages("x", Mode.RAW)


def test_constants_exported():
    assert prompts.USER_PREFIX == "【原文】"
