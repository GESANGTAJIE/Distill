# Distill 竞品分析：Typeless（及同类）

> 调研日期 2026-12-13。调研环境限制：typeless.com、第三方评测站无法直接抓取（域名未放行），**全部信息来自搜索摘要，未读到官网原文**。凡未能核实处均标"未核实"。第三方评测中有不少是竞品厂商（如 Voibe）撰写，已标注。

## 一句话结论

- Typeless 做对的事：**按住/按一下 Fn 就说，说完文字直接出现在任意应用里，并且自动去口头禅、去重复、自动排版**——"说的是草稿，出来的是成稿"。
- Distill 的定位：**完全本地（ASR + Ollama 本地 Qwen）、免费、输出按金字塔原理（结论先行）组织，并可自动粘贴 + 自动回车发送、本地历史**。Typeless 是云端订阅制（约 $12–30/月），这正是 Distill 的差异化空间。

## Typeless 产品概览

- 定位：AI 语音输入法／"AI Voice Keyboard"，主打"比打字快 4 倍"（来源：第三方目录转述的营销语，**无独立测试，未核实**）。
- 平台：Mac（Apple Silicon + Intel）、Windows、iOS、Android；个别来源还列了 Linux（**未核实**）。
- 时间线：iOS 约 2025-12 上线（Product Hunt 日榜第 1，12/24）；Android 2026-01-20 上线（日榜第 3）。不同来源对"各端是否都拿第 1"说法不一。
- 公司：Simply CA LLC，Palo Alto；创始人/CEO Huang Song，自称 Stanford 校友；成立年份来源冲突（2024 / 2025），一说孵化于 StartX（**未核实**）。

## 交互流程（Mac）

| 项 | 已知信息 | 可信度 |
|---|---|---|
| 主热键 | 默认 **Fn**，可自定义（有人建议改成右 Command 避免冲突）；Windows 默认 Alt+Space | 多来源一致 |
| 触发方式 | 评测称"按一下 Fn 开始 → 说话 → 再按一下 Fn 结束"（toggle）；是否支持"按住说话"（push-to-talk）**未核实** | 部分冲突 |
| 免提模式 | 第三方指南称 Fn+Space 为 hands-free；官方 release notes 则描述为"用各模式快捷键开始，再用主快捷键（默认 Fn）结束" | **来源冲突** |
| 多模式 | Dictate（听写）、Translate（翻译）、Ask anything（问答）三种模式，各有独立快捷键 | release notes（搜索摘要） |
| 系统权限 | 需要「辅助功能」+「麦克风」权限 | 多来源一致 |
| 使用 Fn 的坑 | 需把系统设置里"按 🌐/Fn 键时"改为"什么都不做"，否则 Typeless 收不到 | 第三方指南 |
| 悬浮提示 | 外观（浮条/波形/胶囊）**未核实**；移动端有"Typeless Bubble" | 未核实 |
| 提示音 | **未核实** | 未核实 |
| 插入方式 | 通过 Accessibility 检测当前文本框并插入；是粘贴还是模拟键入**未核实** | 未核实 |
| 自动发送 Enter | 未见任何来源提及，推断**不会**自动发送（**未核实**） | 未核实 |
| 取消 | 未找到 Typeless 的取消键说明（搜索中出现的双击 Esc 属于其他开源应用，**勿归于 Typeless**） | 未核实 |
| 单次时长上限 | 有评测称 6 分钟，另一评测称 9 分钟，**冲突** | 冲突 |
| 麦克风占用 | 有用户抱怨应用运行时麦克风需保持激活 | 单一来源 |

## AI 整理能力

已有来源支持的：
- **去口头禅 / 去重复**：几乎所有评测一致称赞。
- **自动排版**：自动整理成段落/列表（也是最常见的槽点，见下）。
- **语气润色**："refine your tone in every app"，应用商店文案；是否按具体 App 切换风格**未核实**。
- **个人词典**：App Store 称会自动保存你用过的人名/术语，下次写对（自动学习；是否可手动编辑**未核实**）。
- **多语言 / 混说**：支持多语种；日英混说有"中间多出空格"的报告。中文准确率、中英混说表现**未找到可靠信息**。
- **翻译**：移动端按住说话键上滑切换目标语言；Mac 有独立 Translate 模式。
- **对选中文字"说话改写"**（改短、换语气）：评测称支持，**官方细节未核实**。
- **Ask anything**：release notes 提到该模式；具体能力（联网？仅问答？）**未核实**。有评测称可通过语音打开应用/搜索（**未核实**）。
- **自我纠正**（"不对，我是说……"）：有宣传暗示，但未见明确来源，**未核实**。

## 历史记录与隐私

- 历史：官方宣传"on-device history"（历史存本机）；具体展示内容、是否可关闭**未核实**。
- 架构：**云端处理**。Typeless 自家隐私政策承认语音在云端服务器处理；竞品 Voibe 称其 2025-11 的逆向分析发现音频走 AWS us-east-2 并收集上下文信号（**竞品厂商说法，未独立核实**）。
- 官方口径：音频、转写、编辑内容均"不存储、不用于训练"，仅保留匿名使用统计（"zero data retention"）。
- 争议点：营销用语（隐私优先/on-device）与"实际云端处理"之间的矛盾，被多篇评测抓住。
- 有日本工程师在社交媒体建议"尽量避免使用"（细节**未核实**）。

## 定价

- 免费版：每周字数限额，**来源冲突**——8,000 词/周、4,000 词/周、官网现仅写 "limited words each week" 不给数字。
- Pro：最常见数字 **$12/月（年付，约 $144/年）**，或 **$30/月（月付）**；企业版定制。Trustpilot 用户吐槽"年付约 $150 太贵"。
- 以上均来自第三方，官方定价页**未能直接核实**。

## 用户评价

优点：
- 去口头禅和重复的效果好，成稿"像写出来的"；后续版本速度有提升。
- 跨平台（Mac/Win/iOS/Android）+ 跨应用可用。
- 自动词典省去手动维护。

槽点：
- **改得太多（over-editing）**：最常见抱怨；普通句子被擅自变成编号列表。
- **崩溃/丢字**：Trustpilot 用户称听写中卡死、已说内容丢失；App Store 有"按钮无反应、重装也没用"。
- **嘈杂环境**识别下降。
- **隐私矛盾**（见上）；离线不可用（云端）。
- **价格**偏贵；免费额度不透明、说法常变。
- 中英/日英混说时多余空格；单次时长上限 6–9 分钟。
- iOS 需要切到应用里开麦克风等摩擦。
- 注意：Product Hunt/Trustpilot/App Store 为用户提交，其余多为竞品站点评测，仅作模式参考。

## 其他竞品速览

- **Wispr Flow**：纯云端；Pro $15/月或 $144/年，无买断；免费版桌面约 2,000 词/周（评测站数字，**未核实官网**）。与 Typeless 最像，同样有隐私争议。交互可借鉴：按住说话 + 松开出字、自动词典。
- **Superwhisper**：可本地离线（含免费本地 Whisper 模型）；Pro $8.49/月、$84.99/年、$249.99 买断。特色是"Modes"（按场景自定义提示词/模型），值得借鉴：**按场景切换整理风格**。
- **VoiceInk**：开源 macOS 应用，本地 whisper.cpp；多数来源称 **GPL v3**（有评测称 GitHub 元数据显示 NOASSERTION，商用前应直接查 LICENSE）；源码免费自编译，付费 $25 买断含签名版/更新/支持（来源：Voibe/官网 FAQ 摘要）。AI enhancement 的具体后端（含 Ollama）本次搜索**未核实**，需看其仓库。可借鉴：按应用自动切换 Power Mode、本地词典替换、历史。
- **其他开源本地方案**：GitHub 上有大量 "hold fn → speak → 出字" 的小工具（Saymuse、voxim、holdfn、AFK 等，均为 on-device Whisper；AFK 自称 "Typeless-like STT + lexicon + light polish"）。证明 **hold-Fn + 本地 Whisper** 是成熟交互；这些项目的取消键（如双击 Esc）可作参考，但各自成熟度**未核实**。

## 对 Distill 的启示

### v0.1 必须借鉴
1. **Fn 作为默认热键**，并允许自定义；引导用户把系统"🌐/Fn 键"设置改为"什么都不做"；需要「辅助功能」+「麦克风」权限引导。
2. **按住说话为主**（简单可靠），可选 toggle/免提模式；明确的开始/结束状态。
3. **屏幕上必须有清晰的悬浮状态**（录音中 / 整理中 / 已插入 / 出错），Typeless 的外观未核实，但用户对"不知道有没有在录"的焦虑是共性。
4. **去口头禅、去重复**作为基础整理；**整理强度可控**，避免 Typeless 最大槽点"改太多"（默认保守，不擅自加列表）。
5. **永远保留原始转写**，整理失败/崩溃时不丢字（对应 Trustpilot 丢字抱怨）；先落盘再插入。
6. **明确的取消键**（如 Esc），取消时不插入、不发送。
7. 本地历史（原文 + 整理后），可一键复制/重新插入。

### 以后再做
- 个人词典（手动 + 自动学习），ASR 热词与 LLM 提示词同时注入。
- 按前台应用切换整理风格（参考 Superwhisper Modes / VoiceInk Power Mode）。
- 对选中文字"语音改写"、翻译模式、"Ask anything"。
- 中英混说的空格/标点后处理（Typeless 日英混说有多余空格问题）。
- 自我纠正（"不对，我是说……"）的专项提示词与评测。
- 长录音分段（避免 6–9 分钟类上限）。

### Distill 的差异化
- **完全本地**：ASR 与 Qwen 7B–8B（Ollama，M1 16GB）都不出本机，直接对标 Typeless/Wispr 的云端隐私争议；无订阅、免费。
- **金字塔原理输出**：结论先行、分层归纳——竞品主打"清理口语"，没有（据已核实信息）结构化重组。
- **自动粘贴 + 自动发送 Enter**：Typeless 未见此能力（**未核实**），适合在聊天框/AI 对话框里"说完即发"；需配套强取消与防误发机制（如仅在白名单应用启用、可一键关闭）。
- **本地透明历史**：全部可审计、可导出、可一键清除。
- 注意本地方案的风险：7–8B 模型延迟与中文整理质量需实测；M1 16GB 同时跑 ASR + LLM 的内存与首字延迟要预留预算。

## 参考来源

- https://www.laxis.com/blog/typeless-review/
- https://note.com/naoyukikubo/n/n8494c0c147de
- https://note.com/jolly_lily391/n/n83fbcc31e4f7
- https://top5soft.com/software/typeless-ai-voice-keyboard-review/
- https://bossai.tech/blog/typeless-review （竞品站）
- https://parrotnotes.app/blog/typeless-review
- https://knowledgegut.com/en/typeless-review/
- https://www.intriq.app/blog/what-is-typeless/
- https://www.getvoibe.com/resources/typeless-privacy-issues/ （竞品站）
- https://www.getvoibe.com/resources/typeless-review/ （竞品站）
- https://www.typeless.com/data-controls （仅见于搜索结果，未抓取）
- https://www.typeless.com/help/release-notes/macos （仅见于搜索摘要）
- https://www.typeless.com/about
- https://apps.apple.com/us/app/typeless-ai-voice-keyboard/id6749257650
- https://play.google.com/store/apps/details?id=com.typeless.mobile
- https://www.trustpilot.com/review/typeless.com
- https://www.producthunt.com/products/typeless-2/reviews
- https://rantbase.app/review/typeless-ai-voice-keyboard-6749257650
- https://linguax.app/docs/push-to-talk/typeless-mouse-button-mac
- https://spokenly.app/blog/superwhisper-vs-wispr-flow
- https://voiceboard.online/superwhisper-vs-wispr-flow/
- https://tryvoiceink.com/faq
- https://www.getvoibe.com/resources/voiceink-review/
- https://github.com/yuchenlin/afk
- https://github.com/SawarSingh/saymuse
- https://github.com/tendant/voxim
- https://github.com/weidhaus/holdfn
