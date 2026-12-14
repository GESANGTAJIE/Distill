# Mac App 技术验证（M0，计划 0004 T1）

日期：2026-12-14。环境：M1、macOS 15、Xcode 16.4、Swift 6.1。验证 App：`mac/Distill.xcodeproj`（当前是验证窗口，以后会被正式界面替换）。

状态说明：已证实 = 实际跑过并看到结果；待用户验证 = 必须在真机上授权或操作；不通过 = 实测不成立。

## 汇总

| # | 问题 | 结论 |
|---|---|---|
| S1 | 证书签名后重新编译是否保留授权 | **已证实**：用户授权后重新编译，代码指纹变了，授权仍有效 |
| S2 | 只有辅助功能能否监听右⌥并拦截 Esc | **已证实**（macOS 15.7）：只授权辅助功能就够，不需要单独的「输入监控」 |
| S3 | 浮层按钮点击后原输入框是否仍有焦点 | **已证实**（备忘录）：前台 App 和焦点元素都没变，粘贴命令已发出 |
| S4 | 各 App 的焦点角色 | **已实测**，见下；微信、VS Code、Chrome 网页读不到焦点 |
| S5 | sherpa-onnx 能否编译、与 Python 结果是否一致、耗时 | 已证实：能编译；逐段解码时 21/21 逐字一致，耗时为 Python 的 0.92 倍 |
| S6 | 开始音是否被录进去 | **待重测**：只留下对照组结果，且环境太吵 |
| S7 | 录音中换麦克风能否保留已录部分 | 已录部分**能保留**；但切换时最长丢 4.6 秒，待改成先开新设备再停旧设备后重测 |
| S8 | 网页密码框能否靠「安全输入」状态认出来 | 待用户验证（S4 实测后新增） |

## S1 签名后授权是否保留

- 做法：在本地创建不入库的 `mac/Signing.local.xcconfig`（团队与 Apple Development 证书，手动签名，不用描述文件）。改一行代码重新编译两次，用 `codesign -dr -` 和 `codesign -dvvv` 对比。
- 已证实：两次编译的 cdhash 不同（`571de4ae…` 与 `4208e115…`），但 designated requirement 完全相同：`identifier "app.distill.Distill" and anchor apple generic and certificate leaf[subject.CN] = <已隐去> and certificate 1[field.1.2.840.113635.100.6.2.1] exists`。系统的隐私授权按这个要求认 App，所以原理上重新编译不会让授权失效。对比之下，临时签名的要求是 `cdhash H"…"`，每次编译都变。
- 证据：`codesign` 输出（证书名与团队 ID 已隐去）。默认的 `mac/Signing.xcconfig` 仍是临时签名，没有证书的机器和 CI 也能编译。
- **用户实测（2026-12-14）**：通过。旧版授权辅助功能后安装重新编译的版本，第一次打开即显示已授权，没有重新操作。

## S2 右⌥ 与 Esc

- 做法：`CGEvent.tapCreate(.cgSessionEventTap, .headInsertEventTap, .defaultTap)`，监听 keyDown、keyUp、flagsChanged。右⌥为 keycode 61 且 `flags & 0x40`；录音状态（按住右⌥或勾选「模拟录音」）时吞掉 Esc 的按下与抬起；遇到 tapDisabledByTimeout / ByUserInput 立即重新启用；自己合成的事件（标记 `0x44535431`）直接放行。回调装在主线程的 run loop 上，用 `MainActor.assumeIsolated` 进入主线程隔离，没有用 `nonisolated(unsafe)`。
- 怎么验证：只授权「辅助功能」，不授权「输入监控」，点开始监听，看是否创建成功、右⌥计数是否增加；再反过来。
- **用户实测**：监听创建成功，右⌥计数 4 次，Esc 拦截 11 次，监听没有被系统停用过。当时「辅助功能」「输入监控」都显示已授权。开发者论坛有人反映辅助功能已包含监听按键的权限，没有找到苹果的正式说明。用户确认从未单独打开过「输入监控」，所以在 macOS 15.7 上，授权辅助功能后系统就视为允许监听按键。macOS 14 没有测过。

## S3 浮层按钮是否抢焦点

- 做法：`NSPanel` 子类，`canBecomeKey = false`、`canBecomeMain = false`，样式 `.borderless + .nonactivatingPanel`，层级 `.statusBar`，`canJoinAllSpaces | stationary | fullScreenAuxiliary`，内容是一个 SwiftUI 胶囊按钮。点击前后各读一次前台 App 与系统级 `AXFocusedUIElement`，用 `CFEqual` 判断焦点元素是否没变；随后向前台粘贴「Distill 验证」（不按回车）。粘贴按 design.md §10：标记合成事件、⌘V 的 flags 显式设置、事后只在剪贴板未被别人改过时恢复。
- 已知局限：「点击前」的记录发生在按钮动作触发的那一刻（鼠标抬起），不是鼠标按下的那一刻。
- **用户实测**：通过。在备忘录里点浮层，前台 App 与焦点元素都没变，已发送 ⌘V，剪贴板已恢复。

## S4 各 App 的焦点角色

- 做法：开启后每 0.5 秒读系统级焦点元素：`AXRole`、`AXSubrole`、`AXSelectedTextRange` 是否可写、`AXValue` 是否可写、读取错误码。**不读取任何文字内容**（不读 AXValue 的值、窗口标题）。按 N4 分类写成 `DistillCore` 里的纯函数 `classifyFocus`，有单元测试。记录按「App + 角色 + 子角色」去重（同一个 App 可能有输入框、侧边栏等多种焦点，只按 App 去重会漏掉）。
- N4 的实现：读取出错 → 无法判断；子角色是 `AXSecureTextField` → 密码框；角色是 `AXTextField / AXTextArea / AXComboBox` 或选区可写 → 可编辑；角色在明确的不可编辑列表（按钮、列表、图片、菜单等）→ 不可编辑；其余（含 `AXGroup`、`AXWebArea`、没有角色）→ 无法判断。
- **用户实测**：

| App | 焦点 | 判断 |
|---|---|---|
| 备忘录 | 正文 `AXTextArea` | 可编辑 |
| 备忘录 | 笔记列表 `AXList`、文件夹 `AXOutline` | 不可编辑 |
| Claude | `AXTextArea` | 可编辑 |
| 终端 | `AXTextArea`（值不可写，选区可写） | 可编辑 |
| Chrome | `AXTextField`（推测是地址栏） | 可编辑 |
| Chrome、微信、VS Code | 读不到焦点元素（错误码 -25212） | 无法判断，按 N4 第 4 条粘贴并发送 |

- Safari 还没有记录。备忘录、终端也出现过一次读不到焦点，推测是切换窗口的瞬间。
- **由此发现的问题**：Chrome 网页读不到焦点，网页里的密码框也就认不出来，会被当成「无法判断」而粘贴并回车，违反「密码框不粘贴」。Python 版有同样的问题。对策：N4 第 2 条增加「安全输入」判断，由 S8 验证。Chromium 源码 `ui/base/cocoa/secure_password_input.mm` 表明它在密码框里会打开安全输入。

## S5 sherpa-onnx 编译与识别对比

- 编译：已证实。用 SwiftPM 引入 `k2-fsa/sherpa-onnx` 2.0.4（它自带 macOS 静态库，并会带上 `csukuangfj/onnxruntime-libs` 1.28.2；这是 sherpa-onnx 的传递依赖，不是我们另加的）。`swift build -c release`、`swift test`、`xcodebuild` 都通过。下载二进制包走了系统代理，没有问题（首次约 1 分钟，约 150 MB）。Python 版同样是 sherpa-onnx 2.0.4。
- 移植：`DistillSpeech.SenseVoiceTranscriber` 对应 Python 的 `SenseVoiceTranscriber`：加载（4 线程、`use_itn`）、VAD（阈值 0.5、最短静音 0.4、最短人声 0.15、窗口 512、最长 15、1 线程、缓冲 60 秒）、每段单独解码、读 lang/event、`select_segments` 过滤、`join_segments` 拼接，以及 <0.1 秒与峰值 <1e-3 的提前返回。命令行 `distill-transcribe` 输出 JSON。对比脚本是 `mac/Tools/s5_compare.py`，只打印汇总，不输出文件名或文字。
- 结果（Release 编译，每个文件跑 3 次取中位数，再把各文件相加）：

| 数据 | 条数 | 总时长 | Python 批量解码（默认） | Python 逐段解码 | Swift |
|---|---|---|---|---|---|
| 官方测试音频 | 5 | 29.7 秒 | 一致 5/5，0.48 秒 | 一致 5/5，0.48 秒 | 0.44 秒（0.92 倍） |
| 用户录音 | 16 | 1127.1 秒 | **一致 7/16**，45.1 秒 | **一致 16/16**，18.1 秒 | 16.7 秒（对默认 0.37 倍，对逐段 0.92 倍） |

  加载耗时 Swift 0.6–0.8 秒。Swift 同一文件连续识别 3 次结果相同。
- **差异的原因（已查明）**：VAD 切出的片段数量和每段时长两边完全一致（逐条核对）；差异来自 Python 默认用 `decode_streams` 把一个文件的所有片段当一个批次解码，批次里的片段会互相影响，某些片段结果与单独解码不同（9 条里有 1–8 个片段不同，表现为标点不同或个别字不同）。Swift 版（sherpa-onnx 的 Swift 接口没有批量解码）逐段单独解码，结果与 Python「逐段解码」21/21 逐字一致。也就是说移植本身是对的，采样率转换（录音本来就是 16 kHz）、参数、库版本都不是原因。
- **结论**：App 采用逐段解码，文字会与 Python 版默认结果有少量出入；耗时约为它的 0.37 倍。哪种更准没有标准答案可以核对，只能说逐段解码的结果不受同一段录音里其他片段影响。Python 版是否也改成逐段解码，另行处理，不属于本计划。

## S6 开始音是否被录进去

- 做法：`AVAudioEngine` 录音。按钮一：先开麦、立刻播放 `start.wav`，录 4 秒；算开始音时间窗内的峰值与录音最后 1.5 秒环境噪声（均方根）的差（dB），再用 DistillSpeech 识别，只显示结果是否为空和字数。按钮二（对照）：响完再开始录。
- **用户实测**：无结论。复制的结果只有对照组（响完才开始录，录音里没有开始音），环境噪声 -27.9 dB，识别出 5 个字，这些字来自环境声。验证 App 只保留最后一次结果、并把对照组的文字也写成「开始音被识别成了文字」，两处都要改，然后在安静环境重测。

## S7 录音中换麦克风

- 做法：录音中停止当前引擎并在新设备上重新开始（`AUAudioUnit.setDeviceID`），两段各自保留在内存里，拼接时重采样到 16 kHz（`DistillCore.resample`，移植自 Python 版，有测试）。显示切换耗时、丢失时长估计（总时间减去两段实际录到的时长）、两段各自的峰值，并可播放拼接结果。录音不落盘。
- **用户实测**：录了 4 段，前面的录音在每次切换后都保留，用户播放拼接结果，各段都听得清。切换 3 次共丢约 5 秒，其中最后一次（切到一支苹果无线麦克风，推测是 iPhone）独占 4.6 秒：旧设备先停，新设备启动慢，这段时间说的话全部丢失。对策写进 §17 N2：旧设备继续录，新设备有声音数据后再停旧设备；启动不占用主线程。

## S8 网页密码框

- 做法：记录焦点时同时读 `IsSecureEventInputEnabled()`，在 Chrome 和 Safari 的网页密码框里各点一次，与普通输入框对比。
- 结论：待用户验证。

## 其他发现

- **录音回调崩溃（已修，用户复测 S6、S7 未再崩溃）**：用户第一次点 S6 时 App 崩溃。`installTap` 的回调写在 `@MainActor` 类里，默认继承主线程隔离；Swift 6 会在回调开头检查线程，而系统在音频线程上调用它，于是直接终止。编译器没有警告。回调标 `@Sendable` 后正常；用静音音源（不开麦克风）复现过修复前后的差别。正式版的录音代码必须照此写。
- 默认输入可能是虚拟声卡，那样测不出外放的开始音。做 S6 前要把系统输入切到真实麦克风；正式版的麦克风选择也要考虑这一点。
- 未优化的 Debug 版本里，`resample` 处理 30 秒 48 kHz 音频约 9.7 秒，Release 版本约 0.16 秒。真机验证请用 Release 版本；正式版不得在主线程做重采样。
- sherpa-onnx 的 Swift 接口在模型文件无法加载时会 `fatalError` 而不是抛错。目前只在加载前检查文件是否存在；文件存在但损坏时 App 会崩溃，正式版需要绕开（直接调用 C 接口并检查空指针）。
- `swift test` 会提示 sherpa-onnx 包里有 10 个未声明的文件，是它自己的警告，不影响构建。
