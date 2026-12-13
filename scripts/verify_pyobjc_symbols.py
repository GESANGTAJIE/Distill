#!/usr/bin/env python3
"""核对 macOS 适配层用到的每个 pyobjc / rumps 符号是否真实存在。

云端（Linux）无法运行 macOS 代码，所以这里下载 macOS arm64 版 pyobjc 轮子，
从各框架的 ``_metadata.py``（函数、常量、枚举、别名、CF 类型）、模块 ``__init__``、
辅助 .py 文件以及 ``_inlines*.so`` 里收集所有可用名字，再用 AST 扫描
``src/distill/macos/*.py`` 与 ``src/distill/app.py``：

* ``import Quartz`` 后的 ``Quartz.X`` 以及 ``from Quartz import X`` 都会被检查；
* Objective-C 类（NSPasteboard、NSPanel……）不在 metadata 里，必须出现在下面的
  ``OBJC_CLASS_ALLOWLIST`` 中（每一个都应人工核对过 Apple 文档）；
* ``rumps.X`` 对照 rumps 源码包的 ``__init__`` 导出。

用法::

    python scripts/verify_pyobjc_symbols.py [--wheels-dir DIR] [--keep]

有任何缺失符号则退出码为 1；下载失败为 2。
"""

from __future__ import annotations

import argparse
import ast
import re
import subprocess
import sys
import tarfile
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

WHEELS = [
    "pyobjc-core",
    "pyobjc-framework-Quartz",
    "pyobjc-framework-Cocoa",
    "pyobjc-framework-ApplicationServices",
    "pyobjc-framework-AVFoundation",
]

# 框架 → 它在 pyobjc 里合并的"父"包（见各包 __init__.py 的 parents=(...)）。
# 查名字时取自身与所有父包的并集。
PARENTS: dict[str, list[str]] = {
    "CoreFoundation": [],
    "Foundation": ["CoreFoundation"],
    "AppKit": ["Foundation"],
    "Cocoa": ["AppKit"],
    "Quartz.CoreGraphics": ["CoreFoundation"],
    "Quartz": [
        "Quartz.CoreGraphics",
        "Quartz.ImageIO",
        "Quartz.ImageKit",
        "Quartz.CoreVideo",
        "Quartz.QuartzCore",
        "Quartz.PDFKit",
        "Quartz.QuartzFilters",
        "Quartz.QuickLookUI",
        "Quartz.QuartzComposer",
        "AppKit",
    ],
    "Quartz.ImageIO": [],
    "Quartz.ImageKit": [],
    "Quartz.CoreVideo": [],
    "Quartz.QuartzCore": [],
    "Quartz.PDFKit": [],
    "Quartz.QuartzFilters": [],
    "Quartz.QuickLookUI": [],
    "Quartz.QuartzComposer": [],
    "HIServices": ["Cocoa"],
    "ApplicationServices": ["Quartz", "HIServices"],  # 另有 CoreText，本项目不用
    "AVFAudio": ["Foundation"],
    "AVFoundation": ["AVFAudio", "Foundation"],  # 另有 CoreAudio / CoreMedia，本项目不用
}

# 被检查的顶层模块
CHECKED_MODULES = {
    "Quartz",
    "AppKit",
    "Foundation",
    "CoreFoundation",
    "ApplicationServices",
    "AVFoundation",
    "HIServices",
    "Cocoa",
}

# Objective-C 类不在 metadata 里（运行时通过 objc.lookUpClass 取得）。
# 这里列出代码实际用到的类及其所在框架——每一个都已对照 Apple 文档人工确认。
OBJC_CLASS_ALLOWLIST: dict[str, str] = {
    "NSPasteboard": "AppKit",
    "NSPasteboardItem": "AppKit",
    "NSWorkspace": "AppKit",
    "NSRunningApplication": "AppKit",
    "NSApplication": "AppKit",
    "NSPanel": "AppKit",
    "NSView": "AppKit",
    "NSTextField": "AppKit",
    "NSColor": "AppKit",
    "NSFont": "AppKit",
    "NSScreen": "AppKit",
    "NSData": "Foundation",
    "NSProcessInfo": "Foundation",
    "AVCaptureDevice": "AVFoundation",
}

ALWAYS_OK_MODULE_ATTRS = {"__name__", "__file__", "__doc__"}


# --------------------------------------------------------------------------- 下载


def run_pip_download(dest: Path, requirement_args: list[str], extra: list[str]) -> bool:
    for pip in ([sys.executable, "-m", "pip"], ["pip"], ["pip3"]):
        cmd = [*pip, "download", "--no-deps", "-d", str(dest), *extra, *requirement_args]
        try:
            r = subprocess.run(cmd, capture_output=True, text=True)
        except FileNotFoundError:
            continue
        if r.returncode == 0:
            return True
        if "No module named pip" in r.stderr:
            continue
        print(r.stderr[-800:], file=sys.stderr)
        return False
    print("找不到 pip（需要 `python -m pip`）", file=sys.stderr)
    return False


def download_wheels(dest: Path) -> bool:
    return run_pip_download(
        dest,
        WHEELS,
        [
            "--only-binary=:all:",
            "--platform",
            "macosx_11_0_arm64",
            "--platform",
            "macosx_10_13_universal2",
            "--python-version",
            "3.12",
        ],
    )


def download_rumps(dest: Path) -> Path | None:
    if not run_pip_download(dest, ["rumps"], ["--no-binary=:all:"]):
        return None
    for p in dest.iterdir():
        if p.name.startswith("rumps") and p.suffix in (".gz", ".zip", ".whl"):
            out = dest / "rumps-src"
            out.mkdir(exist_ok=True)
            if p.suffix == ".gz":
                with tarfile.open(p) as tf:
                    tf.extractall(out, filter="data")
            else:
                with zipfile.ZipFile(p) as zf:
                    zf.extractall(out)
            hits = list(out.rglob("rumps/__init__.py"))
            return hits[0].parent if hits else None
    return None


def extract_wheels(wheels_dir: Path, out: Path) -> None:
    for w in sorted(wheels_dir.glob("*.whl")):
        with zipfile.ZipFile(w) as zf:
            zf.extractall(out)


# --------------------------------------------------------------------------- 收集名字


def _dict_keys(node: ast.AST) -> set[str]:
    if isinstance(node, ast.Dict):
        return {k.value for k in node.keys if isinstance(k, ast.Constant) and isinstance(k.value, str)}
    return set()


def harvest_metadata(path: Path) -> tuple[set[str], set[str]]:
    """返回 (名字集合, 在 registerMetaDataForSelector 等处出现的类名证据)。"""
    text = path.read_text(encoding="utf-8")
    tree = ast.parse(text)
    names: set[str] = set()
    for node in tree.body:
        if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
            target = node.targets[0].id
            value = node.value
            if target in ("constants", "enums") and isinstance(value, ast.Constant):
                for part in str(value.value).split("$"):
                    # 常量写作 $Name$ 或 $Name@类型$，枚举写作 $Name@值$
                    name = part.split("@", 1)[0]
                    if name:
                        names.add(name)
            elif target in ("functions", "aliases", "expressions", "constants_dict", "misc"):
                names |= _dict_keys(value)
            elif target == "cftypes" and isinstance(value, ast.List):
                for elt in value.elts:
                    if isinstance(elt, ast.Tuple) and elt.elts and isinstance(elt.elts[0], ast.Constant):
                        names.add(str(elt.elts[0].value))
        elif isinstance(node, ast.Expr) and isinstance(node.value, ast.Call):
            call = node.value
            f = call.func
            if isinstance(f, ast.Attribute) and f.attr == "update" and call.args:
                names |= _dict_keys(call.args[0])
    class_evidence = set(re.findall(r"""b?["']((?:NS|AV)[A-Za-z0-9_]+)["']""", text))
    return names, class_evidence


def harvest_python(path: Path) -> set[str]:
    try:
        tree = ast.parse(path.read_text(encoding="utf-8"))
    except SyntaxError:
        return set()
    names: set[str] = set()
    for node in tree.body:
        if isinstance(node, (ast.FunctionDef, ast.ClassDef)):
            names.add(node.name)
        elif isinstance(node, ast.Assign):
            for t in node.targets:
                if isinstance(t, ast.Name):
                    names.add(t.id)
        elif isinstance(node, (ast.Import, ast.ImportFrom)):
            for a in node.names:
                if a.name != "*":
                    names.add((a.asname or a.name).split(".")[0])
    return names


def harvest_inline_so(path: Path) -> set[str]:
    """_inlines*.so 里包含 CGEventMaskBit 之类的内联函数名。"""
    data = path.read_bytes()
    return {m.decode() for m in re.findall(rb"[A-Za-z_][A-Za-z0-9_]{3,}", data)}


class Index:
    def __init__(self, root: Path):
        self.own: dict[str, set[str]] = {}
        self.class_evidence: set[str] = set()
        for pkg in PARENTS:
            pkg_dir = root.joinpath(*pkg.split("."))
            names: set[str] = set()
            if pkg_dir.is_dir():
                meta = pkg_dir / "_metadata.py"
                if meta.exists():
                    n, ev = harvest_metadata(meta)
                    names |= n
                    self.class_evidence |= ev
                for py in pkg_dir.glob("*.py"):
                    if py.name != "_metadata.py":
                        names |= harvest_python(py)
                for so in pkg_dir.glob("_inlines*.so"):
                    names |= harvest_inline_so(so)
            self.own[pkg] = names
        # 子包本身也是 Quartz 的属性
        self.own["Quartz"] |= {"CoreGraphics", "QuartzCore", "ImageIO", "CoreVideo", "PDFKit"}

    def closure(self, pkg: str) -> set[str]:
        seen: set[str] = set()
        stack = [pkg]
        out: set[str] = set()
        while stack:
            p = stack.pop()
            if p in seen:
                continue
            seen.add(p)
            out |= self.own.get(p, set())
            stack.extend(PARENTS.get(p, []))
        return out

    def has(self, module: str, name: str) -> bool:
        if name in ALWAYS_OK_MODULE_ATTRS:
            return True
        return name in self.closure(module)


# --------------------------------------------------------------------------- 扫描源码


class Usage:
    def __init__(self, module: str, name: str, file: Path, line: int):
        self.module, self.name, self.file, self.line = module, name, file, line


def scan_file(path: Path) -> tuple[list[Usage], list[Usage]]:
    """返回 (pyobjc 符号用法, rumps 用法)。"""
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    aliases: dict[str, str] = {}  # 局部名 → 模块名
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for a in node.names:
                top = a.name.split(".")[0]
                if top in CHECKED_MODULES or top in ("rumps", "objc"):
                    aliases[a.asname or top] = top
    objc_uses: list[Usage] = []
    rumps_uses: list[Usage] = []

    def add(module: str, name: str, line: int) -> None:
        (rumps_uses if module == "rumps" else objc_uses).append(Usage(module, name, path, line))

    for node in ast.walk(tree):
        if isinstance(node, ast.ImportFrom) and node.module:
            top = node.module.split(".")[0]
            if top in CHECKED_MODULES or top in ("rumps", "objc"):
                for a in node.names:
                    if a.name == "*":
                        objc_uses.append(Usage(top, "*", path, node.lineno))
                    else:
                        add(top, a.name, node.lineno)
        elif isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name):
            mod = aliases.get(node.value.id)
            if mod:
                add(mod, node.attr, node.lineno)
    return objc_uses, rumps_uses


def rumps_exports(pkg_dir: Path) -> set[str]:
    names = harvest_python(pkg_dir / "__init__.py")
    names |= {"separator"}
    return names


# --------------------------------------------------------------------------- 主流程


def source_files() -> list[Path]:
    files = sorted((ROOT / "src" / "distill" / "macos").glob("*.py"))
    files.append(ROOT / "src" / "distill" / "app.py")
    return [f for f in files if f.exists()]


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--wheels-dir", type=Path, help="已下载的 macOS 轮子目录（缺省则下载到临时目录）")
    ap.add_argument("--rumps-dir", type=Path, help="已解压的 rumps 包目录（含 __init__.py）")
    ap.add_argument("--keep", action="store_true", help="保留临时目录并打印路径")
    ap.add_argument("-v", "--verbose", action="store_true", help="列出所有已核对的符号")
    args = ap.parse_args(argv)

    tmp = Path(tempfile.mkdtemp(prefix="distill-pyobjc-"))
    wheels = args.wheels_dir or tmp / "wheels"
    wheels.mkdir(parents=True, exist_ok=True)
    if not list(wheels.glob("*.whl")):
        print("下载 macOS arm64 版 pyobjc 轮子…")
        if not download_wheels(wheels):
            print("❌ 下载失败（需要能访问 PyPI）", file=sys.stderr)
            return 2
    extracted = tmp / "extracted"
    extracted.mkdir(exist_ok=True)
    extract_wheels(wheels, extracted)
    index = Index(extracted)
    for pkg in (
        "Quartz.CoreGraphics",
        "AppKit",
        "Foundation",
        "CoreFoundation",
        "HIServices",
        "AVFoundation",
    ):
        if not index.own[pkg]:
            print(f"❌ 没有从 {pkg} 收集到任何符号，轮子内容异常", file=sys.stderr)
            return 2
    total = sum(len(v) for v in index.own.values())
    print(f"已收集 {total} 个 pyobjc 符号（{len(index.own)} 个包）")

    rumps_dir = args.rumps_dir
    if rumps_dir is None:
        rumps_dir = download_rumps(tmp / "rumps")
    rumps_names = rumps_exports(rumps_dir) if rumps_dir else None
    if rumps_names is None:
        print("⚠️ 未能获取 rumps 源码，跳过 rumps 符号核对")

    missing: list[str] = []
    classes_used: dict[str, set[str]] = {}
    checked = 0
    for path in source_files():
        objc_uses, rumps_uses = scan_file(path)
        rel = path.relative_to(ROOT)
        for u in objc_uses:
            checked += 1
            where = f"{rel}:{u.line}"
            if u.module == "objc":
                if u.name not in {"objc"} and args.verbose:
                    print(f"  objc.{u.name} ({where})")
                continue
            if u.name == "*":
                missing.append(f"{where}: 不要使用 from {u.module} import *")
                continue
            if index.has(u.module, u.name):
                if args.verbose:
                    print(f"  ok  {u.module}.{u.name}")
                continue
            if u.name in OBJC_CLASS_ALLOWLIST:
                framework = OBJC_CLASS_ALLOWLIST[u.name]
                valid = (
                    {framework, "Cocoa", "Quartz", "ApplicationServices"}
                    if framework == "AppKit"
                    else {framework}
                )
                if framework == "Foundation":
                    valid |= {"AppKit", "Cocoa", "Quartz", "ApplicationServices"}
                if u.module in valid:
                    classes_used.setdefault(u.name, set()).add(where)
                    continue
                missing.append(f"{where}: ObjC 类 {u.name} 属于 {framework}，不应从 {u.module} 取")
                continue
            missing.append(f"{where}: {u.module}.{u.name} 不存在（也不在 ObjC 类白名单中）")
        for u in rumps_uses:
            checked += 1
            if rumps_names is not None and u.name not in rumps_names:
                missing.append(f"{rel}:{u.line}: rumps.{u.name} 不存在")

    print(f"已核对 {checked} 处符号引用，涉及 {len(classes_used)} 个 ObjC 类：")
    for cls in sorted(classes_used):
        evidence = "metadata 中有出现" if cls in index.class_evidence else "metadata 中无记录（仅靠白名单）"
        print(f"  class {cls:18s} {OBJC_CLASS_ALLOWLIST[cls]:14s} {evidence}")

    if args.keep:
        print(f"临时目录：{tmp}")
    if missing:
        print(f"\n❌ 发现 {len(missing)} 个问题：")
        for m in missing:
            print("  -", m)
        return 1
    print("\n✅ 所有符号都已核对通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
