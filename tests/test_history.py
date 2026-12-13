from __future__ import annotations

import json
import os
import time

import pytest

from distill.history import HistoryStore, now_iso
from distill.interfaces import HistoryRecord


@pytest.fixture
def store(tmp_path):
    s = HistoryStore(tmp_path / "h.db")
    yield s
    s.close()


def rec(**kw):
    base = dict(created_at=now_iso(), mode="pyramid", status="sent", raw_text="原文", final_text="终稿")
    base.update(kw)
    return HistoryRecord(**base)


def test_add_get_roundtrip(store):
    r = rec(app_name="微信", audio_seconds=3.5, stt_ms=100, llm_model="qwen")
    rid = store.add(r)
    assert rid == r.id == store.last_id()
    got = store.get(rid)
    assert got == r
    assert store.get(9999) is None


def test_update(store):
    rid = store.add(rec(status="processing", final_text=""))
    store.update(rid, status="sent", final_text="好", total_ms=12)
    got = store.get(rid)
    assert (got.status, got.final_text, got.total_ms) == ("sent", "好", 12)
    with pytest.raises(ValueError):
        store.update(rid, bogus=1)


def test_recent_order_and_limit(store):
    ids = [store.add(rec(raw_text=f"r{i}")) for i in range(5)]
    got = store.recent(3)
    assert [r.id for r in got] == ids[::-1][:3]


def test_search(store):
    store.add(rec(raw_text="今天开会", final_text="今天开会。"))
    store.add(rec(raw_text="吃饭", final_text="去吃饭 100%"))
    assert len(store.search("开会")) == 1
    assert len(store.search("吃饭")) == 1
    assert len(store.search("100%")) == 1
    assert store.search("%") != [] and len(store.search("%")) == 1
    assert store.search("没有") == []


def test_wal_and_reopen(tmp_path):
    p = tmp_path / "x.db"
    s = HistoryStore(p)
    s.add(rec())
    mode = s._conn.execute("PRAGMA journal_mode").fetchone()[0]
    assert mode == "wal"
    s.close()
    s2 = HistoryStore(p)
    assert len(s2.recent()) == 1
    s2.close()


def test_export(store, tmp_path):
    store.add(rec(raw_text="a", final_text="b", app_name="X"))
    n = store.export(tmp_path / "o.json", store.recent())
    assert n == 1
    data = json.loads((tmp_path / "o.json").read_text(encoding="utf-8"))
    assert data[0]["final_text"] == "b"
    store.export(tmp_path / "o.md", store.recent())
    md = (tmp_path / "o.md").read_text(encoding="utf-8")
    assert "整理后" in md and "b" in md
    with pytest.raises(ValueError):
        store.export(tmp_path / "o.txt", [])


def test_prune_audio(store, tmp_path):
    old = tmp_path / "old.wav"
    new = tmp_path / "new.wav"
    old.write_bytes(b"x")
    new.write_bytes(b"x")
    t = time.time() - 10 * 86400
    os.utime(old, (t, t))
    a = store.add(rec(audio_path=str(old)))
    b = store.add(rec(audio_path=str(new)))
    assert store.prune_audio(0) == 0
    assert old.exists()
    assert store.prune_audio(7) == 1
    assert not old.exists() and new.exists()
    assert store.get(a).audio_path is None
    assert store.get(b).audio_path == str(new)


def test_concurrent_add(store):
    import threading

    def work():
        for _ in range(20):
            store.add(rec())

    ts = [threading.Thread(target=work) for _ in range(4)]
    [t.start() for t in ts]
    [t.join() for t in ts]
    assert store.last_id() == 80
