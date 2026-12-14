from __future__ import annotations

import tomllib

from distill.config import DEFAULT_CONFIG_TOML, TERMINAL_BUNDLE_IDS, load_config
from distill.interfaces import Mode


def test_template_matches_design_doc():
    from pathlib import Path

    md = (Path(__file__).parent.parent / "docs" / "design.md").read_text(encoding="utf-8")
    block = md.split("```toml\n", 1)[1].split("\n```", 1)[0]
    assert DEFAULT_CONFIG_TOML.strip() == block.strip()


def test_first_run_writes_template(distill_home):
    cfg = load_config()
    assert cfg.path.exists()
    assert cfg.path.read_text(encoding="utf-8") == DEFAULT_CONFIG_TOML
    assert cfg.warnings == []
    assert cfg.hotkey.trigger == "right_option"
    assert cfg.llm.num_ctx == 8192
    assert cfg.dictionary.replace == {"克劳德": "Claude"}
    assert "Qwen" in cfg.dictionary.terms
    tomllib.loads(DEFAULT_CONFIG_TOML)


def test_missing_keys_use_defaults(tmp_path):
    p = tmp_path / "c.toml"
    p.write_text('[llm]\nmodel = "x"\n', encoding="utf-8")
    cfg = load_config(p)
    assert cfg.llm.model == "x"
    assert cfg.llm.backend == "ollama"
    assert cfg.output.auto_send is True
    assert cfg.warnings == []


def test_invalid_values_warn_not_crash(tmp_path):
    p = tmp_path / "c.toml"
    p.write_text(
        '[hotkey]\ntrigger = "caps"\ntap_threshold_ms = "abc"\n[llm]\ntemperature = "hot"\n'
        '[output]\nmode = "weird"\nauto_send = 3\n[apps."a.b"]\nmode = "nope"\nauto_send = true\n',
        encoding="utf-8",
    )
    cfg = load_config(p)
    assert cfg.hotkey.trigger == "right_option"
    assert cfg.hotkey.tap_threshold_ms == 350
    assert cfg.llm.temperature == 0.2
    assert cfg.output.mode == "pyramid"
    assert cfg.output.auto_send is True
    assert len(cfg.warnings) >= 5
    assert cfg.apps["a.b"].mode is None and cfg.apps["a.b"].auto_send is True


def test_broken_toml(tmp_path):
    p = tmp_path / "c.toml"
    p.write_text("[[[ not toml", encoding="utf-8")
    cfg = load_config(p)
    assert cfg.llm.backend == "ollama"
    assert cfg.warnings


def test_int_accepted_for_float(tmp_path):
    p = tmp_path / "c.toml"
    p.write_text("[llm]\ntemperature = 1\n[audio]\nmin_seconds = 1\n", encoding="utf-8")
    cfg = load_config(p)
    assert cfg.llm.temperature == 1.0
    assert cfg.audio.min_seconds == 1.0
    assert cfg.warnings == []


def test_effective_global_and_terminal(cfg):
    e = cfg.effective(None)
    assert (e.mode, e.auto_send, e.send_key) == (Mode.PYRAMID, True, "enter")
    assert cfg.effective("com.tencent.xinWeChat").auto_send is True
    for bid in TERMINAL_BUNDLE_IDS:
        assert cfg.effective(bid).auto_send is False


def test_effective_override_beats_terminal(tmp_path):
    p = tmp_path / "c.toml"
    p.write_text(
        '[apps."com.apple.Terminal"]\nauto_send = true\n[apps."x.y"]\nmode = "clean"\nsend_key = "cmd_enter"\n',
        encoding="utf-8",
    )
    cfg = load_config(p)
    assert cfg.effective("com.apple.Terminal").auto_send is True
    e = cfg.effective("x.y")
    assert (e.mode, e.send_key, e.auto_send) == (Mode.CLEAN, "cmd_enter", True)


def test_update_persists_and_keeps_comments(cfg):
    cfg.update("output.mode", "clean")
    cfg.update("output.auto_send", False)
    cfg.update("llm.model", "qwen2.5:7b")
    assert cfg.output.mode == "clean" and cfg.output.auto_send is False
    text = cfg.path.read_text(encoding="utf-8")
    assert "# Distill 配置文件" in text
    again = load_config(cfg.path)
    assert again.output.mode == "clean"
    assert again.output.auto_send is False
    assert again.llm.model == "qwen2.5:7b"


def test_update_rejects_bad(cfg):
    import pytest

    with pytest.raises(KeyError):
        cfg.update("nope.x", 1)
    with pytest.raises(ValueError):
        cfg.update("output.mode", "weird")
    with pytest.raises(ValueError):
        cfg.update("output.auto_send", "yes")


def test_reload(cfg):
    cfg.path.write_text('[output]\nmode = "raw"\n', encoding="utf-8")
    cfg.reload()
    assert cfg.output.mode == "raw"
    assert cfg.llm.backend == "ollama"


def test_new_keys_defaults(cfg):
    assert cfg.hotkey.mode == "toggle"
    s = cfg.stt
    assert (s.vad_always, s.drop_bgm, list(s.allowed_languages)) == (True, False, ["zh", "en", "yue"])
    assert (s.min_relative_level_db, s.min_chars_per_second, s.density_check_min_seconds) == (0, 0.2, 8)
    assert cfg.warnings == []


def test_new_keys_read_from_file(tmp_path):
    p = tmp_path / "c.toml"
    p.write_text(
        '[hotkey]\nmode = "hold"\n[stt]\nvad_always = false\ndrop_bgm = false\n'
        'allowed_languages = ["zh"]\nmin_relative_level_db = -12\nmin_chars_per_second = 0\n',
        encoding="utf-8",
    )
    c = load_config(p)
    assert c.hotkey.mode == "hold" and c.warnings == []
    assert c.stt.vad_always is False and c.stt.drop_bgm is False
    assert c.stt.allowed_languages == ["zh"] and c.stt.min_relative_level_db == -12
    assert c.stt.min_chars_per_second == 0


def test_new_keys_invalid_warn_not_crash(tmp_path):
    p = tmp_path / "c.toml"
    p.write_text(
        '[hotkey]\nmode = "sideways"\n[stt]\nallowed_languages = "zh"\ndrop_bgm = "yes"\n'
        "min_chars_per_second = -1\n",
        encoding="utf-8",
    )
    c = load_config(p)
    assert c.hotkey.mode == "toggle"
    assert list(c.stt.allowed_languages) == ["zh", "en", "yue"] and c.stt.drop_bgm is False
    assert c.stt.min_chars_per_second == 0.2
    assert len(c.warnings) == 4


def test_bgm_and_level_filters_off_by_default(cfg):
    assert cfg.stt.drop_bgm is False
    assert cfg.stt.min_relative_level_db == 0
