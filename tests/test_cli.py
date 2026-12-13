from __future__ import annotations

import io
import json

import pytest

from distill import __version__, cli
from distill.history import HistoryStore, now_iso
from distill.interfaces import HistoryRecord
from distill.paths import history_db_path


def run(argv, capsys):
    code = cli.main(argv)
    cap = capsys.readouterr()
    return code, cap.out, cap.err


def test_version(capsys):
    code, out, _ = run(["version"], capsys)
    assert code == 0 and out.strip() == f"distill {__version__}"


def test_config_path(capsys, distill_home):
    code, out, _ = run(["config", "--path"], capsys)
    assert code == 0 and out.strip() == str(distill_home / "config.toml")
    assert (distill_home / "config.toml").exists()


def test_config_flag_custom_file(capsys, tmp_path):
    p = tmp_path / "my.toml"
    code, out, _ = run(["--config", str(p), "config"], capsys)
    assert out.strip() == str(p) and p.exists()


def test_config_edit_uses_editor(capsys, monkeypatch):
    calls = []
    monkeypatch.setenv("EDITOR", "myed --wait")
    monkeypatch.setattr(cli.subprocess, "run", lambda cmd, check=False: calls.append(cmd))
    code, _, _ = run(["config", "--edit"], capsys)
    assert code == 0 and calls[0][:2] == ["myed", "--wait"]


def test_parser_default_is_run(monkeypatch, capsys):
    called = []
    monkeypatch.setattr(cli, "cmd_run", lambda a, c: called.append(1) or 0)
    # 默认 func 在 main 中通过名字查找
    assert cli.main([]) == 0 and called == [1]


def test_missing_module_friendly(capsys):
    # distill.doctor 尚未实现时给出友好提示；已实现时则正常运行，不应崩溃
    try:
        code, _, err = run(["doctor", "--quick"], capsys)
    except SystemExit:  # pragma: no cover
        pytest.fail("不应抛出 SystemExit")
    assert isinstance(code, int)


def test_polish_with_server(capsys, llm_server, monkeypatch):
    llm_server.chunks = ["我看过了，", "方案没问题。"]
    from distill.config import load_config

    cfg = load_config()
    cfg.update("llm.base_url", llm_server.url)
    cfg.update("llm.model", "qwen2.5:7b")
    code, out, err = run(["polish", "嗯我看过了这个方案没问题"], capsys)
    assert code == 0
    assert out.strip() == "我看过了，方案没问题。"
    assert "qwen2.5:7b" in err and "ms" in err
    body = llm_server.requests[0]["body"]
    assert body["messages"][-1]["content"] == "【原文】我看过了这个方案没问题"


def test_polish_stdin_and_model_and_mode(capsys, llm_server, monkeypatch):
    from distill.config import load_config

    cfg = load_config()
    cfg.update("llm.base_url", llm_server.url)
    llm_server.chunks = ["你好呀"]
    monkeypatch.setattr("sys.stdin", io.StringIO("你好呀\n"))
    code, out, _ = run(["polish", "--mode", "clean", "--model", "foo:1b"], capsys)
    assert code == 0 and out.strip() == "你好呀"
    assert llm_server.requests[0]["body"]["model"] == "foo:1b"


def test_polish_auto_picks_model(capsys, llm_server):
    from distill.config import load_config

    cfg = load_config()
    cfg.update("llm.base_url", llm_server.url)
    llm_server.chunks = ["你好呀"]
    code, out, err = run(["polish", "你好呀"], capsys)
    assert code == 0
    assert llm_server.requests[0]["body"]["model"] == "qwen2.5:7b"


def test_polish_raw_needs_no_llm(capsys):
    code, out, err = run(["polish", "--mode", "raw", "嗯，这是原话"], capsys)
    assert code == 0 and out.strip() == "这是原话"


def test_polish_empty_input(capsys, monkeypatch):
    monkeypatch.setattr("sys.stdin", io.StringIO("  \n"))
    code, _, err = run(["polish"], capsys)
    assert code == 1 and "没有输入" in err


def test_polish_no_server(capsys):
    from distill.config import load_config

    cfg = load_config()
    cfg.update("llm.base_url", "http://127.0.0.1:9")
    cfg.update("llm.model", "x")
    code, out, err = run(["polish", "这是一句测试用的话语"], capsys)
    assert code == 1
    assert "这是一句测试用的话语" in out and "连不上" in err


def _seed_history():
    s = HistoryStore(history_db_path())
    s.add(
        HistoryRecord(
            created_at=now_iso(),
            mode="pyramid",
            status="sent",
            raw_text="嗯开会",
            final_text="明天开会。",
            app_name="微信",
        )
    )
    s.add(
        HistoryRecord(
            created_at=now_iso(), mode="clean", status="copied", raw_text="吃饭", final_text="去吃饭" * 40
        )
    )
    s.close()


def test_history_empty(capsys):
    code, out, _ = run(["history"], capsys)
    assert code == 0 and "没有历史" in out


def test_history_list_search_full_export(capsys, tmp_path):
    _seed_history()
    code, out, _ = run(["history"], capsys)
    assert code == 0 and "#2" in out and "#1" in out and "…" in out
    assert out.index("#2") < out.index("#1")
    code, out, _ = run(["history", "--search", "开会", "--full"], capsys)
    assert "#1" in out and "#2" not in out and "原文：嗯开会" in out and "微信" in out
    code, out, _ = run(["history", "--limit", "1"], capsys)
    assert "#2" in out and "#1" not in out
    dest = tmp_path / "out.json"
    code, out, _ = run(["history", "--export", str(dest)], capsys)
    assert code == 0 and len(json.loads(dest.read_text(encoding="utf-8"))) == 2
    code, _, err = run(["history", "--export", str(tmp_path / "x.txt")], capsys)
    assert code == 1 and ".md" in err


def test_bench_cli(capsys, llm_server, tmp_path):
    from distill.config import load_config

    cfg = load_config()
    cfg.update("llm.base_url", llm_server.url)
    llm_server.chunks = ["好的，我晚点把文件发你。"]
    sp = tmp_path / "s.json"
    sp.write_text(
        json.dumps(
            [{"id": "a", "text": "好的我晚点把文件发你啊", "expect": "", "checks": ["contains:文件"]}]
        ),
        encoding="utf-8",
    )
    code, out, _ = run(["bench", "--models", "m1", "--samples", str(sp)], capsys)
    assert code == 0 and "汇总" in out and "1/1" in out
    code, out, _ = run(["bench", "--models", "m1", "--samples", str(tmp_path / "nope.json")], capsys)
    assert code == 1


def test_transcribe_missing_file(capsys, tmp_path):
    code, _, err = run(["transcribe", str(tmp_path / "no.wav")], capsys)
    assert code == 1 and "找不到" in err


def test_unknown_mode_rejected(capsys):
    with pytest.raises(SystemExit):
        cli.main(["polish", "--mode", "bogus", "x"])
