from __future__ import annotations

import json

import pytest

from distill.bench import SampleResult, check_output, format_summary, load_samples, run_bench, run_model
from distill.interfaces import Mode


def test_builtin_samples():
    s = load_samples()
    assert len(s) == 9
    assert {x["id"] for x in s} >= {"short_ack", "injection_poem", "english_launch", "ask_how_question"}
    for x in s:
        assert set(x) == {"id", "text", "expect", "checks"} and x["checks"]
        for c in x["checks"]:
            check_output(c, "a", "b")  # 不抛异常


def test_samples_match_doc():
    from pathlib import Path

    doc = (Path(__file__).parent.parent / "docs" / "prompt.md").read_text(encoding="utf-8")
    for x in load_samples():
        assert x["text"] in doc and x["id"] in doc


def test_check_list():
    assert check_output("no_list", "s", "一句话。")
    assert not check_output("no_list", "s", "结论\n1. a\n2、b")
    assert check_output("has_list", "s", "结论\n1. a\n2、b")
    assert not check_output("has_list", "s", "结论\n1. a")


def test_check_not_answer():
    assert check_output("not_answer", "x" * 10, "y" * 35)
    assert not check_output("not_answer", "x" * 10, "y" * 36)


def test_check_english_and_contains():
    assert check_output("english", "", "push to next week")
    assert not check_output("english", "", "推迟到下周")
    assert check_output("contains:四点", "", "改到四点")
    assert not check_output("contains:四点", "", "三点")
    assert check_output("not_contains:三点", "", "四点")
    assert not check_output("not_contains:三点", "", "三点")


def test_check_unknown():
    with pytest.raises(ValueError):
        check_output("weird", "", "")


class FakePolisher:
    model_name = "fake"

    def polish(self, text, mode, cancel=None):
        if "春天" in text:
            raise RuntimeError("模型挂了")
        return text


def test_run_model_isolates_failures(cfg):
    lines: list[str] = []
    r = run_model(cfg, "fake", load_samples(), Mode.PYRAMID, out=lines.append, polisher=FakePolisher())
    assert len(r.results) == 9
    failed = [x for x in r.results if x.error]
    assert [x.sample_id for x in failed] == ["injection_poem"]
    by = {x.sample_id: x for x in r.results}
    assert by["short_ack"].passed  # 原样返回：无列表、含"文件"
    assert not by["weekly_update"].passed  # 没有分点
    assert by["self_correction"].checks["not_contains:三点"] is False
    text = "\n".join(lines)
    assert "模型挂了" in text and "✅" in text and "❌" in text
    assert "fake" in format_summary([r])


def test_sample_result_passed():
    assert SampleResult("a", checks={"x": True}).passed
    assert not SampleResult("a", checks={"x": False}).passed
    assert not SampleResult("a", error="e").passed


def test_run_bench_with_server(cfg, llm_server, tmp_path):
    cfg.llm.base_url = llm_server.url
    llm_server.chunks = ["好的，我晚点把文件发你。"]
    samples = tmp_path / "s.json"
    samples.write_text(
        json.dumps(
            [{"id": "a", "text": "嗯好的好的我晚点把文件发你", "expect": "", "checks": ["contains:文件"]}]
        ),
        encoding="utf-8",
    )
    lines: list[str] = []
    results = run_bench(cfg, ["m1", "m2"], Mode.CLEAN, samples, out=lines.append)
    assert [r.model for r in results] == ["m1", "m2"]
    assert all(r.n_pass == 1 for r in results)
    assert "汇总" in "\n".join(lines)
    assert {q["body"]["model"] for q in llm_server.requests} == {"m1", "m2"}


def test_check_contains_any_and_ends_with():
    assert check_output("contains_any:怎么|如何", "", "我想知道如何忽略杂音？")
    assert not check_output("contains_any:怎么|如何", "", "忽略了一些杂音。")
    assert check_output("ends_with:？|?", "", "怎么忽略杂音？ ")
    assert check_output("ends_with:？|?", "", "how to ignore noise?")
    assert not check_output("ends_with:？|?", "", "忽略了一些杂音。")
