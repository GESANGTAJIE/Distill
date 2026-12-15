"""颜色一致性：Asset Catalog 里的每个颜色必须和 docs/mac-app/tokens.css 的深浅两套值一致（plan 0010）。"""

from __future__ import annotations

import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOG = ROOT / "mac" / "App" / "Assets.xcassets"
TOKENS = ROOT / "docs" / "mac-app" / "tokens.css"

# Color set name -> token name. A color set that is not listed here fails the test, so nothing goes unchecked.
COLOR_SETS = {
    "Accent": "accent",
    "OnAccent": "on-accent",
    "OverlayBackground": "ov-bg",
    "OverlayGhost": "ov-ghost",
    "OverlayText": "ov-text",
    "OverlayText2": "ov-text2",
    "Canvas": "canvas",
    "Base": "base",
    "Panel": "panel",
    "Surface": "surface",
    "Raised": "raised",
    "Text": "text",
    "Text2": "text2",
    "Ghost": "ghost",
    "Fill": "fill",
    "FillStrong": "fill-strong",
    "Line": "line",
    "Danger": "danger",
}

RGBA = tuple[int, int, int, float]


def _declarations(block: str) -> dict[str, str]:
    return {name: value.strip() for name, value in re.findall(r"--([\w-]+):\s*([^;]+?);", block)}


def _block(css: str, selector: str) -> str:
    match = re.search(re.escape(selector) + r"\s*\{(.*?)\n\}", css, re.S)
    assert match, f"tokens.css 里找不到 {selector}"
    return match.group(1)


def _parse(value: str) -> RGBA:
    value = re.sub(r"/\*.*?\*/", "", value).strip()
    if m := re.match(r"#([0-9a-fA-F]{6})\b", value):
        h = m.group(1)
        return int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16), 1.0
    if m := re.match(r"rgba\(\s*(\d+),\s*(\d+),\s*(\d+),\s*([\d.]+)\s*\)", value):
        return int(m.group(1)), int(m.group(2)), int(m.group(3)), float(m.group(4))
    raise AssertionError(f"不认识的颜色写法：{value}")


def _tokens() -> tuple[dict[str, RGBA], dict[str, RGBA]]:
    css = TOKENS.read_text(encoding="utf-8")
    root = _declarations(_block(css, ":root"))
    dark = {**root, **_declarations(_block(css, ':root,\n[data-theme="dark"]'))}
    light = {**root, **_declarations(_block(css, '[data-theme="light"]'))}

    def colors(values: dict[str, str]) -> dict[str, RGBA]:
        out: dict[str, RGBA] = {}
        for name, value in values.items():
            try:
                out[name] = _parse(value)
            except AssertionError:
                continue  # not a colour (sizes, curves, shadows)
        return out

    return colors(dark), colors(light)


def _component(raw: str) -> float:
    return int(raw, 16) if raw.lower().startswith("0x") else float(raw) * (255 if "." in raw else 1)


def _color_set(name: str) -> dict[str, RGBA]:
    """Both appearances of one color set. A set without a dark entry uses its single value for both."""
    data = json.loads((CATALOG / f"{name}.colorset" / "Contents.json").read_text(encoding="utf-8"))
    found: dict[str, RGBA] = {}
    for entry in data["colors"]:
        c = entry["color"]["components"]
        rgba = (
            round(_component(c["red"])),
            round(_component(c["green"])),
            round(_component(c["blue"])),
            float(c["alpha"]),
        )
        dark = any(a.get("value") == "dark" for a in entry.get("appearances", []))
        found["dark" if dark else "light"] = rgba
    if "dark" not in found:
        found["dark"] = found["light"]
    return found


def test_every_color_set_is_registered():
    on_disk = {p.name.removesuffix(".colorset") for p in CATALOG.glob("*.colorset")}
    assert on_disk == set(COLOR_SETS), f"未登记：{on_disk - set(COLOR_SETS)}；目录里没有：{set(COLOR_SETS) - on_disk}"


def test_color_sets_match_the_tokens_in_both_appearances():
    dark, light = _tokens()
    problems: list[str] = []
    for name, token in COLOR_SETS.items():
        for theme, expected in (("dark", dark), ("light", light)):
            if token not in expected:
                problems.append(f"{name}：tokens.css 没有 --{token}（{theme}）")
                continue
            actual = _color_set(name)[theme]
            want = expected[token]
            same = actual[:3] == want[:3] and abs(actual[3] - want[3]) < 0.0015
            if not same:
                problems.append(f"{name}（{theme}）：色板 {actual}，令牌 --{token} 是 {want}")
    assert not problems, "\n".join(problems)


def test_overlay_colors_are_the_same_in_both_appearances():
    # The overlay is always dark, so the :root values apply to both.
    for name in ("OverlayBackground", "OverlayGhost", "OverlayText", "OverlayText2"):
        values = _color_set(name)
        assert values["dark"] == values["light"], name
