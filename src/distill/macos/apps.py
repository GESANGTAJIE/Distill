"""前台 App 与焦点元素查询。"""

from __future__ import annotations

import contextlib
import logging

from distill.interfaces import AppInfo

log = logging.getLogger("distill.apps")


@contextlib.contextmanager
def autorelease_pool():
    """非主线程里调用 Cocoa 需要自己的 autorelease pool，否则对象会泄漏。pyobjc 不可用时是空操作。"""
    try:
        import objc

        pool = objc.autorelease_pool()
    except Exception:  # noqa: BLE001
        yield
        return
    with pool:
        yield


def frontmost_app() -> AppInfo | None:
    try:
        from AppKit import NSWorkspace

        app = NSWorkspace.sharedWorkspace().frontmostApplication()
        if app is None:
            return None
        return AppInfo(
            name=str(app.localizedName() or ""),
            bundle_id=str(app.bundleIdentifier() or ""),
            pid=int(app.processIdentifier()),
        )
    except Exception:  # noqa: BLE001
        log.exception("获取前台 App 失败")
        return None


def focused_is_secure_field() -> bool:
    """系统级 AXFocusedUIElement 的 AXSubrole == AXSecureTextField（密码框）。任何失败返回 False。"""
    try:
        from ApplicationServices import (
            AXUIElementCopyAttributeValue,
            AXUIElementCreateSystemWide,
            kAXFocusedUIElementAttribute,
            kAXSubroleAttribute,
        )

        err, element = AXUIElementCopyAttributeValue(
            AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute, None
        )
        if err != 0 or element is None:
            return False
        err, subrole = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute, None)
        return err == 0 and str(subrole) == "AXSecureTextField"
    except Exception:  # noqa: BLE001
        return False
