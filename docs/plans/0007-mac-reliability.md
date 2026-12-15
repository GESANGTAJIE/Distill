# 0007 — 原生 App 可靠性与可观测性

- 日期：2026-12-15
- 设计 / 评审：Opus
- 状态：第一批完成，等真机验证（用户 2026-12-15 选方案 A，并运行了 `brew services start ollama`）
- 依据：`docs/mac-app/failure-modes.md`

## 背景与目标

M2 真机测试中发现四个问题，它们各自代表一类缺口：

| 现象 | 根因 | 代表的一类缺口 |
|---|---|---|
| 浮层只显示中间几个字 | 宽度取值写成「后到者覆盖」 | 界面状态只能靠真录音看到 |
| 整理「不到位」 | Ollama 没在运行，9 次里 8 次退回粘贴原文 | 依赖不可用时不提前说，退回时不显眼 |
| 在 Claude 里「没听到声音」 | 音频引擎启动 32 毫秒后因配置变化自己停了；诱因是对默认麦克风也重新指定了设备 | 系统组件启动后自己失效，没有看门狗；「没数据」和「声音小」混为一谈 |
| 鼠标经过浮层就抛异常 | 悬停回调按名字调用，名字写错 | 编译器查不到的写法 |

而且这四个问题定位时，日志里的错误原因都是 `<private>`，没声音的录音不留任何记录。只能靠临时写监测程序复现。

目标：按类修，而不是按现象修。真机上已经出现的问题和能让它们更早暴露的手段放在第一批；预判到但还没出现的放在第二批。

## 设计

### 第一批（继续 M2 真机验证之前完成）

**R1 麦克风看门狗**（Core `Dictation.swift` 的协议与处理、`OverlayContent.swift`、`Notice.swift`；System `Microphone.swift`）
- 选中的是系统默认设备时（设置为空，或名字匹配到的正是默认设备），传给工厂的设备是 nil，不再指定设备。这次的诱因由此避开。
- 看门狗在 Microphone 内部，录音期间运行。以下三种情况都在同一设备上重开，沿用换设备的机制，已录部分保留：
  - 打开后 2 秒内没有收到第一块数据；
  - 数据中断超过 1 秒；
  - 收到 `AVAudioEngineConfigurationChange`：先在原地重启同一个引擎（最多 3 次，硬件格式没变时才行），不行再重开。
- 蓝牙麦克风启动慢，前两个时限和重开的等待都放宽到 5 秒。
- 重开成功以收到数据为准，不要求有声音：静音的麦克风应显示「没听到声音」，不能误报成「停止工作」。
- 跟随系统默认设备时，重开要重新取当前的默认设备（录音中可能连上了 AirPods）。
- 不打断用户正在进行的手动切换。旧输入自己恢复了，就不再算失败。
- 重开 2 次仍没有数据，就停止尝试。
- 约定（Core 协议 `MicRecorder` 新增两个只读属性）：
```swift
public enum InputHealth: Sendable, Equatable {
    case receiving   // data is arriving
    case reopening   // no data; reopening the same device
    case stopped     // gave up after 2 reopens
}
public struct InputStats: Sendable, Equatable, Codable {
    public var deviceName: String
    public var transport: String          // builtIn, bluetooth, usb, virtual, aggregate, other
    public var isSystemDefault: Bool
    public var sampleRate: Int
    public var firstBufferDelay: Double?  // seconds; nil if no data ever came
    public var bufferCount: Int
    public var reopenCount: Int
    public var engineRestarts: Int
}
var health: InputHealth { get }
var stats: InputStats { get }
```
- Dictation 在每次刷新时读 `health`：
  - `.reopening`：浮层显示「麦克风没反应，正在重开」。
  - `.stopped`：结束录音。已录部分够长且有信号，照常处理，并发通知「麦克风中途停止工作，只录到前 m:ss」；不够就显示新提示 `.microphoneStopped`「麦克风停止工作，没有发送」。
- 规格见 `docs/mac-app/design.md` §3 新增的两行和「两种没声音」一段。

**R2 大模型健康检查**（Core 新增 `LLMHealth.swift`，复用 `LLMClient.listModels`，因为网络请求只允许在 `LLMClient.swift` 里；App 的 `AppModel`）
- 检查时机：启动时、打开菜单时、每次开始录音时。检查在后台进行，不阻塞录音。
- 已知有问题且没在录音时，每 10 秒重查一次，恢复后提示自动消失；没有问题时不轮询。
- 服务只是反应慢（超时）不算没开，保留上一次的状态。
- 检查内容：当前配置的服务连得上；整理时实际会用的模型存在。如果按设置会自动选模型，那么能选到就算正常。
- 状态分三种：可用、连不上、找不到模型。连不上又分两种情况：Homebrew 装的 Ollama 和其他。
- 结果会影响三处：
  - 菜单栏图标和问题行（R4）；
  - 录音时浮层的文字；
  - 整理失败的提示：原因是连不上时，改为「大模型没开，…」。
- 方案 A：Distill 不启动 Ollama。问题行点一下复制 `brew services start ollama`；装的是 Ollama App 时改为打开它。

**R3 浮层悬停**（`App/Overlay/OverlayPanel.swift`）
- 删掉按名字调用的 `HoverTracker`，改为在宿主视图里 `override mouseEntered/mouseExited`，由编译器检查。

**R4 菜单栏状态**（`App/DistillApp.swift`、`App/MenuContent.swift`）
- 菜单栏图标有「正常」和「有问题」两种样子。
- 问题来源包括：辅助功能权限、麦克风权限、语音模型、大模型、Python 版在运行、历史库。
- 菜单第一行显示最重要的一条问题和对应的办法。

**R5 诊断信息**（Core 新增 `Diagnostics.swift`：记录类型和 `DiagnosticsSink` 协议；System 新增写入器；Dictation 在每次录音的每个结束路径各写一条）
- 文件：`~/Library/Application Support/Distill/logs/diagnostics.jsonl`，超过 1 MB 时改名为 `.1`，再写新文件。
- 字段：
  - 时间、目标 App 的 bundle ID、整理模式；
  - 结果：发送、粘贴、复制、取消、太短、没信号、麦克风停止、没识别到内容、背景声、识别出错、送达失败等；
  - `InputStats`；
  - 录到的秒数、峰值、平均音量（dBFS）；
  - 识别、整理、送达的耗时；
  - 大模型健康状态、退回原文的原因（错误描述）、送达方式。
- **不写任何说话内容**：没有原文、整理稿，也没有从中摘取的片段。测试方法：让假识别和假大模型返回一个哨兵字符串（包括在错误描述里），断言诊断文件里找不到它。
- 设备名只写进本机的这个文件，不进系统日志。
- 系统日志：错误描述、耗时、状态标为公开；说话内容和设备名保持私有。
- 菜单「诊断 → 复制诊断信息」：复制 App 版本、当前健康状态和最近 20 条诊断。

**R6 浮层演示**（`App/Overlay/OverlayController.swift`、`MenuContent.swift`）
- 「诊断」子菜单里加「浮层演示」：用假电平依次播放 `OverlayContent` 的所有状态，每个状态停 2 秒。
- 用参数 `--overlay-demo 目录` 启动时只播放演示，并把每个状态存成 PNG。不监听快捷键，不录音，不读写真实数据。
- 以后改浮层，先用它自己看一遍，再交给用户真机测试。

### 第二批（预判到但还没出现，列入 M5 前完成）

- 合盖、睡眠时正在录音：结束录音，照常处理已录部分。
- 录音中崩溃或被强制退出：录音同步写临时文件，下次启动存入历史。这是红线「永不丢话」要求的，Python 版也有同样的问题。
- 选中虚拟设备时，浮层注明「虚拟设备」。
- 语音模型缺失或损坏时，开始录音前就提示，不等说完才失败。
- 浮层跟随鼠标所在的屏幕。

### 契约与文档

- 先改 `docs/mac-app/design.md` §3：新增「麦克风停止工作」状态和「大模型没开」的副标题；菜单增加问题行和「诊断」子菜单；菜单栏图标两种样式。
- `docs/design.md` §17 的 N 契约不变。看门狗重开发生在录音状态内部，不新增状态。
- `docs/mac-checklist.md` 新增用例 M-59 起。

## 用户决定

- 2026-12-15：Ollama 选方案 A。由 Homebrew 服务开机自动运行，Distill 只负责检测和提示，不管理 Ollama 的启动和退出。

## 任务与归属

| 任务 | 内容 | 执行（模型） | 状态 |
|---|---|---|---|
| T0 | 提交已完成的浮层宽度修复 | chore（Haiku） | 完成 |
| T1 | 改 `docs/mac-app/design.md` §3、§4（菜单栏状态） | Opus | 完成 |
| T2 | R1 麦克风看门狗（Core 协议与 Dictation 处理、浮层文字、`Microphone.swift`，及测试） | implementer（Sonnet） | 完成，评审 PASS（待真机验证） |
| T3 | R2–R6（`LLMHealth`、诊断、`AppModel`、菜单、浮层悬停与演示） | implementer（Sonnet） | 完成，评审 PASS（待真机验证） |
| T4 | 评审、真机前自查（浮层演示截图、诊断文件抽查） | Opus | 完成 |
| T5 | 台账、日志、提交推送 | chore（Haiku） | 完成 |

T2 和 T3 都要改 `Dictation.swift` 和 `OverlayContent.swift`，所以**依次执行**：T2 完成并通过闸门后，再开始 T3。

## 验收标准

1. 用假音频输入测试看门狗：
   - 启动后不给数据：0.5–1 秒内重开，已录部分保留。
   - 重开后恢复：录音正常完成。
   - 连续 2 次失败：结束并提示「麦克风停止工作」。
   - 用系统默认设备时，工厂收到的设备是 nil。
2. 「没收到数据」和「声音很小」在浮层上显示不同的文字。
3. 大模型不可用时：
   - 菜单栏图标变化，菜单第一行写原因和办法，录音时浮层副标题有提示。
   - 检查不会让开始录音变慢（有测试证明录音开始不等检查结果）。
4. 鼠标反复经过浮层，系统日志里没有 `unrecognized selector`。
5. 诊断信息：
   - 每次录音，包括取消、无声和失败，都写一条。
   - 测试断言记录里没有原文、整理稿等任何文本内容。
   - 超过 1 MB 会轮转。
   - 「复制诊断信息」可用。
6. 「浮层演示」能依次显示所有状态，每个状态的宽度都容得下文字。由 Opus 截图核对。
7. `scripts/check.sh` 和 `scripts/check-mac.sh` 全绿。

## 测试计划

- 自动：
  - Microphone：用假输入测看门狗的四种情况。
  - LLMHealth：用假服务器测连得上、连不上、模型不存在三种情况。
  - Diagnostics：测编码、轮转，以及不含文本内容。
  - OverlayContent：测新状态。
- Mac：`docs/mac-checklist.md` 的 M-59 到 M-64。
- 浮层自查：`--overlay-demo` 导出的每个状态的 PNG，由 Opus 逐张核对。

## 评审

### T2 麦克风看门狗（2026-12-15）

- 结论：PASS，待真机验证（M-59、M-62）。
- 第一轮提出 9 条，均已改：
  - 指定了具体麦克风时，重开会再次触发同样的配置变化竞争，可能误报「停止工作」。改为先原地重启同一个引擎。
  - 跟随默认设备时，重开要重新取当前的默认设备。
  - 引擎停止的通知不能取消用户正在进行的手动切换。
  - 重开以收到数据为准，不要求有声音。
  - 旧输入自己恢复时，不再计为失败；健康状态不能卡在「正在重开」。
  - 蓝牙麦克风的时限放宽到 5 秒。
  - 按住说话时，麦克风停掉后松开按键要忽略。
  - 一处注释错位；补齐以上各条的测试。
- 第二轮提出 1 条，已改：通知如果在引擎启动过程中到达，两个线程会同时启动引擎。改为在同一个队列里依次执行。
- 已知限制：真实引擎的原地重启无法在没有硬件时做单元测试，只能靠真机用例 M-59 验证。

### T3 健康检查、菜单状态、诊断、悬停、浮层演示（2026-12-15）

- 结论：PASS，待真机验证（M-60、M-61、M-63、M-64）。
- 浮层的每个状态都导出成图片，Opus 逐张核对：文字完整、宽度到位、图标和按钮齐全。
- 第一轮提出 6 条，均已改：
  - 菜单栏图标要放进单独的 View 里读状态，否则不保证自动刷新。
  - 小圆点不用「擦除」的画法，避免擦穿背景。
  - 大模型恢复后，提示要自己消失：有问题时每 10 秒重查一次。
  - 服务反应慢（超时）不算没开。
  - 服务在、模型不在时，写「找不到模型」，不写「大模型没开」。
  - 在「原话直出」的 App 里录音，不清掉已知的问题。
- 第二轮提出 2 条，均已改：
  - 自动选模型时，不能只凭上次的选择就判定正常，要确认服务和模型还在。
  - 重查不沿用上一个目标 App 的模式。
- 已知限制：菜单栏小圆点、悬停、菜单里的办法都只能在真机上验证。
- 导出图片时胶囊两端有一圈很细的浅色边，来自截图时的白色背景。真机上有没有，由 M-58 确认。
