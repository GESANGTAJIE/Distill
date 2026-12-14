#!/usr/bin/env bash
# Mac 原生 App 的质量闸门：swift test -> xcodebuild build。用法：scripts/check-mac.sh
# 兼容 macOS 自带的 bash 3.2。只能在装有 Xcode 的 macOS 上运行；否则明确失败，不假装通过。
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

if [ "$(uname -s)" != "Darwin" ]; then
  echo "❌ Mac 闸门只能在 macOS 上运行（当前系统：$(uname -s)）" >&2
  exit 3
fi

XCODE_DEV="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
if [ ! -x "$XCODE_DEV/usr/bin/xcodebuild" ]; then
  echo "❌ 找不到 Xcode：$XCODE_DEV（可用 DEVELOPER_DIR 指定）" >&2
  exit 3
fi
export DEVELOPER_DIR="$XCODE_DEV"

SUMMARY=""
FAILED=0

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

run_step "swift test (DistillKit)" bash -c 'cd mac/DistillKit && swift test'
if [ "$FAILED" -eq 0 ]; then
  run_step "xcodebuild build (Distill)" xcodebuild -project mac/Distill.xcodeproj -scheme Distill \
    -configuration Debug -derivedDataPath mac/build build
fi

echo ""
echo "================ 汇总 ================"
printf "%s" "$SUMMARY"
if [ "$FAILED" -ne 0 ]; then
  echo "结果：失败，不得提交"
  exit 1
fi
echo "结果：全部通过"
