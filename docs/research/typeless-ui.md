# Typeless UI 与交互拆解 + 开源组件核实

调研日期：2026-12-14。调研员：researcher。只用公开资料；没有下载、反编译或逆向任何 App。

## 0. 调研局限（先读）

- 容器网络白名单只放行了 GitHub，**无法直接打开** typeless.com、apps.apple.com、producthunt.com、YouTube、各评测博客和 Wispr Flow / Superwhisper 官方文档。以下 Typeless 内容主要来自搜索引擎返回的官方帮助中心**摘要**与第三方评测**摘要**，没有逐页读到原文。
- 搜索没有返回任何 YouTube 视频的标题、字幕或章节信息。所有「视觉」细节（浮层位置、尺寸、波形、音效、配色、字体）**均未核实**。建议由用户在 Mac 上装一次 Typeless（或看官网截图）补这一块。
- 搜索结果里有一篇对 Typeless 早期版本做逆向分析的文章。按任务规则**没有采用**其中任何内容。
- 搜索结果中的 GitHub 仿品（gaojunbin/Typeless、OpenTypeless、Flowtype 等）不是 Typeless 本身，只作为「同类做法」旁证，已明确标注。

## Part A：Typeless macOS UI 与交互

### A1. 整体结构（窗口、侧栏、菜单栏）

| 项 | 结论 | 来源 |
|---|---|---|
| 主窗口 | 桌面 App 有主窗口；设置入口是主窗口**左下角**的设置图标 | https://www.typeless.com/help/quickstart/settings （搜索摘要） |
| 页面 | 帮助中心提到 History（历史）和 Dictionary（词典）两个页面；完整侧栏条目**未核实** | https://www.typeless.com/help/quickstart/history-and-dictionary （搜索摘要） |
| 菜单栏图标的角色 | **未核实** | – |
| 平台 | Mac（Apple 芯片与 Intel）、Windows、Linux、iPhone、Android；App Store 上那条是 iPhone 键盘 | https://www.laxis.com/blog/typeless-review/ ；https://apps.apple.com/app/id6749257650 （均为搜索摘要） |
| 更新日志 | 官方有 macOS 发布说明，最早到 2025 年 8 月 beta | https://www.typeless.com/help/release-notes/macos |

### A2. 录音浮层（浮动条）

- 位置、尺寸、波形样式、动画、音效：**全部未核实**（官方页面和评测摘要都没有给出）。
- 已知的交互状态（来自官方帮助的摘要）：
  - 按住快捷键说话，松开结束；默认键 Mac 为 `fn`。来源：https://www.typeless.com/help/quickstart/first-dictation
  - 该页提到：按 `Esc` 后，Typeless 会继续监听，直到再次按快捷键才停止（原话含义待核实，摘要里语义不完整）。**未核实**，且与「Esc 取消」的常见做法不同，需用户在真机确认。
  - 单次听写上限 9 分钟，8 分钟起倒计时，超限时已说内容会存入历史。来源：搜索摘要（第三方评测，具体 URL 未在摘要中给出，**未核实**）。
  - 出错态：麦克风不可用时会显示「Microphone unavailable」类提示；设置里 Audio → Microphone 旁有一条**蓝色电平条**，随声音动，用来确认麦克风正常。来源：https://www.typeless.com/help/troubleshooting/microphone-unavailable
- 状态机（待机、聆听、处理、完成、取消）在公开资料中**没有完整描述**，未核实。
- 同类做法旁证（**不是 Typeless**）：开源仿品普遍是屏幕底部居中的深色胶囊、实时电平波形、按 Esc 取消。来源：https://github.com/1998x-stack/voice-input ；https://github.com/yashgo0018/flowtype

### A3. 首次引导与权限

来源：https://www.typeless.com/help/installation-and-setup （搜索摘要）

1. 从官网下载 dmg，拖进「应用程序」。
2. 登录（Google、Apple 或邮箱，来自第三方评测摘要 https://parrotnotes.app/blog/typeless-review ，**未核实**官方细节）。
3. 需要两项系统权限：**辅助功能**（把文字写入当前输入框）和**麦克风**。
4. 辅助功能：App 内弹窗点 Allow；若不弹，手动到「系统设置 → 隐私与安全性 → 辅助功能」，列表里没有就用 + 号从应用程序里添加。
5. 麦克风：在 App 内提示和系统弹窗里都点允许；手动路径是「隐私与安全性 → 麦克风」；没出现就回 App 重试以触发系统弹窗。
6. 有麦克风测试步骤，可切换设备。

要点：官方只列了**辅助功能 + 麦克风**两项，**没有提到「输入监控」**。是否真的不需要输入监控（fn 键全局监听通常需要）**未核实**。第三方指南 https://suprflow.app/guides/typeless-not-working 也只提到这两项。

### A4. 设置

| 项 | 结论 | 来源 |
|---|---|---|
| 快捷键 | 设置里「Keyboard shortcuts」下有 Dictate（听写）、Translate（翻译）、Ask anything（问任何事）三项；点当前快捷键后直接按新键即可改；每项有「Add another」可以加第二组（给外接键盘）。默认：听写 `fn`；翻译 `fn + ⇧`；Ask anything 为 `fn + Space` 或右 Option + Space | https://www.typeless.com/help/quickstart/settings ；https://www.typeless.com/help/release-notes/macos/translation-mode ；https://www.laxis.com/blog/typeless-review/ |
| 麦克风 | Settings → Audio → Microphone，选设备，旁有电平条 | https://www.typeless.com/help/troubleshooting/microphone-unavailable |
| 语言 | 自动识别，中途可混说多语言；没有看到手动语言设置 | https://www.typeless.com/help/quickstart/key-features （搜索摘要） |
| 模式 | 按当前 App 自动调整语气（邮件、聊天、客服）；是否有用户可编辑的「模式」或按 App 手动覆盖：**未核实**（摘要说没有看到） | 同上 |
| 词典 | 手动添加人名、缩写、专业词，支持 CSV 导入；改正一个词后会**自动加入**「Auto-added」页签，手动词条在另一个页签；2025 年 12 月（v0.8.0）改版，增加搜索 | https://www.typeless.com/help/quickstart/history-and-dictionary ；https://www.typeless.com/help/release-notes/macos |

### A5. 历史与统计

- 历史：能回看过去的听写和对 Typeless 的请求；「Keep history」可设保留时长（永久到 24 小时或不保留），数据存在本机。来源：https://www.typeless.com/help/quickstart/history-and-dictionary
- Pro 的 Cloud Sync 会把历史文本放到云端，关闭前一直保留。来源：https://www.getvoibe.com/resources/typeless-review/ （搜索摘要，竞品站，倾向性需注意）
- 统计页（字数、节省时间等）：**未核实**，搜索没有任何结果。

### A6. 视觉语言

深浅色、字体、强调色、图标、品牌识别：**全部未核实**，没有可用的公开文字描述。需要看官网截图或实机。

### A7. 值得借鉴的微交互与已知抱怨

可借鉴（有来源的）：
- 快捷键设置用「点一下，直接按新键」录入，并给每项「再加一组」。来源见 A4。
- 麦克风设置旁放实时电平条，一眼确认选对设备。来源见 A2。
- 纠正一个词后自动加入词典，并分「自动 / 手动」两个页签。来源见 A4。
- 历史保留时长可选到「不保留」。来源见 A5。
- 权限引导：App 内先弹，失败再给系统设置手动路径和「+ 号添加」兜底。来源见 A3。
- 超长录音提前倒计时、超限也不丢话。来源见 A2（未核实）。

已知抱怨（均为第三方，**来源互相不完全一致**）：
- 改写过度，像总结而不是转写（App Store 三星评论转述）。来源：https://www.laxis.com/blog/typeless-review/
- 隐私：营销说本地，但有评测称音频走云端处理。这类说法多来自竞品站点，需谨慎。来源：https://www.getvoibe.com/resources/typeless-review/ ；https://spokenly.app/blog/typeless-review
- 价格数字各站不一致（免费 4000 / 8000 词每周；Pro 24.99 / 30 美元每月），以官网为准，**未核实**。
- Trustpilot 约 2.6 星（单一评测转述，**未核实**）：https://ca.trustpilot.com/review/typeless.now

### A8. 与 Wispr Flow、Superwhisper 的简要对照

| 点 | Typeless | Wispr Flow | Superwhisper |
|---|---|---|---|
| 主窗口 | 有，设置在左下角；History、Dictionary 页 | 称为 Hub，侧栏有 Home、Dictionary、Snippets、Style、Scratchpad，底部 Settings 与 Help；Home 有设置提示卡、统计、按日期分组的历史 | 主窗口可缩成 mini 窗口 |
| 浮层 | 未核实 | Flow Bar，默认在屏幕底部；点击或双击 PTT 键开始；近期更新可移动 | 录音窗口三选一：Classic、Mini、None；mini 可常驻为小指示器，悬停展开控制面板，录音时悬停出现停止按钮，右键有菜单 |
| 快捷键 | fn 按住；fn+⇧ 翻译 | PTT 默认 fn；免提默认 fn+Space；启动后半秒内再按会**取消**而非粘贴；Esc 取消 | 切换录音默认 ⌥Space；另有 Push to Talk、Change mode、Cancel、Send |
| 音效 | 未核实 | 未核实 | 开始与结束音效：Simple、Classic、Off（另一页还列 Mechanical），可调音量，可试听；「录音时声音」可按模式设置 |
| 引导 | 辅助功能 + 麦克风 | 选快捷键与 PTT 或免提，开到 Hub 结束；辅助功能是摩擦点，浮动指引可能不出现 | 未核实 |
| 词典 | 手动 + 自动加入 | 自动加入已纠正拼写，可批量导入 | 未核实 |
| 外观 | 未核实 | 未核实 | Theme：Auto、Light、Dark |

来源：Wispr Flow：https://docs.wisprflow.ai/articles/6391241694-Use-Flow-hands-free ；https://docs.wisprflow.ai/articles/6409258247-starting-your-first-dictation ；https://docs.wisprflow.ai/articles/5096240724-navigating-the-wispr-flow-app-desktop-ios-and-android ；https://docs.wisprflow.ai/articles/3152211871-setup-guide ；https://www.digitaltrends.com/computing/wispr-flow-asked-its-haters-what-was-wrong-and-more-than-700-people-answered/ 。Superwhisper：https://superwhisper.com/docs/get-started/interface-rec-window ；https://superwhisper.com/docs/get-started/settings-sound ；https://superwhisper.com/docs/get-started/settings-overview 。以上均为搜索摘要，没有读到原文。分歧：一份第三方文档称 Wispr Flow 条在底部居中，Digital Trends 称现可移动，官方帮助更可信。

## Part B：开源组件核实表

核实方式：GitHub releases.atom（带年份）、raw Package.swift、仓库主页，抓取日 2026-12-14。许可证列来自仓库页面「MIT license」链接，未逐个打开 LICENSE 全文。

| 组件 | 最新版本 | 许可证 | 最近发布 | 最低 macOS | 适配与风险 |
|---|---|---|---|---|---|
| KeyboardShortcuts（sindresorhus） | 3.1.0 | MIT | 2026-09-11 | 10.15（Package.swift 与 README） | 适配：录入快捷键的 SwiftUI Recorder，带冲突检测。风险：只管「修饰键+普通键」组合；**纯 fn 键或单修饰键触发**（Typeless 默认就是 fn）它不支持，需要自己用 CGEventTap 或 NSEvent 全局监听实现（该限制来自我对库的了解，**未核实**）。swift-tools 6.2，需要较新的 Xcode |
| Settings（sindresorhus） | 3.1.2 | MIT | 2025-11-10 | 10.13；SwiftUI 面板需 10.15 | 适配：标准偏好设置窗口，SwiftUI 面板。风险：我们要的是带侧栏的主窗口，设置只是其中一页，用 SwiftUI 自带 `Settings` scene 或自写更灵活；该库近一年只有一个小修复，更新慢 |
| LaunchAtLogin-Modern | 1.1.0 | MIT | 2023-12-21 | 13 | 适配：一个 `LaunchAtLogin.Toggle`。风险：仓库很小（约 5 个提交）、两年无发布；它本质是 `SMAppService` 的薄封装（封装关系**未核实**），自己写十行即可，可不引入 |
| Sparkle | 2.11.0（稳定版） | 页面未显示，我认为是 MIT 加少量内置第三方许可，**未核实** | 2026-12-13 | 12.0（2.x） | 适配：自动更新事实标准，SwiftPM 可用，支持沙盒。风险：需要自备 HTTPS appcast 服务器和 EdDSA 签名密钥；非沙盒分发才省事。活跃度很高 |
| GRDB.swift（groue） | 7.12.1 | MIT | 2026-11-30 | 10.15（Package.swift） | 适配：SQLite 历史库，带观察（SwiftUI 实时刷新）。风险：要求 Swift 6.1 / Xcode 16.3 以上；活跃 |
| sherpa-onnx | 2.0.4 | Apache-2.0 | 2026-12-12 | 10.15（Package.swift） | 见下 |
| 备选：HotKey（soffes） | 0.2.1（README 示例） | MIT | 页面未显示 | 未标明 | 只支持组合键全局热键，库偏小，活跃度**未核实**；比 KeyboardShortcuts 轻，但没有录入控件 |
| 备选：系统 `SMAppService` | 系统自带 | – | – | 13 | 取代 LaunchAtLogin-Modern，零依赖 |

来源：
- KeyboardShortcuts：https://github.com/sindresorhus/KeyboardShortcuts ；https://github.com/sindresorhus/KeyboardShortcuts/releases.atom ；https://raw.githubusercontent.com/sindresorhus/KeyboardShortcuts/main/Package.swift
- Settings：https://github.com/sindresorhus/Settings ；https://github.com/sindresorhus/Settings/releases.atom ；https://raw.githubusercontent.com/sindresorhus/Settings/main/Package.swift
- LaunchAtLogin-Modern：https://github.com/sindresorhus/LaunchAtLogin-Modern ；https://github.com/sindresorhus/LaunchAtLogin-Modern/releases.atom ；https://raw.githubusercontent.com/sindresorhus/LaunchAtLogin-Modern/main/Package.swift
- Sparkle：https://github.com/sparkle-project/Sparkle ；https://github.com/sparkle-project/Sparkle/releases.atom ；https://github.com/sparkle-project/Sparkle/releases
- GRDB：https://github.com/groue/GRDB.swift ；https://github.com/groue/GRDB.swift/releases.atom ；https://raw.githubusercontent.com/groue/GRDB.swift/master/Package.swift
- HotKey：https://github.com/soffes/HotKey

### sherpa-onnx 在 macOS App 中怎么用

- 仓库根目录有 `Package.swift`：macOS 10.15+，iOS 15+，swift-tools 5.9。产品 `sherpa-onnx` 是静态 xcframework（默认），`sherpa-onnx-shared` 是动态版。
- 二进制是 GitHub release `xcframework` 标签下的 `sherpa-onnx-v2.0.4-macos-static.xcframework.zip`（和 shared、iOS 对应文件），带 SHA-256 校验。依赖 `onnxruntime-libs` 精确锁在 1.28.2。
- Swift 封装是 `swift-api-examples/SherpaOnnx.swift`（加桥接头文件）。Swift 示例涵盖 SenseVoice、Whisper、Qwen3 等识别模型，以及 VAD、标点、说话人等。
- 结论：**SPM 直接依赖是官方支持的首选路线**，不需要自己跑构建脚本；xcframework 也是 SPM 背后的实际载体。自建要用仓库里的 `build-macos.sh` 等脚本，只在需要裁剪时才用。
- 风险：SPM 解析时要下载 GitHub release 上的大 zip；固定 onnxruntime 版本，与别的依赖冲突时较难处理；当前版本是否能直接在 Xcode 中干净构建，**未在 macOS 上验证**。
- 来源：https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/master/Package.swift ；https://github.com/k2-fsa/sherpa-onnx ；https://github.com/k2-fsa/sherpa-onnx/tree/master/swift-api-examples ；https://github.com/k2-fsa/sherpa-onnx/releases.atom

### 要避免复制代码的 GPL 项目

- **VoiceInk（Beingpax/VoiceInk）：GPL-3.0**，仓库还写明不接受 PR，要求 macOS 15。它的功能与我们高度重叠（按应用切换模式、词典、推送说话），只能看公开描述找思路，**不要复制代码**。来源：https://github.com/Beingpax/VoiceInk
- 仿 Typeless 的各个小仓库（gaojunbin/Typeless、OpenTypeless、platx-ai/Talk、Flowtype 等）许可证**均未核实**，同样不要复制。

## 对 Distill 的设计建议

- 浮层、配色、字体、统计页在公开资料里查不到。设计阶段不要假设 Typeless 的细节，直接按 `docs/handoff.md` 的品牌色自行设计；视觉对标需要用户提供官网截图或实机观察。
- 录音交互按「按住说话、松开结束」做默认；取消键用 Esc 并明确写进状态机。Typeless 帮助里 Esc 的行为描述含糊，Wispr Flow 的「半秒内再按即取消」是个好的防误触参考。
- 快捷键默认用 fn（对标 Typeless 与 Wispr Flow）。KeyboardShortcuts 不覆盖纯 fn，需自己做全局监听；监听 fn 很可能需要「输入监控」权限，要在引导里单独处理（官方 Typeless 只列了辅助功能和麦克风，是否真的不需要输入监控未核实）。
- 引导流程分三步：辅助功能、麦克风、输入监控，每步先应用内弹窗，失败再给「系统设置路径 + 打开按钮」兜底；Wispr Flow 的浮动指引在辅助功能这一步失灵是前车之鉴，要留手动路径。
- 设置页参考 Typeless 的快捷键录入方式（点一下直接按键、可加第二组），并在麦克风选项旁放实时电平条。
- 词典做成「自动加入」与「手动」两个页签，并支持 CSV 导入；用户改正一个词即自动入库，对中文同音词尤其有用。
- 历史页提供保留时长（含「不保留」），并保持「先存历史再处理」的红线；超长录音提前倒计时、超限也不丢话。
- 主窗口侧栏按已确认方案（首页、历史、词典、整理模式、设置）做；可借 Wispr Flow 的 Home：设置提示卡 + 统计 + 按日期分组的历史。
- 依赖选型：Sparkle（更新）、GRDB（历史库）、sherpa-onnx（SPM 引入静态 xcframework）直接用；LaunchAtLogin-Modern 用系统 `SMAppService` 代替；Settings 库可不用，用 SwiftUI 自带窗口；KeyboardShortcuts 只用于「可录入的组合键」类设置。
- 许可证红线：VoiceInk 是 GPL-3.0，只看公开描述，不读源码、不复制；写入 `docs/design.md` 的依赖清单时注明每项的许可证与核实日期。
