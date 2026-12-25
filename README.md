<img src="docs/images/banner.png" alt="Distill：说完，就是整理好的文字。Mac 上的语音输入，识别和整理都在本机完成">

# Distill

按一下键，随便说，再按一下。Distill 把你的话识别成文字，去掉口头禅，整理成先说结论、再分点的样子，然后放进你正在用的输入框。语音识别和整理都在你的 Mac 上完成，录音和文字不会上传。

需要 macOS 14 或更新的系统、Apple 芯片。免费，MIT 许可。

**[下载 Distill](https://github.com/GESANGTAJIE/Distill/releases/latest)**，然后按[安装](#安装)里的三步做。现在是早期版本（0.0.1）。

## 效果

下面是本地模型 qwen3:8b 的真实输出：

| 你说的 | 发出去的 |
|---|---|
| 帮我记一下啊今天要干的事儿，第一个是给客户回个邮件，然后要把那个合同再看一遍，嗯还有就是下午三点要开设计评审，对了，晚上记得把周报写了 | 帮我记一下今天要做的事情：<br>1. 给客户回邮件；<br>2. 再看一遍合同；<br>3. 下午三点开设计评审；<br>4. 晚上写周报。 |
| 嗯我觉得这次活动还是往后推一周吧，主要是场地那边还没定下来，然后物料也来不及印，还有就是嘉宾有两位那天刚好有事来不了，所以推一周会比较稳 | 建议将活动推迟一周，主要原因是场地尚未确定、物料来不及印刷，以及有两位嘉宾当天有事无法出席，推迟一周会更稳妥。 |

## 界面

说话时，屏幕底部有一条浮层，告诉你有没有听到、文字会发到哪里：

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/overlay-dark.png">
  <img src="docs/images/overlay-light.png" alt="录音浮层的三个状态：说话时、整理中、已发送">
</picture></p>

主窗口里可以切换整理模式，也能找回说过的每一段话（图中是演示内容）：

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/home-dark.png">
  <img src="docs/images/home-light.png" alt="首页：按右 Option 开始说，下面是最近的记录">
</picture></p>

<p><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/history-dark.png">
  <img src="docs/images/history-light.png" alt="历史：左边是记录列表，右边是整理后的文字、原文和录音">
</picture></p>

## 功能

- **三种整理模式**：金字塔整理（先说结论，再分点）、仅润色、原话直出。可以给每个 App 单独设置。
- **直接发出去**：整理好的文字自动粘贴，并按下回车。终端里只粘贴、不回车，密码框里不粘贴；中途切到别的 App，就只复制。
- **不丢话**：文字先存进历史，再整理和粘贴。录音中途 App 意外退出，下次打开会自动找回。
- **词典**：放进人名、产品名这类常用词，减少写错。
- **说清楚哪里不对**：麦克风没接上、声音太小、大模型没开，浮层会当场告诉你。

识别支持普通话、粤语和英语，可以混着说。一次最长 5 分钟。

## 安装

**1. 下载并放进「应用程序」。** 在[下载页](https://github.com/GESANGTAJIE/Distill/releases/latest)下载 `Distill-0.0.1.dmg`，打开后把 Distill 拖到「应用程序」。

**2. 第一次打开时允许它运行。** 双击 Distill，macOS 会提示无法验证它，点「完成」。然后打开「系统设置 → 隐私与安全性」，滚到下面的「安全性」，在 Distill 那一行点「仍要打开」。只需要做一次。Distill 没有加入 Apple 的付费开发者计划，所以 macOS 认不出它的作者。

**3. 跟着引导走完四步**：允许使用麦克风，打开「辅助功能」权限，准备两个模型，试说一段。

- **语音模型**：约 240 MB，点一下按钮就会下载。
- **整理用的大模型**：先安装 [Ollama](https://ollama.com/download) 并打开它，再在终端里运行 `ollama pull qwen3:8b`，大约 5 GB。建议 16 GB 内存。先不装也能用，只是说完会粘贴原话，不整理也不发送。

更新时下载新的安装包，退出 Distill，拖进去替换。macOS 会把新版本当成另一个 App，所以要在「系统设置 → 隐私与安全性 → 辅助功能」里删掉旧的 Distill，再打开新版重新授权。历史、词典和设置都会保留。

## 怎么用

| 操作 | 结果 |
|---|---|
| 按一下右 ⌥ | 开始录音 |
| 再按一下右 ⌥ | 结束录音，整理并发送 |
| 按 Esc | 取消 |

录音键可以在设置里换，也可以改成按住说话、松开结束。

- **快捷键没反应**：看「系统设置 → 隐私与安全性 → 辅助功能」里 Distill 有没有打开。
- **只粘贴，没有发送**：当前是终端，或者整理没有成功，或者「自动发送」关着。
- **觉得慢**：时间主要花在整理上。M1、16 GB 内存的 Mac 上，两分钟的录音识别约 2 秒，整理约 15 秒。赶时间时可以切到「原话直出」。

## 隐私

- 录音、文字、历史和设置都存在你的 Mac 上，没有账号，也不收集使用数据。录音默认 7 天后删除，在设置里可以改。
- 只有下载语音模型时会联网，来源是 Hugging Face 或它的镜像站。
- 大模型默认连接这台 Mac 上的 Ollama。如果你在设置里换成别的地址，文字会发到那个地址。

## 开发

Swift 6、SwiftUI。界面在 `mac/App`，核心、语音和系统模块在 `mac/DistillKit`。

自己编译需要 Xcode 16 或更新的版本：

```bash
git clone https://github.com/GESANGTAJIE/Distill.git
cd Distill
bash scripts/install-mac.sh   # 编译并装进「应用程序」
scripts/check-mac.sh          # Swift 测试、编译和图标检查
```

没有开发者证书时，每次重新编译都要重新授权。想避免这一点，按 [mac/Signing.xcconfig](mac/Signing.xcconfig) 里的说明用自己的证书签名。

- [架构设计](docs/design.md)、[界面规格](docs/mac-app/design.md)、[失败模式总表](docs/mac-app/failure-modes.md)、[提示词](docs/prompt.md)
- [进度日志](docs/progress.md)、[协作规则](CLAUDE.md)
- 最早的 Python 命令行原型在 `src/distill/`，已经停止更新，用法见 [docs/python-prototype.md](docs/python-prototype.md)

## 用到的开源项目

[SenseVoice](https://github.com/FunAudioLLM/SenseVoice)（语音识别模型）、[sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)、[Silero VAD](https://github.com/snakers4/silero-vad)、[GRDB](https://github.com/groue/GRDB.swift)、[Phosphor Icons](https://phosphoricons.com)、[Ollama](https://ollama.com)。

## 许可

[MIT](LICENSE)。模型按各自的许可使用。
