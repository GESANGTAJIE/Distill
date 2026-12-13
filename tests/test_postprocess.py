from __future__ import annotations

import pytest

from distill.llm.postprocess import cjk_ratio, clean_output, suspicious


@pytest.mark.parametrize(
    "raw,expected",
    [
        ("<think>想想</think>你好", "你好"),
        ("<think>\n多行\n思考\n</think>\n\n你好", "你好"),
        ("思考内容</think>你好", "你好"),
        ("你好<think>没闭合", "你好"),
        ("你好 /no_think", "你好"),
        ("```\n你好\n```", "你好"),
        ("```text\n你好\n第二行\n```", "你好\n第二行"),
        ("【整理后】你好", "你好"),
        ("整理后：你好", "你好"),
        ("润色后： 你好", "你好"),
        ("输出：你好", "你好"),
        ("【原文】你好", "你好"),
        ("以下是整理后的内容：\n你好", "你好"),
        ("Here is the result:\nhello", "hello"),
        ("“你好”", "你好"),
        ('"你好"', "你好"),
        ("「你好」", "你好"),
        ("'hi'", "hi"),
        ("**重点**说一下", "重点说一下"),
        ("__a__ b", "a b"),
        ("# 标题\n正文", "标题\n正文"),
        ("a   \nb  ", "a\nb"),
        ("a\n\n\n\n\nb", "a\n\nb"),
        ("  \n你好\n ", "你好"),
        ("说明：这是对的", "说明：这是对的"),
    ],
)
def test_clean_output(raw, expected):
    assert clean_output(raw) == expected


def test_markdown_format_keeps_bold():
    assert clean_output("**重点**", "markdown") == "**重点**"
    assert clean_output("# 标题", "markdown") == "# 标题"


def test_first_line_not_preamble_kept():
    assert clean_output("结论如下：\n1. a") == "结论如下：\n1. a"


def test_cjk_ratio():
    assert cjk_ratio("") == 0.0
    assert cjk_ratio("123 !!") == 0.0
    assert cjk_ratio("你好") == 1.0
    assert cjk_ratio("abcd") == 0.0
    assert cjk_ratio("你好ab") == 0.5


def test_suspicious_ok():
    assert suspicious("这是一个普通的句子", "这是一个普通的句子。") is None


def test_suspicious_empty():
    assert suspicious("你好", "  ") == "大模型返回为空"


def test_suspicious_too_long():
    assert "太多" in suspicious("你好吗", "好" * 100)
    assert suspicious("你好吗", "好" * 30) is None  # 2*3+40 = 46


def test_suspicious_too_short():
    src = "字" * 40
    assert "太多" in suspicious(src, "字" * 7)
    assert suspicious(src, "字" * 8) is None
    assert suspicious("字" * 30, "字") is None  # 阈值要求 > 30


def test_suspicious_language():
    assert suspicious("今天我们讨论一下这个方案", "Today we discuss it") == "输出语言与原文不一致"
    en = "um so I was thinking we should push the launch"
    assert suspicious(en, "我们应该推迟发布这个版本吧大家") == "输出语言与原文不一致"
    assert suspicious("um so hi", "你好你好你好你好") is None  # 原文短于 10 个字符
    assert suspicious("今天 meeting 在 Zoom 上开", "今天 meeting 在 Zoom 上开。") is None
