# Distill Harness 规范

> Harness = 让任何一个新会话、新代理**只读仓库**就能接着干活的那套文件、流程和自动检查。
> `CLAUDE.md` 是它的入口地图，本文是完整规则。

## 1. 为什么需要

项目要长期维护，信息一多就会乱：决策散落在聊天里，进度靠记忆，说不清谁改了什么，只能在 Mac 上测的功能被误标为完成。Harness 把这些固化成仓库里的文件和自动检查。

原则：

1. **仓库是唯一的事实来源**：不在仓库里的信息，等于不存在。
2. **地图，不是百科**：CLAUDE.md 只负责导航，细节分层放在 `docs/`。
3. **能让机器检查的，就不靠自觉**：规则尽量写成测试或脚本。
4. **每个有改动的会话都留下干净的状态**：闸门全绿、进度已记录、已提交推送。
5. **分工固化**：模型分工写在 `.claude/agents/` 里，不靠临场判断。

## 2. 组成

| 组件 | 文件 | 作用 |
|---|---|---|
| 地图与铁律 | `CLAUDE.md` | 每个会话自动加载 |
| 会话定位脚本 | `scripts/harness/orient.sh` | 只读：打印分支、最新提交、最新进度、台账统计、未完成的 P0。会话协议第 1 步手动运行 |
| 分工代理 | `.claude/agents/{implementer,chore,reviewer,researcher}.md` | 固定每个角色用的模型和职责 |
| 契约与设计 | `docs/design.md`、`docs/prompt.md`、`src/distill/interfaces.py` | 改动先改这里 |
| 执行计划 | `docs/plans/NNNN-slug.md`（模板 `TEMPLATE.md`） | 设计 + 验收标准 + 评审记录 |
| 台账 | `docs/features.json` | 功能与缺陷的状态 |
| 会话日志 | `docs/progress.md` | 每个有改动的会话一条 |
| 版本记录 | `CHANGELOG.md` | 面向用户的版本变化 |
| Mac 验证 | `docs/mac-checklist.md` | 只能真机验证的用例与结果 |
| 闸门 | `scripts/check.sh`、`tests/test_architecture.py`、`tests/test_harness.py` | 自动检查 |
| CI | `.github/workflows/ci.yml`、`scripts/macos_smoke.py` | Linux 跑全量闸门；macOS（Apple Silicon）跑真实 pyobjc 导入与符号解析的冒烟测试 |

## 3. 模型分工

| 角色 | 由谁担任 | 负责 | 不负责 |
|---|---|---|---|
| 架构师 / 评审 | Opus（主会话或 `reviewer` 代理，high effort） | 需求分析、顶层设计、计划、提示词设计、最终评审（PASS/FAIL） | 写成块的生产代码、做成批的机械修改 |
| `implementer` | Sonnet | 按计划实现、写测试、跑闸门、集成调试 | 修改契约、git 写操作 |
| `chore` | Haiku | 步骤多、不需要判断的批量机械修改；提交推送、跑检查、更新台账/日志/CHANGELOG 只在调用方交代时做 | 需要设计判断或代码逻辑判断的事 |
| `researcher` | Sonnet | 联网调研，核实外部 API、模型、下载地址、竞品 | 改代码 |

什么时候派：代理每次都要重新读项目、再汇报一遍，任务大到值得这笔开销时才派。计划里能独立完成的大块实现交给 implementer；步骤多、不需要判断的批量修改交给 chore；要查多个来源的调研交给 researcher。几次工具调用就能完成的事（小改动、跑检查、更新台账和日志、提交推送）由主会话直接做。

在 Codex 里做的改动，最终评审要回到 Claude Code 由 Opus 做；Codex 的 `reviewer` 用的是 Codex 自己的模型，只算预审。

## 4. 台账 `docs/features.json`

```json
{
  "version": 1,
  "items": [
    {
      "id": "F-001",
      "type": "feature",
      "title": "……",
      "area": "hotkey",
      "priority": "P0",
      "status": "needs_mac_verify",
      "plan": "docs/plans/0001-v0.1-initial-build.md",
      "notes": "……"
    }
  ]
}
```

- `id`：前缀与 `type` 一一对应——`feature` 用 `F-NNN`，`bug` 用 `B-NNN`，`chore` 用 `C-NNN`（测试强制检查）。编号只增不复用。
- `type`：`feature` / `bug` / `chore`
- `area`：`hotkey` `audio` `stt` `llm` `output` `history` `ui` `cli` `install` `harness` `docs`
- `priority`：`P0`（阻塞使用）/ `P1` / `P2`
- `status` 状态机：`planned → in_progress → done`（云端可完整验证）或 `needs_mac_verify`（需要真机） → `verified`（用户在 Mac 上确认过）。任何状态都可以转到 `blocked` / `dropped`，`notes` 里写原因。
- `plan`：对应计划的路径，没有计划时为 `null`。

## 5. 执行计划 `docs/plans/`

- 文件名 `NNNN-slug.md`（slug 只用小写字母、数字、`-`、`.`），4 位编号递增，从 `TEMPLATE.md` 复制。
- 必填的节：`## 背景与目标`、`## 设计`、`## 任务与归属`、`## 验收标准`、`## 测试计划`、`## 评审`。
- 「评审」一节由 Opus 填写：结论（PASS / FAIL）、问题清单、日期。
- 小改动（单个文件、不涉及契约）可以不写计划，但必须在 progress.md 里记录。

## 6. 会话日志 `docs/progress.md`

最新的在最上面。每条格式：

```markdown
## YYYY-MM-DD 会话标题
- 目标：
- 完成：
- 验证：云端（check.sh 结果）/ Mac（待验证项）
- 下一步：
- 风险/备注：
```

## 7. 闸门 `scripts/check.sh`

- 默认（每次提交前都要跑，目标 2 分钟内）：`ruff check` → `compileall` → `pytest -m "not integration"`（含架构测试与 harness 测试）。
- `--full`：再跑 `pytest -m integration`（需要已下载的模型；`DISTILL_HOME` 指向模型所在目录）和 `scripts/verify_pyobjc_symbols.py`（需要联网下载 macOS 版 pyobjc 轮子）。
- 退出码非 0 就不准提交。

**Mac 闸门 `scripts/check-mac.sh`**（改动了 `mac/` 下的文件才需要，只能在装有 Xcode 的 macOS 上跑）：`swift test`（`mac/DistillKit`）→ `xcodebuild build`（`mac/Distill.xcodeproj`，产物在 `mac/build/`，已被 git 忽略）。非 macOS 或找不到 Xcode 时以退出码 3 失败，不会假装通过。签名默认是临时签名；本机的证书配置放在不入库的 `mac/Signing.local.xcconfig`，写法见 `mac/Signing.xcconfig` 的注释。

## 8. 架构测试守护的规则

`tests/test_architecture.py`：

1. `interfaces.py` 不导入任何 `distill.*` 模块。
2. 核心层（`paths` `config` `cleanup` `history` `pipeline` `bench` `llm/*` `stt/*` `audio/*`）不导入 `distill.macos`、`distill.app`、`distill.controller`。
3. `controller.py` 只依赖 `distill.interfaces`、标准库和 numpy（纯逻辑）。
4. 原生依赖（Quartz、AppKit、Foundation、CoreFoundation、ApplicationServices、AVFoundation、objc、PyObjCTools、rumps、sounddevice、sherpa_onnx、mlx_whisper）不得在模块顶层导入（`if TYPE_CHECKING:` 块除外）。
5. `src/distill/` 下每个 `.py` 文件都出现在 `docs/design.md` §3 的归属表里，防止代码和设计脱节。
6. `mac/DistillKit` 的 `DistillCore` 不引用 AppKit / SwiftUI / Cocoa，`URLSession` 只出现在 `LLMClient.swift`。

`tests/test_prompts.py`：`prompts.py` 与 `docs/prompt.md` 逐字一致。

`tests/test_fixtures.py`：原生版的对照用例和提示词由 Python 导出，改了规则、提示词或配置后要运行 `uv run python scripts/export_fixtures.py`，否则闸门不通过。

`tests/test_harness.py`：

1. features.json 通过 schema 校验，id 唯一，`plan` 指向的文件存在。
2. plans 文件名格式正确，且包含全部必填的节。
3. CLAUDE.md 里引用的仓库路径都存在。
4. `.claude/agents/*.md` 的 frontmatter 有 name / description / model，且分工正确：implementer=sonnet、chore=haiku、reviewer=opus、researcher=sonnet。
5. `AGENTS.md` 与 `CLAUDE.md` 一致，只允许标题和代理目录不同；`.codex/agents/*.toml` 与 `.claude/agents/*.md` 一致，只允许 `CLAUDE.md` 换成 `AGENTS.md`。改了 Claude 这边，要同步 Codex 那边。

## 9. 提交规范

- Conventional Commits，描述用中文或英文均可，一个提交只做一件事。
- 结尾附上会话要求的署名行。
- 仓库是公开的：用户的录音、历史记录、说过的原话都不入库。测试和评测用的句子一律自己编写；记录真机问题时只写数量和现象。
- 不 force push，不改写已推送的历史。暂存时排除 `.venv`、缓存、大于 5 MB 的文件。

## 10. Mac 真机验证协议

云端验证不了：麦克风、快捷键、粘贴/发送、HUD、菜单栏、系统权限，以及真实大模型的效果与速度。

1. 这类功能在 features.json 里标 `needs_mac_verify`，并在 `docs/mac-checklist.md` 里有对应用例（用例里写明台账 ID）。
2. 用户在 Mac 上执行后，把结果（通过/失败、`distill doctor` 输出、日志片段）贴回会话。
3. Opus 据此把条目改成 `verified`，或者新开缺陷 `B-NNN`。

## 11. 需要用户明确同意才能添加的部分

以下内容会自动执行命令，或减少人工确认环节，**不能由代理自行添加**。用户明确同意后，写一份计划再添加：

- 会话启动钩子（在项目设置里注册 SessionStart hook，新会话自动 `uv sync` 并运行 orient.sh）。
- 命令自动放行白名单（在项目设置里加 permissions.allow）。

## 12. CI（`.github/workflows/ci.yml`）

- `linux`（每次 push 和 PR）：`uv sync --locked` → `scripts/check.sh`
- `macos`（Apple Silicon `macos-15`；PR、推送到 main、手动触发）：`uv sync --locked` → `pytest -m "not integration"` → `scripts/macos_smoke.py`（用真实 pyobjc 导入所有 macOS 模块并解析每个用到的符号）。
- 若 GitHub App 没有 workflows 权限导致推送被拒，把文件暂存到 `docs/ci/ci.yml`，并在 progress.md 里提示用户手动启用。
