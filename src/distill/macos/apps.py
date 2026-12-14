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


def secure_input_active() -> bool:
    """安全输入模式是否开启（Carbon IsSecureEventInputEnabled）。

    Chrome 等读不到焦点元素的 App 靠它识别密码框。失败返回 False。
    """
    try:
        import ctypes

        carbon = ctypes.CDLL("/System/Library/Frameworks/Carbon.framework/Carbon")
        carbon.IsSecureEventInputEnabled.argtypes = []
        carbon.IsSecureEventInputEnabled.restype = ctypes.c_ubyte
        return bool(carbon.IsSecureEventInputEnabled())
    except Exception:  # noqa: BLE001
        log.exception("查询安全输入状态失败")
        return False


def focused_is_secure_field() -> bool:
    """安全输入模式开启，或焦点元素的 AXSubrole == AXSecureTextField，即视为密码框。

    其余失败返回 False。
    """
    if secure_input_active():
        return True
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
