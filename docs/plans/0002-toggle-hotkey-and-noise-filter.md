# 0002 — 切换式快捷键、背景声过滤、录音日志

- 日期：2026-12-14
- 设计 / 评审：Opus
- 状态：完成

## 背景与目标

用户真机首测（2026-12-14，历史 #7–#9 与对应录音）发现：

1. 长时间说话要一直按住右 ⌥，很难受；按住时手指一松录音就被截断（日志确认不是系统停用按键监听）。
2. 手机放歌时，歌词被识别进文字（#9 的「ど是た」）；一段 29 秒的纯音乐录音被识别成「只恨一。」并**自动发送**（#7）。
3. 日志里没有录音开始/结束原因，无法排查。
4. 整理把「怎么去忽略杂音」改成了「忽略了一些杂音」（问句被改成陈述）。

完成标准：默认「按一下开始、再按一下结束」；背景音乐和远处声源的片段被丢弃；纯音乐录音不会被送达；每次录音的开始/结束原因、时长、电平、丢弃的片段都写进日志；提示词要求问句保持问句。

## 设计

### D1 快捷键模式（`[hotkey] mode`）

- 新配置键 `[hotkey] mode = "toggle"`（默认）| `"hold"`。取值非法时按现有规则记 warning 并用默认值。
- `toggle`：IDLE 时 `trigger_down` → 开始录音（相当于已锁定的免提）；RECORDING 时 `trigger_down` → 结束并处理；`trigger_up` 一律忽略；`other_key` 一律忽略（不取消）；Esc 照旧取消；PROCESSING 时 `trigger_down` 的处理与现有 hold 模式相同。`tap_threshold_ms` 在 toggle 模式下不起作用。
- `hold`：保持现有行为不变（按住说话 / 轻点免提 / 组合键取消）。
- `mode` 在每个事件处理时从 `cfg.hotkey.mode` 读取（与 `tap_threshold_ms` 一样走现有配置读取方式）。
- 因为 toggle 模式忽略 `trigger_up`，按键监听被系统停用后补发的 `trigger_up` 也不会截断录音。

### D2 录音与流水线日志（INFO 级，写入 `logs/distill.log`）

- 控制器：开始录音（模式、目标 App 名）；结束录音及**原因**：`release`（hold 松开）、`toggle`（再按一次）、`esc`、`max_seconds`、`other_key`、`too_short`；带录音时长与峰值电平。
- 快捷键层：系统停用按键监听时已有 warning，补一句是否因此补发了 `trigger_up`。
- 语音层：每次识别记录片段总数 / 保留数 / 丢弃数；每个被丢弃的片段记录原因（`bgm` / `language` / `quiet`）、时长、RMS、识别出的语言、事件标签、文字（日志只在本机）。
- 流水线：识别耗时、字数；内容密度过低时的拒绝原因；大模型耗时；送达状态。

### D3 背景声过滤（`stt/sensevoice.py`）

新配置键（`[stt]` 节）：

| 键 | 默认 | 含义 |
|---|---|---|
| `vad_always` | `true` | 只要 VAD 模型存在，所有录音都先切出人声片段再识别（原先只对 > 20 秒的录音） |
| `drop_bgm` | `true` | 丢弃 SenseVoice 事件标签为背景音乐（BGM）的片段 |
| `allowed_languages` | `["zh", "en", "yue"]` | `language = "auto"` 时，丢弃识别语言不在列表里的片段；语言为空或未知时保留；列表为空表示不过滤 |
| `min_relative_level_db` | `-20` | 丢弃 RMS 比本次最响片段低这么多 dB 以上的片段（远处的手机、电视）；`0` 表示关闭 |

- 每个片段单独解码，读取 sherpa-onnx 结果的 `text`、`lang`、`event`（例如 `<|zh|>`、`<|BGM|>`；实现时用真实模型核实字段名与取值，去掉尖括号与竖线后比较，大小写不敏感）。
- 判定顺序：quiet → bgm → language；任一命中即丢弃并按 D2 记日志。全部丢弃时返回空字符串。
- VAD 模型缺失时退回整段识别（行为同现在），仍做 bgm / language 判定；quiet 判定需要至少两个片段才有意义，整段时跳过。
- `Transcriber` 协议（`interfaces.py`）不变：`transcribe()` 仍返回 `str`。

### D4 内容密度守卫（`pipeline.py`）

- 新配置键 `[stt] min_chars_per_second = 0.2`、`density_check_min_seconds = 8`。
- 录音 ≥ `density_check_min_seconds` 秒，且识别文字的可见字数 / 录音秒数 < `min_chars_per_second` 时：识别原文照常交给 `on_transcript`（写入历史，永不丢话），但返回空的 `final_text`，`error = "识别到的内容太少，可能是背景声，未发送（原文已存入历史）"`；不调用大模型。控制器现有逻辑会把它记为 `empty` 并提示，不粘贴、不发送。
- 用例：29 秒只识别出 3 个字（0.1 字/秒）→ 拒绝。正常说话约 3–5 字/秒。

### D5 提示词

`docs/prompt.md` 两套提示词的规则 1 末尾已加入（Opus 已改）：「提问必须仍是提问（"怎么、如何、能不能、是不是、多少"等不得改写成陈述），肯定与否定不得反转。」`src/distill/llm/prompts.py` 必须逐字同步（`tests/test_prompts.py` 守护）。bench 样例新增 `ask_how_question`：口语化的「那首先呢就是怎么去，对吧？忽略啊旁边的一些杂音」类输入，检查输出仍含「怎么」或「如何」且以问号结尾。

### 文档同步

`docs/design.md`：§5 默认配置模板与配置键说明加入 D1/D3/D4 的新键；§6 状态表加入 toggle 模式的行；§9 语音层写明 D3 的过滤流程。README：「日常使用」快捷键表改为默认 toggle，并说明 `mode = "hold"` 可切回；「已知限制」删除与 toggle 无关的内容不变。`docs/mac-checklist.md`：M-01/M-02 改写为 toggle，新增 M-29（手机放歌时说话，歌词不进文字）、M-30（纯音乐录音不发送）。

## 任务与归属

| 任务 | 内容 | 执行（模型） | 状态 |
|---|---|---|---|
| T1 | 提示词规则（`docs/prompt.md`）与本计划 | Opus | 完成 |
| T2 | D1–D5 实现、测试、design.md / README / mac-checklist / bench 样例同步 | implementer（Sonnet） | 完成 |
| T3 | 评审 | Opus | 完成（PASS） |
| T4 | 台账、日志、提交推送 | chore（Haiku） | 待开始 |

## 验收标准

1. toggle 模式：按下开始、再按下结束；`trigger_up`、`other_key` 不影响录音；Esc 取消；hold 模式行为与原来完全一致（原有控制器测试全部保留并通过）。
2. 过滤：用合成数据测试 quiet / bgm / language 三种丢弃路径与「全部丢弃 → 空」；用真实 SenseVoice 模型的集成测试确认结果对象的 `lang` / `event` 字段可读，且普通中文语音样例不被误丢。
3. 密度守卫：29 秒 3 字 → 不送达、历史有原文；8 秒以下或正常密度 → 不受影响。
4. 日志：控制器每种结束原因都有 INFO 日志（测试用 `caplog` 断言）。
5. 提示词与代码逐字一致；新 bench 样例存在。
6. 新配置键在默认模板里有中文注释，非法值记 warning 不崩溃。
7. `scripts/check.sh` 全绿，`--full`（真实模型）全绿。

## 测试计划

- 云端：控制器 toggle 全状态测试；`sensevoice` 过滤逻辑单元测试（伪造解码结果）；真实模型集成测试；pipeline 密度守卫；配置校验；caplog 日志断言。
- Mac：用户用 2026-12-14 的四段录音跑 `uv run distill transcribe`，对比修复前后（#7 应为空，#9 不含「ど是た」）；M-01、M-02、M-29、M-30。

## 评审

**结论：PASS**（2026-12-14，Opus）。快捷键、背景声过滤的真机效果须按 M-01、M-02、M-29、M-30 验证。

- 闸门：`check.sh --full` 全绿（380 个非集成测试 + 10 个真实模型集成测试 + pyobjc 符号核对）。
- 真实 SenseVoice 结果字段已核实：`lang` 为 `<|zh|>` 等，`event` 为 `<|Speech|>`；`<|BGM|>` 存在于词表，但云端没有音乐样本，背景音乐判定未实测。
- 接受的偏差：`docs/prompt.md` §9 补了新样例行（样例与文档一致性测试要求）；bench 新增 `contains_any` / `ends_with` 检查；`app.py` 启动提示按模式显示；`test_e2e` 的真实流水线测试显式设为 hold 模式（它模拟按住 1 秒）。
- 遗留：菜单栏状态行仍写「按住 … 说话」（有测试锁定该文案），toggle 模式下文案不准确 → 台账 B-002。
- 风险：音量过滤以本次最响片段为基准，若音乐比人声更响，人声片段可能被判为 quiet 丢弃（原文仍在历史）；`-20 dB` 与 `0.2 字/秒` 两个阈值需用用户的真实录音校准。

**真机复测（2026-12-14）**：SenseVoice 会把背景有音乐的正常说话也标为 BGM（用户 73 秒录音中 15 段被丢 13 段）。决定：`drop_bgm` 与 `min_relative_level_db` 默认关闭；保留语言白名单与内容密度守卫。复测结果：说话片段全部保留，只丢日文歌词片段；纯音乐录音被密度守卫拦下。
