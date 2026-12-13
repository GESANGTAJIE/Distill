"""提示音（afplay，不阻塞）与 MacFeedback。"""

from __future__ import annotations

import logging
import subprocess
import threading
from typing import Any

from distill.macos.notify import send_notification

log = logging.getLogger("distill.sounds")

SOUND_FILES = {
    "start": "Tink",
    "stop": "Pop",
    "done": "Glass",
    "error": "Basso",
    "cancel": "Funk",
}


def afplay_argv(sound: str) -> list[str] | None:
    name = SOUND_FILES.get(sound)
    if name is None:
        return None
    return ["afplay", "-v", "0.6", f"/System/Library/Sounds/{name}.aiff"]


class MacFeedback:
    def __init__(self, ui_cfg: Any):
        self.ui = ui_cfg
        self._procs: list[subprocess.Popen] = []
        self._lock = threading.Lock()

    def play(self, sound: str) -> None:
        if not getattr(self.ui, "sounds", True):
            return
        argv = afplay_argv(sound)
        if argv is None:
            return
        try:
            proc = subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except OSError:
            log.exception("播放提示音失败")
            return
        with self._lock:
            self._procs = [p for p in self._procs if p.poll() is None]  # 回收已结束的子进程
            self._procs.append(proc)

    def notify(self, title: str, message: str) -> None:
        send_notification(title, message)
