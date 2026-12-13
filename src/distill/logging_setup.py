"""日志配置：文件（1 MB × 3 轮转）+ 控制台。"""

from __future__ import annotations

import logging
import sys
from logging.handlers import RotatingFileHandler

from distill import paths

_FMT = "%(asctime)s %(levelname)s %(name)s: %(message)s"


def setup_logging(verbose: bool = False, *, console: bool = True) -> logging.Logger:
    root = logging.getLogger("distill")
    root.setLevel(logging.DEBUG if verbose else logging.INFO)
    for h in list(root.handlers):
        if getattr(h, "_distill", False):
            root.removeHandler(h)
            h.close()
    try:
        paths.logs_dir().mkdir(parents=True, exist_ok=True)
        fh = RotatingFileHandler(
            paths.logs_dir() / "distill.log", maxBytes=1_000_000, backupCount=3, encoding="utf-8"
        )
        fh.setFormatter(logging.Formatter(_FMT))
        fh._distill = True  # type: ignore[attr-defined]
        root.addHandler(fh)
    except OSError:
        pass
    if console:
        ch = logging.StreamHandler(sys.stderr)
        ch.setLevel(logging.DEBUG if verbose else logging.WARNING)
        ch.setFormatter(logging.Formatter("%(levelname)s %(message)s"))
        ch._distill = True  # type: ignore[attr-defined]
        root.addHandler(ch)
    root.propagate = False
    return root
