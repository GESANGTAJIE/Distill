# 0006 — 原生 App M2：最小闭环

- 日期：2026-12-15
- 设计 / 评审：Opus
- 状态：完成（2026-12-15 用户确认 M-40 至 M-58 全部通过）
- 上级计划：`0004-mac-app.md` 的 M2；接入要求见 `0005-mac-core.md` 末尾

## 背景与目标

M1 已把状态机、流水线、历史移植进 `DistillCore`，但没有接上真实的麦克风、快捷键、粘贴和界面。M2 把它们接上，做出一个只在菜单栏里的 App。

**完成的定义**：用户退出 Python 版，只用这个 App 说话、整理、发送，`docs/mac-checklist.md` 的 M2 用例全部通过。

不在本计划内：主窗口和设置页（M3）、首次引导和模型下载（M4）、正式图标和登录时打开（M5）。

## 设计

### M2 的取舍（相对完整设计）

| 项 | M2 的做法 | 之后 |
|---|---|---|
| 窗口 | 只有菜单栏图标，没有程序坞图标和主窗口 | M3 加主窗口 |
| 设置 | 第一次打开时从 `config.toml` 导入（M1 已实现）；菜单里能改整理模式、自动发送、快捷键方式、麦克风 | M3 设置页 |
| 浮层的「查看」 | 不显示。文字从菜单「最近记录」点一下复制 | M3 打开历史页 |
| 浮层的「查麦克风」 | 打开系统设置的声音输入页 | M3 打开自己的设置页 |
| 权限 | 启动时检查辅助功能；没有就弹系统授权并在菜单里给入口，授权后**不用重启**（每 2 秒重试创建快捷键监听）。麦克风在第一次录音时申请。通知在第一次启动时申请 | M4 引导 |
| 模型 | 用 Python 版已下载的 `models/`。找不到时菜单写明原因 | M4 下载 |
| 指定的麦克风不在 | 用系统默认麦克风，开头 2 秒显示的名字能看出来。Python 版会报错不录 | — |
| 和 Python 版同时运行 | 启动时检查，发现就发通知并在菜单顶部提示「Python 版还在运行，会重复录音」 | — |

### 模块

`DistillKit` 新增目标 **`DistillSystem`**：凡是调用系统接口、又有值得测的先后顺序的部分都放这里，通过可替换的小接口在 `swift test` 里用假对象测。App 目标只剩界面和组装。

| 位置 | 文件 | 内容 |
|---|---|---|
| `DistillCore` | `KeyTracker.swift` | 移植 `macos/keys.py`：触发键表、按键去重、组合键判断。纯逻辑 |
| `DistillCore` | `DeviceChoice.swift` | 按设置里的名字（包含、不分大小写）选麦克风，找不到用默认 |
| `DistillCore` | `OverlayContent.swift` | 由状态机的状态、录音时长和设置算出浮层该显示什么（图形、文字、时间、按钮）。对照 `docs/mac-app/design.md` §3 逐行测试 |
| `DistillSystem` | `AudioDevices.swift` | CoreAudio 列出输入设备、默认设备、是否虚拟设备 |
| `DistillSystem` | `Microphone.swift` | 实现 `MicRecorder`。音频输入经 `AudioInputFactory` 接口打开，真实实现是 `AVAudioEngine`，测试用假输入 |
| `DistillSystem` | `Focus.swift` | 前台 App、焦点元素快照（AX，带 0.4 秒超时）、安全输入状态。不读任何文字 |
| `DistillSystem` | `Delivery.swift` | 实现 `TextDelivery`。剪贴板和合成按键经 `Pasteboard`、`KeyPoster` 接口，测试用假对象 |
| `DistillSystem` | `Hotkey.swift` | `CGEventTap` 装在主线程的 run loop 上，把按键交给 `KeyTracker`，再交给状态机 |
| `DistillSystem` | `Feedback.swift` | 三个木琴音（预加载，音量 0.7）；系统通知 |
| `DistillSystem` | `SystemChecks.swift` | 辅助功能、麦克风权限，打开系统设置的各个页面，检查 Python 版是否在运行 |
| `DistillSpeech` | `SenseVoiceTranscriber.swift` | 实现 Core 的 `Transcriber`；语言、线程数变了才重新加载；模型文件损坏时抛错而不是崩溃（直接调用 C 接口检查空指针）；错误实现 `LocalizedError` |
| App | `DistillApp.swift` `AppModel.swift` `MenuContent.swift` | 菜单栏 App；`AppModel` 持有所有系统对象，与进程同寿命 |
| App | `Overlay/` | `NSPanel`（不抢焦点）+ SwiftUI 胶囊，几何与动效照 `docs/mac-app/overlay.js` |
| App | `Assets.xcassets`、`Resources/Sounds/` | 用到的 Phosphor 图标（附 MIT 许可）；三个提示音，与 `docs/mac-app/sounds/` 逐字节相同（闸门检查） |

M0 的验证窗口和 `*Lab.swift` 删除，有用的部分已经搬进 `DistillSystem`。`mac/Tools/` 保留。

### 必须遵守的实现要求

来自 M0 的崩溃和 M1 的评审，评审时逐条核对：

1. 交给系统、会在其他线程回调的闭包一律 `@Sendable`（录音回调、通知回调）。M0 的录音崩溃就是这个原因。
2. 快捷键、录音、浮层的持有者是 `AppModel`，与 App 同寿命，不挂在任何窗口或视图上。
3. 麦克风：打开设备不占主线程；`cancel()` 让挂起的 `start()` 尽快结束，晚到的旧启动不碰新录音；`stop()` 立即返回；`elapsed` 是打开以来的真实时间。
4. 换麦克风（N2）：旧设备继续录，新设备送来第一段声音后才停旧设备；新设备 10 秒内没有声音就放弃并抛错，旧设备照常录。不同采样率的片段在 `stop()` 时统一重采样到 16 kHz。
5. 送达：照 `docs/design.md` §10 paste.py 的顺序，加上 N4（用 Core 的 `planDelivery`）。按发送键前检查任务是否已取消。合成按键带标记 `0x44535431` 并显式设置 flags。只在剪贴板没被别人改过时恢复。
6. 快捷键：系统停用监听时立即重新启用；停用时触发键是按下状态，就补一个松开。只在状态机非空闲时吞掉 Esc（连同对应的抬起）。传给状态机的时间与 `systemUptime` 同一时钟。
7. 重采样、识别、整理都不在主线程。
8. 除了 `LLMClient.swift`，任何文件不发网络请求。
9. 测试不读写真实的 `~/Library/Application Support/Distill` 和 App 的 UserDefaults。

### 风险（真机验证时重点看）

| 风险 | 应对 |
|---|---|
| 系统处于安全输入时，快捷键可能收不到 | 浮层的 × ✓ 照常可用；记录现象 |
| 从浮层弹出的麦克风菜单抢走焦点 | 若抢焦点，改为浮层内列出设备 |
| 不抢焦点的浮层收不到鼠标悬停 | 用 `.activeAlways` 的跟踪区域 |
| 启动慢的麦克风（M0 的 S7 未测完） | 用例 M-46 |

## 任务与归属

按顺序执行，不并行（都要改 `Package.swift` 并在同一个包里跑测试）。

| 批次 | 内容 | 执行 | 状态 |
|---|---|---|---|
| A | Core 的 `KeyTracker` `DeviceChoice`；`DistillSystem` 全部；`DistillSpeech` 改造。带测试 | implementer（Sonnet） | 完成，评审 PASS（1 处并入 B） |
| B | Core 的 `OverlayContent`；App 外壳、菜单、浮层、图标、声音；删除验证窗口 | implementer（Sonnet） | 完成，评审 PASS |
| C | 评审，独立跑闸门，编译 Release 版 | Opus | 完成 |
| D | 真机验证（M-40 至 M-58） | 用户 | 完成，全部通过 |
| E | 台账、日志、提交推送 | chore（Haiku） | 完成 |

## 验收标准

1. `scripts/check.sh`、`scripts/check-mac.sh` 全绿，新增逻辑都有测试：`KeyTracker`（搬 `tests/test_keys.py` 的用例）、`DeviceChoice`、`OverlayContent`（§3 表逐行）、`Microphone`（上面第 3、4 条逐项）、`Delivery`（第 5 条逐项）。
2. 架构测试：`DistillCore` 仍不引用 AppKit / SwiftUI；`URLSession` 仍只在 `LLMClient.swift`；提示音与 `docs/mac-app/sounds/` 一致。
3. App 只出现在菜单栏，没有任何窗口时快捷键照常可用。
4. `docs/mac-checklist.md` 的 M2 用例全部通过（用户确认后才标 `verified`）。

## 测试计划

- 自动：见验收标准 1、2。
- 真机：新增 M-40 起的用例，覆盖日常流程、取消与恢复、换麦克风、无声、终端、密码框、窗口切换、Ollama 未启动、浮层不抢焦点、安全输入、减弱动态效果、中途退出。

## 评审

### 批次 A（2026-12-15，Opus）：PASS

- 麦克风的取消、晚到的启动、换设备、超时、换设备中途结束，送达的顺序、取消后不按发送键、剪贴板恢复条件，都有对应测试。
- 识别改用 C 接口后重跑 M0 的对比：官方 5 条、用户 16 条，与 Python 逐段解码 21/21 逐字一致，耗时 0.92 倍，与 M0 相同。
- `CGEvent.timestamp` 在本机是 mach 时钟单位、合成事件为 0，所以快捷键在回调里取 `systemUptime`。
- 换设备的重采样提前到切换时在后台做，`stop()` 只拼接，避免主线程重采样。认可。
- 需改（并入批次 B）：设备名先精确匹配再包含匹配，否则「AirPods」可能选到「AirPods Pro」。
- 真机看：系统更换默认输入或拔掉设备时引擎会自己停，已录部分保留，之后显示无声提示，可当场换设备；合成按键的按下和抬起之间没有间隔（Python 版有 10 毫秒），粘贴丢字时先查这里。

### 批次 B 与 C（2026-12-15，Opus）：PASS，待真机验证

- 组装：`AppModel` 由 `DistillApp` 创建一次，持有快捷键、麦克风、浮层；历史库打不开时换成总是失败的历史，提示里就不会说「在历史里」；检查 Python 版放在后台线程；只在非空闲时持有防 App Nap 的活动。符合计划。
- 浮层：面板外框与胶囊同大小，透明处不挡点击；悬停用 `.activeAlways` 跟踪区域；动画数学放进 Core 的 `OverlayMotion` 并有测试（计划外新增，认可：App 目标没有测试）。
- 独立复跑：`scripts/check.sh` 388 通过、1 跳过；`scripts/check-mac.sh` 全绿（swift test 293 个）。只有 `LLMClient.swift` 发请求；`Polisher.swift` 里只有本机地址常量（自动探测本地大模型，与 Python 相同）。
- Release 版：证书签名，designated requirement 与 M0 相同，辅助功能授权应当保留；`LSUIElement` 为真；三个提示音和图标许可已打包。
- 启动冒烟测试（Opus 打开约 10 秒后关闭）：进程正常，空闲 CPU 0%，没有错误日志和崩溃报告；设置已从 `config.toml` 导入；历史库先备份为 `history-before-app.db`，版本号 1，16 条记录都在。
- 与设计不同、待用户看过再定：浮层没有阴影（面板与胶囊同大小，阴影会被裁掉）；完成时的勾照原型 CSS 延迟 0.2 秒出现；菜单不显示导入设置时的警告（用户的配置导入 0 条警告）；「最近记录」点了直接复制，没有提示。
- 记入 M5：常驻内存约 620 MB，主要是语音模型和 onnxruntime；浮层只出现在主屏，多屏时不跟随目标 App 所在的屏幕。

### 批次 D：真机验证（2026-12-15）：PASS

- 用户确认 M-40 至 M-58 全部通过。M-41、M-44、M-48、M-49、M-50、M-51、M-54 另有诊断记录或历史记录可对照，其余以用户确认为准。
- 期间发现的可靠性问题按类修复，见计划 0007。
