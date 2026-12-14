"""Native-app fixtures must match what the Python code produces today (plan 0005)."""

from __future__ import annotations

import importlib.util
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def _load_exporter():
    spec = importlib.util.spec_from_file_location("export_fixtures", ROOT / "scripts" / "export_fixtures.py")
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def test_fixtures_are_up_to_date():
    stale = []
    for rel, content in _load_exporter().build().items():
        path = ROOT / rel
        if not path.exists() or path.read_text(encoding="utf-8") != content:
            stale.append(rel)
    assert not stale, "对照用例已过期，请运行 uv run python scripts/export_fixtures.py：\n" + "\n".join(stale)


def test_fixtures_are_deterministic():
    mod = _load_exporter()
    assert mod.build() == mod.build()
