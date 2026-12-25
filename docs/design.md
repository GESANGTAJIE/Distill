# Distill 架构设计 v0.1

> 顶层设计文档。实现必须遵守本文 + `docs/prompt.md` + `src/distill/interfaces.py`。
> 偏离设计时，在交付报告里写明原因，不要静默修改契约。

## 0. 目标

按一个键说话 → 本地语音识别 → 本地 7B/8B 千问按**金字塔原理**整理 → 自动粘贴到当前输入框并**按回车发送** → 本地保存历史。

- 平台：macOS（M1 / 16 GB）。核心逻辑跨平台，便于在 Linux 云端测试。
- 全部本地：录音、识别、整理、历史都不出本机。
- v0.1 形态：Python 菜单栏程序（终端启动）。最终形态：Mac App（见 §15）。

非目标（v0.1 不做）：选中文字后"说话改写"、翻译模式、自动学习词典、设置窗口、开机自启、Windows/Linux 图形界面。

## 1. 关键决策

| # | 决策 | 理由 |
|---|---|---|
| D1 | v0.1 用 Python，macOS 层薄而隔离 | 云端无法编译/运行 Swift GUI；Python 核心可在云端测试；明早可直接跑；之后可 py2app 打包或移植 Swift |
| D2 | 语音识别默认 SenseVoice-Small（sherpa-onnx，int8） | 中文/中英混说准确且极快（10 秒音频约 0.1–0.3 秒），自带标点与数字规整；模型托管在 GitHub Releases（国内相对可达）；mlx-whisper 作为可选引擎 |
| D3 | 大模型走本地 HTTP：Ollama 原生 API，或任意 OpenAI 兼容接口 | 用户的千问/Llama 可能在 Ollama、LM Studio、GGUF 或 MLX 里；HTTP 一种协议全覆盖；不在进程内加载 5 GB 模型 |
| D4 | 系统提示 + few-shot 固定不变且排在最前 | 命中 KV 前缀缓存：M1 上 7B 处理 700 token 提示约需 6 秒，缓存后约等于 0 |
| D5 | 送达方式：剪贴板 + ⌘V + 回车，事后恢复剪贴板 | 适用于几乎所有 App（含 Electron、微信、浏览器）；中文输入法下无组字冲突 |
| D6 | 默认快捷键：右 Option。按住 = 按住说话；轻点 = 免提（再按一次结束）；Esc = 取消 | 不需要改系统设置（Fn 需要把"按下 🌐 键"设为"不执行任何操作"）；外接键盘也有；一个键覆盖两种习惯 |
| D7 | 安全规则：终端类 App 默认不自动回车；焦点在密码框时不粘贴；目标窗口切换时只复制不粘贴；大模型失败时粘贴原文但不发送 | 自动发送 = 有副作用的动作，必须可预期 |
| D8 | 永不丢话：识别出文字后**先写历史**再调用大模型和粘贴；录音文件处理前先落盘（可配置） | Typeless 用户的主要槽点之一是"卡死丢字" |
| D9 | 克制整理：单一要点或短句不分点 | Typeless 用户最大槽点是过度改写成列表 |
| D10 | 历史用 SQLite（WAL），录音保留 7 天 | 零依赖、可检索、可导出 |

## 2. 总体架构

```
          ┌──────────────── macOS 层（distill/macos，pyobjc + rumps，只能在 Mac 上运行）───────────────┐
 键盘 ──▶ │ HotkeyListener(CGEventTap 线程) ──post()──┐            MacOutput: 剪贴板/⌘V/回车/前台App │
          │ DistillMenuBar(rumps 主线程) + Hud(NSPanel) ◀─snapshot()─┐         MacFeedback: 声音/通知  │
          └───────────────────────────────────────────┼────────────┼────────────────────▲───────────┘
                                                      ▼            │                    │
                                     ┌──────── Controller（纯 Python 状态机，worker 线程）────────┐
                                     │ IDLE ⇄ RECORDING ⇄ PROCESSING；任务在 job 线程中执行        │
                                     └──┬───────────────┬──────────────────────┬────────────────┘
                                        ▼               ▼                      ▼
                         Recorder(sounddevice)   Pipeline(process_audio)   HistoryStore(SQLite)
                                                   │            │
                                     Transcriber(SenseVoice)  Polisher(LLM) ──HTTP──▶ Ollama / LM Studio / llama.cpp / mlx_lm
                                                                └ prompts + postprocess + 守卫
```

线程模型：

| 线程 | 职责 |
|---|---|
| 主线程 | NSApplication 运行循环（rumps）；每 100 ms 的 rumps.Timer 读取 `controller.snapshot()` 刷新菜单栏标题与 HUD（所有 AppKit UI 只在主线程操作） |
| 快捷键线程 | 自己的 CFRunLoop 跑 CGEventTap；回调只做分类 + `controller.post()`，必须极快 |
| Controller worker | 串行处理事件队列（开始/停止录音等）；队列空闲 0.2 s 时自检最长录音时长 |
| job 线程 | 每次录音结束起一个：识别 → 整理 → 送达 → 写历史 |
| PortAudio 回调线程 | 录音数据追加到缓冲区，计算音量 |

## 3. 目录结构与负责人

| 路径 | 负责人 | 说明 |
|---|---|---|
| `src/distill/interfaces.py`、`__init__.py`、`docs/design.md`、`docs/prompt.md` | Opus（设计） | 契约，实现方不得改动 |
| `pyproject.toml`、`.python-version`、`.gitignore`、`uv.lock` | S1 | 依赖见 §12 |
| `src/distill/{__main__,paths,config,logging_setup,cleanup,history,pipeline,cli,bench}.py` | S1 | |
| `src/distill/llm/{__init__,client,detect,prompts,postprocess,polisher}.py` | S1 | |
| `src/distill/data/samples.json` | S1 | 来自 prompt.md §9 |
| `src/distill/audio/{__init__,utils,recorder}.py` | S2 | |
| `src/distill/stt/{__init__,models,sensevoice,whisper_mlx}.py` | S2 | |
| `src/distill/controller.py`、`src/distill/app.py` | S3 | |
| `src/distill/macos/*` | S3 | |
| `scripts/verify_pyobjc_symbols.py` | S3 | |
| `src/distill/{doctor,bootstrap}.py`、`scripts/install.sh`、`README.md`、`docs/mac-checklist.md` | S4 | 集成阶段 |
| `tests/test_<模块>.py` | 各模块负责人 | `tests/conftest.py` 归 S1 |
| `docs/competitive-analysis.md` | 调研 | 已完成 |
| `CLAUDE.md`、`docs/harness.md`、`docs/plans/0001-*.md`、`.claude/agents/*` | Opus（设计） | Harness 规范与分工定义 |
| `scripts/check.sh`、`scripts/macos_smoke.py`、`scripts/harness/*`、`.github/workflows/ci.yml`、`tests/test_architecture.py`、`tests/test_harness.py`、`docs/features.json`、`docs/plans/TEMPLATE.md`、`docs/progress.md`、`CHANGELOG.md` | S5 | Harness 机制（见 docs/harness.md） |

> 本表是**机器检查**的：`tests/test_architecture.py` 会展开 `{a,b}` 与 `*`，要求 `src/distill/` 下每个 `.py` 都能在表中找到。新增模块时先改本表。

## 4. 路径（`paths.py`）

`data_dir()`：环境变量 `DISTILL_HOME` → macOS 为 `~/Library/Application Support/Distill` → 其他系统为 `$XDG_DATA_HOME/distill` 或 `~/.local/share/distill`。

| 函数 | 路径 |
|---|---|
| `config_path()` | `data_dir()/config.toml` |
| `history_db_path()` | `data_dir()/history.db` |
| `audio_dir()` | `data_dir()/audio/` |
| `models_dir()` | `data_dir()/models/` |
| `logs_dir()` | `data_dir()/logs/`（日志文件 `distill.log`，RotatingFileHandler 1 MB × 3） |
| `ensure_dirs()` | 创建以上目录 |

## 5. 配置（`config.py`）

首次运行时把下面的模板**原样**写入 `config_path()`（`DEFAULT_CONFIG_TOML`）。用 `tomlkit` 读写以保留注释。TOML 键与属性一一对应：`cfg.hotkey.trigger`、`cfg.llm.model`……

```toml
# Distill 配置文件（修改后在菜单栏点「重新加载配置」或重启 Distill 生效）

[hotkey]
# 触发键：right_option（右⌥，默认）| right_command | right_control | right_shift | fn | f13 ~ f19
# 用 fn 时需在「系统设置 → 键盘 → 按下 🌐 键时」选「不执行任何操作」
trigger = "right_option"
# 快捷键模式：toggle（默认，按一下开始、再按一下结束）| hold（按住说话，松开结束；轻点 = 免提）
mode = "toggle"
# 仅 hold 模式有效：按住超过这个毫秒数再松开 = 按住说话；更短的轻点 = 免提录音（再按一次结束）
tap_threshold_ms = 350

[audio]
# 麦克风设备名（包含即可），留空 = 系统默认输入设备
input_device = ""
# 单次录音最长秒数，到时自动结束并整理
max_seconds = 300
# 短于该秒数的录音直接丢弃
min_seconds = 0.5

[stt]
# 语音识别引擎：sensevoice（默认，中文快且准）| whisper（需额外安装 mlx-whisper）
engine = "sensevoice"
# 语言：auto | zh | en | ja | ko | yue
language = "auto"
num_threads = 4
whisper_model = "mlx-community/whisper-large-v3-turbo"
# 只要 VAD 模型存在，所有录音都先切出人声片段再识别（false = 只对超过 20 秒的录音切分）
vad_always = true
# 丢弃被识别为背景音乐（BGM）的片段，例如手机在放歌
# 默认关闭：SenseVoice 也会把背景有音乐的正常说话标为 BGM，开启会丢掉你自己的话
drop_bgm = false
# language = "auto" 时，丢弃识别语言不在这个列表里的片段；留空 [] 表示不过滤
allowed_languages = ["zh", "en", "yue"]
# 丢弃比本次最响片段低这么多 dB 以上的片段（远处的手机、电视）；0 = 关闭（默认）
min_relative_level_db = 0
# 内容密度守卫：录音不短于 density_check_min_seconds 秒、但识别出的字数/秒低于该值时，
# 判定为背景声，不粘贴不发送（原文仍存入历史）
min_chars_per_second = 0.2
density_check_min_seconds = 8

[llm]
enabled = true
# 后端：ollama | openai（任何 OpenAI 兼容接口：LM Studio / llama.cpp server / mlx_lm.server）
backend = "ollama"
base_url = "http://127.0.0.1:11434"
# 模型名；留空 = 自动挑选已安装的千问模型（distill setup 会写入）
model = ""
api_key = ""
temperature = 0.2
num_ctx = 8192
keep_alive = "30m"
timeout_seconds = 60
# 少于这么多字的短句不调用大模型，直接规则清理（更快）
min_chars = 12

[output]
# 整理模式：pyramid（金字塔整理）| clean（仅润色）| raw（原话直出）
mode = "pyramid"
# 粘贴后自动按发送键（终端类 App 默认不自动发送，见文末 [apps]）
auto_send = true
# 发送键：enter | cmd_enter
send_key = "enter"
# 输出格式：plain（纯文本，默认）| markdown
format = "plain"
# ⌘V 之后等待多少毫秒再按发送键
paste_delay_ms = 250
restore_clipboard = true
restore_delay_ms = 1000

[dictionary]
# 常用专有名词，帮助大模型纠正识别错误
terms = ["Distill", "Typeless", "Claude", "Ollama", "Qwen"]

[dictionary.replace]
# 识别结果中的固定替换："错误写法" = "正确写法"
"克劳德" = "Claude"

[history]
enabled = true
# 保留录音文件（方便排查识别问题），超过天数自动清理；0 = 永久保留
keep_audio = true
audio_retention_days = 7

[ui]
hud = true
sounds = true

# 每个 App 的单独设置（键为 bundle id），可设置 mode / auto_send / send_key。
# 内置安全规则：终端类 App（Terminal、iTerm2、Warp、Ghostty 等）默认不自动发送。
# 如需在终端里（例如 Claude Code）也自动回车，取消下面两行的注释：
# [apps."com.apple.Terminal"]
# auto_send = true
#
# [apps."com.tencent.xinWeChat"]
# mode = "clean"
```

API：

- `load_config(path: Path | None = None) -> Config`：文件不存在则写入模板。缺失的键用默认值；类型或取值非法时记 warning 并用默认值，**绝不因配置错误崩溃**。`Config.warnings: list[str]` 收集这些问题（doctor 会显示）。
- 各节是 dataclass：`HotkeyConfig, AudioConfig, SttConfig, LlmConfig, OutputConfig, DictionaryConfig(terms: list[str], replace: dict[str, str]), HistoryConfig, UiConfig, AppOverride(mode: str | None, auto_send: bool | None, send_key: str | None)`；`Config.apps: dict[str, AppOverride]`；`Config.path: Path`。
- `Config.effective(bundle_id: str | None) -> Effective`：从全局 `output.mode/auto_send/send_key` 出发；bundle_id ∈ `TERMINAL_BUNDLE_IDS` 时 `auto_send=False`；再叠加 `apps[bundle_id]` 中非 None 的字段（显式覆盖优先于内置规则）。
- `TERMINAL_BUNDLE_IDS = {"com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "dev.warp.Warp", "com.mitchellh.ghostty", "org.alacritty", "io.alacritty", "net.kovidgoyal.kitty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio"}`
- `Config.update(dotted_key: str, value) -> None`：同时更新 dataclass 与 TOML 文档并写回文件（如 `"output.mode"`、`"output.auto_send"`、`"llm.model"`）。
- `Config.reload() -> None`：原地重新读取文件。

## 6. 交互状态机（`controller.py`，纯 Python，可完整单元测试）

构造：

```python
Controller(cfg, recorder: Recorder, pipeline: PipelineLike, output: Output, feedback: Feedback, *,
           history: HistorySink | None = None,
           save_audio: Callable[[np.ndarray, int], str | None] | None = None,  # 返回保存路径
           warmup: Callable[[], None] | None = None,                          # 开始录音时在后台调用
           clock: Callable[[], float] = time.monotonic,
           sync: bool = False)   # True：post() 直接同步处理、job 同步执行（测试用）
```

公开方法：`start()/stop()`（worker 线程生命周期）、`post(event, t=None)`（`t` 缺省取 `clock()`；快捷键回调里传事件发生时刻）、`is_busy()`（RECORDING 或 PROCESSING）、`snapshot() -> UiState`、`set_mode(Mode)`、`set_auto_send(bool)`（经 `cfg.update` 持久化）。

`UiState` 定义在 controller.py：`phase: Phase, locked: bool, elapsed: float, level: float, message: str, flash: str | None, flash_kind: str | None ("ok"|"warn"|"error"), last_text: str | None, history_version: int`。`flash` 在设置后 `ok` 显示 1.5 s、`warn` 3 s、`error` 4 s，过期后 snapshot 返回 None。

事件：`trigger_down`、`trigger_up`、`other_key`、`cancel`、`tick`。

快捷键模式 `cfg.hotkey.mode`（每次处理事件时读取）：`toggle`（默认）或 `hold`。下表中不带「toggle」标注的行描述 `hold` 模式（v0.1 行为，保持不变）；toggle 模式的差异见表后带「toggle」标注的几行。

| 当前状态 | 事件 | 动作 |
|---|---|---|
| IDLE | trigger_down(t) | `target = output.frontmost_app()`；`recorder.start()`（失败 → flash error + 播放 error，保持 IDLE）；phase=RECORDING，locked=False，down_at=t；play("start")；若有 warmup 则后台线程调用 |
| RECORDING（未锁定） | trigger_up(t) | held = t − down_at；held < tap_threshold → locked=True（免提，继续录）；否则 → `finish()` |
| RECORDING（已锁定） | trigger_down | `finish()`；ignore_next_up=True |
| RECORDING（未锁定） | other_key | 视为组合键：`recorder.cancel()`，静默回到 IDLE，ignore_next_up=True |
| RECORDING | cancel | `recorder.cancel()` → IDLE；flash "已取消"（warn）；play("cancel") |
| RECORDING | tick | `recorder.elapsed ≥ max_seconds` → `finish()` |
| PROCESSING | trigger_down | 忽略；flash "上一段还在整理，请稍候"（warn）；ignore_next_up=True |
| PROCESSING | cancel | 设置 cancel_event；job_id += 1（作废当前任务）；→ IDLE；flash "已取消"；play("cancel") |
| 任意 | trigger_up 且 ignore_next_up | 清除标志，忽略 |
| IDLE | other_key / cancel / tick | 忽略 |
| toggle IDLE | trigger_down | 同 hold 的开始录音，但直接 locked=True（相当于已锁定的免提）；`tap_threshold_ms` 不起作用 |
| toggle RECORDING | trigger_down | `finish("toggle")` |
| toggle 任意 | trigger_up / other_key | 一律忽略（因此系统停用按键监听后补发的 `trigger_up` 不会截断录音；组合键不取消） |
| toggle | cancel / tick / PROCESSING 时的 trigger_down | 与 hold 相同（Esc 取消、超过 max_seconds 自动结束、处理中按键提示稍候） |

日志（INFO，写入 `logs/distill.log`）：开始录音（模式、目标 App）；结束录音（原因 `release` / `toggle` / `esc` / `max_seconds` / `other_key` / `too_short`，时长，峰值电平）。

`finish(reason)`（reason 只用于日志）：`audio, sr = recorder.stop()`；play("stop")；phase=PROCESSING；job_id += 1；新建 cancel_event；起 job 线程执行 `_run_job(job_id, audio, sr, target, cancel_event)`。

`_run_job`（任何异常都不能逃出；结束时若 job_id 仍为当前任务则回到 IDLE）：

1. `eff = cfg.effective(target.bundle_id if target else None)`
2. 若 `cfg.history.keep_audio` 且有 `save_audio`：先落盘，得到 audio_path（失败只记日志）。
3. `on_transcript(raw)` 回调：若历史开启，立刻 `history.add(HistoryRecord(status="processing", raw_text=raw, ...))`，记下 record_id（**先保存再整理，永不丢话**）。
4. `result = pipeline.process_audio(audio, sr, eff.mode, cancel_event, on_transcript)`；捕获 `Cancelled` → 历史标记 cancelled，结束。
5. 若任务已被作废（job_id 变了）→ 历史标记 cancelled，**不送达**，结束。
6. `result.final_text == ""` → flash `result.error or "没有识别到内容"`（warn）；若已有 record 则标记 empty；结束。
7. `status = output.deliver(result.final_text, target=target, auto_send=eff.auto_send and not result.fallback, send_key=eff.send_key)`
8. 历史：已有 record → `update(...)` 补全所有字段；否则 `add(...)`。history_version += 1。
9. 反馈：SENT → "✅ 已发送"；PASTED → "✅ 已粘贴"（若是终端安全规则导致未发送，追加"（终端中不自动发送）"）；COPIED → "📋 已复制到剪贴板"（warn）；FAILED → error。`result.fallback` 时 flash warn "整理失败，已粘贴原文（未发送）" + `feedback.notify(...)` + play("error")；否则 play("done")。
10. 异常兜底：记日志；flash error；play("error")；`feedback.notify("Distill 出错", msg)`；若已拿到识别原文则 `output.copy(raw)` 并提示"原文已复制到剪贴板"。

## 7. 处理流水线（`pipeline.py`）

```python
class Pipeline:
    def __init__(self, cfg: Config, transcriber: Transcriber | None, polisher: Polisher | None): ...
    stt_name: str   # transcriber.name，没有则为 "none"
    def process_audio(self, audio, sample_rate, mode, cancel=None, on_transcript=None) -> PipelineResult
    def process_text(self, text, mode, cancel=None) -> PipelineResult
```

`process_audio`：

1. `audio_seconds < cfg.audio.min_seconds` → 返回 final_text=""、error="录音太短"。
2. `peak(audio) < 1e-4` → final_text=""、error="没有检测到声音：请检查麦克风权限（系统设置 → 隐私与安全性 → 麦克风）"。
3. 识别（计时 stt_ms）；结果为空 → error="没有识别到语音内容"。
3a. 内容密度守卫：`seconds ≥ cfg.stt.density_check_min_seconds`（默认 8）且 `visible_len(raw) / seconds < cfg.stt.min_chars_per_second`（默认 0.2，0 = 关闭）→ 先调用 `on_transcript(raw)`（写入历史，永不丢话），再返回 final_text=""、error="识别到的内容太少，可能是背景声，未发送（原文已存入历史）"，不调用大模型。
4. 调用 `on_transcript(raw)`（异常只记日志）。
5. 检查 cancel → `raise Cancelled`。
6. `process_text(raw, ...)`，合并计时。

`process_text`：

1. `cleaned = apply_replacements(rule_clean(text), cfg.dictionary.replace)`
2. 满足以下任一条件则不调用大模型，final = cleaned：mode == RAW；`not cfg.llm.enabled`；polisher 为 None；`visible_len(cleaned) < cfg.llm.min_chars`
3. 否则 `out = polisher.polish(cleaned, mode, cancel)`；`Cancelled` 原样抛出；其他异常 → fallback=True、error=f"整理失败：{e}"、final=cleaned
4. final 再做一次 `apply_replacements`。

`cleanup.py`（保守，宁可少删）：`rule_clean(text)` 去掉开头的口头禅（嗯/呃/额/啊/唔/那个/就是 + 紧随的逗号或空白）、标点之间独立的"嗯/呃/额"、重复标点，strip；`apply_replacements(text, mapping)`；`visible_len(text)` = 非空白字符数。

## 8. 大模型层（`llm/`）

**client.py**：`LLMError(Exception)`（中文消息，可直接展示）；`ChatResult(text, model, prompt_tokens, completion_tokens, elapsed_ms)`。

- `OllamaClient(base_url, model, *, keep_alive="30m", num_ctx=8192, timeout=60.0)`：`POST /api/chat`，`stream: true`，body 含 `model, messages, keep_alive, think: false, options: {temperature, top_p, num_ctx, num_predict}`；逐行解析 NDJSON，累加 `message.content`（忽略 `message.thinking`），`done: true` 结束，读 `prompt_eval_count / eval_count`。遇到 `{"error": ...}` 或 HTTP 错误 → LLMError；HTTP 400 且错误含 `think` → 去掉 `think` 重试一次；404 / "not found" → `LLMError(f"Ollama 里找不到模型 {model}，请用 ollama list 查看，或运行 distill setup")`；连接失败 → `LLMError("连不上 Ollama（{base_url}），请先启动 Ollama")`。`list_models()` = `GET /api/tags`；`ping()`。
- `OpenAICompatClient(base_url, model, *, api_key="", timeout=60.0)`：`POST {base}/v1/chat/completions`（base_url 已以 `/v1` 结尾时不要重复），`stream: true`，解析 SSE `data:` 行的 `choices[0].delta.content`，`[DONE]` 结束；有 api_key 则加 `Authorization: Bearer`。`list_models()` = `GET /v1/models`。
- 两者 `chat(messages, *, temperature=0.2, max_tokens=512, cancel=None) -> ChatResult`：每个分块之间检查 `cancel.is_set()` → 关闭连接并 `raise Cancelled`；总耗时超过 timeout → LLMError("大模型超时")。用 `httpx`（connect 超时 3 s）。
- `make_client(llm_cfg)`。

**detect.py**：`DetectedBackend(backend, base_url, models)`；`detect_backends(timeout=0.6)` 依次探测 `ollama@http://127.0.0.1:11434`（/api/tags）、`openai@http://127.0.0.1:1234`（LM Studio，/v1/models）、`openai@http://127.0.0.1:8080`（llama.cpp / mlx_lm.server）。`pick_model(models)`：排除名字含 embed/embedding/vl/vision/llava/whisper/coder 的；按 qwen3 > qwen2.5 > qwen > llama3 > llama > 其他 排序，同族内优先名字含 7b/8b 的；无可选返回 None。

**prompts.py**：`PYRAMID_SYSTEM`、`CLEAN_SYSTEM`、`FEW_SHOT_PYRAMID`、`FEW_SHOT_CLEAN`（与 prompt.md 逐字一致）；`build_messages(text, mode, *, terms=(), model_name="") -> list[dict]`。

**postprocess.py**：`clean_output(text, fmt="plain")`、`suspicious(source, output)`、`cjk_ratio(text)`、`visible_len`（可从 cleanup 复用），规则见 prompt.md §7–§8。

**polisher.py**：`PolishError(Exception)`；`LLMPolisher(client, cfg)` 实现 `Polisher`：`model_name = client.model`；`polish()` = build_messages → chat（max_tokens 按 prompt.md §6）→ clean_output → suspicious（有问题则 raise PolishError(原因)）；`warmup()`：发送同样的 system + few-shot + `【原文】你好`、max_tokens=1，用来加载模型并填充前缀缓存；120 秒内不重复；**从不抛异常**。

## 9. 语音层（`audio/`、`stt/`）

**audio/utils.py**：`resample(audio, src_rate, dst_rate=16000)`（先做窗函数 sinc 低通再插值，仅用 numpy）；`to_mono_float32(audio)`；`write_wav(path, audio, sample_rate)`（16-bit PCM，标准库 wave）；`read_wav(path) -> (audio, sr)`；`peak(audio)`；`rms(audio)`。

**audio/recorder.py**：`SoundDeviceRecorder(device: str | None = None, max_seconds: float = 300)` 实现 `Recorder`；**在函数内部延迟 import sounddevice**（Linux 云端没有 PortAudio）。按设备默认采样率打开 `InputStream(channels=1, dtype="float32")`，回调中复制数据块并更新平滑后的音量 level（RMS × 8，截断到 1）；`stop()` 关流、拼接、重采样到 16 kHz 返回 `(audio, 16000)`；`cancel()` 关流丢弃；`input_device` 按名字子串匹配。打开失败抛 `RecorderError`（中文）。另提供 `list_input_devices() -> list[dict]`（index, name, default_samplerate, is_default）和 `record_seconds(seconds, device=None) -> (audio, 16000)`。

**stt/models.py**：模型清单 `MODELS`：
- `"sensevoice"`：sherpa-onnx 官方 SenseVoice（zh/en/ja/ko/yue）int8 模型，来自 `github.com/k2-fsa/sherpa-onnx/releases`（tag `asr-models`；实现时核实确切文件名与大小，优先只含 int8 的包）。解压到 `models/sensevoice/`，必须包含 `model.int8.onnx`、`tokens.txt`；保留 `test_wavs/`（doctor 自测用）；删除 fp32 的 `model.onnx` 以节省磁盘。
- `"silero_vad"`：`silero_vad.onnx`（同一 release），放在 `models/silero_vad.onnx`。

API：`model_path(name, root) -> Path`、`is_installed(name, root) -> bool`、`download(name, root, progress=None, proxy=None) -> Path`（httpx 流式下载到临时文件再改名；tar 安全解压；`proxy` 或环境变量 `DISTILL_GITHUB_PROXY` 作为 URL 前缀，供国内镜像使用）。

**stt/sensevoice.py**：`SenseVoiceTranscriber(model_dir, *, language="auto", num_threads=4, vad_model=None, vad_always=True, drop_bgm=False, allowed_languages=("zh","en","yue"), min_relative_level_db=0)`，`name = "sensevoice"`。`load()` 加锁、幂等，创建 `sherpa_onnx.OfflineRecognizer.from_sense_voice(..., use_itn=True)`。

`transcribe()` 的背景声过滤流程（`[stt]` 的 `vad_always` / `drop_bgm` / `allowed_languages` / `min_relative_level_db`）。默认值 `drop_bgm = false`、`min_relative_level_db = 0`（关闭）：真机复测中 SenseVoice 会把背景有音乐的正常说话标为 BGM，默认关闭以免丢掉自己的话。

1. 有 VAD 模型且（`vad_always` 或音频 > 20 s）→ 先用 silero VAD 切出人声片段（< 0.1 s 的丢弃；切不出片段返回空串）；否则整段作为唯一片段。
2. 每个片段单独批量解码，读取 sherpa-onnx 结果对象的 `text`、`lang`、`event`。已用真实 SenseVoice-Small 模型核实：`lang` 形如 `<|zh|>` / `<|en|>` / `<|yue|>` / `<|ja|>` / `<|ko|>`，`event` 形如 `<|Speech|>`（普通人声；词表中另有 `<|BGM|>`、`<|Laughter|>`、`<|nospeech|>` 等），`emotion` 形如 `<|NEUTRAL|>`。比较前去掉 `<|`、`|>` 并转小写。
3. 判定顺序 quiet → bgm → language，命中即丢弃：
   - quiet：片段 RMS 比本次最响片段低 `|min_relative_level_db|` dB 以上（需 ≥ 2 个片段；`min_relative_level_db = 0` 关闭）；
   - bgm：`drop_bgm` 且 `event == "bgm"`；
   - language：`language = "auto"`、`allowed_languages` 非空，且 `lang` 非空、非 `unknown` / `nospeech`、（按 `/` 拆开后）都不在列表里。
4. 保留的片段拼接（中文段之间不加空格，拉丁字母段之间加空格）；全部丢弃返回 `""`。
5. 日志（INFO）：片段总数 / 保留 / 丢弃；每个被丢弃片段的原因、时长、RMS、语言、事件、文字（日志只在本机）。

`Transcriber` 协议不变，`transcribe()` 仍返回 `str`。`make_transcriber` 从 `cfg.stt` 读取上述四个键，与 `language` 同样方式传入。

**stt/whisper_mlx.py**：`MlxWhisperTranscriber(model, *, language="auto")`，`name = "whisper"`；延迟 import `mlx_whisper`；中文时 `initial_prompt="以下是普通话的句子，使用简体中文和标点。"`。

**stt/__init__.py**：`SttUnavailable(Exception)`；`make_transcriber(stt_cfg, models_root) -> Transcriber`。模型缺失时抛 SttUnavailable("语音模型还没下载，请先运行 distill setup")。

## 10. macOS 层（`macos/`，S3）

所有 pyobjc / rumps 一律在函数或方法内部 import，保证 `import distill.macos.keys` 等纯逻辑模块在 Linux 上可导入、可测试。实现可参考 pynput 的 darwin 实现（成熟的 CGEventTap 用法），但不引入 pynput 依赖。

**keys.py（纯逻辑）**

| 名称 | keycode | 判断按下 |
|---|---|---|
| right_option | 61 | flagsChanged 且 `flags & 0x40`（NX_DEVICERALTKEYMASK） |
| right_command | 54 | `flags & 0x10` |
| right_control | 62 | `flags & 0x2000` |
| right_shift | 60 | `flags & 0x04` |
| fn | 63 | `flags & 0x800000`（kCGEventFlagMaskSecondaryFn） |
| f13–f19 | 105, 107, 113, 106, 64, 79, 80 | keyDown / keyUp（忽略自动重复） |

常量：Esc=53，Return=36，V=9；事件类型 keyDown=10、keyUp=11、flagsChanged=12；`DISTILL_EVENT_MARKER = 0x44535431`（写入我们自己合成事件的 kCGEventSourceUserData，回调遇到则直接放行）。`TriggerSpec`、`parse_trigger(name)`（非法名抛 ValueError，中文提示）、`trigger_label(name)`（"右⌥"、"右⌘"、"🌐 Fn"、"F13"…）。`KeyTracker(spec).feed(event_type, keycode, flags, autorepeat=False) -> str | None` 返回 `trigger_down` / `trigger_up` / `esc_down` / `esc_up` / `other_key` / None；对触发键去重（重复的 down 不再上报）。

**hotkey.py**：`HotkeyListener(trigger_name, controller)`；`start() -> bool`（起线程：`CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault, mask(keyDown|keyUp|flagsChanged), callback, None)` → 加入该线程的 CFRunLoop → `CFRunLoopRun()`；创建失败说明没有权限，返回 False 并设置 `error`）；`stop()`（`CFRunLoopStop`）。回调：收到 `kCGEventTapDisabledByTimeout / ByUserInput` 时立即 `CGEventTapEnable(tap, True)`；带我们标记的事件直接放行；`esc_down` 且 `controller.is_busy()` → `post("cancel")` 并**吞掉**（返回 None），同时吞掉对应的 `esc_up`；其余语义事件 `post(...)` 后原样放行（不吞修饰键事件）。回调 Python 对象要保持引用，防止被回收。回调内任何异常都要捕获，并原样返回事件。

**clipboard.py**：`snapshot() -> list[dict[str, bytes]]`（所有 pasteboardItems 的所有类型数据）；`restore(snap)`；`set_text(text, transient=True) -> int`（声明 `NSPasteboardTypeString` + `"org.nspasteboard.TransientType"`，让剪贴板管理器不记录；返回 changeCount）；`change_count()`；`get_text()`。

**apps.py**：`frontmost_app() -> AppInfo | None`（NSWorkspace）；`secure_input_active() -> bool`（Carbon `IsSecureEventInputEnabled()`，用 ctypes 调用，函数内加载；失败时记日志并返回 False）；`focused_is_secure_field() -> bool`（先看 `secure_input_active()`，为真即返回 True；否则看 AX：系统级 AXFocusedUIElement 的 AXSubrole == "AXSecureTextField"；AX 失败返回 False）。需要前一项是因为 Chrome 的网页读不到焦点元素，只有安全输入能认出里面的密码框（B-003，2026-12-14 真机证实）。

**paste.py**：`MacOutput(output_cfg)` 实现 `Output`。`deliver()`：

1. 有 target 且当前前台 pid ≠ target.pid → `copy(text)`（不恢复剪贴板）→ COPIED
2. `focused_is_secure_field()` → `copy(text)` → COPIED
3. 若 restore_clipboard：`snap = snapshot()`
4. `cc = set_text(text)`；sleep 30 ms；发送 ⌘V（keycode 9，flags 显式设为仅 Command）
5. sleep `paste_delay_ms`；auto_send 时发送发送键（enter：Return，flags=0；cmd_enter：Return + Command）→ SENT，否则 PASTED
6. 若 restore_clipboard：`restore_delay_ms` 后用 `threading.Timer` 恢复，前提是 `change_count() == cc`（期间用户又复制了别的就不恢复）
7. 任何异常 → 记日志，尽量 `copy(text)` → COPIED；连复制也失败 → FAILED

合成按键：`CGEventSourceCreate(kCGEventSourceStateHIDSystemState)` → `CGEventCreateKeyboardEvent` → `CGEventSetFlags` 显式设置（防止用户仍按着 ⌥ 导致变成 ⌥+Return）→ 设置标记 → `CGEventPost(kCGHIDEventTap, ev)`。

**permissions.py**：`accessibility(prompt=False) -> bool`（AXIsProcessTrustedWithOptions）、`listen_events(request=False) -> bool`（CGPreflightListenEventAccess / CGRequestListenEventAccess）、`post_events(request=False) -> bool`（CGPreflightPostEventAccess / CGRequestPostEventAccess）、`microphone_status() -> str`（AVCaptureDevice：authorized / denied / restricted / not_determined / unknown）、`request_microphone()`、`open_privacy_pane(name)`（accessibility → `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`；input_monitoring → `?Privacy_ListenEvent`；microphone → `?Privacy_Microphone`）。任何 API 不可用时返回保守值，不抛异常。

**sounds.py / notify.py**：`MacFeedback(ui_cfg)` 实现 `Feedback`。声音用 `subprocess.Popen(["afplay", "-v", "0.6", "/System/Library/Sounds/<名字>.aiff"])`，不阻塞：start=Tink，stop=Pop，done=Glass，error=Basso，cancel=Funk；`ui.sounds=false` 时静音。通知用 osascript，**通过 argv 传参**防注入：`osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' -e 'end run' <title> <message>`。

**hud.py**：`Hud`（只在主线程调用）。无边框、非激活（NonactivatingPanel）、忽略鼠标、`NSStatusWindowLevel`、`canJoinAllSpaces | stationary | fullScreenAuxiliary` 的 NSPanel；深色半透明圆角（layer cornerRadius 12）；宽 460 pt、高 44 pt，位于主屏 visibleFrame 底部居中、距底 90 pt；白色 14 pt 文字居中。`update(state: UiState, trigger_label: str)`：

| 状态 | 文案 |
|---|---|
| 录音中（按住） | `🔴 正在聆听 0:07 ▁▃▅▇  松开结束 · Esc 取消` |
| 录音中（免提） | `🔴 免提录音 0:07 ▁▃▅▇  再按 右⌥ 结束 · Esc 取消` |
| 整理中 | `💭 正在整理… 3s  Esc 取消` |
| flash | flash 文本（如 `✅ 已发送`、`⚠️ …`） |
| 空闲且无 flash | 隐藏 |

音量条：HUD 自己保留最近 8 个 level，用 `▁▂▃▄▅▆▇█` 画出。

**menubar.py**：`DistillMenuBar(cfg, controller, history, *, hotkey_ok: bool, hotkey_error: str | None)`，继承 `rumps.App`（`quit_button=None`，自己加退出项）。标题：空闲 `🎙`，录音 `🔴`，整理 `💭`，flash ok `✅`，warn/error `⚠️`；快捷键不可用时为 `🎙⚠️`。菜单：

1. 状态行（不可点）：`就绪：按住 右⌥ 说话 · 轻点免提 · Esc 取消` / `录音中…` / `整理中…` / `⚠️ 快捷键不可用：需要辅助功能/输入监控权限`
2. （仅权限缺失时）`打开「辅助功能」设置…`、`打开「输入监控」设置…`
3. `整理模式` ▸ 金字塔整理 / 仅润色 / 原话直出（勾选当前；点击 → `controller.set_mode`）
4. `自动发送（回车）`（勾选；点击 → `controller.set_auto_send`）
5. `最近记录` ▸ 最近 10 条（标题为 final_text 首行截断到 30 字 + 时间；点击 → 复制到剪贴板并 flash "已复制"）。`history_version` 变化时重建
6. `打开数据文件夹`（`open data_dir`）、`打开配置文件`（`open -t config.toml`）、`重新加载配置`
7. `退出 Distill`

rumps.Timer(0.1 s)：`snapshot()` → 更新标题、HUD；每 10 次 tick 调用 `controller.post("tick")`。

**app.py**：`run_app(cfg) -> int`：

1. 非 macOS → 打印"distill run 只支持 macOS；可以用 distill polish / transcribe / record 测试核心功能"，返回 2。
2. 日志；`HistoryStore`；`prune_audio`；`make_transcriber`（SttUnavailable → 打印提示并返回 1）；后台线程 `transcriber.load()`。
3. `make_client` + `LLMPolisher`；后台线程 `warmup()`；`Pipeline`；`SoundDeviceRecorder`；`MacOutput`；`MacFeedback`。
4. `save_audio` = 写到 `audio_dir()/YYYYmmdd-HHMMSS.wav` 的闭包；`Controller(...)`；`controller.start()`。
5. 权限：`accessibility(prompt=True)`、`listen_events(request=True)`；`HotkeyListener.start()`。
6. `NSApplication.sharedApplication().setActivationPolicy_(1)`（Accessory，不显示 Dock 图标、永不抢焦点）；`NSProcessInfo.beginActivityWithOptions_reason_` 防 App Nap（保留返回的 token）；SIGINT → `rumps.quit_application()`。
7. 终端打印一段中文使用说明（快捷键、模式、退出方式、日志位置）；启动菜单栏 App（启动后 HUD flash "Distill 已就绪：按住 右⌥ 说话" 3 秒）。

## 11. 历史记录（`history.py`）

SQLite（WAL，`check_same_thread=False` + 锁），表 `records`，列与 `HistoryRecord` 字段一一对应（`id INTEGER PRIMARY KEY AUTOINCREMENT`），并对 created_at 建索引。`HistoryStore(db_path)`：`add / update / get / recent(limit=20) / search(query, limit=50)`（raw_text 或 final_text LIKE）/ `last_id() / export(path, records)`（按后缀 .md / .json）/ `prune_audio(retention_days) -> int`（删除超期的 wav 文件并把 audio_path 置空；0 = 不清理）/ `close()`。

## 12. 依赖与打包（`pyproject.toml`，S1）

- 构建：hatchling，src 布局，包名 `distill-voice`，命令行入口 `distill = "distill.cli:main"`，`requires-python = ">=3.11"`，`.python-version` = `3.12`。
- 依赖：`numpy>=1.26`、`httpx>=0.27`、`tomlkit>=0.12`、`sounddevice>=0.4.6`、`sherpa-onnx>=1.10`；仅 darwin：`rumps>=0.4.0`、`pyobjc-framework-Quartz>=10`、`pyobjc-framework-Cocoa>=10`、`pyobjc-framework-ApplicationServices>=10`、`pyobjc-framework-AVFoundation>=10`。
- 可选 `whisper`：`mlx-whisper`（darwin + arm64）。
- 开发组（uv dependency-groups）：`pytest>=8`、`ruff>=0.6`。
- 包含 `src/distill/data/*.json`。pytest 标记 `integration`（需要已下载的模型）。ruff：line-length 110，target py311。
- 提交 `uv.lock`（通用解析，保证 Mac 上装到同样的版本）。

## 13. 命令行（`cli.py`，S1 实现；依赖其他模块的子命令在函数内延迟 import）

全局参数：`--config PATH`、`-v/--verbose`。不带子命令 = `run`。

| 子命令 | 行为 |
|---|---|
| `run` | `distill.app.run_app(cfg)` |
| `setup [--github-proxy URL] [--yes]` | `distill.bootstrap.run_setup(cfg, github_proxy=..., yes=...)`（S4） |
| `doctor [--quick] [--mic]` | `distill.doctor.run_doctor(cfg, quick=..., mic=...)`（S4） |
| `polish [TEXT] [--mode M] [--model NAME]` | 只跑整理（TEXT 缺省读 stdin）；打印结果 + 用时 + 模型；不需要任何权限 |
| `transcribe WAV [--polish] [--mode M]` | 只跑识别（可选再整理） |
| `record [--seconds 8] [--mode M]` | 录音 N 秒 → 识别 → 整理 → 打印（不粘贴）；音频存到 audio_dir |
| `bench [--models a,b] [--mode M] [--samples PATH]` | 跑评测样例，逐条打印输出、用时与检查结果，最后打印汇总表 |
| `history [--limit N] [--search KW] [--full] [--export PATH]` | 查看 / 搜索 / 导出历史 |
| `config [--path] [--edit]` | 打印配置路径 / 用编辑器打开 |
| `version` | 版本 |

`bench.py`：按 prompt.md §9 的检查规则判定；`--models` 为每个模型分别构造 client；单条失败不影响其他条。

## 14. 测试策略（云端能测什么）

| 层 | 云端测试方式 |
|---|---|
| config / paths / history / cleanup / postprocess / prompts / bench 检查规则 | 纯单元测试 |
| LLM client | 测试内起 `http.server` 线程，模拟 Ollama NDJSON 流与 OpenAI SSE 流、错误、`think` 400 重试、取消 |
| pipeline | 假 Transcriber + 假 Polisher：短句不调用模型、fallback、取消、on_transcript 回调 |
| controller | 假 Recorder/Pipeline/Output/Feedback/History + 假时钟 + `sync=True`：轻点免提、按住说话、组合键取消、Esc 取消、超长自动结束、处理中忽略触发、作废任务不送达、先写历史 |
| macos/keys | 纯逻辑：各触发键按下/松开判断、去重、Esc、其他键 |
| macOS 适配层 | 无法运行：`py_compile` + ruff + `scripts/verify_pyobjc_symbols.py`（下载 macOS 版 pyobjc 轮子，核对代码用到的每个 Quartz/AppKit/ApplicationServices/AVFoundation 符号都真实存在）+ 对照 rumps 源码核对 API |
| STT | 真实下载 SenseVoice + VAD，识别模型自带的 test_wavs（标记 integration） |
| 整理质量 | 云端无法运行 7B → 明早 `distill bench` 实测 |

## 15. 性能预算（M1 8 核 GPU，16 GB，Qwen2.5-7B Q4_K_M）

| 阶段 | 预计 |
|---|---|
| 开始录音（开麦） | < 0.2 s |
| SenseVoice 识别 15 s 音频 | 0.2–0.4 s |
| 提示词处理（前缀已缓存，约 60 个新 token） | ~0.5 s |
| 生成 ~60 token（约 12–15 tok/s） | ~4–5 s |
| 粘贴 + 发送 | ~0.3 s |
| **合计（15 s 口述）** | **约 5–6 s**；换 3B/4B 模型约 2–3 s |

首次请求若模型未加载需额外 2–5 s（开始录音时预热可覆盖）。`distill bench --models qwen2.5:7b,qwen2.5:3b` 实测后再定默认模型。

## 16. 路线图

- **v0.1（今晚）**：本文全部内容。
- **v0.2**：说话改写选中文字（Speak to edit）、翻译模式、按 App 的风格提示、基于历史的词典学习、设置窗口、用 py2app 打包 `Distill.app`（权限归属到 Distill.app 而不是终端）、开机自启。
- **v1.0（Mac App）**：原生 Swift（SwiftUI 菜单栏 + AVAudioEngine + sherpa-onnx Swift API + MLX Swift / Ollama），沿用本项目的提示词、配置格式与历史库结构；签名公证 DMG；开源发布。

## 17. 原生 Mac App 的交互契约（用户 2026-12-14 定稿）

只适用于原生 App（F-107）。§5–§11 仍是共同基础；本节与它们不同的地方，原生 App 以本节为准。v0.1 Python 版的行为不变。界面、文案全表和动效见 `docs/mac-app/design.md`，实施计划见 `docs/plans/0004-mac-app.md`。

| # | 契约 | 相对 §6–§10 的变化 |
|---|---|---|
| N1 | **误按 Esc 可恢复**：录音满 10 秒且有信号（峰值 ≥ 1e-4）时按 Esc，进入 6 秒的 `cancelled` 提示，音频保留在内存；点「恢复」按原目标 App 继续识别和整理。6 秒到期、开始新录音或退出 App 时丢弃。不满 10 秒或没有信号，直接丢弃，提示 1.5 秒 | RECORDING + cancel 不再一律丢弃 |
| N2 | **录音可以换麦克风**：每次录音前重新读取输入设备（同 F-112）；开始的 2 秒显示设备名。开头连续 3 秒、或说过话后连续 10 秒低于 0.02（平滑音量，RMS × 8）时提示，可当场换设备，已录的部分保留。**换设备不能漏话**：旧设备继续录，等新设备收到第一段声音再停旧设备；新设备 10 秒内没有声音数据就继续用旧设备并提示。启动设备不得占用主线程。判断有没有声音时，不计开始音响起的头 0.6 秒 | 新增。阈值只用于提示，是否识别仍按峰值 < 1e-4 判断 |
| N3 | **浮层可点击但不抢焦点**：取消、完成、恢复、换麦克风、查看、去打开 | 原 HUD 忽略鼠标 |
| N4 | **送达前检查焦点**，规则见下 | 原来只检查密码框和窗口切换 |
| N5 | **停留时长**：成功 1.5 秒；只复制、终端已粘贴、太短、没识别到内容 3 秒；整理失败、识别出错 4 秒；背景声和带按钮的提示 6 秒 | 原来按 ok / warn / error 分三档 |
| N6 | **提示音三种**：开始、结束、出错（`docs/mac-app/sounds/`）。完成和取消不出声 | 原来五种系统提示音 |
| N7 | **文案**按 `docs/mac-app/design.md` §3、§6，不用 emoji；经过大模型整理且成功时才写「整理完成」 | 替换 §6 第 9 步的文案 |
| N8 | **先建历史记录，再识别**：历史开启时，录音结束就新建 `processing` 记录并关联录音文件，识别出原文后立刻写入，再整理。识别出错或 App 中途退出，录音仍能从历史里找到 | §6 第 3 步在识别出文字后才建记录 |
| N9 | **录音边录边存**：历史开启时，录音中每秒把新增的声音写进 `recording/` 下的草稿；历史里有了这段录音（或原文）才删，取消和没录上的立刻删。上次中断的录音（录音中、识别中退出或崩溃），下次启动时识别出原文存入历史并通知，不整理、不粘贴、不发送；每段只重试一次。细则见 `docs/plans/0008-mac-recording-journal.md` | 原来录音结束前只在内存里 |
| N10 | **在 Distill 自己的窗口里说话**：光标在自己窗口的文本框里，只粘贴，**不按发送键**；不在文本框里，只复制。这条排在 N4 第 2 条之后，单独设置和全局的自动发送都不能改变它 | 原来没有自己的窗口 |
| N11 | **历史可以重新整理和删除**，规则见下 | 原来只能看最近 10 条并复制 |
| N12 | **固定替换执行几遍结果都一样**：左边的字已经是右边写法的一部分时不再换。例：「Claude → Claude Code」遇到「Claude Code」不动。例外：替换后的字和旁边的字又拼成左边时会再换，但不会越换越长 | §7 在大模型前后各替换一次，右边包含左边时会叠加成「Claude Code Code」 |
| N13 | **设置逐段读取**：一段读不出来，只有这一段用默认值；原始内容先另存到 `settings.unreadable`，再写回能用的设置，并告诉用户是哪几段 | 原来一处读不出来，全部设置和词典变回默认，下次改动覆盖旧内容 |
| N14 | **过期录音每天清理一次**：启动时，以及说完话时距上次清理超过 24 小时。改了保留时间后重新计 24 小时 | 原来只在启动时清理 |
| N15 | **首次引导**：第一次启动时，麦克风、辅助功能、语音模型有一项没准备好，就打开引导；三项都好（老用户升级）直接记为完成。之后只在语音模型不能用时自动打开。随时可以离开，下次从第一个没准备好的步骤开始。规则见下 | 新增。v0.1 在终端里运行 `distill setup` |
| N16 | **语音模型由 App 下载和检查**：只在用户点按钮后联网，只连固定地址，请求不带用户信息；每个文件核对大小和 SHA-256，不对就不装。规则见下 | 新增。v0.1 下载后不校验（B-001） |
| N17 | **语音模型不能用时不开始录音**：按快捷键时语音模型缺文件或无法加载，不打开麦克风，浮层直接说明并给 `去下载`。模型正在加载（启动后几秒）不算，照常录音 | 原来照常录音，说完才报「识别出错」 |
| N18 | **登录时打开以系统为准**：开关状态每次从系统登录项（`SMAppService.mainApp`）读取，不另存，不写进 `config.toml`。测试版不提供这个开关。规则见下 | 新增 |
| N19 | **离开时结束录音，离开过就只复制**：录音中系统睡眠（合盖）、锁屏或切换用户，立刻结束录音并照常处理已录部分；录音结束到送达之间发生过这三件事之一，只复制、不粘贴、不发送。规则见下 | 新增 |
| N20 | **短片段判错语言时再认一次**：因为语言被丢掉、不超过 2 秒的片段，按中文再识别一次，有内容就放回原位；丢了多少要计数，写进诊断。规则见下 | §9 第 3 步直接丢弃 |
| N21 | **没有文字的录音不自动清理**：历史里原文为空、状态是 `processing` 或 `error` 的记录，它的录音过期也保留，直到转出文字或用户删除记录；读不到历史库时一个都不删 | 原来只看文件日期 |
| N22 | **录音中麦克风消失就换系统默认**：指定的设备不在了，或在它上面重开失败过一次，换到系统默认输入，已录部分保留，浮层写新设备的名字 | N2 原来只在同一设备上重开 |
| N23 | **每次模拟按键之前都再看一次**：⌘V 之前看前台 App 和 N19；发送键之前重新走一遍 N4 和 N19。变了就不按：前者只复制，后者只粘贴，并告诉用户 | N4 原来只在开头判断一次 |
| N24 | **权限和按键状态会在运行中变**：每 5 秒核对辅助功能权限，没有了就提示并自动重试；没有权限时只复制，不写「已粘贴」；漏掉的松键要能自己恢复 | 新增 |
| N25 | **音量按分贝显示**：浮层声波和两处音量条都用同一个换算，−60 dBFS 为平，−18 dBFS 到顶。只管显示，N2 的阈值不变 | 原来直接用 RMS × 8，小声说话几乎不动 |
| N26 | **识别前先把小声的录音放大**，规则见下。只影响交给识别器的那一份，存下来的录音不变 | §9 直接识别 |
| N27 | **声音偏小就当场提示**：听到声音累计满 3 秒，其中不到一成达到 0.04（平滑音量，约 −46 dBFS）时提示，并写出麦克风名；大声起来就消失；换了麦克风重新计 | 新增 |
| N28 | **选的麦克风没接上，一开始录音就说**：浮层写 3 秒 `名字 没接上，在用 名字`，诊断里记下 | 原来只写日志 |

麦克风打开需要时间（实测 0.1–4.6 秒），所以原生版比 §6 多一个 `starting` 状态，完整状态表见 `docs/plans/0005-mac-core.md`。

N4 判断顺序（AX = macOS 辅助功能接口），命中即止：

1. 前台窗口已不是录音开始时的 App → 只复制。
2. 焦点是密码框，或系统正处于「安全输入」状态（`IsSecureEventInputEnabled()`）→ 只复制。
3. 焦点元素可编辑（角色是文本框、文本区或组合框，或选中文本范围可写）→ 粘贴，按设置发送。
4. 读不到焦点，或角色无法判断（部分 Electron、自绘界面）→ 按现有做法粘贴并发送。
5. 明确是不可编辑的控件（按钮、列表、图片、菜单等）→ 只复制。

第 4 条是有意的取舍：宁可沿用现有行为，也不让微信、浏览器这类 App 用不了。哪些 App 落在第 4 条，由技术验证实测并记录。

第 2 条为什么要查安全输入：实测 Chrome 的网页内容读不到焦点元素，只看角色会把网页里的密码框当成「无法判断」而粘贴并回车。浏览器在密码框获得焦点时会打开安全输入。已在 Chrome 和 Safari 真机证实（技术验证 S8）。

N10 判断自己窗口的焦点时，直接看窗口里当前接收输入的控件，不走辅助功能接口：向自己的进程发查询，主线程会等自己的回答。

N11 规则：

- **重新整理**：用原文按选定的模式再整理一次，不粘贴、不发送。成功才写回整理结果、模式、大模型名和耗时；状态（已发送、已粘贴……）描述的是当时的送达，不变。失败时旧结果不动，告诉用户原因。原文永远不变。
- 重新整理期间可以继续录音；同一条记录同一时间只整理一次。结果按记录编号写回，记录已删除就丢弃。
- **删除**：先从列表里消失，6 秒内可以撤销；到期、关窗口或退出 App 时才真正删除。先删录音文件，再删记录；文件删不掉就保留记录并告诉用户。只删除数据目录 `audio/` 里的文件，记录里指向别处的路径一律不碰。
- 6 秒内 App 崩溃，记录仍在：宁可没删掉，也不多删。
- 正在处理的记录（`processing`）不能删除，也不能重新整理。

N15 规则（计划 0011）：

- 「已完成」标记存在 UserDefaults 的 `onboarding.completed`，和设置的 JSON 分开存，所以设置读不出来（N13）时不会被当成第一次启动。不写进 `config.toml`。
- 「准备好」的意思：麦克风已授权；快捷键监听真的在运行（不只是系统报告已授权）；语音模型文件齐全、大小正确。
- 启动时（快捷键监听启动之后）判断一次：
  1. 已完成：语音模型缺文件或无法加载，才打开引导，直接到模型这一步；否则不打开。
  2. 未完成：三项都准备好，记为已完成，不打开；否则打开引导，从第一个没准备好的步骤开始。
  这时的语音模型状态来自快速检查（只看文件在不在、大小对不对）。启动时的完整检查和加载结束后，结果是缺文件或无法加载、窗口又没在引导里，就按同一条规则再判断一次（每次运行只一次）。
- 引导打开时，启动阶段不再弹系统的辅助功能授权窗口，由第 2 步的按钮来弹，免得两个窗口叠在一起。
- 点「开始使用」或「跳过」记为完成。中途关窗口不记，App 照常在菜单栏运行。
- 设置页的「首次引导：重新走一遍」从第 1 步开始。辅助功能和模型已经准备好的，可以直接继续；麦克风这一步仍要听到一次声音，顺便确认麦克风好用。
- 同一次运行中关掉窗口再打开，回到离开时的那一步；下次启动按上面的判断重新决定。
- 引导开着时从菜单或浮层去别的页面：离开引导，不记为完成。
- 「试一次」遵守 N10：在引导的输入框里只粘贴，不发送。点页面上的按键开始时，先把光标放回输入框。

N16 规则（计划 0011）：

- 文件清单（相对路径、字节数、SHA-256）和来源写在代码里。来源固定到 Hugging Face 上的一个提交，不跟随 main；先连 huggingface.co，连不上换 hf-mirror.com。一个地址连不上、15 秒没有数据或返回错误，就立刻换下一个；只有已经收到数据、下到一半断开时，才在同一个地址再续传一次（真机 M-107 发现：原来每个地址都试两次，要等约 30 秒才换）。语音检测文件 `silero_vad.onnx` 随 App 打包，不下载。
- 只在用户点「下载」「重试」「重新下载」后联网；不带 Cookie，不缓存；请求里没有任何用户信息。这不是遥测，「全部本地」的红线不变。
- 先下到 `models/.download/`，断了能续传。每个文件校验通过后，原子地改名到正式位置；在此之前旧文件不动。每个文件都对照同一份清单校验，所以中途断电也不会留下错的文件。
- 开始前检查剩余空间：还要下的字节数再加 200 MB，不够就说明还缺多少。
- 下载归 App 所有：关窗口不中断，退出 App 后下次续传。
- 检查：启动时比对每个文件的大小和修改时间，与上次校验通过时一致就算通过；不一致（包括第一次，以及手动放进去的文件）就在后台完整校验一次。校验通过的记录存在 `models/.verified.json`。
- 校验不一致但模型能加载：提示重新下载，不拦录音。缺文件或无法加载：按 N17 拦录音。
- 装好后立刻重新加载模型，不用重启；启动时因为没有模型而没做的事（找回中断的录音，N9）此时补做。
- 窗口回到前台时重新检查（手动放进或删掉了文件）：没装时每次都看；不一致或无法加载时，只有文件的大小或修改时间和上次检查时不同，才重新校验和加载。几次检查重叠时，只有最后开始的那次能写结果。

N18 规则（计划 0012）：

- 设置页出现、窗口回到前台时读一次系统状态。已启用 → 开；未注册 → 关；需要批准（用户在系统设置里关掉了）→ 关，说明 `在系统设置里被关掉了`，加按钮 `打开登录项设置`；找不到 → 关，说明 `系统找不到 Distill，没法设置`，开关仍可点（有资料说从没注册过的 App 也可能报「找不到」，不能把人锁住），点了失败就按出错处理。每次读到的状态和上次不同时写一行日志。注册或注销出错：开关保持原状，红字写原因，日志记错误码。
- 用户在系统设置里关掉的，App 不自动重新打开。
- 测试版和正式版是两个 App，都登录时打开会同时监听快捷键、粘贴两遍，所以测试版这一行写 `测试版不能登录时打开`，开关不可点。
- 正式版装在「应用程序」文件夹，用 `scripts/install-mac.sh` 安装，编译目录里不留第二份。

N19 规则（计划 0012）：

- 「离开」指三件事：系统睡眠（`NSWorkspace.willSleepNotification`）、锁屏（`com.apple.screenIsLocked`）、切换到别的用户（`sessionDidResignActiveNotification`）。显示器自己熄灭不算。
- 录音中（含 `starting`）离开：按结束键一样处理，N8、N9 照常；太短的按原规则丢弃。
- 浮层的屏幕在每次开始录音时选，即使上一次的结果还显示着。
- 录音结束到送达之间离开过：只复制，排在 N4 第 1 条之前，N10 也让位。浮层用「只复制」那几行现有的文字（`docs/mac-app/design.md` §3）；另发系统通知，因为送达时用户可能还没回来：标题 `睡眠前说的话已复制`（锁屏写 `锁屏前…`，切换用户写 `切换用户前…`），正文 `按 ⌘V 粘贴，文字也在历史里`（历史没存上时只写 `按 ⌘V 粘贴`）。整理失败退回原文时只发这一条，正文前加 `整理失败，复制的是原文。`，不再另发整理失败的通知。
- 醒来、解锁后：核对快捷键监听仍在运行，重查大模型服务。麦克风按 N2 在下次录音前重新读取。
- 诊断记录加 `endedBy`（录音为什么结束：`user` / `maxDuration` / `microphoneStopped` / `sleep` / `lock` / `sessionSwitch`）、`away`（录音结束后、送达之前离开的原因，没有就不写）和 `prepareMs`（录音结束到开始识别）。

N20 规则（计划 0013）：

- 只在 `language = "auto"` 且 `allowed_languages` 含 `zh` 时做。因为音量或音乐被丢的不救。
- 再识别用另外加载的、固定中文的识别器，用完就释放，加载失败就照旧丢弃。**不能**对主识别器调用 `SherpaOnnxOfflineRecognizerSetConfig`：它会把声音特征的参数改回默认值，之后每次识别都变差。
- 再识别的结果只有标点和语气词（嗯、啊、呃、额、唔、哦、噢）时仍然丢弃：安静的呼吸声也常被认成这些字。
- 诊断记录加 `segments`：总数、救回、因语言 / 音量 / 音乐丢弃的个数、丢弃的秒数。日志写同样的数字，不写文字。
- 救不回来的外语合计超过 2 秒：发通知 `有 6 秒的话没有写进去`，正文 `识别成了别的语言。` 有录音文件时加 `录音在历史里`。一个字都没留下时，历史里的原因写 `识别成了别的语言，没有保留文字`。

N26 规则（计划 0014）：

- 按 100 毫秒一块算音量。把第 95 百分位放大到 −26 dBFS；最响的一块不超过 −14 dBFS；最多放大 24 dB；本来就够响的不动，也不调小。
- 再加约 1 个 16 位最小单位的噪声，听不见。全零的停顿会让识别变差。噪声每次都一样，同一段录音的结果不变。
- **哪里有人说话，以原始录音为准**：在放大后的声音里切片段，只留下和原始录音里的人声重叠的，前后最多各多出 1 秒；原始录音里有、放大后反而没切到的，照样保留。不这样做，环境噪声放大后会被认成字。
- 放大了多少写进诊断（`segments.gainDb`）和日志。

N24 规则（计划 0013）：

- 没有权限了：停掉监听，菜单和首页按现有的「没有辅助功能权限」提示，发一次通知，每 2 秒重试；恢复后提示自动消失。
- 修饰键：别的按键事件的标志里既没有这一侧的位，也没有这一类的位（例如左右 Option 都没按着），而我们以为它按着，就当作松开。Esc 例外：只重置，不另发松开，由 Esc 自己取消。
- 醒来、解锁、切回用户、监听停掉时，按键状态重置，并把松开告诉状态机。

主窗口另有两项只用于原生 App 的设置，不写进 `config.toml`：

| 键 | 取值 | 默认 | 作用 |
|---|---|---|---|
| `ui.appearance` | `system` / `light` / `dark` | `system` | 主窗口的外观；浮层始终是深色 |
| `ui.show_in_dock` | 布尔 | `true` | 在程序坞显示；关掉后从菜单栏图标打开 |
