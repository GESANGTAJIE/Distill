#!/usr/bin/env bash
# Distill 的质量闸门，每次提交前都要过；改了 mac/ 的还要过 scripts/check-mac.sh。用法：scripts/check.sh [--full]
# 兼容 macOS 自带的 bash 3.2。
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

FULL=0
for arg in "$@"; do
  case "$arg" in
    --full) FULL=1 ;;
    -h|--help) echo "用法: scripts/check.sh [--full]"; exit 0 ;;
    *) echo "未知参数: $arg" >&2; exit 2 ;;
  esac
done

SUMMARY=""
FAILED=0

# run_step <名称> <命令...>
run_step() {
  local name="$1"; shift
  echo ""
  echo "==> $name"
  local start end rc
  start=$(date +%s)
  set +e
  "$@"
  rc=$?
  set -e
  end=$(date +%s)
  if [ "$rc" -eq 0 ]; then
    SUMMARY="${SUMMARY}✅ ${name} ($((end - start))s)
"
  else
    SUMMARY="${SUMMARY}❌ ${name} ($((end - start))s, 退出码 ${rc})
"
    FAILED=1
  fi
}

note() { SUMMARY="${SUMMARY}$1
"; }

run_step "ruff check" uv run ruff check src tests scripts
run_step "compileall" uv run python -m compileall -q src scripts
run_step "shell 语法" bash -c 'for f in scripts/*.sh scripts/harness/*.sh; do bash -n "$f" || exit 1; done'
run_step "pytest (非集成)" uv run pytest -q

if [ "$FULL" -eq 1 ]; then
  MODELS_DIR="$(uv run python -c 'from distill.paths import models_dir; print(models_dir())' 2>/dev/null || echo '(未知)')"
  if [ ! -d "$MODELS_DIR" ]; then
    echo ""
    echo "⚠️  未找到模型目录 $MODELS_DIR；集成测试大多会被跳过。"
    echo "    下载模型：uv run distill setup（或设置 DISTILL_HOME 指向模型所在目录）"
    note "⚠️  模型目录不存在: $MODELS_DIR（集成测试多半跳过）"
  fi
  run_step "pytest (集成)" uv run pytest -q -m integration
  if [ -f scripts/verify_pyobjc_symbols.py ]; then
    run_step "pyobjc 符号核对" uv run python scripts/verify_pyobjc_symbols.py
  else
    echo ""
    echo "⚠️  scripts/verify_pyobjc_symbols.py 不存在，跳过"
    note "⚠️  pyobjc 符号核对已跳过（脚本不存在）"
  fi
fi

echo ""
echo "================ 汇总 ================"
printf "%s" "$SUMMARY"
if [ "$FAILED" -ne 0 ]; then
  echo "结果：失败，不得提交"
  exit 1
fi
echo "结果：全部通过"
