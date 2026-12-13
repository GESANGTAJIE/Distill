"""历史记录：SQLite（WAL）。见 docs/design.md §11。"""

from __future__ import annotations

import json
import logging
import sqlite3
import threading
import time
from dataclasses import asdict, fields
from datetime import datetime
from pathlib import Path

from distill.interfaces import HistoryRecord

log = logging.getLogger(__name__)

_COLUMNS = [f.name for f in fields(HistoryRecord) if f.name != "id"]

_SCHEMA = """
CREATE TABLE IF NOT EXISTS records (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    created_at TEXT NOT NULL,
    mode TEXT NOT NULL,
    status TEXT NOT NULL,
    raw_text TEXT NOT NULL DEFAULT '',
    final_text TEXT NOT NULL DEFAULT '',
    app_name TEXT,
    app_bundle_id TEXT,
    audio_seconds REAL,
    error TEXT,
    stt_engine TEXT,
    stt_ms INTEGER,
    llm_model TEXT,
    llm_ms INTEGER,
    total_ms INTEGER,
    audio_path TEXT
);
CREATE INDEX IF NOT EXISTS idx_records_created_at ON records(created_at);
"""


def now_iso() -> str:
    """本地时间 ISO 8601（带时区，精确到秒）。"""
    return datetime.now().astimezone().isoformat(timespec="seconds")


class HistoryStore:
    def __init__(self, db_path: Path | str) -> None:
        self.db_path = Path(db_path)
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        with self._lock:
            try:
                self._conn.execute("PRAGMA journal_mode=WAL")
            except sqlite3.DatabaseError as e:  # pragma: no cover
                log.warning("无法启用 WAL：%s", e)
            self._conn.executescript(_SCHEMA)
            self._conn.commit()

    @staticmethod
    def _to_record(row: sqlite3.Row) -> HistoryRecord:
        return HistoryRecord(**{k: row[k] for k in row.keys()})

    def add(self, record: HistoryRecord) -> int:
        cols = ", ".join(_COLUMNS)
        qs = ", ".join("?" for _ in _COLUMNS)
        vals = [getattr(record, c) for c in _COLUMNS]
        with self._lock:
            cur = self._conn.execute(f"INSERT INTO records ({cols}) VALUES ({qs})", vals)
            self._conn.commit()
            rid = int(cur.lastrowid or 0)
        record.id = rid
        return rid

    def update(self, record_id: int, **fields_: object) -> None:
        bad = [k for k in fields_ if k not in _COLUMNS]
        if bad:
            raise ValueError(f"未知历史字段：{', '.join(bad)}")
        if not fields_:
            return
        sets = ", ".join(f"{k} = ?" for k in fields_)
        with self._lock:
            self._conn.execute(f"UPDATE records SET {sets} WHERE id = ?", [*fields_.values(), record_id])
            self._conn.commit()

    def get(self, record_id: int) -> HistoryRecord | None:
        with self._lock:
            row = self._conn.execute("SELECT * FROM records WHERE id = ?", (record_id,)).fetchone()
        return self._to_record(row) if row else None

    def recent(self, limit: int = 20) -> list[HistoryRecord]:
        with self._lock:
            rows = self._conn.execute("SELECT * FROM records ORDER BY id DESC LIMIT ?", (limit,)).fetchall()
        return [self._to_record(r) for r in rows]

    def search(self, query: str, limit: int = 50) -> list[HistoryRecord]:
        esc = query.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
        like = f"%{esc}%"
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM records WHERE raw_text LIKE ? ESCAPE '\\' OR final_text LIKE ? ESCAPE '\\' "
                "ORDER BY id DESC LIMIT ?",
                (like, like, limit),
            ).fetchall()
        return [self._to_record(r) for r in rows]

    def last_id(self) -> int:
        with self._lock:
            row = self._conn.execute("SELECT MAX(id) AS m FROM records").fetchone()
        return int(row["m"] or 0)

    def export(self, path: Path | str, records: list[HistoryRecord] | None = None) -> int:
        path = Path(path)
        if records is None:
            with self._lock:
                rows = self._conn.execute("SELECT * FROM records ORDER BY id").fetchall()
            records = [self._to_record(r) for r in rows]
        suffix = path.suffix.lower()
        path.parent.mkdir(parents=True, exist_ok=True)
        if suffix == ".json":
            path.write_text(
                json.dumps([asdict(r) for r in records], ensure_ascii=False, indent=2), encoding="utf-8"
            )
        elif suffix == ".md":
            lines = ["# Distill 历史记录", ""]
            for r in records:
                lines.append(f"## {r.created_at} · {r.mode} · {r.status}")
                if r.app_name:
                    lines.append(f"- 应用：{r.app_name}")
                lines += [
                    "",
                    "**整理后**",
                    "",
                    r.final_text or "（空）",
                    "",
                    "**原文**",
                    "",
                    r.raw_text or "（空）",
                    "",
                ]
            path.write_text("\n".join(lines), encoding="utf-8")
        else:
            raise ValueError("导出文件后缀必须是 .md 或 .json")
        return len(records)

    def prune_audio(self, retention_days: int) -> int:
        if retention_days <= 0:
            return 0
        cutoff = time.time() - retention_days * 86400
        removed = 0
        with self._lock:
            rows = self._conn.execute(
                "SELECT id, audio_path FROM records WHERE audio_path IS NOT NULL AND audio_path != ''"
            ).fetchall()
            for row in rows:
                p = Path(row["audio_path"])
                try:
                    if p.exists():
                        if p.stat().st_mtime >= cutoff:
                            continue
                        p.unlink()
                        removed += 1
                    # 文件已不存在或已删除：清空路径
                    self._conn.execute("UPDATE records SET audio_path = NULL WHERE id = ?", (row["id"],))
                except OSError as e:
                    log.warning("清理录音失败 %s：%s", p, e)
            self._conn.commit()
        return removed

    def close(self) -> None:
        with self._lock:
            try:
                self._conn.close()
            except sqlite3.Error:  # pragma: no cover
                pass
