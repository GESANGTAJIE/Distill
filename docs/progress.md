# 进度日志

最新的在最上面。每个会话开始时读最新一条，结束前追加新的一条。格式：

```markdown
## YYYY-MM-DD 会话标题
- 目标：
- 完成：
- 验证：云端（check.sh 结果）/ Mac（待验证项）
- 下一步：
- 风险/备注：
```

## 2026-12-14 原生 App M0：第一轮真机结果与第二轮准备
- 目标：根据用户真机结果得出结论，修正发现的问题。
- 完成：S1–S5 通过（重新编译后授权保留；只需辅助功能，不需要输入监控；点浮层不抢焦点）。契约更新：§17 N2 换麦克风时旧设备继续录，N4 增加安全输入判断。验证 App 更新：切换不停旧设备、开始音两组结果分开保留、记录安全输入状态。
- 验证：check.sh 与 check-mac.sh 全绿（Swift 22 个测试）。第二轮真机测试尚未进行。
- 下一步：用户重测 S6、S7、S8 → 记录结论 → 开始 M1。
- 风险/备注：第一轮切换麦克风最长漏录 4.6 秒。Chrome、微信、VS Code 读不到焦点；Python 版可能把文字粘贴进网页密码框，已登记 B-003。

## 2026-12-14 原生 App M0：工程骨架与技术验证
- 目标：搭好原生工程，回答计划 0004 的 S1–S7。
- 完成：`mac/`（Xcode 工程、本地 Swift 包 DistillKit、验证 App）、Mac 闸门 `scripts/check-mac.sh`、验证报告 `docs/research/mac-app-spike.md`。用户确认了依赖（sherpa-onnx、GRDB；GRDB 到 M1 再加入）并建好开发者证书。
- 验证：check.sh 与 check-mac.sh 全绿（Swift 20 个测试）。S5 通过：16 条真实录音与 Python 逐段解码逐字一致，与 Python 默认的批量解码 7/16 一致；耗时为默认方式的 0.37 倍。证书签名后两次不同编译的身份相同。
- 下一步：用户按 `docs/mac-checklist.md` 的 A-S 用例真机验证 → 记录结论 → 开始 M1。
- 风险/备注：用户首次点 S6 时 App 崩溃（录音回调的线程检查），已修，待复测。S1–S4、S6、S7 尚未在真机确认。验证请用 Release 版本，Debug 版本处理长录音会卡住界面。模型文件损坏时 App 会崩溃，M2 处理。

## 2026-12-14 Mac App 设计定稿，原生 App 技术计划
- 目标：把用户定稿的交互写进契约，并写出原生 App 的技术计划。
- 完成：`docs/design.md` 新增 §17（N1–N7）；`docs/plans/0004-mac-app.md`（草案：五个阶段，先做技术验证）；规格、交接文档和台账同步。
- 验证：用临时工程确认 Xcode 16.4 能从命令行编译 SwiftUI App、跑 Swift 测试；确认没有开发者证书时签名身份随每次编译改变。本地 check.sh 全绿。
- 下一步：用户确认两个新依赖（sherpa-onnx、GRDB）和签名方式 → 开始 M0 技术验证。
- 风险/备注：更正：之前几条日志写「没有 Xcode」有误，`/Applications/Xcode.app` 已安装，只是系统默认指向命令行工具。sherpa-onnx 的 Swift 包还没有实际编译过。

## 2026-12-14 Mac App 音效：换成木琴
- 目标：用户反馈原型音效廉价，要求给几套选择，选定后替换，控制在 2 到 3 个。
- 完成：合成 4 套候选供试听，用户选定木琴；保留开始、结束、出错 3 个音（`docs/mac-app/sounds/`），删除其余候选和旧的噪声音；规格与提案 P7 同步。
- 验证：无头浏览器确认开始、结束、出错都在正确时机播放，关掉提示音后不响；本地 check.sh 全绿。没有原生代码，无 Mac 真机项。
- 下一步：用户确认原型第二版的视觉与 `docs/mac-app/design.md` §7 其余提案 → 写计划 0004-mac-app。
- 风险/备注：开始音可能被麦克风录进去，Swift 技术验证时要实测。

## 2026-12-14 Mac App 原型第二版：按用户反馈修改
- 目标：用户看过原型后提了三条意见：图标太锐利且不统一；三条横杠难看，改成转动的圆环，浮层用胶囊；侧栏与主体改成圆角模块。
- 完成：图标全部换成 Phosphor（MIT，`docs/mac-app/icons.js`）；浮层改为胶囊加橘色圆环，完成后打勾显示「整理完成」；主窗口、历史页和引导改为圆角面板；规格同步，提案 P2 撤回。
- 验证：无头浏览器复跑浮层场景、深浅色、全屏和 820 宽，无报错、无外部请求；本地 check.sh 全绿。没有原生代码，无 Mac 真机项。
- 下一步：用户确认第二版与 `docs/mac-app/design.md` §7 其余提案 → 写计划 0004-mac-app。
- 风险/备注：浮层外形现在与 Typeless 同为黑色胶囊，靠圆环、流动波形和目标 App 文字区分；PhosphorSwift 是新依赖，写 0004 时再确认。

## 2026-12-14 Mac App 设计令牌与可点击原型
- 目标：补查 Typeless 的浮层与视觉；产出 Mac App 的设计令牌、界面规格和可点击原型（计划 `docs/plans/0003-mac-app-design.md`）。
- 完成：
  - researcher：读到 Typeless 官网、帮助中心与 macOS 更新日志原文，修订 `docs/research/typeless-ui.md` Part A。要点：它现在也是按一次开始、再按一次结束；浮层是黑色胶囊加 ×/✓。
  - Opus：`docs/mac-app/`（规格 `design.md`、令牌 `tokens.css`、原型 `prototype.html`）。浮层为直角黑条，声波在整理时重排成三行金字塔。
  - reviewer：三轮评审，最终 PASS。
- 验证：本地 check.sh 全绿（380 通过、1 跳过，10 个集成测试未跑）；无头浏览器跑完全部浮层场景、深浅色、对比度、键盘焦点，无外部请求。没有原生代码，无 Mac 真机项。
- 下一步：用户看原型，确认 `docs/mac-app/design.md` §7 的 8 条契约提案 → 写计划 0004-mac-app → 安装 Xcode 后做 Swift 技术验证。
- 风险/备注：本机只有命令行工具，没有 Xcode；Typeless 浮层的真实位置、尺寸和 Esc 行为仍查不到；原型里的麦克风、识别和整理都是模拟的。

## 2026-12-14 交接：转入本地 Mac 开发与 Mac App 规划
- 目标：确定 Mac App 方向，准备从云端切换到本地 Claude Code 继续开发。
- 完成：许可证定为 MIT；写交接文档 `docs/handoff.md`（现状、本地开发步骤、Mac App 决定、品牌色）；台账新增 F-112，F-107 升为 P1，F-105 放弃（改走 Swift）；派调研代理拆解 Typeless 公开 UI 资料。
- 验证：云端 check.sh 全绿。
- 下一步：本地会话读 handoff.md → Opus 基于调研做设计令牌与原型 → 计划 0003-mac-app。
- 风险/备注：对标 Typeless 只依据公开资料，不逆向、不使用其资源；Swift 编译与 UI 只能在本地 Mac 验证。

## 2026-12-14 真机首测反馈：切换式快捷键与背景声过滤
- 目标：解决用户首测问题：按住右⌥太累且松手截断、背景音乐被识别并自动发送、缺少排查日志、问句被整理成陈述（计划 `docs/plans/0002-toggle-hotkey-and-noise-filter.md`）。
- 完成：默认 toggle 快捷键；全程 VAD + 背景音乐/语言/相对音量过滤；内容密度守卫（纯音乐不送达，原文进历史）；录音与流水线 INFO 日志；提示词「问句保持问句」。Opus 设计与评审 PASS，Sonnet 实现，Haiku 记录与提交。
- 验证：云端 `check.sh --full` 全绿（380 + 10 集成）。Mac：F-109、F-110 待验证（M-01、M-02、M-29、M-30）；用用户 2026-12-14 的四段录音跑 `distill transcribe` 对比。
- 下一步：用户 git pull 后重启实测；按真实录音校准 `-20 dB` 与 `0.2 字/秒` 阈值；B-002 菜单栏文案。
- 风险/备注：背景音乐判定在云端没有音乐样本可测；音乐比人声更响时人声片段可能被音量过滤丢弃（原文仍在历史）。

## 2026-12-13 v0.1 初版构建
- 目标：交付可在 M1 Mac 上安装运行的 v0.1 与完整 Harness（计划 `docs/plans/0001-v0.1-initial-build.md`）。
- 完成：
  - Opus：竞品调研指导、设计文档、模块契约、提示词、Harness 规范与分工代理定义；最终评审 PASS（见计划 0001「评审」）。
  - Sonnet：S1 核心层 + LLM 层 + CLI；S2 录音 + SenseVoice/VAD；S3 交互状态机 + macOS 层；S5 Harness 机制；S4 集成（setup、doctor、install.sh、README 上手指南、Mac 验证清单）及评审问题 A1–A5。
  - Haiku：评审返工 R1–R5、R7–R9（提交 ad0c4e4）；台账、日志、提交与推送。
- 验证：云端 `scripts/check.sh --full` 全绿（347 个单元/架构/harness 测试 + 8 个真实模型集成测试 + pyobjc 符号核对）。Mac：`docs/features.json` 中 9 项 `needs_mac_verify`，按 `docs/mac-checklist.md` 逐项验证。
- 下一步：用户按 README「明早上手」安装并跑验证清单，把结果和 `distill doctor` 输出贴回会话；按结果修复，通过的项再标 `verified`。
- 风险/备注：会话启动钩子与命令放行白名单需要用户明确同意才能添加（harness.md §11）；许可证待定；真机首跑风险见计划 0001「评审」。
