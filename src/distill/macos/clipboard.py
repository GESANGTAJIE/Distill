"""剪贴板（NSPasteboard）：快照 / 恢复 / 写入文字（可标记为临时，避免剪贴板管理器记录）。"""

from __future__ import annotations

import logging

log = logging.getLogger("distill.clipboard")

TRANSIENT_TYPE = "org.nspasteboard.TransientType"
CONCEALED_TYPE = "org.nspasteboard.ConcealedType"


def _pb():
    from AppKit import NSPasteboard

    return NSPasteboard.generalPasteboard()


def snapshot() -> list[dict[str, bytes]]:
    """所有 pasteboardItems 的所有类型数据。"""
    snap: list[dict[str, bytes]] = []
    for item in _pb().pasteboardItems() or []:
        entry: dict[str, bytes] = {}
        for t in item.types() or []:
            try:
                data = item.dataForType_(t)
            except Exception:  # noqa: BLE001
                data = None
            if data is not None:
                entry[str(t)] = bytes(data)
        if entry:
            snap.append(entry)
    return snap


def restore(snap: list[dict[str, bytes]]) -> None:
    from AppKit import NSPasteboardItem
    from Foundation import NSData

    pb = _pb()
    pb.clearContents()
    items = []
    for entry in snap:
        item = NSPasteboardItem.alloc().init()
        for t, raw in entry.items():
            try:
                item.setData_forType_(NSData.dataWithBytes_length_(raw, len(raw)), t)
            except Exception:  # noqa: BLE001
                log.debug("无法恢复剪贴板类型 %s", t)
        items.append(item)
    if items:
        pb.writeObjects_(items)


def set_text(text: str, transient: bool = True) -> int:
    """写入纯文本，返回写入后的 changeCount。transient=True 时声明临时类型。"""
    from AppKit import NSPasteboardItem, NSPasteboardTypeString
    from Foundation import NSData

    pb = _pb()
    pb.clearContents()
    item = NSPasteboardItem.alloc().init()
    item.setString_forType_(text, NSPasteboardTypeString)
    if transient:
        item.setData_forType_(NSData.data(), TRANSIENT_TYPE)
    pb.writeObjects_([item])
    return int(pb.changeCount())


def change_count() -> int:
    return int(_pb().changeCount())


def get_text() -> str | None:
    from AppKit import NSPasteboardTypeString

    value = _pb().stringForType_(NSPasteboardTypeString)
    return None if value is None else str(value)
