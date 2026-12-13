#!/usr/bin/env python3
"""macOS 冒烟测试：真实 pyobjc 导入所有 macOS 模块，并解析源码中用到的每个 pyobjc 符号。

非 macOS：打印跳过信息并退出 0。导入失败或符号缺失：退出 1。
行为性调用（权限、前台 App、剪贴板）只告警，不影响退出码。
"""

from __future__ import annotations

import ast
import importlib
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "src" / "distill"
FRAMEWORKS = {
    "Quartz", "AppKit", "Foundation", "CoreFoundation", "ApplicationServices",
    "AVFoundation", "objc", "PyObjCTools",
}


def collect_symbols(path: Path) -> set[tuple[str, str]]:
    """扫描 `Mod.X`（Mod 为 import 进来的框架）和 `from Mod import X`。"""
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    aliases: dict[str, str] = {}
    found: set[tuple[str, str]] = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for a in node.names:
                if a.name.split(".")[0] in FRAMEWORKS:
                    aliases[a.asname or a.name.split(".")[0]] = a.name
        elif isinstance(node, ast.ImportFrom) and node.module and node.level == 0:
            if node.module.split(".")[0] in FRAMEWORKS:
                for a in node.names:
                    if a.name != "*":
                        found.add((node.module, a.name))
    for node in ast.walk(tree):
        if isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name):
            mod = aliases.get(node.value.id)
            if mod:
                found.add((mod, node.attr))
    return found


def main() -> int:
    if sys.platform != "darwin":
        print(f"SKIP: macos_smoke 只在 macOS 上运行（当前 {sys.platform}）")
        return 0

    sys.path.insert(0, str(ROOT / "src"))
    failures: list[str] = []
    warnings: list[str] = []

    modules = ["distill.app", "distill.controller"]
    modules += sorted(
        f"distill.macos.{p.stem}" for p in (SRC / "macos").glob("*.py") if p.stem != "__init__"
    )
    modules.insert(0, "distill.macos")
    for name in modules:
        try:
            importlib.import_module(name)
            print(f"OK   import {name}")
        except Exception as e:  # noqa: BLE001
            failures.append(f"导入失败 {name}: {type(e).__name__}: {e}")

    files = sorted((SRC / "macos").glob("*.py")) + [SRC / "app.py"]
    symbols: dict[tuple[str, str], list[str]] = {}
    for f in files:
        if not f.exists():
            continue
        for sym in collect_symbols(f):
            symbols.setdefault(sym, []).append(f.name)
    loaded: dict[str, object] = {}
    for (mod, attr), where in sorted(symbols.items()):
        try:
            if mod not in loaded:
                loaded[mod] = importlib.import_module(mod)
            getattr(loaded[mod], attr)
        except Exception as e:  # noqa: BLE001
            used = ", ".join(sorted(set(where)))
            failures.append(f"符号缺失 {mod}.{attr}（用于 {used}）: {type(e).__name__}: {e}")
    print(f"已核对 {len(symbols)} 个 pyobjc 符号")

    # 尽力而为的行为性调用：只告警
    def attempt(label: str, fn) -> None:
        try:
            fn()
            print(f"OK   {label}")
        except Exception as e:  # noqa: BLE001
            warnings.append(f"{label}: {type(e).__name__}: {e}")

    def check_permissions() -> None:
        from distill.macos import permissions

        r = permissions.accessibility(prompt=False)
        assert isinstance(r, bool), f"accessibility() 应返回 bool，实际 {type(r).__name__}"

    def check_apps() -> None:
        from distill.macos import apps

        print(f"     frontmost_app() -> {apps.frontmost_app()!r}")

    def check_clipboard() -> None:
        from distill.macos import clipboard

        snap = clipboard.snapshot()
        try:
            clipboard.set_text("distill-smoke")
            got = clipboard.get_text()
            assert got == "distill-smoke", f"剪贴板往返不一致: {got!r}"
        finally:
            clipboard.restore(snap)

    attempt("permissions.accessibility(prompt=False)", check_permissions)
    attempt("apps.frontmost_app()", check_apps)
    attempt("clipboard 往返", check_clipboard)

    for w in warnings:
        print(f"WARN {w}")
    for f in failures:
        print(f"FAIL {f}")
    if failures:
        print(f"冒烟测试失败：{len(failures)} 项")
        return 1
    print("冒烟测试通过")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
