# Distill

按住一个键说话，**本地**语音识别 + **本地**大模型把口语按「金字塔原理」整理成结论先行的文字，自动粘贴到当前输入框并发送。全部在你的 Mac 上完成，不联网、不收费。

> v0.1：Python 菜单栏原型（从终端启动）。最终形态是原生 Mac App。

## 特性

- **按键说话**：右 ⌥ 按一下开始录音，再按一下结束并处理；Esc 取消。（想要「按住说话、松开结束」，在配置里设 `[hotkey] mode = "hold"`。）
- **本地识别**：SenseVoice-Small（中/英/日/韩/粤，中英混说友好），10 秒音频约零点几秒出结果。
- **金字塔整理**：多要点时「结论先行 + 分点」，单一要点或短句只润色不改写（克制，不会把一句话硬拆成列表）。三种模式：金字塔整理 / 仅润色 / 原话直出。
- **自动粘贴 + 自动发送**：任意 App 都能用；终端类 App 默认只粘贴不回车；密码框不粘贴；整理失败时粘贴原文且不发送。
- **永不丢话**：识别出文字后先写进本地历史，再整理、再粘贴；录音文件保留 7 天。
- **全部本地**：历史是本机 SQLite，没有任何联网遥测。

### 和 Typeless 对比

| | Distill | Typeless（据公开资料） |
|---|---|---|
| 语音识别与整理 | 本地（SenseVoice + 你自己的本地大模型） | 云端处理 |
| 费用 | 免费 | 订阅制（免费版有字数限额） |
| 金字塔式整理（结论先行） | 有，可切换模式 | 以自动排版 / 润色为主 |
| 自动发送（粘贴后按回车） | 有，可按 App 开关 | 未见说明 |
| 历史记录 | 在本机，可搜索、可导出 | 本机历史 |
| 平台 | macOS（v0.1） | Mac / Windows / 手机 |

详见 [docs/competitive-analysis.md](docs/competitive-analysis.md)。

---

## 🌅 明早上手

> 约 20 分钟。每步都写了命令和预期结果；某一步不对，直接跳到第 8 步把信息发给 Claude。

**0. 确认本地模型。** 在终端运行：

```bash
ollama list
```

预期：列表里有千问（如 `qwen2.5:7b`、`qwen3:8b`）。模型不在 Ollama 里（LM Studio / GGUF / MLX），看文末「附录」。Ollama 没启动就先打开 Ollama 应用。

**1. 获取代码。**

```bash
git clone -b claude/pensive-pasteur-m7p7tg https://github.com/GESANGTAJIE/Distill.git && cd Distill
```

预期：进入 `Distill` 目录。

**2. 一键安装。**

```bash
./scripts/install.sh
```

国内网络（PyPI 慢）加 `--cn`：`./scripts/install.sh --cn`。（镜像只用于这次下载，装完会恢复 `uv.lock`，不影响之后 `git pull` 更新。）预期：依次出现 5 个步骤，下载约 160 MB 的语音模型（带进度条），自动探测并选好你的本地大模型，最后打印「安装完成」和下一步提示。可以重复运行。语音模型下载失败时见下方常见问题「下载失败」。

**3. 先测「大脑」（整理）——不需要任何权限。**

```bash
uv run distill polish "嗯那个我觉得这个方案可以然后明天我们开会讨论一下顺便把预算也定了"
uv run distill bench
```

预期：`polish` 打印整理后的文字，并在最后一行显示模型名和耗时；`bench` 逐条跑评测样例并给出通过数。想对比 7B 与更小的模型：`uv run distill bench --models qwen2.5:7b,qwen2.5:3b`（模型名换成你 `ollama list` 里有的）。

**4. 再测「耳朵」（录音 + 识别）。**

```bash
uv run distill record --seconds 8
```

预期：第一次会弹出「终端想要使用麦克风」，点「好」；开始录音后对着麦克风说一两句话，8 秒后打印识别并整理后的文字。如果弹窗后没有结果，重新运行一次。

**5. 授权（让快捷键和粘贴能工作）。** 打开 系统设置 → 隐私与安全性：

- **辅助功能**：打开「终端」
- **输入监控**：打开「终端」

然后按 **⌘Q 完全退出终端**，再重新打开终端（不退出重开，权限不会生效）。用 iTerm2 / Warp 等就给那个 App 授权。

**6. 启动。**

```bash
cd Distill && uv run distill
```

预期：菜单栏出现 🎙，屏幕上提示「Distill 已就绪」。

**7. 实测。** 先在「备忘录」里试（按一下右 ⌥，说一句话，再按一下，文字会出现在光标处），再去微信 / Claude 网页等地方试。完整的逐项用例和记录表见 [docs/mac-checklist.md](docs/mac-checklist.md)。

**8. 出问题时：**

```bash
uv run distill doctor > ~/Desktop/distill-report.txt 2>&1
tail -n 80 ~/Library/Application\ Support/Distill/logs/distill.log >> ~/Desktop/distill-report.txt
```

把桌面上的 `distill-report.txt` 内容发给 Claude。`doctor` 会逐项检查系统、依赖、配置、权限、麦克风、语音模型和大模型，并给出具体的修复提示（`uv run distill doctor --mic` 会额外录 1 秒检测麦克风）。

---

## 日常使用

**快捷键**（默认右 ⌥，可在配置里改；默认是「切换」模式 `[hotkey] mode = "toggle"`）：

| 操作 | 效果 |
|---|---|
| 按一下右 ⌥ | 开始录音（松手后继续录，想说多久说多久） |
| 再按一下右 ⌥ | 结束录音，开始处理并粘贴 |
| Esc | 取消录音或处理中的任务 |
| 录音中按别的键 / 松开触发键 | 不受影响，继续录音 |

想用「按住说话」：把配置改成 `[hotkey] mode = "hold"`，然后重启 Distill。此模式下：按住右 ⌥ 说话、松开即处理；轻点一下 = 免提录音，再点一下结束；按住时按了别的键视为组合键，静默放弃本次录音。

**三种整理模式**（菜单栏 → 整理模式 切换，也可在配置里设默认）：

- **金字塔整理**：多个要点时结论先行、分点；只有一个要点时只润色。
- **仅润色**：去口头禅、纠正明显错误、加标点，不重组结构。
- **原话直出**：只做规则清理，不调用大模型（最快）。

**菜单栏 🎙**：显示状态；整理模式；自动发送开关；最近记录（点一条复制到剪贴板）；打开数据文件夹 / 配置文件；重新加载配置；退出。录音时图标变 🔴，处理时变 💭。

**终端里默认只粘贴、不回车。** 在终端（Terminal、iTerm2、Warp、Ghostty 等）里说话，文字会粘贴到命令行，但不会自动按回车，防止误执行。想在终端里（比如用 Claude Code）也自动回车，在配置文件里加：

```toml
[apps."com.apple.Terminal"]
auto_send = true
```

iTerm2 的 bundle id 是 `com.googlecode.iterm2`。每个 App 还可以单独设 `mode`、`send_key`。

**历史记录：**

```bash
uv run distill history                    # 最近 20 条
uv run distill history --search 预算      # 搜索
uv run distill history --limit 5 --full   # 显示原文和错误
uv run distill history --export ~/Desktop/distill.md   # 导出（.json 或 .md）
```

## 配置

配置文件：`~/Library/Application Support/Distill/config.toml`（`uv run distill config --path` 打印路径，`uv run distill config --edit` 打开编辑；改完在菜单栏点「重新加载配置」即可，但 `[hotkey]` 和 `[llm]` 的改动要退出 Distill 再重新 `uv run distill` 才生效）。文件里每一项都有中文注释。关键项：

| 配置项 | 说明 |
|---|---|
| `[hotkey] trigger` | `right_option`（默认）/ `right_command` / `right_control` / `right_shift` / `fn` / `f13`–`f19` |
| `[output] mode` | `pyramid` / `clean` / `raw` |
| `[output] auto_send` | 粘贴后是否自动发送；`send_key` 可选 `enter` / `cmd_enter` |
| `[llm] backend / base_url / model` | 大模型后端、地址、模型名（`distill setup` 会自动写入） |
| `[llm] min_chars` | 少于这么多字的短句不调用大模型 |
| `[hotkey] mode` | `toggle`（默认，按一下开始、再按一下结束）/ `hold`（按住说话） |
| `[stt] language` | `auto`（默认）/ `zh` / `en` / `ja` / `ko` / `yue` |
| `[stt] vad_always` | 默认 `true`：所有录音都先切出人声片段再识别 |
| `[stt] drop_bgm` | 默认 `false`：开启后丢弃被识别为背景音乐的片段（如手机放歌）。默认关闭：真机复测中 SenseVoice 会把背景有音乐的正常说话标为 BGM，开启会丢掉自己的话 |
| `[stt] allowed_languages` | 默认 `["zh", "en", "yue"]`：`language = "auto"` 时丢弃其他语言的片段；`[]` = 不过滤 |
| `[stt] min_relative_level_db` | 默认 `0` = 关闭；设为 `-20` 等负值时丢弃比最响片段轻这么多 dB 的片段（远处的声音）。默认关闭的原因同 `drop_bgm`：背景音乐比人声响时会误丢人声 |
| `[stt] min_chars_per_second` / `density_check_min_seconds` | 默认 `0.2` / `8`：长录音识别出的字数过少（多半是背景声）时不粘贴不发送，原文仍存入历史 |
| `[audio] input_device` | 麦克风名称（包含即可），留空 = 系统默认 |
| `[history] audio_retention_days` | 录音保留天数，默认 7 |

**词典**：`[dictionary] terms` 里放常用专有名词，帮大模型纠正识别错误；`[dictionary.replace]` 放固定替换，例如 `"克劳德" = "Claude"`。

**每个 App 单独设置**：`[apps."bundle.id"]` 下可设 `mode` / `auto_send` / `send_key`，例如微信用「仅润色」：

```toml
[apps."com.tencent.xinWeChat"]
mode = "clean"
```

## 模型

**语音识别：SenseVoice-Small（int8）**。下载约 160 MB，解压后约 230 MB，在 `~/Library/Application Support/Distill/models/sensevoice/`；另有 0.6 MB 的 Silero VAD（长录音自动切段）。由 `distill setup` 下载，已有则跳过。

**本地大模型**：任何 Ollama 或 OpenAI 兼容接口的模型。`distill setup` 会按「千问 → Llama、7B/8B 优先」自动挑选。参考速度（M1 / 16 GB，Qwen2.5-7B Q4_K_M，口述 15 秒）：

| 阶段 | 预计 |
|---|---|
| 语音识别 | 0.2–0.4 s |
| 大模型整理（约 12–15 tok/s） | 约 4–5 s |
| 粘贴 + 发送 | 约 0.3 s |
| **合计** | **约 5–6 s**；换 3B / 4B 模型约 2–3 s |

首次请求要加载模型，会多 2–5 s（启动和开始录音时会预热）。这只是估算，用 `uv run distill bench --models a,b` 在你的机器上实测 7B 与 3B / 4B 的速度和质量，再决定默认模型，用 `uv run distill config --edit` 把 `[llm] model` 改成你选的，然后重启 Distill。嫌慢就切到「原话直出」或「仅润色」。

### 附录：把你的模型接进来

**Ollama**（默认）：`ollama pull qwen2.5:7b`，保持 Ollama 运行。配置 `backend = "ollama"`、`base_url = "http://127.0.0.1:11434"`。

**LM Studio**：加载模型后在 Developer 页启动本地服务（默认端口 1234），然后：

```toml
[llm]
backend = "openai"
base_url = "http://127.0.0.1:1234"
model = "LM Studio 里显示的模型名"
```

**GGUF 文件**：用 Ollama 导入。新建文件 `Modelfile`，内容一行 `FROM /绝对路径/你的模型.gguf`，然后：

```bash
ollama create my-qwen -f Modelfile
ollama list    # 确认出现 my-qwen
uv run distill setup
```

也可以直接用 llama.cpp 的 `llama-server`（默认 8080 端口），按 OpenAI 兼容方式配置，`base_url = "http://127.0.0.1:8080"`。

**MLX**：`pip install mlx-lm`（或 `uv tool install mlx-lm`），启动服务：

```bash
mlx_lm.server --model mlx-community/Qwen2.5-7B-Instruct-4bit --port 8080
```

配置 `backend = "openai"`、`base_url = "http://127.0.0.1:8080"`、`model` 填同样的模型名。

本机地址（127.0.0.1 / localhost）的请求不走系统代理，开着 Clash 等代理软件也不会影响。

---

## 常见问题

**快捷键没反应。** 按顺序检查：① 系统设置 → 隐私与安全性 → 辅助功能 / 输入监控，给你运行 `distill` 的那个终端 App 打开；② 授权后必须 ⌘Q 完全退出并重新打开终端；③ 菜单栏图标若是「🎙⚠」，点开菜单有直达设置的入口；④ `uv run distill doctor` 看「权限」一节。

**终端的「安全键盘输入」。** 终端 App 菜单「终端 → 安全键盘输入」如果被勾选（或某个密码管理器 / 登录框正在占用），系统会屏蔽所有全局按键监听，快捷键会失灵。取消勾选；如果没勾选仍失灵，关掉正在显示密码框的 App 再试。

**只粘贴、没发送。** 可能原因：当前 App 是终端类（默认不回车，见上文开启方法）；整理失败退回了原文（失败时不自动发送，状态栏会提示）；菜单栏「自动发送」被关了；目标窗口在处理期间被切换（此时只复制到剪贴板，按 ⌘V 自己粘贴）。

**太慢。** 先看 `distill polish` 末尾的耗时分段：识别通常不到 1 秒，慢在大模型。换小模型（3B / 4B）、把常用的 App 设成「仅润色」或「原话直出」、调大 `[llm] min_chars` 让短句跳过大模型。第一次请求慢是加载模型，正常。

**识别成了粤语 / 英文 / 日文。** 自动语种判断偶尔会错，把 `[stt] language` 设为 `"zh"`。

**想用 Fn 键。** 配置 `trigger = "fn"`，并在 系统设置 → 键盘 → 「按下 🌐 键时」选「不执行任何操作」，否则系统会抢走这个键。

**剪贴板。** Distill 通过「剪贴板 + ⌘V」粘贴，之后约 1 秒自动恢复你原来的剪贴板（`[output] restore_clipboard`）。剪贴板里的富文本 / 图片会尽量保留。

**下载失败（语音模型在 GitHub）。** 设置镜像前缀后重试，例如 `DISTILL_GITHUB_PROXY=https://ghfast.top/ uv run distill setup`，或 `uv run distill setup --github-proxy https://ghfast.top/`（镜像站会变，换一个可用的即可）。也可以按终端里打印的地址手动下载，解压到提示的目录。

**uv 下载 Python 很慢或失败。** Distill 用 Python 3.12，本机没有时 uv 会从 GitHub 下载。可以先 `brew install python@3.12`，再重跑 `./scripts/install.sh`（uv 会直接用它）。

**数据在哪。** 全部在 `~/Library/Application Support/Distill/`：`config.toml`、`history.db`、`audio/`、`models/`、`logs/distill.log`。设置环境变量 `DISTILL_HOME` 可以换位置。

**卸载。** 删除克隆下来的 `Distill` 目录和 `~/Library/Application Support/Distill/`，并在系统设置的辅助功能 / 输入监控里去掉终端的授权（如果不再需要）。

## 隐私

语音识别、整理、历史全部在本机完成，没有账号、没有云端调用、没有遥测。唯一的联网行为是第一次安装时从 GitHub 下载语音模型（以及你自己用 uv / pip 安装依赖）。大模型只连接你本机的服务（127.0.0.1）。

## 项目结构与开发

- [CLAUDE.md](CLAUDE.md)：项目驾驶手册（每个会话先读）
- [docs/](docs/)：`design.md` 架构设计、`prompt.md` 提示词、`harness.md` 工程规则、`plans/` 执行计划、`progress.md` 进度、`features.json` 功能台账、`mac-checklist.md` Mac 真机验证清单
- `src/distill/`：核心逻辑（`llm/` `stt/` `audio/` 与流水线、配置、历史）；`src/distill/macos/`：只能在 Mac 上运行的系统层
- `scripts/check.sh`：质量闸门（`--full` 另加集成测试），改了 `mac/` 再跑 `scripts/check-mac.sh`；`scripts/install.sh`：一键安装
- 开发：`uv sync && scripts/check.sh`。项目按「分工代理」协作：Opus 设计与评审，Sonnet 实现，Haiku 做机械任务（见 `.claude/agents/`）。

## 已知限制（v0.1）

- 菜单栏「重新加载配置」不会重建快捷键和大模型连接：改 `[hotkey]`、`[llm]` 后要重启 Distill。
- 处理中按 Esc：任务立即作废、不会粘贴；但本地大模型可能还要一两秒才停下（还没吐出第一个字时无法立刻打断）。
- 权限挂在终端上（辅助功能、输入监控、麦克风），换终端 App 要重新授权；v0.2 打包成 App 后解决。
- 「终端不自动回车」按 App 识别：VS Code、Cursor 等编辑器的内置终端会被当作编辑器，照常自动回车。需要时单独设置，例如 `[apps."com.microsoft.VSCode"]` 下写 `auto_send = false`。

## 路线图

- **v0.1（当前）**：菜单栏原型，本文档里的全部功能。
- **v0.2**：说话改写选中的文字、翻译模式、按 App 的风格提示、基于历史的词典学习、设置窗口、打包成 `Distill.app`（权限归属到 App 而不是终端）、开机自启。
- **v1.0**：原生 Swift Mac App，签名公证，开源发布。

## 许可证

MIT，见 [LICENSE](LICENSE)。
