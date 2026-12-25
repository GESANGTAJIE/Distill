# CLAUDE.md — Distill 项目驾驶手册

Distill：macOS 本地语音输入工具。按键说话 → SenseVoice 本地识别 → 本地千问按**金字塔原理**整理 → 粘贴到当前输入框并发送 → 本地保存历史。v0.1 是 Python 菜单栏原型（`src/distill/`），正式产品是 Mac App（`mac/`）。

本文件是**地图**，细节在 `docs/`。每个会话先读本文件，要改代码时按「会话协议」执行。完整规则见 `docs/harness.md`。

## 0. 工程思维（最高原则）

以软件开发工程师的方式**系统地**思考问题，不头痛医头、脚痛医脚。

1. **先查证，再动手**：用日志、数据、复现确认根因，不凭猜测改代码。查不到证据，就先补上诊断手段，再修。
2. **修一类，不修一个**：每个缺陷先回答三个问题：它属于哪一类失败？同一类还会在哪里出现？为什么没有更早发现？修法要覆盖整类，并补上让它更早暴露的手段（测试、演示模式、诊断信息）。
3. **设计时先想怎么坏**：每个环节都要写清：失败方式 → 用户看到什么 → 怎么检测 → 怎么兜底 → 怎么告诉用户 → 留下什么诊断信息。Mac App 的总表是 `docs/mac-app/failure-modes.md`：写计划前、评审时都要对照它，新发现的问题先归入这张表再修。
4. **失败不能悄悄发生**：能在用户开口前发现的问题（大模型没开、权限缺失、设备不可用），要提前告诉用户。系统组件「启动成功」后也可能自己停掉，要有看门狗。每次操作都要留下不含用户内容的诊断信息。
5. **真机测试只用来验证系统交互**：布局、状态和逻辑错误，要在自动测试或演示模式里先暴露出来，不能靠用户试用时才发现。
6. **汇报要讲全**：说清根因、影响范围，以及同类问题怎么处理，不只说「这个修好了」。

## 1. 仓库地图

| 路径 | 内容 |
|---|---|
| `docs/progress.md` | 进度日志（最新在上）：每个会话从这里开始，也在这里收尾 |
| `docs/handoff.md` | 用户已确认的产品、品牌和图标决定，以及真机得出的结论 |
| `docs/features.json` | 功能/缺陷台账，状态的唯一来源 |
| `docs/plans/` | 执行计划：每个非平凡改动一份，含验收标准与评审结论 |
| `docs/design.md` | 架构设计、决策、状态机、文件归属表 |
| `docs/mac-app/` | Mac App 的界面规格、设计令牌和可点击原型（浏览器打开其中的 prototype.html） |
| `docs/mac-app/icon/` | App 图标：规范在其中的 README.md，唯一来源是 `docs/mac-app/icon/final/` 的 SVG，用 `scripts/export-icon.sh` 导出到 App |
| `docs/prompt.md` | 提示词的唯一来源，代码必须与它逐字一致（有测试守护） |
| `docs/harness.md` | Harness 完整规则：分工、台账状态机、闸门、CI、Mac 验证协议 |
| `docs/mac-checklist.md` | 只能在用户 Mac 上验证的手工用例与结果 |
| `docs/competitive-analysis.md` | 竞品 Typeless 调研 |
| `docs/python-prototype.md` | Python 原型的安装和用法（README 只介绍 Mac App） |
| `docs/images/` | README 用的图。`banner.svg` 改完后用 `rsvg-convert -w 2560` 导出 PNG；界面图来自演示模式，不用真实记录截图 |
| `src/distill/interfaces.py` | 模块间契约，改动前必须先改设计 |
| `mac/` | Mac App 代码：`mac/App`（界面）、`mac/DistillKit`（核心、语音、系统模块和 Swift 测试）、`mac/Distill.xcodeproj`（工程） |
| `src/distill/` | Python 原型代码：`llm/` `stt/` `audio/` `macos/` 与核心模块 |
| `tests/` | 单元测试、集成测试（integration 标记）、架构测试、harness 测试 |
| `scripts/check.sh` | 质量闸门，每次提交前都要过 |
| `scripts/check-mac.sh` | Mac 闸门，改了 `mac/` 的提交前还要过这一道；只能在装有 Xcode 的 Mac 上跑 |
| `.claude/agents/` | 分工代理：implementer（Sonnet）、chore（Haiku）、reviewer（Opus）、researcher（Sonnet） |

## 2. 铁律

1. **模型分工（节省额度）**：代理每次都要重新读项目、再汇报一遍，任务大到值得这笔开销时才派。
   - 顶层设计与最终评审：Opus（主会话，或 `reviewer` 代理，high effort）。在 Codex 里做的改动，最终评审也要回到 Claude Code 由 Opus 做；Codex 的 `reviewer` 用的是 Codex 自己的模型，只算预审。
   - 主会话直接做：几次工具调用就能完成的事，例如小改动、跑检查、更新台账和日志、提交推送。
   - `implementer` 代理（Sonnet）：计划里能独立完成的大块实现、集成和写测试。
   - `chore` 代理（Haiku）：步骤多、不需要判断的批量机械修改。
   - `researcher` 代理（Sonnet）：要查多个来源的调研。
2. **契约先行**：修改 `interfaces.py`、配置键、提示词、交互状态机之前，先改 `docs/design.md` / `docs/prompt.md` 并写计划。
3. **闸门**：提交前 `scripts/check.sh` 必须全绿，改了 `mac/` 的还要 `scripts/check-mac.sh` 全绿；新行为必须带测试；不得为了变绿而跳过、删除或弱化测试。动手前跑一次基线，中途只跑改到的那部分测试，提交前完整跑一次；通过后没再改代码就不重复跑。
4. **记录**：会话结束前更新 `docs/features.json` 与 `docs/progress.md`，然后提交并推送。
5. **Mac 真机项**：麦克风、快捷键、粘贴/发送、HUD、菜单栏、权限、真实模型效果，在用户确认之前只能标 `needs_mac_verify`，不得标 `verified`。
6. **产品红线**：永不丢话（先存历史再处理）；终端类 App 不自动回车；密码框不粘贴；全部本地，不加任何联网遥测。
7. **导入纪律**：pyobjc、rumps、sounddevice、sherpa_onnx、mlx_whisper 只能在函数内导入（架构测试守护），保证核心逻辑在 Linux 云端可测。
8. 用户可见文字用简体中文，代码标识符用英文。
9. 提交用 Conventional Commits（feat/fix/docs/test/refactor/chore），一个提交只做一件事；在 `claude/*` 分支开发，不直接推 main（用户要求除外）；不 force push，不改写已推送的历史。

## 3. 会话协议（要改代码时走）

只是提问或查资料：直接回答，不走流程，也不用写记录。只改几处文字：直接改，提交前过闸门。

1. **定位**：`uv sync`（云端容器每次都是新的）→ `bash scripts/harness/orient.sh`（只读，打印分支、最新进度、台账统计、未完成的 P0）→ 按需细读 `docs/progress.md` 最新一条、`docs/features.json`、`git log --oneline -15`。
2. **基线**：运行 `scripts/check.sh`。失败就先修基线，不在红灯上叠加新改动。
3. **选题**：用户的请求，或 features.json 中优先级最高、尚未完成的一项。一次只做一项。
4. **设计**（Opus）：非平凡改动复制 `docs/plans/TEMPLATE.md` 写计划，写清目标、设计、文件归属与执行模型、验收标准、测试，以及按 §0 列出的失败模式。
5. **执行**：按 §2 的分工决定直接做还是派代理。派之前一次交代清楚，收到结果后不重做。并行的代理不得修改同一文件。
6. **闸门**：`scripts/check.sh` 全绿；改了 `mac/` 的还要 `scripts/check-mac.sh` 全绿。
7. **评审**（Opus）：对照计划与设计审查 diff，并按 §0 检查是否只修了表面、同类问题是否都已覆盖；在计划的「评审」一节写 PASS / FAIL 和问题清单。FAIL 就回到第 5 步。
8. **收尾**：更新 features.json 与 progress.md（发版时再改 CHANGELOG.md），然后提交并推送。

## 4. 常用命令

```bash
uv sync                      # 安装/同步开发环境
scripts/check.sh             # 闸门：ruff + 编译检查 + 单元/架构/harness 测试
scripts/check.sh --full      # 另加集成测试（需要已下载的模型）和 pyobjc 符号核对
scripts/check-mac.sh         # Mac 闸门：Swift 测试 + 编译 + 图标检查（需要 Xcode）
scripts/install-mac.sh       # 编译正式版并装进「应用程序」（先退出正在运行的正式版）
scripts/package-mac.sh       # 生成给别人下载的安装包 mac/build/Distill-版本号.dmg（先提交代码）
uv run distill polish "…"    # 只测整理
uv run distill bench         # 提示词评测（需要本地大模型）
uv run distill doctor        # 环境自检
```

## 5. 环境事实

- 云端容器是 Linux：没有麦克风和 macOS，访问不了 huggingface.co；能访问 GitHub 和 PyPI。
- 用户机器（日常开发在这台 Mac 上）：M1、16 GB 内存，装有 Xcode，本地已有千问 7B–8B 和 Llama。
- 会话启动钩子和命令自动放行白名单**尚未启用**：它们会自动执行命令或减少人工确认，必须由用户明确同意后才能添加。
