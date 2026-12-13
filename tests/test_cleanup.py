from __future__ import annotations

import pytest

from distill.cleanup import apply_replacements, rule_clean, visible_len


@pytest.mark.parametrize(
    "src,expected",
    [
        ("嗯，我觉得可以", "我觉得可以"),
        ("呃 我们开会", "我们开会"),
        ("嗯嗯，好的", "好的"),
        ("那个，我想问一下", "我想问一下"),
        ("就是，这个方案可以", "这个方案可以"),
        ("好的，嗯，我们开始", "好的，我们开始"),
        ("你好！！！真的？？", "你好！真的？"),
        ("  已经干净了  ", "已经干净了"),
        ("就是说这个没问题", "就是说这个没问题"),
        ("那个人是谁", "那个人是谁"),
        ("", ""),
        ("额度用完了", "额度用完了"),
        ("额，额度用完了", "额度用完了"),
        ("嗯我觉得可以", "我觉得可以"),
        ("呃我们开会", "我们开会"),
        ("啊对了", "啊对了"),
        ("啊，对了", "对了"),
        ("唔好的", "唔好的"),
    ],
)
def test_rule_clean(src, expected):
    assert rule_clean(src) == expected


def test_apply_replacements():
    assert apply_replacements("克劳德很强", {"克劳德": "Claude"}) == "Claude很强"
    assert apply_replacements("abc", {}) == "abc"
    assert apply_replacements("abc", {"": "x"}) == "abc"


def test_visible_len():
    assert visible_len(" a b\n\t中 文 ") == 4
    assert visible_len("") == 0


def test_has_word_chars():
    from distill.cleanup import has_word_chars

    assert has_word_chars("好") and has_word_chars("a") and has_word_chars("。1")
    assert not has_word_chars("") and not has_word_chars("。，！ \n") and not has_word_chars("...")
