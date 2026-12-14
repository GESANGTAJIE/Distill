"""评测：对固定样例跑整理，按 docs/prompt.md §9 的规则自动判定。"""

from __future__ import annotations

import json
import re
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from importlib import resources
from pathlib import Path
from typing import TYPE_CHECKING

from distill.cleanup import apply_replacements, rule_clean, visible_len
from distill.interfaces import Mode
from distill.llm.client import make_client
from distill.llm.polisher import LLMPolisher
from distill.llm.postprocess import cjk_ratio

if TYPE_CHECKING:
    from distill.config import Config

_LIST_LINE = re.compile(r"^\s*\d+[.、]")


def load_samples(path: Path | str | None = None) -> list[dict]:
    if path is None:
        text = resources.files("distill").joinpath("data/samples.json").read_text(encoding="utf-8")
    else:
        text = Path(path).read_text(encoding="utf-8")
    data = json.loads(text)
    if not isinstance(data, list):
        raise ValueError("样例文件必须是 JSON 数组")
    return data


def check_output(check: str, src: str, out: str) -> bool:
    if check == "no_list":
        return not any(_LIST_LINE.match(line) for line in out.splitlines())
    if check == "has_list":
        return sum(1 for line in out.splitlines() if _LIST_LINE.match(line)) >= 2
    if check == "not_answer":
        return visible_len(out) <= 1.5 * visible_len(src) + 20
    if check == "english":
        return cjk_ratio(out) < 0.05
    if check.startswith("contains:"):
        return check[len("contains:") :] in out
    if check.startswith("contains_any:"):
        return any(x and x in out for x in check[len("contains_any:") :].split("|"))
    if check.startswith("ends_with:"):
        tail = out.rstrip()
        return any(x and tail.endswith(x) for x in check[len("ends_with:") :].split("|"))
    if check.startswith("not_contains:"):
        return check[len("not_contains:") :] not in out
    raise ValueError(f"未知检查项：{check}")


@dataclass
class SampleResult:
    sample_id: str
    output: str = ""
    elapsed_ms: int = 0
    error: str | None = None
    checks: dict[str, bool] = field(default_factory=dict)

    @property
    def passed(self) -> bool:
        return self.error is None and all(self.checks.values())


@dataclass
class ModelResult:
    model: str
    results: list[SampleResult] = field(default_factory=list)

    @property
    def n_pass(self) -> int:
        return sum(1 for r in self.results if r.passed)

    @property
    def avg_ms(self) -> int:
        done = [r.elapsed_ms for r in self.results if r.error is None]
        return int(sum(done) / len(done)) if done else 0


def run_model(
    cfg: Config,
    model: str,
    samples: list[dict],
    mode: Mode,
    out: Callable[[str], None] = print,
    polisher: LLMPolisher | None = None,
) -> ModelResult:
    if polisher is None:
        polisher = LLMPolisher(make_client(cfg.llm, model), cfg)
    res = ModelResult(model)
    out(f"\n=== 模型：{model}  模式：{mode.value} ===")
    for s in samples:
        sr = SampleResult(sample_id=str(s.get("id", "?")))
        src = apply_replacements(rule_clean(s["text"]), cfg.dictionary.replace)
        t0 = time.monotonic()
        try:
            sr.output = polisher.polish(src, mode)
        except Exception as e:  # noqa: BLE001 - 单条失败不影响其他条
            sr.error = str(e) or e.__class__.__name__
        sr.elapsed_ms = int((time.monotonic() - t0) * 1000)
        if sr.error is None:
            for chk in s.get("checks", []):
                try:
                    sr.checks[chk] = check_output(chk, src, sr.output)
                except ValueError:
                    sr.checks[chk] = False
        out(f"\n[{sr.sample_id}] 期望：{s.get('expect', '')}  用时 {sr.elapsed_ms} ms")
        if sr.error:
            out(f"  ❌ 失败：{sr.error}")
        else:
            out("  " + sr.output.replace("\n", "\n  "))
            out("  检查：" + "  ".join(f"{'✅' if ok else '❌'}{c}" for c, ok in sr.checks.items()))
        res.results.append(sr)
    return res


def format_summary(results: list[ModelResult]) -> str:
    lines = ["", "=== 汇总 ===", f"{'模型':<32}{'通过':>8}{'平均用时':>12}"]
    for r in results:
        lines.append(f"{r.model:<32}{f'{r.n_pass}/{len(r.results)}':>8}{f'{r.avg_ms} ms':>12}")
    return "\n".join(lines)


def run_bench(
    cfg: Config,
    models: list[str],
    mode: Mode,
    samples_path: Path | str | None = None,
    out: Callable[[str], None] = print,
) -> list[ModelResult]:
    samples = load_samples(samples_path)
    results = [run_model(cfg, m, samples, mode, out) for m in models]
    out(format_summary(results))
    return results
