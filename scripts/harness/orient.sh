#!/usr/bin/env bash
# 只读定位脚本：打印分支、最新提交、最新进度、台账统计、未完成的 P0。始终退出 0。
cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null || exit 0

echo "分支: $(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
echo "最新提交: $(git log -1 --format='%h %s' 2>/dev/null || echo '?')"
if [ -f docs/progress.md ]; then
  echo "最新进度: $(grep -m1 -E '^## [0-9]{4}-' docs/progress.md | sed 's/^## //')"
else
  echo "最新进度: (docs/progress.md 不存在)"
fi

PY=python3
command -v "$PY" >/dev/null 2>&1 || PY=python
if [ -f docs/features.json ] && command -v "$PY" >/dev/null 2>&1; then
  "$PY" - <<'PYEOF' 2>/dev/null || echo "台账: 无法解析 docs/features.json"
import json
from collections import Counter
items = json.load(open("docs/features.json", encoding="utf-8")).get("items", [])
c = Counter(i.get("status", "?") for i in items)
print("台账: 共 %d 项 | " % len(items) + " ".join("%s=%d" % kv for kv in sorted(c.items())))
open_p0 = [i for i in items if i.get("priority") == "P0" and i.get("status") not in ("done", "verified")]
print("未完成的 P0: %s" % ("无" if not open_p0 else "%d 项" % len(open_p0)))
for i in open_p0[:8]:
    print("  - %s [%s] %s" % (i["id"], i["status"], i["title"][:40]))
if len(open_p0) > 8:
    print("  ... 另有 %d 项" % (len(open_p0) - 8))
PYEOF
else
  echo "台账: (docs/features.json 不存在或没有 python)"
fi

[ -d .venv ] || echo "提示: 缺少 .venv，先运行 uv sync"
echo "铁律见 CLAUDE.md；提交前跑 scripts/check.sh"
exit 0
