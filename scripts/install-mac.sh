#!/usr/bin/env bash
# Builds the Release app and installs it to /Applications, replacing the old copy.
# Stops at the first failure and leaves the installed app alone unless the new one is ready.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

DEST="/Applications/Distill.app"
STAGING="/Applications/Distill.app.installing"
OLD="/Applications/Distill.app.old"
BUILT="$ROOT/mac/build/Build/Products/Release/Distill.app"
LOG="$ROOT/mac/build/install-release.log"

die() { echo "错误：$*" >&2; exit 1; }

# Always remove a half-copied staging folder. A leftover .old goes only while the installed app is in place,
# so the old app is never lost.
cleanup() {
  rm -rf "$STAGING"
  if [ -d "$DEST" ]; then rm -rf "$OLD"; fi
}
trap cleanup EXIT

plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist"; }
# The designated requirement is what the permissions (microphone, accessibility) are tied to.
# Without a certificate codesign prints it as a comment: "# designated => cdhash ...".
requirement() { codesign -d -r- "$1" 2>&1 | grep -E '^(# )?designated =>' || true; }

# 1. A running Release Distill must be quit first. Match the executable path: the Debug build has the same process name.
if ps -axo comm= | grep -Fx -e "$DEST/Contents/MacOS/Distill" -e "$BUILT/Contents/MacOS/Distill" >/dev/null; then
  die "正式版 Distill 正在运行。请先在菜单栏图标里选「退出」，再重新运行这个脚本。"
fi
echo "没有正在运行的正式版。"

# 2. Build Release into mac/build; the output goes to a log.
mkdir -p "$ROOT/mac/build"
echo "正在编译 Release（日志：$LOG）…"
if ! xcodebuild -project "$ROOT/mac/Distill.xcodeproj" -scheme Distill -configuration Release \
  -derivedDataPath "$ROOT/mac/build" build >"$LOG" 2>&1; then
  tail -n 40 "$LOG" >&2
  die "编译失败。完整日志：$LOG"
fi
[ -d "$BUILT" ] || die "编译成功但找不到 $BUILT"

# 3. Check what was built.
codesign --verify --strict "$BUILT" 2>/dev/null || die "签名校验没通过：$BUILT"
[ "$(plist "$BUILT" CFBundleIdentifier)" = "app.distill.Distill" ] \
  || die "App 的标识不是 app.distill.Distill，这不是正式版。"
SILERO="$(find "$BUILT/Contents/Resources" -name silero_vad.onnx -print -quit 2>/dev/null || true)"
[ -n "$SILERO" ] || die "App 里缺少 silero_vad.onnx。"
echo "编译结果校验通过。"

# 4. Same signing requirement as the installed app, or macOS asks for the permissions again.
NEW_REQ="$(requirement "$BUILT")"
[ -n "$NEW_REQ" ] || die "读不出新 App 的签名要求。"
if [ -d "$DEST" ]; then
  OLD_REQ="$(requirement "$DEST")"
  if [ "$OLD_REQ" != "$NEW_REQ" ]; then
    {
      echo "错误：新编译的 App 和已安装的 App 签名身份不同。"
      echo "已安装：${OLD_REQ:-读不出}"
      echo "新编译：$NEW_REQ"
      echo "继续安装的话，macOS 会把它当成另一个 App，麦克风和辅助功能的授权要重新给，快捷键会暂时没反应。"
      echo "如果你接受这一点：自己删除 $DEST，再重新运行这个脚本。"
    } >&2
    exit 1
  fi
  IDENTITY_NOTE="签名身份和上一次安装的相同，授权保留。"
else
  IDENTITY_NOTE="这是第一次安装，首次打开时需要给麦克风和辅助功能授权。"
fi

# 5. Copy next to the target first, then swap with the old app kept aside until the new one is in place.
rm -rf "$STAGING"
ditto "$BUILT" "$STAGING" || die "复制到 $STAGING 失败，已装的 App 没动。"
if [ -d "$DEST" ]; then
  rm -rf "$OLD"
  mv "$DEST" "$OLD" || die "挪不开旧的 $DEST，已装的 App 没动。"
fi
if ! mv "$STAGING" "$DEST"; then
  if [ -d "$OLD" ]; then mv "$OLD" "$DEST" || true; fi
  die "新版放不到 $DEST，已把旧版放回。新版仍在 $BUILT。"
fi
rm -rf "$OLD"
touch "$DEST"

# 6. Only one Release copy may exist, or the system may open the old one.
rm -rf "$BUILT"

echo "已安装：$DEST"
echo "版本：$(plist "$DEST" CFBundleShortVersionString)（$(plist "$DEST" CFBundleVersion)）"
echo "$IDENTITY_NOTE"
