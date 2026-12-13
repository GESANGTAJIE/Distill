#!/usr/bin/env bash
# Distill 一键安装（macOS）。可重复运行。
#   ./scripts/install.sh          # 默认
#   ./scripts/install.sh --cn     # 国内网络：PyPI 清华镜像，并提示 GitHub 下载镜像
set -euo pipefail

CN=0
for arg in "$@"; do
  case "$arg" in
    --cn) CN=1 ;;
    -h|--help)
      echo "用法：./scripts/install.sh [--cn]"
      echo "  --cn   国内网络：使用清华 PyPI 镜像，并提示设置 DISTILL_GITHUB_PROXY"
      exit 0
      ;;
    *) echo "未知参数：$arg（可用：--cn）" >&2; exit 2 ;;
  esac
done

say() { printf '%s\n' "$*"; }
step() { printf '\n==> %s\n' "$*"; }

# 切到仓库根目录（脚本在 scripts/ 下）
cd "$(dirname "$0")/.."

step "1/5 检查系统"
if [ "$(uname -s)" != "Darwin" ]; then
  say "❌ 这个脚本只支持 macOS（当前：$(uname -s)）。"
  say "   在 Linux 上开发请直接运行：uv sync && scripts/check.sh"
  exit 1
fi
if [ "$(uname -m)" != "arm64" ]; then
  say "⚠️  当前不是 Apple Silicon（$(uname -m)）。可以运行，但本地大模型会慢很多。"
fi
say "✅ macOS $(sw_vers -productVersion 2>/dev/null || echo '?') · $(uname -m)"

if [ "$CN" = "1" ]; then
  export UV_DEFAULT_INDEX="https://pypi.tuna.tsinghua.edu.cn/simple"
  say "🇨🇳 已使用清华 PyPI 镜像：$UV_DEFAULT_INDEX"
  say "   语音模型从 GitHub 下载，如果很慢或失败，请先设置镜像前缀再重跑本脚本，例如："
  say "     export DISTILL_GITHUB_PROXY=https://ghfast.top/"
fi

step "2/5 检查 uv"
if ! command -v uv >/dev/null 2>&1; then
  if command -v brew >/dev/null 2>&1; then
    say "用 Homebrew 安装 uv……"
    brew install uv
  else
    say "用官方脚本安装 uv……"
    curl -LsSf https://astral.sh/uv/install.sh | sh
  fi
  export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
fi
if ! command -v uv >/dev/null 2>&1; then
  say "❌ 没找到 uv。请手动安装后重试：https://docs.astral.sh/uv/getting-started/installation/"
  exit 1
fi
say "✅ $(uv --version)"

step "3/5 安装依赖（uv sync）"
if [ "$CN" = "1" ]; then
  # 镜像只用于这次下载：uv 换索引后会把镜像地址写进 uv.lock。装完恢复原文件并取消镜像变量，
  # 避免后面的 uv run 再改写 uv.lock（否则之后 git pull 会冲突）。
  LOCK_BAK="$(mktemp)"
  cp uv.lock "$LOCK_BAK"
  rc=0
  uv sync || rc=$?
  cp "$LOCK_BAK" uv.lock
  rm -f "$LOCK_BAK"
  unset UV_DEFAULT_INDEX
  if [ "$rc" -ne 0 ]; then
    say "❌ 依赖安装失败（退出码 $rc）"
    exit "$rc"
  fi
else
  uv sync
fi

step "4/5 下载语音模型并配置本地大模型（distill setup）"
if ! uv run distill setup --yes; then
  say "❌ 语音模型没有装好。网络慢或失败时，换镜像后重跑本脚本："
  say "     export DISTILL_GITHUB_PROXY=https://ghfast.top/ && ./scripts/install.sh --cn"
  exit 1
fi

step "5/5 环境自检（distill doctor --quick）"
if uv run distill doctor --quick; then
  say "✅ 自检通过"
else
  say "⚠️  自检有未通过的项（见上面 ❌ 的提示）。多数是权限还没授权，按下面的步骤做完再试。"
fi

cat <<'NEXT'

======================================================
安装完成。接下来：

  1. 授权：系统设置 → 隐私与安全性
       · 辅助功能  → 打开「终端」
       · 输入监控  → 打开「终端」
     （麦克风权限会在第一次录音时弹窗询问，点「好」）
  2. 按 ⌘Q 完全退出「终端」，再重新打开（权限要重启终端才生效）
  3. 回到本目录，启动：

       uv run distill

     菜单栏出现 🎙 就成功了；按住右 ⌥ 说话，松开后自动整理并粘贴。

  先不想授权？可以只测「大脑」和「耳朵」：
       uv run distill polish "嗯那个我觉得这个方案可以然后明天开会讨论"
       uv run distill record --seconds 8

  出问题：uv run distill doctor（把输出发给 Claude）
======================================================
NEXT
