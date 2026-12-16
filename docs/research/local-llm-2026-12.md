# 本地大模型选型调研（2026-12-14）

> **已有更新版**：[本机可用的开源大模型档案（2026-12-17）](local-llm-profiles-2026-12-17.md)，数据在官方来源核对过，并有本机实测。本篇首推的 Qwen3.5-9B 实测漏内容更多，不再推荐。

> 调研员产出，只含调研，不改代码。目标机器：M1 / 16 GB 统一内存，Ollama 可用 GPU 内存约 10.7 GB；任务：中文口述 → 金字塔式整理（忠实改写、不加事实、问句仍是问句），输入 50–800 字，延迟敏感。
>
> **可信度说明**：本环境网络受限，huggingface.co、ollama.com、registry.ollama.ai、benchlm.ai、modelgrep.com 全部无法访问（DNS 解析失败）。能用的只有搜索结果摘要和 github.com/QwenLM 页面（可达 1 个）。因此所有 Ollama 官方 tag、体积、速度都来自搜索摘要或第三方页面，标「未核实」的必须在 Mac 上确认。MiniCPM、GLM、InternLM、DeepSeek 在 2026 年是否有 14B 以下的新版本，本次搜索没有找到证据（未核实）；有二手说法称 Z.ai、Moonshot、MiniMax 几乎不发布 70B 以下模型（见下方来源 S9）。

## 1. Top 5 排名

| 排名 | 模型 | 参数（激活/总） | Q4 体积 | M1 估计速度 | 中文质量证据 | 安装方式 | 许可证 | 一句话理由 |
|---|---|---|---|---|---|---|---|---|
| 1 | Qwen3.5-9B（2026-03 发布） | 9B / 9B 稠密 | MLX 4bit 约 5.6 GB；GGUF Q4 约 5.5–6.5 GB | 约 8–11 tok/s（社区 M1 16GB 实测 10.9，另一条 4.5；见下） | IFEval 91.5、MMLU-Pro 82.5（官方卡表，经二手转载，未核实原表）；Qwen 系中文强 | MLX：`mlx-community/Qwen3.5-9B-MLX-4bit`；GGUF：`ollama run hf.co/unsloth/Qwen3.5-9B-GGUF:UD-Q4_K_XL`；官方 `qwen3.5:9b` tag 未核实 | Apache 2.0 | 同家族直接升级，指令遵循最好，体积与基线相当 |
| 2 | Gemma 4 12B（Google，2026） | 12B / 12B 稠密 | MLX 4bit 约 6.3 GB（OptiQ 混合精度 8.3 GB）；GGUF Q4_K_M 体积未核实 | 约 6–9 tok/s（按带宽推算，未核实） | 官方称支持 140+ 语言；中文改写质量无直接证据（未核实） | Ollama：`gemma4:12b-it-q4_K_M`（tag 名见搜索结果，未核实可拉取）；MLX：`mlx-community/gemma-4-12B-it-OptiQ-4bit` | Apache 2.0 | 非 Qwen 系的强备选，指令遵循风格不同，可作交叉验证 |
| 3 | Qwen3-14B（2025，成熟） | 14B / 14B 稠密 | 约 9 GB（凭记忆，未核实） | 约 5–7 tok/s（按带宽推算） | Qwen3 系中文表现经多年验证；无 2026 对比数据 | Ollama：`qwen3:14b`（未核实）；`think:false` 和 `/no_think` 已被现有代码支持 | Apache 2.0 | 只在 9B 质量不够时用；10.7 GB 预算下偏紧，长文易慢 |
| 4 | Qwen3.5-4B（2026-03） | 4B / 4B 稠密 | GGUF Q4_K_M 约 3.4 GB（社区上传） | 约 15–22 tok/s（推算，未核实） | IFEval 89.8（二手转载，未核实）；略低于 9B | GGUF：`hf.co/unsloth/Qwen3.5-4B-GGUF`（repo 名按 9B 命名规律推断，未核实）；社区 Ollama：`frob/qwen3.5-instruct:4b` | Apache 2.0 | 速度优先的降级选项，短文本几乎实时 |
| 5 | Gemma 4 E4B（Google，2026） | 有效 4B / 约 8B（含逐层嵌入） | GGUF Q4_K_M 4.95 GiB；Google 称 3.65 GB | 某 Gist 称 93.6 tok/s，机型不明，很可能是高端芯片，M1 不能照搬（未核实） | 无中文改写证据（未核实） | Ollama：`gemma4:e4b-it-q4_K_M`；MLX：`mavis-ai/Gemma4-E4B-MLX-Q4` | Apache 2.0 | 体积小、速度可能最快，但中文忠实度没有证据，仅作实验 |

未入选的说明：Qwen3.5-27B、Qwen3.6-35B-A3B、Qwen3.8-27B、Gemma 4 26B-A4B 的 4bit 体积都在 17 GB 以上（35B-A3B 的 3bit 约 13 GB），超出 10.7 GB 预算，不符合硬约束。Phi、Llama、Mistral、DeepSeek、GLM、MiniCPM、InternLM 的 2026 小模型没有找到可用证据，故未排入。

## 2. 逐个说明

### 1. Qwen3.5-9B
- 2026-03-02 Qwen 发布 0.8B/2B/4B/9B 四个稠密小模型，Apache 2.0，原生 262144 上下文。来源：https://rits.shanghai.nyu.edu/ai/qwen-3-5-small-models-9b-parameters-that-beat-120b/ 、https://huggingface.co/Qwen/Qwen3.5-9B（仅见搜索摘要，未能打开）。
- IFEval 91.5，高于表中 Qwen3-30B 的 88.9（二手转载，原表未核实）。来源：同上 NYU 页面与 https://artificialanalysis.ai/articles/qwen3-5-small-models （仅见摘要）。
- **思考开关有分歧**：模型卡称默认思考；Unsloth 称 Small 系列默认关闭思考。来源：https://unsloth.ai/docs/models/qwen3.5 。Qwen3 的 `/no_think` 软开关已取消，改用 API 参数 `enable_thinking`。**现有代码只对名字含 qwen3 的模型加 `/no_think` 后缀并传 `think:false`，`qwen3.5` 名字含 `qwen3`，所以会追加 `/no_think`；该后缀对 3.5 是否有害未核实，需在 Mac 上测。**
- 速度：oMLX 社区基准在 M1 16 GB 上测得 10.9 tok/s（6.3 GB 峰值，4k 上下文，量化未标明），另一条为 4.5 tok/s（机型未标明）。来源：https://omlx.ai/benchmarks/9hxgxqtk 、https://omlx.ai/benchmarks/nmc4781d 。MLX 4bit 仓库：https://huggingface.co/mlx-community/Qwen3.5-9B-MLX-4bit 。
- 风险：Unsloth 文档警告 Qwen3.5 的 GGUF 因视觉 mmproj 文件在 Ollama 中可能无法使用，而社区 Ollama 上传却能用，两者矛盾。来源：https://unsloth.ai/docs/models/qwen3.5 。建议优先走 MLX（mlx_lm 的 OpenAI 兼容服务）。

### 2. Gemma 4 12B
- Google 开发文档列出 E2B/E4B/12B/31B/26B-A4B；发布博文只列四个，没有 12B，来源之间有出入。Apache 2.0。来源：https://ai.google.dev/gemma/docs/core 、https://blog.google/innovation-and-ai/technology/developers-tools/gemma-4/ 。
- Ollama tag 在搜索结果里出现：`gemma4:12b-it-q4_K_M`、`gemma4:e4b-it-q4_K_M`、`gemma4:e2b-it-q4_K_M`（页面本身无法打开，未核实）。来源：https://ollama.com/library/gemma4:12b-it-q4_K_M 。
- MLX 4bit 社区转换约 6.3 GB。来源：https://huggingface.co/mlx-community/gemma-4-12B-it-OptiQ-4bit 、https://huggingface.co/TyKaoz/gemma-4-12B-it-4bit 。
- 社区称 Qwen3.5-9B 在 8 项测试中赢了 5 项，具体项目未列出。来源：https://aiproductivity.ai/news/qwen35-9b-vs-gemma-4-12b-benchmark-results/ （仅见摘要）。中文改写质量没有直接数据，需实测。

### 3. Qwen3-14B
- 来自 Qwen3 系列（0.6B 到 32B 稠密），Hugging Face 的 2026 文章仍推荐 Qwen3 8B/14B/30B 作为多数本地用户的实用选择。来源：https://huggingface.co/blog/daya-shankar/open-source-llm-models-to-run-locally 、https://en.wikipedia.org/wiki/Qwen 。
- Q4 体积约 9 GB 是凭记忆，没有在本次调研中核实；10.7 GB 预算里留给 KV 缓存的空间很小，长输入（800 字加 few-shot）可能溢出到 CPU。
- 优点是现有代码对 qwen3 的 `think:false` 与 `/no_think` 路径完全适配，无新风险。

### 4. Qwen3.5-4B
- 同属 3.5 小模型系列，IFEval 89.8（二手转载，未核实）。来源：https://rits.shanghai.nyu.edu/ai/qwen-3-5-small-models-9b-parameters-that-beat-120b/ 。
- 社区 Ollama 上传的 Q4_K_M 约 3.4 GB。来源：https://ollama.com/frob/qwen3.5-instruct:4b 。Unsloth 表中 4bit 为 5.5 GB，与之不一致，可能口径不同。来源：https://unsloth.ai/docs/models/qwen3.5 。
- 速度是按带宽（M1 约 68 GB/s）对 3.4 GB 权重推算，没有实测。适合作为「快」档。

### 5. Gemma 4 E4B
- 一份 Gist 称 E4B Q4_K_M 为 4.95 GiB，文本生成约 93.6 tok/s，8K 深度时 86.8 tok/s，机型未说明，单人测量。来源：https://gist.github.com/selfup/8954c1850d9103dce94e8d191f57a119 。M1 基础款的内存带宽只有高端芯片的几分之一，不要照搬。
- Google 页面给出 E4B 模型大小 3.65 GB。来源：https://developers.google.com/edge/litert-lm/models/gemma-4 。
- 没有中文改写忠实度的证据，排在最后。

## 3. 与现有基线对比（qwen3:8b / qwen2.5:7b）

| 项目 | qwen3:8b（基线） | qwen2.5:7b | Qwen3.5-9B（推荐） |
|---|---|---|---|
| 发布 | 2025 | 2024 | 2026-03 |
| 体积（Q4） | 约 5 GB（记忆，未核实） | 约 4.7 GB（记忆，未核实） | 约 5.6 GB |
| 思考 | 可关（`think:false` / `/no_think`） | 无 | 可关，但机制变了（见上） |
| 指令遵循 | 无直接对照数据 | 无直接对照数据 | IFEval 91.5（二手） |
| 速度 | 与 9B 同量级 | 略快 | 约 8–11 tok/s |

本次没有找到 Qwen3.5-9B 与 qwen3:8b 的直接对比（只有与 Qwen3-30B 的对比），所以「更好」是推断，不是证据。结论必须靠 `distill bench` 在你的提示词与样本上验证。

## 4. 建议

- **默认模型**：先试 Qwen3.5-9B（MLX 4bit，走 OpenAI 兼容服务；或 Ollama 的 GGUF）。理由：体积与基线相当、2026 年的小模型里指令遵循分数最高、同家族。若关闭思考有问题，退回 `qwen3:8b`（现状）。
- **更快的备选**：Qwen3.5-4B（约 3.4 GB）。短文本（少于 200 字）的延迟收益最大；如果忠实度够用，可作为「短文本走快档」的依据。
- **交叉验证**：Gemma 4 12B，用来判断 Qwen 系的偏差是模型问题还是提示词问题。

在 Mac 上验证（先确认模型已拉取，并确认关闭思考生效，输出里不应出现思考内容）：

```bash
# Ollama 路径（tag 以 ollama list 为准）
ollama pull gemma4:12b-it-q4_K_M
ollama pull qwen3:8b
uv run distill bench --models qwen3:8b,qwen2.5:7b,gemma4:12b-it-q4_K_M

# GGUF 路径
ollama pull hf.co/unsloth/Qwen3.5-9B-GGUF:UD-Q4_K_XL
uv run distill bench --models qwen3:8b,hf.co/unsloth/Qwen3.5-9B-GGUF:UD-Q4_K_XL

# MLX 路径需先起 mlx_lm 服务并让 Distill 指向它，具体配置键见 docs/design.md
```

评测时同时看：是否把问句改成陈述、是否加了原文没有的内容、短文本是否被误分点、首字延迟与 tok/s、`ollama ps` 里 GPU 占比（应为 100%）。

## 5. 来源可达性

- 可打开：github.com/QwenLM/Qwen3.5（1 个）。
- 不可打开（DNS 失败）：huggingface.co、ollama.com、registry.ollama.ai、benchlm.ai、modelgrep.com。
- 其余全部是搜索摘要（约 15 个页面标题与片段）。
- S9：https://www.tun.com/home/hugging-faces-2026-open-model-report-qwen-leads-hype-vs-reality/ （二手）。
- 另有一个搜索结果称 Qwen4-35B-A3B 于 2026-12 发布，只有一个来源且来源可信度低，未核实；它也超出内存预算。
