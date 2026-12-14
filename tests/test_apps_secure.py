from __future__ import annotations

import builtins
import ctypes
import logging
from types import SimpleNamespace

from distill.interfaces import AppInfo, DeliveryStatus
from distill.macos import apps, clipboard, paste


def _block_ax(monkeypatch):
    real_import = builtins.__import__

    def fake(name, *a, **k):
        if name == "ApplicationServices":
            raise ImportError("no AX")
        return real_import(name, *a, **k)

    monkeypatch.setattr(builtins, "__import__", fake)


def test_secure_input_true_wins_even_without_ax(monkeypatch):
    monkeypatch.setattr(apps, "secure_input_active", lambda: True)
    _block_ax(monkeypatch)
    assert apps.focused_is_secure_field() is True


def test_secure_input_false_and_ax_unavailable(monkeypatch):
    monkeypatch.setattr(apps, "secure_input_active", lambda: False)
    _block_ax(monkeypatch)
    assert apps.focused_is_secure_field() is False


def test_carbon_load_failure_logs_and_returns_false(monkeypatch, caplog):
    def boom(*a, **k):
        raise OSError("no carbon")

    monkeypatch.setattr(ctypes, "CDLL", boom)
    with caplog.at_level(logging.ERROR, logger="distill.apps"):
        assert apps.secure_input_active() is False
    assert any("安全输入" in r.message for r in caplog.records)


def test_deliver_in_secure_field_only_copies(monkeypatch):
    monkeypatch.setattr(apps, "secure_input_active", lambda: True)
    keys: list[tuple[int, int]] = []
    copied: list[str] = []
    monkeypatch.setattr(paste, "post_key", lambda k, f: keys.append((k, f)))
    monkeypatch.setattr(clipboard, "set_text", lambda t, transient=False: copied.append(t))
    out = paste.MacOutput(SimpleNamespace(restore_clipboard=False, paste_delay_ms=0, restore_delay_ms=0))
    target = AppInfo(name="Chrome", bundle_id="com.google.Chrome", pid=1)
    monkeypatch.setattr(apps, "frontmost_app", lambda: target)
    status = out.deliver("hi", target=target, auto_send=True, send_key="enter")
    assert status == DeliveryStatus.COPIED
    assert copied == ["hi"]
    assert keys == []
