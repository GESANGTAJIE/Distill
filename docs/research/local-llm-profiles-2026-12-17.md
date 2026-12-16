# 本机可用的开源大模型档案（2026-12-17）

**目标电脑**：Apple M1，16 GB 内存，Ollama 0.40.22，显存上限 10.7 GB。
**用途**：把中文口述整理成有条理的文字。最看重不漏内容，其次是不把提问当成问题来回答，再次是条理和速度。

体积取自 Ollama 的下载清单或 Hugging Face 的文件列表，许可证和日期取自 Hugging Face，都在 2026-12-17 直接打开官方来源核对过。文末链接当天都能打开。

## 结论

| 用途 | 模型 | 把握 |
|---|---|---|
| **现在就用** | qwen3:8b | 有本机实测：漏得最少，体积小 |
| **最值得试** | MiniCPM5-15B-A2.5B | 只有公开资料：理论上快很多，忠实度未知，内存偏紧 |
| 想更快 | qwen3:4b | 只有公开资料：体积是 8b 的一半，英文榜单上的忠实度接近 8b |

「性价比最高」目前只能确定到 qwen3:8b。后两个要在这台电脑上测过才能下结论：我们已经遇到过一次，更新的 qwen3.5:9b 反而漏得更多。

## 本机实测（2026-12-16）

20 段专门编写的长口述（137–405 字），每个模型各整理 2 次，共 640 条要点；另有 6 段提问或命令，各 2 次。

| | qwen3:8b | qwen3.5:9b | qwen3.5:4b |
|---|---|---|---|
| 漏掉的要点 | 20（3.1%） | 61（9.5%） | 95（14.8%） |
| 该分点时分了点 | 14/34 | 28/34 | 20/34 |
| 没有整理，而是回答或拒绝 | 2/12 | 0/12 | 2/12 |
| 现有评测样例 | 5/9 | 9/9 | 6/9 |
| 每段用时（中位数） | 10.8 秒 | 9.6 秒 | 7.1 秒 |
| 写字速度 | 11.7 tokens/s | 12.6 tokens/s | 14.2 tokens/s |

局限：口述是编写的，不是真实录音；要点用关键词判断，个别换了说法的可能误判；qwen3.5:9b 两次都把「九点半到十一点半」写成「9:30–10:30」。

## 公开数据：会不会编造

Vectara 幻觉榜（2026-11-30 更新），测的是摘要里有多少编造的内容，越低越好。**只测英文，也不测漏内容**，只能当线索。

| 模型 | 编造率 |
|---|---|
| gemma-3-12b | 4.4% |
| **qwen3-8b** | **4.8%** |
| gemma-4-26b-a4b / gemma-4-31b | 5.2% / 7.4% |
| qwen3-14b | 5.4% |
| **qwen3-4b** | **5.7%** |
| qwen3.6-27b | 9.9% |
| qwen3.5-35b-a3b / qwen3.5-27b | 10.5% / 12.1% |
| ministral-3-8b | 21.7% |

Qwen3 比 Qwen3.5 更忠实，和本机实测的方向一致。榜上没有 MiniCPM5、Gemma 4 12B、Granite 4.2 和 Qwen3.5-9B。没有查到中文的同类榜单。

## 模型档案

六个候选都是 Apache 2.0 许可证，可以商用，也可以随开源软件使用。

### 1. Qwen3-8B（正在用）
- 阿里，2025-04；81.9 亿参数；Ollama `qwen3:8b`，5.23 GB
- 关闭思考：`think: false`，Distill 已支持
- 优点：本机实测最忠实。缺点：长口述常不分点，偶尔会执行口述里的命令

### 2. MiniCPM5-15B-A2.5B（最值得试）
- OpenBMB（面壁智能），2026-11；总共 150 亿参数，每个字只动用 25 亿（混合专家结构）；模型卡标明支持中文
- 4bit 版（Q4_K_M）9.12 GB，官方说明写明适合 16 GB 的电脑。另有第三方 3bit 版约 7–8 GB，质量会下降
- 速度：官方只给了 iPhone 18 Pro Max 上 52 tokens/s，**没有 M1 的数据**
- 能不能运行：本机 Ollama 的引擎里已包含它的支持代码，还没有实际加载过
- 风险一：官方说明写着，在 Ollama 的聊天接口里它总是先思考再回答。关不掉的话会慢得不能用，要改 Distill 的调用方式
- 风险二：运行时约占 10 GB 内存，同时开着设计或剪辑软件可能会卡
- 风险三：没有任何忠实度数据
- Ollama 上的 `openbmb/minicpm5` 是 1B 左右的小模型，不是这一个，不要下错

### 3. Qwen3-4B（更快的备选）
- 阿里，2025-04；40.2 亿参数；Ollama `qwen3:4b`，2.50 GB
- 和正在用的模型同系列，Distill 不用改。省下的时间可以用来做第二遍核对
- 风险：中文长口述会漏多少，没有数据

### 4. Gemma 4 12B
- Google，2026-05；119.6 亿参数；Ollama `gemma4:12b`，8.02 GB
- 多语言问答（MMMLU）83.4%。同系列大模型的编造率 5.2–7.4%，12B 没有数据
- 体积比现在大一半，按内存带宽估计会明显更慢，不符合「不牺牲时间」

### 5. Granite 4.2 8B
- IBM，2026-08；87.9 亿参数；Ollama `granite4.2:8b`，5.35 GB
- 官方测试过的语言包含中文，可关闭思考。没有查到中文质量或忠实度的数据

### 6. Qwen3.5-9B（已测，不推荐作默认）
- 阿里，2026-02；96.5 亿参数；Ollama `qwen3.5:9b`，6.55 GB
- 条理最好，不会回答提问，但漏内容是 8b 的 3 倍

## 这台电脑跑不了或不合适

| 模型 | 体积 | 原因 |
|---|---|---|
| Qwen4-35B-A3B | 36.98 GB | 装不下 |
| GLM-4.7-Flash | 19.02 GB | 装不下 |
| Qwen3.6-27B | 17.77 GB | 装不下 |
| gpt-oss-20b | 13.79 GB | 超过显存上限 |
| Qwen3-14B | 9.28 GB | 勉强装下，但参数多近一倍，会慢很多，编造率也没有更低 |
| Phi-4 14B | 9.05 GB | 同上；榜单上约两成的题没有作答 |
| Ministral 3 8B | 6.02 GB | 编造率 21.7% |

截至今天，Qwen 官方的 3.6、3.8 和 4 系列都没有 10B 左右的通用模型。

## 官方链接

| 模型 | 模型页 | 其他 |
|---|---|---|
| Qwen3-8B | [Hugging Face](https://huggingface.co/Qwen/Qwen3-8B) | [技术报告](https://arxiv.org/abs/2505.09388)、[Ollama](https://ollama.com/library/qwen3) |
| Qwen3-4B | [Hugging Face](https://huggingface.co/Qwen/Qwen3-4B) | 同上 |
| MiniCPM5-15B-A2.5B | [Hugging Face](https://huggingface.co/openbmb/MiniCPM5-15B-A2.5B) | [4bit 文件](https://huggingface.co/openbmb/MiniCPM5-15B-A2.5B-GGUF)、[Ollama 部署说明](https://github.com/OpenBMB/MiniCPM/blob/main/docs/deployment/minicpm5-15b-a2.5b/ollama.md)、[GitHub](https://github.com/OpenBMB/MiniCPM) |
| Gemma 4 12B | [Hugging Face](https://huggingface.co/google/gemma-4-12B-it) | [技术报告](https://arxiv.org/abs/2607.02770)、[Ollama](https://ollama.com/library/gemma4) |
| Granite 4.2 8B | [Hugging Face](https://huggingface.co/ibm-granite/granite-4.2-8b) | [Ollama](https://ollama.com/library/granite4.2) |
| Qwen3.5-9B | [Hugging Face](https://huggingface.co/Qwen/Qwen3.5-9B) | [Ollama](https://ollama.com/library/qwen3.5) |
| 幻觉榜 | [Vectara](https://github.com/vectara/hallucination-leaderboard) | |
