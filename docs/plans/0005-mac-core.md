# 0005 — 原生 App M1：移植核心逻辑

- 日期：2026-12-14
- 设计 / 评审：Opus
- 状态：完成（2026-12-14，评审 PASS），待用户确认进入 M2
- 上级计划：`0004-mac-app.md` 的 M1

## 背景与目标

把 Python 版的核心逻辑搬进 `mac/DistillKit` 的 `DistillCore`。没有界面，不接麦克风和快捷键。

**完成的定义**：同样的输入，Swift 与 Python 的结果逐字一致；状态机覆盖 `tests/test_controller.py` 的行为和 `docs/design.md` §17 的 N1–N8。

不在本计划内：`DistillSpeech` 改造、录音、快捷键、粘贴、浮层（M2）；历史导出为文件、`bench`、`doctor`、whisper 引擎（App 不需要）。

## 设计

### 文件

全部在 `mac/DistillKit/Sources/DistillCore/`，不引用 AppKit 和 SwiftUI。`URLSession` 只出现在 `LLMClient.swift`。

| 文件 | 内容 | 批次 |
|---|---|---|
| `Types.swift` | `PolishMode` `SendKey` `DeliveryStatus` `AppInfo` `Effective` `HistoryRecord` | A |
| `TextRules.swift` | 规则清理、固定替换、`hasWordChars`、`visibleLength` | A |
| `OutputGuard.swift` | 输出后处理、可疑输出判断、`maxTokens` | A |
| `Prompts.swift` + `Resources/prompts.json` | 读取导出的提示词，拼装消息 | A |
| `AppSettings.swift` | 设置的值类型、默认值、`effective(bundleID:)`、`SettingsStore` | A |
| `ConfigImport.swift` | TOML 子集解析，从 `config.toml` 导入一次 | A |
| `LLMClient.swift` | Ollama 与 OpenAI 兼容接口，流式 | B |
| `Polisher.swift` | 选模型、预热、整理 | B |
| `Pipeline.swift` | 识别结果检查、整理与兜底 | B |
| `HistoryStore.swift` | GRDB 读写历史库、录音文件 | C |
| `Notice.swift` | 浮层提示的文案、按钮、停留时长 | C |
| `SilenceDetector.swift` | N2 的无声判断 | C |
| `Dictation.swift` | 状态机 | C |
| `FocusRule.swift`（已有） | 加 `planDelivery`：N4 的完整判断顺序 | C |

类型不叫 `Settings`、`Recorder`：会和 SwiftUI、现有验证代码重名。

### 对照用例

`scripts/export_fixtures.py` 调用真实的 Python 函数生成下列文件，输入写在脚本里，不含用户的任何内容。`tests/test_fixtures.py` 重新生成并与磁盘逐字比较，所以改了 Python 忘了导出，`scripts/check.sh` 就会红。

| 文件 | 内容 |
|---|---|
| `Sources/DistillCore/Resources/prompts.json` | 两份系统提示词、示例、`【原文】` 前缀 |
| `Tests/DistillCoreTests/Fixtures/text.json` | 规则清理、固定替换、有无文字、可见字数 |
| `…/output.json` | 输出后处理（两种格式）、中文占比、可疑判断、`max_tokens` |
| `…/messages.json` | 消息拼装；两种后端的完整请求体 |
| `…/settings.json` | 默认值、终端名单、`effective`、TOML 导入 |
| `…/pipeline.json` | 内容密度守卫、跳过大模型的条件、兜底、`pick_model`、`has_model`、`is_local_url` |

每类除了搬 Python 现有测试的输入，还要有边界输入：`\r\n`、全角空格、`U+0085`、`U+2028`、`U+001C`、表情（含 ZWJ 组合）、组合附加符、`一二三`、`½`、`②`、空串、只有标点、嵌套引号、多层标签。

### 与 Python 逐字一致的要点

1. 一律在 `unicodeScalars` 上处理，不用 `Character`。`"\r\n"` 在 Swift 里是一个 `Character`。
2. 替换用 `.literal`；Foundation 默认按「规范等价」匹配，会把组合字符算作相同。
3. Python 的 `\s` 和 `strip()` 包含 `U+001C–U+001F`、`U+0085`、`U+000B`，ICU 的 `\s` 不含。用显式字符类。
4. 多行模式的 `^` 只认 `\n`：`NSRegularExpression` 要加 `useUnixLineSeparators`。
5. 固定替换按书写顺序逐条执行，前一条的结果会被后一条继续替换。设置里用**有序数组**，不用字典。

### 设置

`AppSettings` 的分组和键与 §5 的配置一致，去掉 `stt.engine`、`stt.whisper_model`、`ui.hud`。枚举用 Swift `enum`，原始值与 TOML 相同。整体编码成一段 JSON 存进 `UserDefaults` 的 `settings` 键；读取时先铺默认值再覆盖，缺的键用默认值，这样以后加设置不会让旧数据读不出来。

- **导入**：`UserDefaults` 里没有 `settings` 时读一次 `config.toml`，立刻写入 `UserDefaults`，之后不再读。不修改、不删除 `config.toml`。
- 支持我们模板会用到的语法：表头（含带引号的段）、字符串、整数、小数、布尔、字符串数组（可跨行）、注释、`\r\n`。读不懂的行跳过并给出带行号的中文警告，其余照常导入。
- 类型不对、枚举不认识、数值为负的规则与 Python 相同：用默认值并警告。

### 大模型

- 请求体与 Python 完全相同；`think` 参数被 400 拒绝时去掉重试一次。
- 本机地址（`isLocalURL`）的 `URLSession` 关掉代理：`connectionProxyDictionary = [:]`。用户的 Mac 开着系统代理，走代理会破坏流式响应。
- 用 `URLSessionConfiguration.ephemeral`：不留缓存和 Cookie。
- 响应按字节的 `\n` 切行，不用 `AsyncBytes.lines`，它会在 `U+2028`、`U+0085` 处多切。
- 取消用 Swift 任务取消：任务被取消时断开连接并抛 `CancellationError`，不能变成「整理失败」。
- 总时长上限沿用 `timeout_seconds`。不单独设 3 秒的连接超时：本机没启动时会立即拒绝连接。
- 模型名留空时在第一次需要时自动挑选，并记住结果；调用失败就忘掉，下次重新挑。Python 版只在启动时挑一次，Ollama 后启动就一直不可用，这里不沿用。
- 错误文案沿用 Python，把「运行 distill setup」换成「在设置里换一个」。
- **输出不完整不算成功**（比 Python 严）：结束原因是 `length`，或连接断开前没收到结束标记，都按整理失败处理，退回原文、不发送。否则会把半句话当成完整结果发出去。预热请求除外，它只要一个字，必然是 `length`。

### 流水线

拆成两步，状态机在中间存历史，所以不需要 `on_transcript` 回调：

```swift
public struct Pipeline: Sendable {
    /// Recognises 16 kHz mono samples, then applies the no-words and low-density guards.
    func transcribe(_ samples: [Float], settings: AppSettings) async throws -> Transcript
    /// Cleans, polishes and guards. Throws only CancellationError; every other failure falls back to the cleaned text.
    func organize(_ raw: String, mode: PolishMode, settings: AppSettings) async throws -> Organized
}
```

每次调用传入设置的值，处理途中改设置不影响正在进行的这一段。

### 历史

- 表结构不变。两个版本可能先后使用同一个库：WAL，等锁最多 5 秒。
- 第一次由 App 打开已有的库时，先用 SQLite 备份接口存一份 `history-before-app.db`（先写临时名再改名）。备份失败就抛错，不继续写。「第一次」用库自带的 `PRAGMA user_version` 判断：0 表示 App 没打开过，处理完设为 1。Python 版不读它。
- **写入不受任务取消影响。** GRDB 的异步写入在任务被取消时会直接抛错，而「已取消」这个状态恰好要在取消之后写。
- 录音存为 `audio/年月日-时分秒.wav`，重名加序号，与 Python 相同。
- 清理：删除 `audio/` 里超过保留天数的 `.wav`，再把文件已不存在的 `audio_path` 置空。按目录清理，不按记录：没有记录指向的文件也要删。
- `created_at` 用本地时间带时区，精确到秒，UTC 写 `+00:00`。
- 启动时把遗留的 `processing` 记录改为 `error`，错误写「上次没有处理完」。

### 状态机

`@MainActor @Observable final class Dictation`。依赖（录音、送达、提示音与通知、历史、时钟、设置）从构造函数传入，协议定义在 `Dictation.swift`。

状态：`idle`、`starting`（麦克风正在打开）、`recording`、`transcribing`、`organizing`。

| 状态 | 事件 | 动作 |
|---|---|---|
| `idle` | 录音键按下 | 记下前台 App；`starting`；后台打开麦克风，同时预热大模型 |
| `starting` | 麦克风已打开 | `recording`，播放开始音 |
| `starting` | 打开失败 | `idle`，提示，播放出错音 |
| `starting` | toggle：再按；hold：按住超过阈值后松开 | 取消录音，提示「太短了」 |
| `starting` | Esc / hold 时按了别的键 | 取消录音，提示「已取消」/ 不提示 |
| `recording` | 结束（再按、松开、浮层 ✓、到时） | 不足最短时长 →「太短了」；峰值 < 1e-4 →「没录到声音」；否则播放结束音，开始处理 |
| `recording` | Esc、浮层 × | 满 10 秒且有信号：留住录音，提示 6 秒、可恢复；否则丢弃，提示 1.5 秒 |
| `transcribing` `organizing` | 录音键按下 | 不打断，显示「上一段还在整理」3 秒 |
| `transcribing` `organizing` | Esc、浮层 × | 取消任务，`idle`，提示「已取消」 |
| `idle`，有可恢复的录音 | 点「恢复」 | 按原目标 App 开始处理 |
| `idle`，有可恢复的录音 | 开始新录音、满 6 秒 | 丢弃 |

hold / toggle 的其余细节（锁定、忽略下一次松开、组合键）与 §6 相同。

处理一段录音：

1. 取当前设置，算出 `effective`。
2. 重采样到 16 kHz（不在主线程）。
3. 历史开启时：保留录音开启就先存文件；新建 `processing` 记录。**在识别之前**（N8）。
4. 识别。得到原文后**立刻写进记录，再检查是否已取消**。
5. 没有文字或密度过低：记录改为 `empty`，提示。
6. 整理。
7. 送达前最后检查一次是否已取消；送达。
8. 写最终记录（送达后即使被取消，也写真实的送达状态）。
9. 提示、声音、通知。

历史的任何一步失败都只记日志，不影响送达。日志只记字数、耗时、状态，**不记文字内容**。

任务用递增编号识别，作废的任务不得改状态、不得送达、不得提示。

### 提示

文案、按钮、时长见 `docs/mac-app/design.md` §3。表里的「处理出错，已有原文」在原生版里不会出现：整理和送达的失败都有各自的兜底，不做这条。历史关闭或写入失败时，「原文在历史里」「文字在历史里」和「查看」按钮都不显示。

失败类提示（警告图标）都播放出错音；没有录上时只播放出错音，不播放结束音。整理失败和处理出错另发系统通知：标题用提示原文，正文写原因。

## 任务与归属

| 任务 | 内容 | 执行（模型） | 状态 |
|---|---|---|---|
| A | 导出脚本、对照用例、文字处理、提示词、设置与导入 | implementer（Sonnet） | 完成，评审 PASS |
| B | 大模型客户端、整理、流水线 | implementer（Sonnet） | 完成，评审 PASS（输出不完整的处理并入 C） |
| C | 历史（加入 GRDB 7.12.1）、提示、状态机；输出不完整的处理 | implementer（Sonnet） | 完成，第二轮评审 PASS |
| D | 每批评审；最后用随机文本再比对一次 | Opus | 完成 |
| E | 台账、日志、提交推送 | chore（Haiku） | 完成 |

按 A → B → C 顺序执行，不并行：同一个 Swift 包里有没写完的代码时，别人编译不过。

## 验收标准

1. 对照用例 100% 通过，没有跳过。
2. 评审时另外随机生成至少 5000 条文本，Swift 与 Python 的规则清理、输出后处理、可疑判断全部一致。
3. `tests/test_controller.py`、`test_pipeline.py`、`test_history.py`、`test_llm_client.py`、`test_config.py` 的每条用例，都在报告里对应到一条 Swift 测试，或写明为什么不适用。
4. N1、N2、N4–N8 各有测试。
5. 用户现有的 `config.toml` 与 `history.db`（用副本）能导入和打开，记录数一致。
6. 真实 Ollama 跑通一次整理。
7. `scripts/check.sh` 与 `scripts/check-mac.sh` 全绿。

## 测试计划

- Swift 测试用 Swift Testing。大模型客户端用测试里的本机 HTTP 小服务器，不用假的 `URLProtocol`：要测真实的流式、超时和断开。
- 状态机用假的录音、送达和可控时钟，另有一组用真实的 `HistoryStore`（临时目录）。
- `tests/test_architecture.py` 加一条：`DistillCore` 不引用 AppKit / SwiftUI，`URLSession` 只在 `LLMClient.swift`。

## 风险

| 风险 | 应对 |
|---|---|
| 两种语言处理 Unicode 的差别 | 边界用例 + 随机比对 |
| 明文 HTTP 在正式 App 里可能被系统的网络安全策略拦截 | `swift test` 不受影响，测不出来；记入 M2，在 App 里实测 |
| `api_key` 明文存放（`config.toml` 本来也是明文） | M3 做设置页时改存钥匙串 |

## 评审

### 批次 A（2026-12-14，Opus）：PASS

- 读完全部代码：手写规则与 Python 的正则逐条对应；替换有序；`config.toml` 只读。
- 独立的随机比对：两轮共 6 万条随机文本（规则清理、固定替换、输出后处理、中文占比、可疑判断），另把基本平面的已分配字符和部分表情逐个比对有无文字，全部一致。比对时改用逐码位比较。
- 问题：测试用 Swift 的 `==` 比较字符串，发现不了 `é` 这类编码不同、看起来相同的差异。已在批次 B 改为逐码位比较。

### 批次 B（2026-12-14，Opus）：PASS

- 取消、超时、本机直连、拆在两个数据块里的汉字都用真实的本机服务器测过。
- 真实 Ollama（qwen3:8b）跑通两次：首次含加载 14.7 秒，之后 2.7 秒，没有兜底。
- 问题：模型输出中途断开或到达长度上限时，被当成完整结果。Python 版同样如此，实际很难触发（录音最长 5 分钟，离上限还远）。原生版在批次 C 改为兜底。

### 批次 C（2026-12-14，Opus）：首轮 FAIL，5 处修改后 PASS

1. 上次中断的 `processing` 记录只在第一次打开库时收尾，之后每次启动都跳过 → 每次打开都执行。
2. 「上一段还在整理」「没换成，还在用…」在任务结束后仍留到 3 秒期满 → 进入空闲或识别时清掉。
3. `organize` 的「意外错误」分支永远到不了 → 删掉。
4. `total_ms` 包含了粘贴等待 → 改在送达前计算，与 Python 一致。
5. `MicRecorder.elapsed` 没写清是真实时间 → 麦克风打开后即使没有样本也要走，否则坏掉的麦克风不会触发无声提示。

第二轮核对：5 处都已改，第 1 条的新测试在修改前确实失败。

用户真实数据（副本）：16 条历史记录逐字段与 Python 读出的一致，重复打开正常，备份完整；`config.toml` 导入 0 条警告，模型、词典、快捷键一致；原文件没有变化。

### 验收结果

| # | 结果 |
|---|---|
| 1 | 通过。没有跳过的对照用例；唯一不默认运行的是真实 Ollama 测试 |
| 2 | 通过，共 6 万条随机文本 |
| 3 | 通过，逐条对照；不适用的是导出文件、线程与锁、`config.toml` 写回 |
| 4 | 通过。N3（点击浮层不抢焦点）是界面行为，属于 M2 |
| 5 | 通过 |
| 6 | 通过（批次 B 时运行两次） |
| 7 | 通过 |

## 留给 M2 的要求

1. `MicRecorder`：`cancel()` 要让挂起的 `start()` 尽快结束，且不影响之后新开的录音；`stop()` 立即返回；引擎启动不占主线程。
2. `TextDelivery`：按发送键之前检查任务是否已取消；粘贴失败自己退回复制。
3. 录音最长 5 分钟。`resample` 处理 30 秒要 0.16 秒，5 分钟约 1.6 秒，M2 实测后决定要不要加快。
4. `DistillSpeech` 的错误要实现 `LocalizedError`，否则历史和通知里会是系统的英文描述。
5. 本机 Ollama 是明文 HTTP，要在正式 App 里确认没有被系统的网络安全策略拦截。
6. 历史库打不开（例如备份失败）时 App 仍要能用，并提示用户。
7. 无声阈值 0.02 用真实麦克风校准。
