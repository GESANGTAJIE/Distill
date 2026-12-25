"""Harness 测试：台账、计划、CLAUDE.md 路径引用、分工代理、Codex 副本一致性。规则见 docs/harness.md §8。"""

from __future__ import annotations

import json
import re
import subprocess
import tomllib
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent

TYPES = {"feature", "bug", "chore"}
AREAS = {"hotkey", "audio", "stt", "llm", "output", "history", "ui", "cli", "install", "harness", "docs"}
PRIORITIES = {"P0", "P1", "P2"}
STATUSES = {"planned", "in_progress", "done", "needs_mac_verify", "verified", "blocked", "dropped"}
REQUIRED_KEYS = {"id", "type", "title", "area", "priority", "status", "plan", "notes"}
PLAN_SECTIONS = ["## 背景与目标", "## 设计", "## 任务与归属", "## 验收标准", "## 测试计划", "## 评审"]
AGENT_MODELS = {"implementer": "sonnet", "chore": "haiku", "reviewer": "opus", "researcher": "sonnet"}
PREFIX_TYPES = {"F": "feature", "B": "bug", "C": "chore"}


def test_features_json_schema():
    data = json.loads((ROOT / "docs" / "features.json").read_text(encoding="utf-8"))
    assert data.get("version") == 1
    items = data["items"]
    assert items, "台账为空"
    errors: list[str] = []
    seen: set[str] = set()
    for it in items:
        iid = it.get("id", "<缺 id>")
        missing = REQUIRED_KEYS - it.keys()
        if missing:
            errors.append(f"{iid}: 缺少字段 {sorted(missing)}")
        if not re.fullmatch(r"[FBC]-\d{3}", str(iid)):
            errors.append(f"{iid}: id 格式应为 ^[FBC]-\\d{{3}}$")
        elif it.get("type") != PREFIX_TYPES[iid[0]]:
            errors.append(f"{iid}: id 前缀 {iid[0]} 要求 type={PREFIX_TYPES[iid[0]]}，实际 {it.get('type')!r}")
        if iid in seen:
            errors.append(f"{iid}: id 重复")
        seen.add(iid)
        for key, allowed in (("type", TYPES), ("area", AREAS), ("priority", PRIORITIES), ("status", STATUSES)):
            if it.get(key) not in allowed:
                errors.append(f"{iid}: {key}={it.get(key)!r} 不在 {sorted(allowed)}")
        if not isinstance(it.get("title"), str) or not it.get("title"):
            errors.append(f"{iid}: title 必须是非空字符串")
        plan = it.get("plan")
        if plan is not None and not (isinstance(plan, str) and (ROOT / plan).is_file()):
            errors.append(f"{iid}: plan 指向的文件不存在: {plan}")
    assert not errors, "\n".join(errors)


def test_plan_files_format_and_sections():
    errors: list[str] = []
    plans = sorted((ROOT / "docs" / "plans").glob("*.md"))
    assert any(p.name == "TEMPLATE.md" for p in plans), "缺少 docs/plans/TEMPLATE.md"
    for p in plans:
        if p.name != "TEMPLATE.md" and not re.fullmatch(r"\d{4}-[a-z0-9.-]+\.md", p.name):
            errors.append(f"{p.name}: 文件名应为 NNNN-slug.md（slug 仅限小写字母、数字、连字符、点）")
        lines = {ln.strip() for ln in p.read_text(encoding="utf-8").splitlines()}
        errors.extend(f"{p.name}: 缺少必填节 {s}" for s in PLAN_SECTIONS if s not in lines)
    assert not errors, "\n".join(errors)


def test_claude_md_path_references_exist():
    text = (ROOT / "CLAUDE.md").read_text(encoding="utf-8")
    # 去掉围栏代码块，只检查行内反引号
    text = re.sub(r"```.*?```", "", text, flags=re.S)
    errors: list[str] = []
    for tok in sorted(set(re.findall(r"`([^`\n]+)`", text))):
        if " " in tok or "<" in tok or "…" in tok:
            continue
        if not ("/" in tok or tok.endswith((".md", ".json", ".py", ".sh", ".toml"))):
            continue
        if tok.startswith(("http", "-", "$", "~")):
            continue
        if "*" in tok or "{" in tok:
            continue
        path = tok.rstrip("/")
        # 简写（如 `llm/`、`interfaces.py`）相对 src/distill/ 解析
        if not ((ROOT / path).exists() or (ROOT / "src" / "distill" / path).exists()):
            errors.append(f"CLAUDE.md 引用的路径不存在: {tok}")
    assert not errors, "\n".join(errors)


def _frontmatter(p: Path) -> dict[str, str]:
    m = re.match(r"^---\n(.*?)\n---\n", p.read_text(encoding="utf-8"), re.S)
    assert m, f"{p.name}: 缺少 frontmatter"
    fm: dict[str, str] = {}
    for line in m.group(1).splitlines():
        if ":" in line:
            k, v = line.split(":", 1)
            fm[k.strip()] = v.strip()
    return fm


def test_agent_definitions():
    errors: list[str] = []
    found = set()
    for p in sorted((ROOT / ".claude" / "agents").glob("*.md")):
        fm = _frontmatter(p)
        for key in ("name", "description", "model"):
            if not fm.get(key):
                errors.append(f"{p.name}: frontmatter 缺少 {key}")
        name = fm.get("name", "")
        found.add(name)
        if name in AGENT_MODELS and fm.get("model") != AGENT_MODELS[name]:
            errors.append(f"{p.name}: model 应为 {AGENT_MODELS[name]}，实际 {fm.get('model')}")
        if name == "reviewer" and fm.get("effort") != "high":
            errors.append(f"{p.name}: reviewer 必须 effort: high")
    errors.extend(f"缺少代理 {n}" for n in AGENT_MODELS if n not in found)
    assert not errors, "\n".join(errors)


def test_agents_md_matches_claude_md():
    expected = (ROOT / "CLAUDE.md").read_text(encoding="utf-8")
    expected = expected.replace("# CLAUDE.md — ", "# AGENTS.md — ", 1).replace("`.claude/agents/`", "`.codex/agents/`")
    actual = (ROOT / "AGENTS.md").read_text(encoding="utf-8")
    want, got = expected.splitlines(), actual.splitlines()
    diff = [i for i, (a, b) in enumerate(zip(want, got, strict=False), 1) if a != b]
    assert actual == expected, f"AGENTS.md 与 CLAUDE.md 不同步，不同的行: {diff or '行数或结尾换行不同'}"


def test_codex_agents_match_claude_agents():
    claude = {p.stem: p for p in (ROOT / ".claude" / "agents").glob("*.md")}
    codex = {p.stem: p for p in (ROOT / ".codex" / "agents").glob("*.toml")}
    assert claude.keys() == codex.keys(), f"两边的代理不一致: {sorted(claude.keys() ^ codex.keys())}"
    errors: list[str] = []
    for name, p in sorted(claude.items()):
        fm = _frontmatter(p)
        body = p.read_text(encoding="utf-8").split("\n---\n", 1)[1].replace("`CLAUDE.md`", "`AGENTS.md`")
        expected = {
            "name": fm["name"],
            "description": fm["description"],
            "model_reasoning_effort": fm.get("effort"),
            "developer_instructions": body.strip(),
        }
        actual = tomllib.loads(codex[name].read_text(encoding="utf-8"))
        actual["developer_instructions"] = actual.get("developer_instructions", "").strip()
        errors.extend(f"{codex[name].name}: {k} 与 {p.name} 不同步" for k, v in expected.items() if actual.get(k) != v)
    assert not errors, "\n".join(errors)


@pytest.mark.parametrize("printed", ['designated => identifier "app.distill.Distill"', '# designated => cdhash H"00"'])
def test_install_mac_reads_the_signature_with_and_without_a_certificate(printed):
    """Without a certificate codesign prints the line as a comment; missing it stopped every new user (B-025)."""
    script = (ROOT / "scripts/install-mac.sh").read_text(encoding="utf-8")
    function = next(line for line in script.splitlines() if line.startswith("requirement()"))
    fake = f"codesign() {{ printf '%s\\n' 'Executable=x' '{printed}'; }}"
    result = subprocess.run(["bash", "-c", f"{fake}\n{function}\nrequirement x"], capture_output=True, text=True)
    assert result.stdout.strip() == printed
