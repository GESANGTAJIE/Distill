# Distill 交接文档

> 用途：从云端会话切换到用户 Mac 上的本地 Claude Code 继续开发时，先读本文，再按 `CLAUDE.md` 的「会话协议」执行。
> 写于 2026-12-14（Opus）。之后的进度以 `docs/progress.md` 最新一条为准。

## 1. 现在的状态

- **v0.1 Python 原型**：已在用户的 M1 Mac 上跑通（右⌥ 录音 → SenseVoice 识别 → 本地千问整理 → 粘贴并发送 → 本地历史）。
- **分支**：`claude/pensive-pasteur-m7p7tg`（也是仓库当前的默认分支）。全部工作都已提交并推送。
- **闸门**：`scripts/check.sh` 全绿（381 个测试）；`--full` 另含真实模型集成测试与 pyobjc 符号核对。
- **计划**：`docs/plans/0001`（v0.1 初版，评审 PASS）、`0002`（切换式快捷键、背景声过滤、录音日志，评审 PASS，真机复测后背景音乐与音量过滤默认关闭）。
- **台账**：`docs/features.json`。`needs_mac_verify` 的项需要用户在 Mac 上确认后才能标 `verified`。

### 真机反馈中已确认的结论

| 主题 | 结论 |
|---|---|
| 快捷键 | 默认 toggle：按一下开始、再按一下结束；`[hotkey] mode = "hold"` 可切回 |
| 背景音乐 | SenseVoice 会把「背景有音乐的正常说话」也标成 BGM，所以 `drop_bgm` 默认关闭；语言白名单（zh/en/yue）+ 内容密度守卫已能处理用户的真实录音 |
| 速度 | 识别很快（73 秒音频约 2.3 秒）；慢在大模型整理（3 分钟口述约 40 秒）。用户明确表示**不牺牲质量**，暂不做「长录音降级」 |
| 麦克风 | 用系统默认输入设备；启动后才插上的设备要重启才能看到 → 待做：每次录音前重新扫描设备（台账 F-112） |
| 已知小问题 | toggle 模式下菜单栏状态行仍写「按住…说话」（台账 B-002） |

## 2. 在本地 Mac 上继续开发

云端容器是 Linux，**编译不了 Mac App**。下一阶段（原生 Mac App）必须在本地进行。

### 2.1 一次性准备

1. **Xcode**（2026-12-14 已装好 16.4，可用）：App Store 安装 Xcode（免费，约 10 GB 以上），装完打开一次同意协议，然后在终端运行 `xcode-select --install`。
2. **Claude Code（本地）**：按官方文档安装命令行版或桌面 App（https://code.claude.com/docs ）。登录同一个账号。
3. **代码**：用户的 Mac 上已经有 `~/Distill`（就是这个仓库）。更新到最新：
   ```bash
   cd ~/Distill
   git checkout claude/pensive-pasteur-m7p7tg
   git pull
   ```
4. **打开项目**：在 `~/Distill` 里运行 `claude`（或在桌面 App 里打开这个文件夹）。

### 2.2 每次开新会话的第一句话

> 先读 CLAUDE.md 和 docs/handoff.md，按「会话协议」定位（`bash scripts/harness/orient.sh`，读 `docs/progress.md` 最新一条）。这次的任务是：……

### 2.3 本地与云端的不同

- 本地可以直接跑 `uv run distill`、录音、粘贴，也可以用 Xcode 编译 Swift。真机验证不必再转述。
- `.claude/agents/` 里的分工代理（implementer=Sonnet、chore=Haiku、reviewer=Opus、researcher=Sonnet）在本地同样生效，分工规则不变。
- 会话启动钩子和命令自动放行白名单仍**未启用**，要用户明确同意才能加（`docs/harness.md` §11）。
- 本地开发新功能时，从当前分支拉一个新分支（例如 `git checkout -b feat/mac-app`），做完合并回来；不 force push。

## 3. 下一阶段：原生 Mac App（已与用户确认的方向）

| 主题 | 决定 |
|---|---|
| 形态 | 完整 App（Dock + 主窗口），不是只有菜单栏图标。主窗口：首页、历史、词典、整理模式、设置；底部居中的录音浮层；首次引导（授权 + 下载模型）；菜单栏图标只作辅助入口 |
| 对标 | 对标 Typeless 的**交互和信息结构**，依据公开资料（官网、YouTube 教程、评测）。**不逆向、不使用 Typeless 的代码、图片、图标或文案**（法律风险，且项目将开源） |
| 技术路线（建议，待开工前定稿） | Swift + SwiftUI 重写；语音识别用 sherpa-onnx 的 Swift 接口；大模型仍走 Ollama HTTP。Python 版保留为命令行与评测工具，它的提示词、规则、状态机和测试用例作为 Swift 版的规格 |
| 不造轮子 | 系统字体 SF Pro / PingFang SC；界面图标 Phosphor（MIT，用户 2026-12-14 要求统一换用开源图标）；开源组件优先 MIT / Apache：KeyboardShortcuts、Settings、LaunchAtLogin、Sparkle（以上均为 MIT）、GRDB（MIT）、sherpa-onnx（Apache 2.0）。GPL 项目（如 VoiceInk）只参考思路，不复制代码。具体版本与许可证由调研代理核实（`docs/research/`） |
| 许可证 | MIT（已定） |
| 视觉 | 遵循 macOS 系统美学（材质、系统字体、标准控件、深浅色自适应），叠加品牌色与标识。录音浮层是品牌辨识度的重点 |

### 3.1 品牌色（来自用户的 GeChester G Canvas 规范）

| Token | 深色（默认） | 浅色 | 用途 |
|---|---|---|---|
| canvas | `#0E0D0C` | `#F7F7F5` | 大背景 |
| surface | `#171615` | `#FFFFFF` | 容器底色 |
| text / text2 | `#F5F5F3` / `#8A8A86` | `#0E0D0C` / `#6E6C68` | 主文字 / 次文字 |
| ghost | `#3A3936` | `#D6D4CE` | 弱化元素 |
| accent | `#FF6B2C` | `#FF6B2C` | 唯一强调色 |
| shadow | `rgba(0,0,0,.55)` | `rgba(14,13,12,.16)` | 投影 |
| glow | `rgba(255,107,44,.10)` | `rgba(255,107,44,.045)` | 强调色光晕 |

规则：黑色背景为默认，白色背景为浅色主题；**橘色只用于焦点、当前状态和关键标注，不做装饰**。品牌色：黑 `#0E0D0C`、橘 `#FF6B2C`、灰白 `#F5F5F3`、纯白 `#FFFFFF`、暖白 `#F7F7F5`。

### 3.1.1 App 图标（已定稿，2026-12-15）

- **方案**：一个被声波分成两块的字母 D，黑底、白竖笔、橘弧面。用户看过六轮后选定 2b，**不再重开概念**，只按用户要求微调。
- **规范**：`docs/mac-app/icon/README.md`（含义、文件、尺寸、颜色、使用规则、怎么改）。唯一来源是 `docs/mac-app/icon/final/` 的 SVG；`exploration/` 是历史方案，不要使用。
- **在 App 里**：`mac/App/Assets.xcassets` 的 `AppIcon`（访达、通知、系统设置；有主窗口后也用于程序坞）和 `menubar-icon`（菜单栏单色版，有问题时右下角加小圆点）。改了 SVG 后运行 `scripts/export-icon.sh`，再跑 `scripts/check-mac.sh`。
- **例外**：图标里的橘色是大色块，这不改变界面「橘色只表示焦点和当前状态」的规则。
- **未做**：没有查商标近似，公开发布前要查；可点击原型里仍是占位波形。
- **做后续图形的经验**：前几轮让生图模型出的图都被否决；可行的做法是用代码画矢量，实心块面加一条负形，先在纯黑白和 16 px 下成立。

### 3.2 建议的推进顺序

1. 调研：Typeless UI 与交互拆解（`docs/research/typeless-ui.md`）+ 开源组件核实清单。云端初稿已完成，但云端网络打不开 typeless.com、YouTube、App Store，浮层视觉、统计页等标为「未核实」；本地会话先让 researcher 代理补查这些部分（本地网络正常）。
2. 设计（Opus）：设计令牌（上表扩展为 SwiftUI 可用的颜色、字号、间距、圆角）、页面结构、录音浮层的状态与动效、首次引导流程；做成可点击的原型给用户确认。产出在 `docs/mac-app/`。
3. 计划（Opus）：`docs/plans/0004-mac-app.md`（0003 是设计与原型的计划），写清技术路线、模块划分、与 Python 版的对应关系、验收标准。
4. 实现（Sonnet）：先做录音浮层 + 快捷键 + 识别 + 整理 + 粘贴的最小闭环，再做主窗口各页。
5. 每一步都过闸门与 Opus 评审（Swift 部分需要在本地新增 `xcodebuild` 测试步骤，写进 `scripts/check.sh` 或单独的 Mac 闸门）。

## 4. 待办清单（来自台账）

- F-112 麦克风热插拔：每次录音前重新扫描输入设备。
- B-002 toggle 模式下菜单栏文案。
- F-108 「重新加载配置」时热更新快捷键与大模型连接。
- B-001 模型下载的大小 / 哈希校验。
- 用户真机验证：`docs/mac-checklist.md`（M-01…M-30），通过的项在台账里标 `verified`。
