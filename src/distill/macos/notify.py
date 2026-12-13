"""系统通知：osascript，文字通过 argv 传递（防注入）。"""

from __future__ import annotations

import logging
import subprocess

log = logging.getLogger("distill.notify")

_SCRIPT = (
    "on run argv",
    "display notification (item 2 of argv) with title (item 1 of argv)",
    "end run",
)


def notify_argv(title: str, message: str) -> list[str]:
    cmd = ["osascript"]
    for line in _SCRIPT:
        cmd += ["-e", line]
    return [*cmd, title, message]


def send_notification(title: str, message: str) -> None:
    try:
        subprocess.Popen(
            notify_argv(title, message),
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    except OSError:
        log.exception("发送通知失败")
