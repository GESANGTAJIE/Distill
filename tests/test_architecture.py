"""架构测试：纯 ast 扫描，绝不导入被扫描的模块。规则见 docs/harness.md §8。"""

from __future__ import annotations

import ast
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PKG = ROOT / "src" / "distill"

NATIVE = {
    "Quartz", "AppKit", "Foundation", "CoreFoundation", "ApplicationServices", "AVFoundation",
    "objc", "PyObjCTools", "rumps", "sounddevice", "sherpa_onnx", "mlx_whisper",
}
CORE_MODULES = {"paths", "config", "cleanup", "history", "pipeline", "bench"}
CORE_DIRS = {"llm", "stt", "audio"}
FORBIDDEN_FROM_CORE = ("distill.macos", "distill.app", "distill.controller")


def _py_files() -> list[Path]:
    return sorted(p for p in PKG.rglob("*.py") if "__pycache__" not in p.parts)


def _rel(p: Path) -> str:
    return p.relative_to(ROOT).as_posix()


def _module_name(p: Path) -> str:
    parts = list(p.relative_to(ROOT / "src").with_suffix("").parts)
    if parts[-1] == "__init__":
        parts.pop()
    return ".".join(parts)


def _is_type_checking(test: ast.expr) -> bool:
    return (isinstance(test, ast.Name) and test.id == "TYPE_CHECKING") or (
        isinstance(test, ast.Attribute) and test.attr == "TYPE_CHECKING"
    )


def _imports(tree: ast.Module, current: str, is_pkg: bool, *, top_level_only: bool,
             skip_type_checking: bool = True) -> list[tuple[str, int]]:
    """返回 (绝对模块名, 行号)。top_level_only：只看模块顶层（含顶层 try/if 内部，不含函数/类内部）。"""
    out: list[tuple[str, int]] = []

    def visit(nodes: list[ast.stmt], in_scope: bool) -> None:
        for node in nodes:
            if isinstance(node, ast.Import):
                if top_level_only and in_scope:
                    continue
                out.extend((a.name, node.lineno) for a in node.names)
            elif isinstance(node, ast.ImportFrom):
                if top_level_only and in_scope:
                    continue
                mod = node.module or ""
                if node.level:
                    base = current.split(".")
                    if not is_pkg:
                        base = base[:-1]
                    base = base[: len(base) - (node.level - 1)]
                    mod = ".".join(base + ([mod] if mod else []))
                out.append((mod, node.lineno))
                if mod == "distill" or (node.level and mod == "distill"):
                    out.extend((f"distill.{a.name}", node.lineno) for a in node.names)
            elif isinstance(node, ast.If):
                if skip_type_checking and _is_type_checking(node.test):
                    visit(node.orelse, in_scope)
                else:
                    visit(node.body, in_scope)
                    visit(node.orelse, in_scope)
            elif isinstance(node, ast.Try):
                visit(node.body, in_scope)
                for h in node.handlers:
                    visit(h.body, in_scope)
                visit(node.orelse, in_scope)
                visit(node.finalbody, in_scope)
            elif isinstance(node, (ast.With, ast.For, ast.While)):
                visit(node.body, in_scope)
            elif isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
                visit(node.body, True)

    visit(tree.body, False)
    return out


def _parse(p: Path) -> ast.Module:
    return ast.parse(p.read_text(encoding="utf-8"), filename=str(p))


def _all_imports(p: Path, **kw) -> list[tuple[str, int]]:
    return _imports(_parse(p), _module_name(p), p.name == "__init__.py", **kw)


def _is_core(p: Path) -> bool:
    rel = p.relative_to(PKG)
    if len(rel.parts) == 1:
        return rel.stem in CORE_MODULES
    return rel.parts[0] in CORE_DIRS


def test_rule1_interfaces_imports_no_distill():
    p = PKG / "interfaces.py"
    bad = [f"{_rel(p)}:{ln} → 规则1: interfaces.py 不得导入 {m}"
           for m, ln in _all_imports(p, top_level_only=False, skip_type_checking=False)
           if m == "distill" or m.startswith("distill.")]
    assert not bad, "\n".join(bad)


def test_rule2_core_does_not_import_ui_layers():
    bad = []
    for p in _py_files():
        if not _is_core(p):
            continue
        for m, ln in _all_imports(p, top_level_only=False, skip_type_checking=False):
            if any(m == f or m.startswith(f + ".") for f in FORBIDDEN_FROM_CORE):
                bad.append(f"{_rel(p)}:{ln} → 规则2: 核心层不得导入 {m}")
    assert not bad, "\n".join(bad)


def test_rule3_controller_is_pure():
    p = PKG / "controller.py"
    if not p.exists():
        return
    bad = []
    for m, ln in _all_imports(p, top_level_only=False, skip_type_checking=False):
        root = m.split(".")[0]
        if m == "distill.interfaces" or root in sys.stdlib_module_names or root == "numpy":
            continue
        bad.append(f"{_rel(p)}:{ln} → 规则3: controller.py 只能依赖标准库、numpy、distill.interfaces，发现 {m}")
    assert not bad, "\n".join(bad)


def test_rule4_native_deps_not_imported_at_module_level():
    bad = []
    for p in _py_files():
        for m, ln in _all_imports(p, top_level_only=True):
            if m.split(".")[0] in NATIVE:
                bad.append(f"{_rel(p)}:{ln} → 规则4: 原生依赖 {m} 只能在函数内导入")
    assert not bad, "\n".join(bad)


# ---- 规则 5：design.md §3 归属表 ----

def _expand_braces(s: str) -> list[str]:
    m = re.search(r"\{([^{}]*)\}", s)
    if not m:
        return [s]
    out: list[str] = []
    for opt in m.group(1).split(","):
        out.extend(_expand_braces(s[: m.start()] + opt + s[m.end():]))
    return out


def _ownership_patterns() -> list[str]:
    text = (ROOT / "docs" / "design.md").read_text(encoding="utf-8")
    m = re.search(r"^## 3\..*?(?=^## 4\.)", text, re.S | re.M)
    assert m, "docs/design.md 缺少 §3 目录结构与负责人"
    patterns: list[str] = []
    for line in m.group(0).splitlines():
        if not line.startswith("|"):
            continue
        first_cell = line.split("|")[1]
        base = ""
        for tok in re.findall(r"`([^`]+)`", first_cell):
            for item in tok.split("、"):
                item = item.strip()
                if "/" in item:
                    base = item.rsplit("/", 1)[0] + "/"
                elif base and not item.startswith("{"):
                    item = base + item  # 简写：与前一个路径同目录
                patterns.extend(_expand_braces(item))
    return patterns


def _glob_to_re(pat: str) -> re.Pattern[str]:
    return re.compile("^" + re.escape(pat).replace(r"\*", "[^/]*") + "$")


def test_ownership_table_is_parseable():
    pats = _ownership_patterns()
    assert any(p.startswith("src/distill/") for p in pats), "归属表解析失败，没有 src/distill 条目"


def test_rule5_every_module_in_design_ownership_table():
    regexes = [_glob_to_re(p) for p in _ownership_patterns() if p.startswith("src/distill/")]
    missing = [
        f"{_rel(p)} → 规则5: 未出现在 docs/design.md §3 归属表中（先改设计表）"
        for p in _py_files()
        if not any(r.match(_rel(p)) for r in regexes)
    ]
    assert not missing, "\n".join(missing)


# ---- 原生 App：DistillCore 不碰界面框架，网络只在 LLMClient ----

_NETWORK_FILES = {"LLMClient.swift", "SpeechModelDownload.swift"}


def test_native_core_has_no_ui_frameworks_and_confines_urlsession():
    core = ROOT / "mac" / "DistillKit" / "Sources" / "DistillCore"
    bad = []
    for p in sorted(core.rglob("*.swift")):
        text = p.read_text(encoding="utf-8")
        for m in re.finditer(r"\b(AppKit|SwiftUI|Cocoa)\b", text):
            bad.append(f"{_rel(p)} → DistillCore 不得引用 {m.group(1)}")
        if "URLSession" in text and p.name not in _NETWORK_FILES:
            bad.append(f"{_rel(p)} → URLSession 只允许出现在 LLMClient.swift 和 SpeechModelDownload.swift")
    assert not bad, "\n".join(bad)


def test_native_model_download_only_names_the_two_download_hosts():
    download = ROOT / "mac" / "DistillKit" / "Sources" / "DistillCore" / "SpeechModelDownload.swift"
    assert download.is_file(), "找不到 SpeechModelDownload.swift"
    # 地址写在 SpeechModel.swift 的来源清单里；两个文件里出现的网址主机都只能是这两个
    sources = download.with_name("SpeechModel.swift")
    bad = []
    seen = set()
    for p in (download, sources):
        for m in re.finditer(r'https?://([^/\s"\\]+)', p.read_text(encoding="utf-8")):
            seen.add(m.group(1))
            if m.group(1) not in {"huggingface.co", "hf-mirror.com"}:
                bad.append(f"{_rel(p)} → 下载网址的主机只能是 huggingface.co 或 hf-mirror.com，发现 {m.group(1)}")
    assert seen == {"huggingface.co", "hf-mirror.com"}, f"来源清单应该正好是这两个主机，实际 {seen}"
    assert not bad, "\n".join(bad)


def test_native_app_sounds_match_design_sounds():
    design = ROOT / "docs" / "mac-app" / "sounds"
    bundled = ROOT / "mac" / "App" / "Resources" / "Sounds"
    names = sorted(p.name for p in design.glob("*.wav"))
    assert names, "docs/mac-app/sounds 里没有 wav 文件"
    bad = [
        f"mac/App/Resources/Sounds/{n} → 与 docs/mac-app/sounds/{n} 不一致或缺失"
        for n in names
        if not (bundled / n).is_file() or (bundled / n).read_bytes() != (design / n).read_bytes()
    ]
    assert not bad, "\n".join(bad)


def test_bundled_vad_matches_the_manifest_and_has_its_licence():
    # silero_vad.onnx ships inside the app; its size and hash are read from the Swift source, not repeated here
    import hashlib

    source = (ROOT / "mac" / "DistillKit" / "Sources" / "DistillCore" / "SpeechModel.swift").read_text(encoding="utf-8")
    m = re.search(
        r'bundledVAD\s*=\s*SpeechModelFile\(\s*path:\s*"([^"]+)",\s*size:\s*([\d_]+),\s*sha256:\s*"([0-9a-f]{64})"', source
    )
    assert m, "SpeechModel.swift 里找不到 bundledVAD 的清单"
    path, size, sha = m.group(1), int(m.group(2).replace("_", "")), m.group(3)
    resources = ROOT / "mac" / "App" / "Resources"
    data = (resources / path).read_bytes() if (resources / path).is_file() else None
    assert data is not None, f"mac/App/Resources/{path} 不存在"
    assert len(data) == size, f"{path} 大小 {len(data)}，清单写 {size}"
    assert hashlib.sha256(data).hexdigest() == sha, f"{path} 的 SHA-256 与清单不一致"
    licence = resources / "Licenses" / "silero-vad-LICENSE.txt"
    assert licence.is_file(), "缺少 silero-vad 的许可证文件"
    assert "MIT License" in licence.read_text(encoding="utf-8"), "silero-vad 许可证应是 MIT"
