#!/usr/bin/env bash
# 把 docs/mac-app/icon/final/ 的图标导出到 mac/App/Assets.xcassets/。用法：scripts/export-icon.sh
# 兼容 macOS 自带的 bash 3.2。
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

if ! command -v rsvg-convert >/dev/null 2>&1; then
  echo "❌ 找不到 rsvg-convert，请先安装：brew install librsvg" >&2
  exit 3
fi

SRC=docs/mac-app/icon/final
ASSETS=mac/App/Assets.xcassets
APPICON="$ASSETS/AppIcon.appiconset"
MENUBAR="$ASSETS/menubar-icon.imageset"

mkdir -p "$APPICON" "$MENUBAR"

# Pixel size <= 32 uses the small variant, so the gap stays crisp.
for pt in 16 32 128 256 512; do
  for scale in 1 2; do
    px=$((pt * scale))
    if [ "$px" -le 32 ]; then svg="$SRC/distill-icon-small-accent.svg"; else svg="$SRC/distill-icon-accent.svg"; fi
    name="icon_${pt}x${pt}"
    [ "$scale" -eq 2 ] && name="${name}@2x"
    rsvg-convert -w "$px" -h "$px" "$svg" -o "$APPICON/$name.png"
  done
done

cp "$SRC/distill-menubar.svg" "$MENUBAR/distill-menubar.svg"
echo "✅ 图标已导出到 $ASSETS"
