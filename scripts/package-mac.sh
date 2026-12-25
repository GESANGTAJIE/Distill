#!/usr/bin/env bash
# Builds the installer that goes on the GitHub release page: mac/build/Distill-<version>.dmg.
# It has no Apple Developer ID, so macOS asks people to allow it once (see the note inside the image).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

die() { echo "错误：$*" >&2; exit 1; }

[ -z "$(git -C "$ROOT" status --porcelain)" ] || die "有没提交的改动。安装包只从已提交的代码编译，请先提交。"

WORK="$(mktemp -d /private/tmp/distill-package.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

# 1. Build a clean copy outside the home folder: no local signing file, and no user name in any path.
mkdir "$WORK/src"
git -C "$ROOT" archive HEAD | tar -x -C "$WORK/src"
echo "正在编译…"
xcodebuild -project "$WORK/src/mac/Distill.xcodeproj" -scheme Distill -configuration Release \
  -derivedDataPath "$WORK/build" build >"$WORK/build.log" 2>&1 || { tail -n 40 "$WORK/build.log" >&2; die "编译失败。"; }
APP="$WORK/build/Build/Products/Release/Distill.app"
[ -d "$APP" ] || die "编译成功但找不到 $APP"

# 2. The speech code is linked into the program. The framework copies next to it are never loaded, and one
#    contains links to themselves that make a deep signature check fail (B-020).
if otool -L "$APP/Contents/MacOS/Distill" | grep -q '@rpath'; then die "主程序会加载 Frameworks 里的库，不能去掉它们。"; fi
rm -rf "$APP/Contents/Frameworks"
codesign --force --sign - "$APP"

# 3. Nothing broken and nothing personal may go out.
codesign --verify --deep --strict "$APP" || die "签名校验没通过。"
SIGNATURE="$(codesign -dvv "$APP" 2>&1)"
if grep -q '^Authority=' <<<"$SIGNATURE"; then die "安装包带着开发者证书的信息，不能发布。"; fi
if grep -rqaF "$(id -un)" "$APP"; then die "安装包里有这台电脑的用户名，不能发布。"; fi

# 4. The disk image: the app, a shortcut to Applications, and the note for the first launch.
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
OUT="$ROOT/mac/build/Distill-$VERSION.dmg"
mkdir -p "$WORK/image" "$ROOT/mac/build"
ditto "$APP" "$WORK/image/Distill.app"
ln -s /Applications "$WORK/image/应用程序"
cp "$ROOT/mac/first-launch.txt" "$WORK/image/第一次打开请看.txt"
hdiutil create -quiet -ov -volname Distill -srcfolder "$WORK/image" -format UDZO "$OUT"
hdiutil verify -quiet "$OUT" || die "安装包校验没通过。"

echo "已生成：$OUT（$(du -h "$OUT" | cut -f1 | tr -d ' ')）"
echo "SHA-256：$(shasum -a 256 "$OUT" | cut -d' ' -f1)"
