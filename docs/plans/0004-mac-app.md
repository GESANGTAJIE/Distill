# 0004 — 原生 Mac App

- 日期：2026-12-14
- 设计 / 评审：Opus
- 状态：进行中（M0、M1、M2、M3、M4 完成；M4 见计划 0011，2026-12-17 真机 M-101 至 M-115 通过；M5 待用户确认后开始）

## 背景与目标

v0.1 Python 版已在用户的 Mac 上跑通，界面已定稿（`docs/mac-app/`，计划 0003）。本计划把它做成原生 App：一个可以双击打开、有主窗口和首次引导、可以每天用的 Distill。

**完成的定义**：用户用它替代 Python 版，连续使用一周没有丢话，也没有需要打开终端的时候。

不在本计划内：说话改写（F-101）、翻译（F-102）、按 App 的风格（F-103）、词典学习（F-104）、自动更新、对外分发的公证。换大模型另行评测。

## 已核实的事实（2026-12-14，用户的 Mac）

| 事实 | 依据 |
|---|---|
| Xcode 16.4 已安装且可用；系统默认仍指向命令行工具 | `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -version`。脚本里设这个变量即可，不必改系统设置 |
| 能从命令行编译 SwiftUI App，也能跑 Swift Testing | 用临时工程实测，`BUILD SUCCEEDED`，测试通过 |
| 同步文件夹格式的工程文件（objectVersion 77）可用 | 同上。新增源文件不用改工程文件，代理之间不会冲突 |
| 临时签名的身份是代码指纹，每次编译都会变；用户的 Apple Development 证书签名后身份不变 | `codesign -dr -`：临时签名输出 `cdhash …`，证书签名输出 `identifier … certificate leaf …`，两次不同的编译结果相同 |
| sherpa-onnx 2.0.4 可用 SwiftPM 引入，自带 macOS 静态库，Swift 结果含 `lang`、`event` | 已在工程里编译并跑通，见 `docs/research/mac-app-spike.md` S5 |

## 设计

### 技术选择

| 主题 | 决定 | 理由 |
|---|---|---|
| 界面 | SwiftUI，最低 macOS 14；浮层用 AppKit `NSPanel` 装 SwiftUI 内容 | SwiftUI 窗口做不到「可点击但不抢焦点」 |
| 工程 | `mac/` 下一个 Xcode 工程（只放 App 外壳）+ 一个本地 Swift 包 `DistillKit` | 逻辑放进包里，`swift test` 几秒跑完，不用启动 App |
| 语音识别 | sherpa-onnx（Apache-2.0），沿用已下载的 SenseVoice 和 VAD 模型 | 与 Python 版同一引擎、同一模型，结果可以对比 |
| 大模型 | Ollama / OpenAI 兼容 HTTP，用系统自带 `URLSession` | 与 §8 一致，不加网络库 |
| 历史 | GRDB（MIT），直接使用现有 `history.db` | 现有记录全部保留；界面可随数据自动刷新 |
| 快捷键 | 自己用 `CGEventTap` 实现 | 需要单独的右⌥，现成的快捷键库只支持组合键 |
| 图标 | 从 Phosphor 复制用到的约 25 个 SVG 进 Asset Catalog，附许可证 | 不引入完整图标包，它含数千个图标 |
| 登录时打开 | 系统自带 `SMAppService` | 不需要第三方库 |
| 设置 | 存在系统的 `UserDefaults`；首次启动从 `config.toml` 读一次 | 避免两个版本同时写一个带注释的文件。只需解析我们自己模板用到的 TOML 子集，不引入 TOML 库 |

**新增依赖只有两个：sherpa-onnx 和 GRDB**（前者会带上 onnxruntime）。用户已于 2026-12-14 确认；GRDB 到 M1 移植历史时再加入。

### 模块

| 模块 | 内容 | 对应 Python |
|---|---|---|
| `DistillCore` | 设置、规则清理、提示词、后处理与守卫、大模型客户端、流水线、状态机、历史。不引用 AppKit | `config` `cleanup` `pipeline` `controller` `history` `llm/` |
| `DistillSpeech` | sherpa-onnx 封装、VAD 切分、背景声过滤、模型下载 | `stt/` |
| App：`System/` | 快捷键、录音、粘贴发送、焦点判断、权限、提示音 | `macos/` `audio/` |
| App：`Overlay/` | 胶囊浮层 | `hud` |
| App：`Views/` | 主窗口五页、首次引导、菜单栏菜单 | `menubar`（其余为新增） |

状态机是 `@MainActor` 类：所有状态只在主线程改，耗时的识别和整理放到后台任务，完成后回到主线程。这样不会出现 Python 版要用锁来防的数据竞争。

### 与 Python 版保持一致

Python 版是规格。新增 `scripts/export_fixtures.py`，导出两类东西（位置见计划 0005）：

1. **提示词**：App 直接读取导出的 JSON，不在 Swift 里再写一份。唯一来源仍是 `docs/prompt.md`。
2. **对照用例**：规则清理、固定替换、提示词拼装、输出后处理、可疑输出判断、内容密度守卫的输入与期望输出。Swift 测试逐条比对。

闸门检查导出文件是否最新，防止改了 Python 忘了同步。

### 数据

- 共用 `~/Library/Application Support/Distill/` 下的历史库、录音和模型。不改表结构。
- 第一次写入前把 `history.db` 备份为 `history-before-app.db`。
- 两个版本同时运行会各录一遍、各发一遍。App 启动时若发现 Python 版在运行，提示用户先退出它。

## 阶段

每个阶段结束都能单独使用或验证，用户确认后再进入下一个。

### M0 技术验证

回答下面的问题，结果写进 `docs/research/mac-app-spike.md`。代码可以丢弃。

| # | 问题 | 不通过时 |
|---|---|---|
| S1 | 用 Apple ID 的免费证书签名后，重新编译是否保留授权？ | 改用本机自签证书 |
| S2 | 只有辅助功能授权，能否监听右⌥并拦截 Esc？还是需要「输入监控」？ | 并入引导第 2 步 |
| S3 | 浮层按钮点击后，原输入框是否仍有焦点？ | 改为只接收鼠标、由 App 转发 |
| S4 | 微信、备忘录、Safari、Chrome、VS Code、终端、Claude 的焦点角色各是什么？ | 落入 §17 N4 第 4 条，按现有做法 |
| S5 | sherpa-onnx 能否在工程里编译？同一段录音的结果是否与 Python 版一致，耗时差多少？ | 改用动态库，或自行构建 |
| S6 | 外放时，开始音是否会被录进去并影响识别？ | 缩短，或响完再开始录 |
| S7 | 录音中途换麦克风，已录部分能否保留？ | 换设备时分段录，结束后拼接 |
| S8 | 网页密码框读不到焦点，能否靠系统「安全输入」状态认出来？（S4 实测后新增） | 浏览器里读不到焦点时只复制 |

### M1 核心逻辑

`DistillCore` 全部移植，对照用例全部通过。没有界面。

### M2 最小闭环

菜单栏图标 + 快捷键 + 录音 + 识别 + 整理 + 粘贴发送 + 历史 + 完整浮层和提示音。**到这一步用户就可以开始日常使用。**

### M3 主窗口

首页、历史、词典、整理模式、设置。

### M4 首次引导

麦克风、辅助功能、模型下载（含大小与哈希校验，解决 B-001）、试一次。

### M5 收尾

正式 App 图标、登录时打开、内存与耗电检查、一周试用的问题修复。

## 任务与归属

| 任务 | 内容 | 执行（模型） | 状态 |
|---|---|---|---|
| T0 | 用户确认依赖与签名方式 | 用户 | 完成 |
| T1 | M0：工程骨架与 S1–S7；Mac 闸门 | implementer（Sonnet）；真机操作由用户配合 | S1–S6、S8 通过；S7 快设备通过，启动慢的设备留到 M2 一起测 |
| T2 | M1：`scripts/export_fixtures.py`、`mac/DistillKit/` 的 Core，细则见 `0005-mac-core.md` | implementer（Sonnet） | 完成，评审 PASS |
| T3 | M2：`DistillSpeech`、`DistillSystem`、`Overlay/`，细则见 `0006-mac-loop.md` | implementer（Sonnet） | 完成，评审 PASS，真机通过 |
| T4 | M3：`Views/` | implementer（Sonnet） | 完成（计划 0010） |
| T5 | M4、M5 | implementer（Sonnet） | M4 完成（计划 0011）；M5 待开始 |
| T6 | 每个阶段结束评审 | reviewer（Opus） | 待开始 |
| T7 | 台账、日志、提交推送 | chore（Haiku） | 待开始 |

各阶段按顺序进行，不并行。M2 起按阶段补充更细的任务表。开发分支 `claude/mac-app`，每个阶段通过后合并回当前分支。

## 验收标准

1. 对照用例 100% 通过，没有跳过。
2. 同一组录音，App 与 Python 版**逐段解码**的识别文字一致；识别耗时不超过它的 1.2 倍。（Python 版默认把各片段成批解码，文字会有少量出入，原因见 M0 的 S5。）
3. 任何一步失败（Ollama 未启动、模型报错、窗口切走、App 崩溃），已识别出的原文都能在历史里找到。
4. 终端不自动回车，密码框不粘贴。
5. 除了本机 Ollama 和用户主动触发的模型下载，没有任何网络请求。
6. 界面与 `docs/mac-app/prototype.html` 逐屏对比，深浅色都要看。
7. 空闲时 CPU 占用低于 1%。
8. `scripts/check.sh` 与 Mac 闸门全绿。

## 测试计划

- Mac 闸门 `scripts/check-mac.sh`：导出文件是否最新 → `swift test` → `xcodebuild build`。`scripts/check.sh` 仍是必过项；`docs/harness.md` §7 在 T1 里同步。
- 状态机：把 `tests/test_controller.py` 的用例逐条搬过来，另加 §17 N1–N7。
- Mac（`docs/mac-checklist.md`）：每个阶段新增用例，由用户确认后才标 `verified`。

## 风险

| 风险 | 应对 |
|---|---|
| 免费证书只适合本机使用，每隔一段时间要重新签名 | 自己用足够。要给别人安装时需要付费的 Apple 开发者账号，到时再定 |
| Swift 部分无法在 Linux 云端编译 | 原生开发只在本地进行；CI 另加 macOS 任务 |
| 移植时悄悄改变行为 | 对照用例 + 同一组录音对比 |
| 两个版本写同一个历史库 | 启动时检测；写入前备份 |

## 评审

### M0 代码评审（2026-12-14，Opus）

- 结论：PASS（仅代码与 S5；真机项等用户验证后再下结论）。
- 独立复跑：`scripts/check.sh`、`scripts/check-mac.sh` 全绿；S5 对比结果一致；App 能打开窗口，签名有效。
- 问题清单：
  1. 浮层粘贴测试没有避开密码框，违反产品红线 → 已要求修改。
  2. 未优化的编译版本里，重采样 30 秒 48 kHz 录音要约 10 秒，并且在主线程 → 验证改用 Release 版本（0.16 秒）；正式版不得在主线程做重采样。
  3. 模型文件损坏时 sherpa-onnx 的 Swift 接口会让 App 崩溃 → 记入 M2，改用 C 接口检查。
  4. 录音回调在音频线程触发主线程检查，导致 App 崩溃。评审漏掉，由用户真机发现 → 已修，详见验证报告。凡是交给系统框架、会在其他线程回调的闭包，一律标 `@Sendable`，评审时逐个核对。
  5. 第二轮评审：麦克风启动途中点「停止」，启动完成后引擎会一直开着 → 已要求修改。正式版的录音状态机要有对应测试。
  6. 快捷键监听的对象随窗口释放，监听仍在运行，下一次按键崩溃。评审漏掉，由崩溃报告发现 → 已要求修改。M2 的 `System/` 各模块由 App 级对象持有，并测试「关闭主窗口后快捷键照常可用」。
  7. 待观察：系统处于「安全输入」时，快捷键监听可能收不到按键。录音中点进密码框时，要保证浮层的「完成」「取消」仍可用，M2 实测。
