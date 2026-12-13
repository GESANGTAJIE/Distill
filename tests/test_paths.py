from __future__ import annotations

from pathlib import Path

from distill import paths


def test_distill_home_env(distill_home):
    assert paths.data_dir() == distill_home
    assert paths.config_path() == distill_home / "config.toml"
    assert paths.history_db_path() == distill_home / "history.db"
    assert paths.audio_dir() == distill_home / "audio"
    assert paths.models_dir() == distill_home / "models"
    assert paths.logs_dir() == distill_home / "logs"


def test_ensure_dirs(distill_home):
    paths.ensure_dirs()
    for d in (paths.audio_dir(), paths.models_dir(), paths.logs_dir()):
        assert d.is_dir()


def test_default_linux_xdg(monkeypatch, tmp_path):
    monkeypatch.delenv("DISTILL_HOME")
    monkeypatch.setattr("sys.platform", "linux")
    monkeypatch.setenv("XDG_DATA_HOME", str(tmp_path / "xdg"))
    assert paths.data_dir() == tmp_path / "xdg" / "distill"
    monkeypatch.delenv("XDG_DATA_HOME")
    assert paths.data_dir() == Path.home() / ".local" / "share" / "distill"


def test_default_macos(monkeypatch):
    monkeypatch.delenv("DISTILL_HOME")
    monkeypatch.setattr("sys.platform", "darwin")
    assert paths.data_dir() == Path.home() / "Library" / "Application Support" / "Distill"
