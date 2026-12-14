# 更新日志

格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本号遵循语义化版本。

## [0.1.0] - 未发布

### 新增
- 按键说话：右⌥ 按住说话、轻点进入免提、Esc 取消（快捷键可配置）。
- 本地录音（自动重采样到 16 kHz、设备选择、音量电平）。
- SenseVoice-Small 本地识别，长音频 VAD 分段，模型自动下载；可选 mlx-whisper。
- 本地大模型整理：Ollama 原生与 OpenAI 兼容接口，后端与模型自动探测与预热；按金字塔原理克制整理，输出后处理与守卫，失败退回原文。
- 粘贴到当前输入框并可自动回车发送，恢复原剪贴板；终端类 App 不自动发送、密码框不粘贴、窗口切换后只复制。
- 本地 SQLite 历史：先存后处理（永不丢话）、录音保留 7 天、搜索与导出。
- 菜单栏（状态、整理模式、自动发送开关、最近记录）、HUD、提示音与系统通知。
- 命令行：`polish`、`transcribe`、`record`、`bench`、`history`、`config`、`version`、`doctor`、`setup`。
- install.sh 一键安装、`distill setup` 安装向导与 `distill doctor` 环境自检；README 中文上手指南与 Mac 真机验证清单。
- Harness：台账、计划、进度日志、闸门 `scripts/check.sh`、架构测试、CI。
- 快捷键 toggle 模式（默认）：按一下开始、再按一下结束；`[hotkey] mode = "hold"` 可切回按住说话。
- 背景声过滤与内容密度守卫：背景音乐、非中英粤语片段、远处声源不进文字；纯背景声的录音不发送。
- 录音开始/结束原因与片段丢弃写入日志。

### 备注
- 全部本地运行，无联网遥测。
- 菜单栏、快捷键、粘贴等 macOS 行为待用户在真机上验证。
- 已知限制见 README「已知限制（v0.1）」。
