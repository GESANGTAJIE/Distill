"""数据目录与路径（见 docs/design.md §4）。"""

from __future__ import annotations

import os
import sys
from pathlib import Path


def data_dir() -> Path:
    env = os.environ.get("DISTILL_HOME")
    if env:
        return Path(env).expanduser()
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / "Distill"
    xdg = os.environ.get("XDG_DATA_HOME")
    base = Path(xdg).expanduser() if xdg else Path.home() / ".local" / "share"
    return base / "distill"


def config_path() -> Path:
    return data_dir() / "config.toml"


def history_db_path() -> Path:
    return data_dir() / "history.db"


def audio_dir() -> Path:
    return data_dir() / "audio"


def models_dir() -> Path:
    return data_dir() / "models"


def logs_dir() -> Path:
    return data_dir() / "logs"


def ensure_dirs() -> None:
    for d in (data_dir(), audio_dir(), models_dir(), logs_dir()):
        d.mkdir(parents=True, exist_ok=True)
