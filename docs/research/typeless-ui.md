# Typeless UI 与交互拆解 + 开源组件核实

调研日期：2026-12-14（初稿为云端会话，同日下午在本地 Mac 补查并修订）。调研员：researcher。只用公开资料；没有下载、安装、反编译或逆向任何 App；没有登录或提交表单。

证据标签：**[原文]** 官方页面文字，本次直接读到；**[目测]** 官方公开图片（官网、更新日志配图）我亲眼看过后的描述；**[第三方]** 评测或搜索摘要转述；**[未核实]** 仍然查不到。

## 0. 调研局限（先读）

- 本地网络已通。官网 typeless.com、帮助中心全部页面、macOS 更新日志（V0.1.0 至 V2.12.0，2025-08-14 至 2026-11-17）、官方图片 CDN（typeless-static.com）都读到了原文。初稿里标「搜索摘要」的官方条目已逐页核对。
- **图片的性质要分清**：官网首页和更新日志里的配图是官方宣传插画与产品截图的混合。Home 页（V2.2.0 配图）和 Dictionary 页（V2.6.0 配图）看起来是真实界面截图；录音条（Voice bar）出现的配图多是风格化插画，尺寸、位置只能当示意，不能当像素规格。所有描述都是目测，没有量取像素。
- **没有读到 Voice bar 的任何官方文字规格**（位置、尺寸、悬停、动画、提示音内容）。帮助中心只提到「Voice bar」这个名字、倒计时和交互音开关。
- YouTube：内置浏览器打开搜索页后页面不渲染，未取得任何视频标题、章节或字幕。Product Hunt：搜到的页面是另一个同名词产品，未采用。App Store 页面没有再读（iPhone 键盘，与 Mac 无关）。评测站只用于旁证，且多为竞品站。
- 搜索结果里有一篇对 Typeless 早期版本做逆向分析的文章，按规则**没有采用**。
- GitHub 仿品（gaojunbin/Typeless、OpenTypeless、Flowtype 等）不是 Typeless 本身，只作「同类做法」旁证。
- 官方帮助页 https://www.typeless.com/help/quickstart/first-dictation 与 /key-features 现在返回 404，初稿引用它们的结论已无法回溯原文，见 A2、A4 的更正。

## Part A：Typeless macOS UI 与交互

### A1. 整体结构（窗口、侧栏、菜单栏）

| 项 | 结论 | 标签与来源 |
|---|---|---|
| 主窗口 | 标准 macOS 窗口（红黄绿按钮）。左上角是 Typeless 字标，旁边有套餐徽标（Free / Pro）；侧栏三项：**Home、History、Dictionary**；设置入口是侧栏左下角的设置图标 | 设置图标位置：[原文] https://www.typeless.com/help/quickstart/dictate ；三项侧栏与徽标：[目测] https://typeless-static.com/webpage/assets/release-notes/desktop/macos-v2-2-0.webp 、https://typeless-static.com/cms/assets/release-note/macos-v2-6-0.webp |
| 设置 | 不在侧栏里，是左下角图标进入的独立页面，分组见 A4 | [原文] https://www.typeless.com/help/quickstart/settings |
| 菜单栏图标 | **帮助中心、更新日志、官网全文均没有提到菜单栏图标**。设置里有「Show app in dock」（仅 macOS），说明可以不显示 Dock 图标，但菜单栏是否有图标、点开有什么，查不到 | [原文] 无提及；设置项见 https://www.typeless.com/help/quickstart/settings ；菜单栏作用 [未核实] |
| 平台 | macOS、Windows、Linux、iOS、Android（官方更新日志分五个平台页） | [原文] https://www.typeless.com/help/release-notes |
| 更新日志 | macOS 从 2025-08-14 的 V0.1.0 beta 到 2026-11-17 的 V2.12.0；2026-07-08 V2.0.0 重做了 Home | [原文] https://www.typeless.com/help/release-notes/macos |

### A2. 录音浮层（官方叫 Voice bar）

**官方原文能确认的**
- 触发：在任意输入框里按一次听写快捷键（macOS 默认 `Fn`），听到交互音或看到 Voice bar 后开口；再按一次同一快捷键结束，润色后的文字出现在开始处。即**按一次开始、再按一次结束（toggle）**。来源：https://www.typeless.com/help/quickstart/dictate
- 翻译：按 `Fn + 左 Shift`，Voice bar 出现后，把鼠标移到当前语言上可以**选目标语言**；说完按主快捷键（`Fn`）结束。来源：https://www.typeless.com/help/quickstart/translate
- Ask anything：按 `Fn + Space`，说完按 `Fn` 结束。选中文字时是编辑或提问，编辑结果**直接替换选区**；提问类答案在**弹出的卡片**里查看（原选区不变）；「快速操作」会打开对应网页。来源：https://www.typeless.com/help/quickstart/ask-anything ；Help me write（无选区时直接写进输入框）：https://www.typeless.com/help/release-notes/macos/use-help-me-write-desktop
- 时长上限：每次听写 Free 9 分钟、Pro 15 分钟、Ultra 25 分钟；**剩 1 分钟时 Voice bar 上出现倒计时**；到上限自动把已说内容存入 History。来源：https://www.typeless.com/help/troubleshooting/dictation-limit
- 处理中：V0.4.3（2025-10-28）新增转写**进度条**，让用户看到语音变文字的进度。来源：https://www.typeless.com/help/release-notes/macos
- 麦克风激活：V0.4.4 起按下 Fn 的瞬间就开麦。同上。
- 出错：麦克风不可用时 App 显示文字「Microphone unavailable」；在哪里显示（Voice bar 还是别处）[未核实]。设置 → Audio → Microphone 旁有一条蓝色电平条，说话会动。来源：https://www.typeless.com/help/troubleshooting/microphone-unavailable
- 交互音：设置里「Interaction sounds」开关，开始或结束 Dictate / Translate / Ask anything 时播放；「Mute when dictating」会暂停其他音频。音色、时长、是否分开始/结束 [未核实]。来源：https://www.typeless.com/help/quickstart/settings
- 结果卡：「Where did my transcript go」写到「关掉了卡片」，说明完成后存在一张可手动关闭的结果卡（内容与出现条件 [未核实]）。来源：https://www.typeless.com/help/troubleshooting/missing-transcript

**官方图片目测（插画，非像素规格）**
- 待机：**没有**常驻浮层的证据。所有说明都以「按快捷键后 Voice bar 出现」叙述，空闲时是否常驻 [未核实]（倾向不常驻，但无官方明说）。
- 聆听：**黑色胶囊**（全圆角），白色线条话筒图标加居中对称的竖条波形（中间高两侧低，两端是点）。V0.4.4 配图：左话筒、右波形。来源：https://s3.us-west-2.amazonaws.com/typeless-static.com/webpage/assets/release-notes/0-4-4.webp
- 带按钮版：胶囊**左侧深灰圆形 ×（取消）**，中间波形，**右侧白色圆形 ✓（确认完成）**。V2.7.0（鼠标快捷键）和首页「各 App 不同语气」配图都是这个样子。来源：https://typeless-static.com/cms/assets/release-note/desktop-v2-7-0.webp 、https://typeless-static.com/webpage/assets/homepage/Different-tones-for-each-app.webp?t=17 。注意：×/✓ 版本是否就是 macOS 当前形态、是否常显还是悬停才出现，[未核实]。
- 处理：黑色胶囊，左边一条横向**进度条**（白色填充），右边**转圈 spinner**。V0.4.3 配图，是早期版本，现在是否仍如此 [未核实]。来源：https://s3.us-west-2.amazonaws.com/typeless-static.com/webpage/assets/release-notes/0-4-3.webp?t=1
- 位置：配图里胶囊都画在目标文本框/文档窗口的**下缘附近**（如 Platform 图里在文档窗口底部居中偏下）。真实屏幕位置（屏幕底部还是跟随输入框）[未核实]。
- 尺寸与比例：胶囊长宽比约 3.5:1（目测）；绝对尺寸 [未核实]。
- 浅色变体：Ask / 改写类配图里有一个**白色小胶囊**，只有话筒图标加一小段波形，位于文本卡片下缘（https://s3.us-west-2.amazonaws.com/typeless-static.com/webpage/assets/release-notes/rewrite.webp ，V0.4.0 时期）。是否是 Ask anything 模式的专属样式 [未核实]。
- 移动端对照（不是 Mac）：iPhone 键盘上是一个大圆形黑色按钮加波形，提示文字「Tap again to finish」。来源：https://typeless-static.com/webpage/assets/homepage/Platform.webp?t=1

**仍查不到**：完成态、取消态各自的动画和文字；Esc 的行为；悬停行为；动效曲线；提示音文件；Translate / Ask 模式下 Voice bar 是否有模式标签（Translate 能确认「条上显示当前目标语言并可悬停切换」）。

**同类做法旁证（不是 Typeless）**：开源仿品普遍是屏幕底部居中的深色胶囊、实时电平波形、按 Esc 取消。来源：https://github.com/1998x-stack/voice-input ；https://github.com/yashgo0018/flowtype

### A3. 首次引导与权限

来源：https://www.typeless.com/help/installation-and-setup  [原文]

顺序：
1. 官网下载 dmg → 拖进「应用程序」→ 首次打开时 macOS 确认「打开」。
2. **登录**：Google、Apple 或邮箱；企业版可走 SSO。
3. **授权两项**：先**辅助功能**（App 内点 Allow；若弹系统提示，点 Open System Settings 再打开开关），再**麦克风**（App 内点 Allow，再点 macOS 系统弹窗的允许）。官方只列这两项，**没有提到「输入监控」**，是否真的不需要 [未核实]。
4. **麦克风测试页**：对着话筒说话，**蓝色条**会动就算正常，点 Continue；不动就点「No, change microphone」换设备，或去系统设置 → 声音 → 输入检查。
5. **确认三个快捷键**（Dictate / Translate / Ask anything）。
6. **带引导的练习**：每个功能一组示例，照着念就能看到效果。Dictate 示例展示去口头禅、改拼写和格式、补回想不起的细节、边说边重排；Translate 展示地道、格式、语气、贴合场合；Ask anything 展示改写选中文字、回答关于选中文字的问题、查询、快速操作。示例的版式、是否有跳过按钮 [未核实]。
7. 结束，进入主窗口。

权限失败兜底：手动路径「系统设置 → 隐私与安全性 → 辅助功能 / 麦克风」，没列出时用 + 号添加（仅辅助功能），或回 App 重做该步骤以重新触发系统弹窗；系统要求时点「退出并重新打开」。另一页「权限问题」建议把开关关了再开。来源：https://www.typeless.com/help/troubleshooting/permission-issues 。登录方式的第三方说法（parrotnotes）与官方一致，不再引用。

### A4. 设置

来源：https://www.typeless.com/help/quickstart/settings  [原文]，除非另注。

| 分组 | 内容 |
|---|---|
| Keyboard shortcuts | Dictate、Translate、Ask anything 三项；点当前快捷键后按新键即改；每项可「Add another」加多组、可删除。2026-05（V1.5.0）起支持外接键盘加第二组，2026-09（V2.7.0）起支持把**鼠标侧键或中键**设为快捷键。默认：Dictate `Fn`；Translate `Fn + 左 Shift`；Ask anything `Fn + Space`。来源另见 https://www.typeless.com/help/release-notes/macos |
| Audio | Microphone（Auto-detect 或指定设备，旁有蓝色电平条）、Interaction sounds、Mute when dictating |
| Language | 界面语言（58 种）、语言变体（英、中、西、法、葡，路径 Language → Select language variants）、翻译目标语言（Translation targets：可加多个、拖动排序） |
| General | Appearance（Light / Dark / System，2026-07 V2.2.0 加入深色）、Launch app at login、Show app in dock（仅 macOS） |
| Personalization | 查看并可关闭「学习我的写作风格」；来源 https://www.typeless.com/help/quickstart/personalization |

其他：
- 听写语言自动检测，可中途混说（官网首页称 100+ 种语言）。[原文] https://www.typeless.com
- 语气按当前 App 自动调整。[原文] 同上。用户可编辑的「模式」或按 App 手动覆盖：官方文档没有看到，[未核实]。
- **更正初稿**：初稿写「没有看到手动语言设置」不对，Language 分组里有变体与翻译目标。
- **更正初稿**：初稿写 Ask anything 默认还可以是「右 Option + Space」，官方只给 macOS `Fn + Space`、Windows `Right Alt + Space`，初稿那条来自第三方，疑似把 Windows 的混进来，不采用。

### A5. 主窗口各页：Home、History、Dictionary

**Home**（V2.0.0 重做为「更轻、更清楚」，2026-07-08）
- 目测（V2.2.0 配图，白天/深色对半）：大标题 **Speak, don't type**；下方一张**快捷键卡**，三行：Dictate（副文案 Messy thoughts → Clear writing，键帽 `Fn`）、Translate（Natural speech → Clear, native writing，`Fn` + `Left Shift`）、Ask anything（Edit or ask about text，`Fn` + `Space`），键帽是圆角描边小方块；右侧一张**统计卡**，五行图标加数值（图中示例 12 min、1,566 words、140 WPM、32 min、0.1%），底部锁形小字「Your data stays private」；下方 **Popular use cases** 卡片行（Gmail、Slack、ChatGPT 等图标）；右下 **Refer friends** 卡。来源：https://typeless-static.com/webpage/assets/release-notes/desktop/macos-v2-2-0.webp 。五行各自的文字标签配图里没出现，0.1% 的含义 [未核实]；这是 V2.2.0 的图，之后 Home 还可能有改动。
- 原文：Home 上有 **Personalization 卡**（点 View report 看详情）、**Give feedback**（V0.2.0 起放在 Home）、**Share** 按钮（V2.5.0，分享洞察卡片）。来源：https://www.typeless.com/help/quickstart/personalization ；https://www.typeless.com/help/release-notes/macos
- 洞察（V2.3.0，2026-08）：活跃天数、当前连续天数、最长连续天数，加一张**按周排列的活动热力图**。目测：蓝色渐变方块，浅到深；分享卡标题为 My insights / My highlights / My activity，指标有 Words dictated、Time saved、Average dictation speed、Total dictation time。来源：https://typeless-static.com/webpage/assets/release-notes/desktop/desktop-v2-3-0.webp 、https://typeless-static.com/cms/assets/release-note/desktop-v2-5-0.webp 。**这修正了初稿的「统计页：未核实」**：统计在 Home 上，不是独立页面。

**History**
- 原文：列表可按 **All / Dictations / Ask anything** 筛选；鼠标移到条目上出现操作图标：**Copy**、**Feedback**（写或口述反馈后 Send feedback）、**Retry**（用同一段音频重试）、**More (•••)** → Download audio、Delete transcript（需确认）；页面右上角 More → **Delete all**。页面里有 **Keep history** 下拉：Forever / 1 year / 1 month / 1 week / 24 hours / Never，数据只存本机；开启 Cloud Sync 后改为云端保留时长，跨设备同步（V2.4.0，2026-08）。来源：https://www.typeless.com/help/quickstart/history-and-dictionary ；https://www.typeless.com/help/release-notes/macos
- 目测：页面大标题 History，右上 ••• 菜单，Keep history 是一个带图标的说明行加下拉框（V2.4.0 配图）。条目行的版式（时间、App 名、预览长度）[未核实]。

**Dictionary**
- 原文：顶部页签 **All / Auto-added / Manually-added**；右上 **New word** 按钮，其中可 **Import CSV**；右上放大镜展开搜索；悬停条目出现 Edit / Delete；V2.6.0 起悬停出复选框，可多选后批量删除。来源：https://www.typeless.com/help/quickstart/history-and-dictionary ；https://www.typeless.com/help/release-notes/macos
- 目测：V0.8.0 起词条是**胶囊网格**（两到三列），自动添加的词前面是青绿色**星芒**图标，手动添加的是灰色**羽毛笔**图标；多选时顶部出现「N words selected」和红色 Delete；New word 是黑色全圆角按钮。来源：https://typeless-static.com/cms/assets/release-note/macos-v2-6-0.webp 、https://typeless-static.com/webpage/assets/homepage/Personal-dictionary.webp?t=10

### A6. 视觉语言

全部为 **[目测]**（官方公开图片），没有量取色值；字体如无另注为目测。

- **深浅色**：浅色是默认，2026-07 起有深色，设置里三选一（Light / Dark / System）。浅色：侧栏浅灰、主区近白、选中项是灰色圆角块；深色：炭灰底、卡片略浅一档。V2.2.0 配图把同一界面左右各半展示。来源：https://typeless-static.com/webpage/assets/release-notes/desktop/macos-v2-2-0.webp
- **强调色**：App 内以**黑色**为主按钮色（New word、Voice bar 底）；强调用**蓝色**（热力图、选中语言卡、测试条蓝色电平）；自动词条用**青绿**星芒；危险操作**红色**。官网营销配图背景是天空蓝/白的柔和渐变加颗粒噪点。
- **字体气质**：官网正文 CSS 字体栈首选 Inter（读到的计算样式，只代表网站，不代表 App）。App 大标题（Speak, don't type / History / Dictionary）字重偏粗、略圆润的几何无衬线；数字统计用较大粗体，单位用小号轻字。具体字体名 [未核实]。
- **圆角**：整体偏大。窗口和卡片约 12 至 16 px 量级，输入控件和按钮是全圆角胶囊，键帽是小圆角方块。
- **图标**：线性（outline）图标，笔画均匀、端点圆；营销图里的功能图标放在白色**多瓣花形（scalloped）徽章**里。
- **留白与密度**：页面大标题加大量留白，卡片之间间距宽松，一屏信息少；Dictionary 改版时官方措辞是「从列表改为宽松的胶囊网格」。来源：https://www.typeless.com/help/release-notes/macos
- **品牌识别**：黑色字标 Typeless 配一个类似折叠「T」的黑色小标；官网大标题用黑灰两色（Speak, 黑；don't type 灰）做层次。

### A7. 值得借鉴的微交互与已知抱怨

可借鉴：
- 快捷键设置用「点一下，直接按新键」录入，并给每项「再加一组」；还能录鼠标侧键。来源见 A4。
- 麦克风设置旁放实时电平条，引导里也有同样的蓝条测试。来源见 A3、A4。
- 纠正一个词后自动加入词典，分「自动 / 手动」页签，不同图标区分来源，支持多选批量删除。来源见 A5。
- History 的保留时长可选「不保留」；转写失败可用同一音频 Retry；可下载原始音频。来源见 A5。
- 权限引导：App 内先弹，失败再给系统设置手动路径。来源见 A3。
- 超长录音剩 1 分钟倒计时、超限自动存历史。来源见 A2。
- 引导里的练习示例，让用户第一次就看到「去口头禅、重排」的价值。来源见 A3。
- Home 上的洞察：连续天数加热力图，激励回访；可生成分享卡。来源见 A5。

已知抱怨（均为第三方，**来源互相不完全一致**）：
- 改写过度，像总结而不是转写（App Store 三星评论转述）。来源：https://www.laxis.com/blog/typeless-review/
- 隐私：营销写「全部在本机」，有评测称音频走云端处理。这类说法多来自竞品站点，需谨慎。来源：https://www.getvoibe.com/resources/typeless-review/ ；https://spokenly.app/blog/typeless-review ；官方首页同时写「zero data retention」和「on-device history」。
- 价格数字各站不一致（免费 4000 / 8000 词每周；Pro 12 / 24.99 / 30 美元每月），以官网 https://www.typeless.com/pricing 为准，本次**未读**。
- Trustpilot 约 2.6 星（单一评测转述，**未核实**）：https://ca.trustpilot.com/review/typeless.now

### A8. 与 Wispr Flow、Superwhisper 的简要对照

| 点 | Typeless | Wispr Flow | Superwhisper |
|---|---|---|---|
| 主窗口 | 侧栏 Home / History / Dictionary，设置在左下角图标；Home 含快捷键卡、统计卡、Personalization 卡 | 称为 Hub，侧栏有 Home、Dictionary、Snippets、Style、Scratchpad，底部 Settings 与 Help；Home 有设置提示卡、统计、按日期分组的历史 | 主窗口可缩成 mini 窗口 |
| 浮层 | Voice bar：黑色胶囊，话筒加波形，带 ×/✓ 的版本；按需出现，位置未核实 | Flow Bar，默认在屏幕底部；点击或双击 PTT 键开始；近期更新可移动 | 录音窗口三选一：Classic、Mini、None；mini 可常驻为小指示器，悬停展开控制面板，录音时悬停出现停止按钮，右键有菜单 |
| 快捷键 | `Fn` 按一次开始、再按一次结束；`Fn + ⇧` 翻译；`Fn + Space` Ask anything | PTT 默认 fn；免提默认 fn+Space；启动后半秒内再按会**取消**而非粘贴；Esc 取消 | 切换录音默认 ⌥Space；另有 Push to Talk、Change mode、Cancel、Send |
| 音效 | Interaction sounds 开关，音色未核实；另有 Mute when dictating | 未核实 | 开始与结束音效：Simple、Classic、Off（另一页还列 Mechanical），可调音量，可试听；「录音时声音」可按模式设置 |
| 引导 | 登录 → 辅助功能 → 麦克风 → 麦克风测试 → 确认快捷键 → 三个功能的带引导练习 | 选快捷键与 PTT 或免提，开到 Hub 结束；辅助功能是摩擦点，浮动指引可能不出现 | 未核实 |
| 词典 | 手动 + 自动加入，胶囊网格，CSV 导入 | 自动加入已纠正拼写，可批量导入 | 未核实 |
| 外观 | Light / Dark / System | 未核实 | Theme：Auto、Light、Dark |

来源：Typeless 列见 A1 至 A6。Wispr Flow：https://docs.wisprflow.ai/articles/6391241694-Use-Flow-hands-free ；https://docs.wisprflow.ai/articles/6409258247-starting-your-first-dictation ；https://docs.wisprflow.ai/articles/5096240724-navigating-the-wispr-flow-app-desktop-ios-and-android ；https://docs.wisprflow.ai/articles/3152211871-setup-guide ；https://www.digitaltrends.com/computing/wispr-flow-asked-its-haters-what-was-wrong-and-more-than-700-people-answered/ 。Superwhisper：https://superwhisper.com/docs/get-started/interface-rec-window ；https://superwhisper.com/docs/get-started/settings-sound ；https://superwhisper.com/docs/get-started/settings-overview 。Wispr Flow 与 Superwhisper 两列沿用初稿的搜索摘要，本次没有重读原文。分歧：一份第三方文档称 Wispr Flow 条在底部居中，Digital Trends 称现可移动，官方帮助更可信。

## Part B：开源组件核实表

核实方式：GitHub releases.atom（带年份）、raw Package.swift、仓库主页，抓取日 2026-12-14。许可证列来自仓库页面「MIT license」链接，未逐个打开 LICENSE 全文。

| 组件 | 最新版本 | 许可证 | 最近发布 | 最低 macOS | 适配与风险 |
|---|---|---|---|---|---|
| KeyboardShortcuts（sindresorhus） | 3.1.0 | MIT | 2026-09-11 | 10.15（Package.swift 与 README） | 适配：录入快捷键的 SwiftUI Recorder，带冲突检测。风险：只管「修饰键+普通键」组合；**纯 fn 键或单修饰键触发**（Typeless 默认就是 fn）它不支持，需要自己用 CGEventTap 或 NSEvent 全局监听实现（该限制来自我对库的了解，**未核实**）。swift-tools 6.2，需要较新的 Xcode |
| Settings（sindresorhus） | 3.1.2 | MIT | 2025-11-10 | 10.13；SwiftUI 面板需 10.15 | 适配：标准偏好设置窗口，SwiftUI 面板。风险：我们要的是带侧栏的主窗口，设置只是其中一页，用 SwiftUI 自带 `Settings` scene 或自写更灵活；该库近一年只有一个小修复，更新慢 |
| LaunchAtLogin-Modern | 1.1.0 | MIT | 2023-12-21 | 13 | 适配：一个 `LaunchAtLogin.Toggle`。风险：仓库很小（约 5 个提交）、两年无发布；它本质是 `SMAppService` 的薄封装（封装关系**未核实**），自己写十行即可，可不引入 |
| Sparkle | 2.11.0（稳定版） | 页面未显示，我认为是 MIT 加少量内置第三方许可，**未核实** | 2026-12-13 | 12.0（2.x） | 适配：自动更新事实标准，SwiftPM 可用，支持沙盒。风险：需要自备 HTTPS appcast 服务器和 EdDSA 签名密钥；非沙盒分发才省事。活跃度很高 |
| GRDB.swift（groue） | 7.12.1 | MIT | 2026-11-30 | 10.15（Package.swift） | 适配：SQLite 历史库，带观察（SwiftUI 实时刷新）。风险：要求 Swift 6.1 / Xcode 16.3 以上；活跃 |
| sherpa-onnx | 2.0.4 | Apache-2.0 | 2026-12-12 | 10.15（Package.swift） | 见下 |
| 备选：HotKey（soffes） | 0.2.1（README 示例） | MIT | 页面未显示 | 未标明 | 只支持组合键全局热键，库偏小，活跃度**未核实**；比 KeyboardShortcuts 轻，但没有录入控件 |
| 备选：系统 `SMAppService` | 系统自带 | – | – | 13 | 取代 LaunchAtLogin-Modern，零依赖 |

来源：
- KeyboardShortcuts：https://github.com/sindresorhus/KeyboardShortcuts ；https://github.com/sindresorhus/KeyboardShortcuts/releases.atom ；https://raw.githubusercontent.com/sindresorhus/KeyboardShortcuts/main/Package.swift
- Settings：https://github.com/sindresorhus/Settings ；https://github.com/sindresorhus/Settings/releases.atom ；https://raw.githubusercontent.com/sindresorhus/Settings/main/Package.swift
- LaunchAtLogin-Modern：https://github.com/sindresorhus/LaunchAtLogin-Modern ；https://github.com/sindresorhus/LaunchAtLogin-Modern/releases.atom ；https://raw.githubusercontent.com/sindresorhus/LaunchAtLogin-Modern/main/Package.swift
- Sparkle：https://github.com/sparkle-project/Sparkle ；https://github.com/sparkle-project/Sparkle/releases.atom ；https://github.com/sparkle-project/Sparkle/releases
- GRDB：https://github.com/groue/GRDB.swift ；https://github.com/groue/GRDB.swift/releases.atom ；https://raw.githubusercontent.com/groue/GRDB.swift/master/Package.swift
- HotKey：https://github.com/soffes/HotKey

### sherpa-onnx 在 macOS App 中怎么用

- 仓库根目录有 `Package.swift`：macOS 10.15+，iOS 15+，swift-tools 5.9。产品 `sherpa-onnx` 是静态 xcframework（默认），`sherpa-onnx-shared` 是动态版。
- 二进制是 GitHub release `xcframework` 标签下的 `sherpa-onnx-v2.0.4-macos-static.xcframework.zip`（和 shared、iOS 对应文件），带 SHA-256 校验。依赖 `onnxruntime-libs` 精确锁在 1.28.2。
- Swift 封装是 `swift-api-examples/SherpaOnnx.swift`（加桥接头文件）。Swift 示例涵盖 SenseVoice、Whisper、Qwen3 等识别模型，以及 VAD、标点、说话人等。
- 结论：**SPM 直接依赖是官方支持的首选路线**，不需要自己跑构建脚本；xcframework 也是 SPM 背后的实际载体。自建要用仓库里的 `build-macos.sh` 等脚本，只在需要裁剪时才用。
- 风险：SPM 解析时要下载 GitHub release 上的大 zip；固定 onnxruntime 版本，与别的依赖冲突时较难处理；当前版本是否能直接在 Xcode 中干净构建，**未在 macOS 上验证**。
- 来源：https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/master/Package.swift ；https://github.com/k2-fsa/sherpa-onnx ；https://github.com/k2-fsa/sherpa-onnx/tree/master/swift-api-examples ；https://github.com/k2-fsa/sherpa-onnx/releases.atom

### 要避免复制代码的 GPL 项目

- **VoiceInk（Beingpax/VoiceInk）：GPL-3.0**，仓库还写明不接受 PR，要求 macOS 15。它的功能与我们高度重叠（按应用切换模式、词典、推送说话），只能看公开描述找思路，**不要复制代码**。来源：https://github.com/Beingpax/VoiceInk
- 仿 Typeless 的各个小仓库（gaojunbin/Typeless、OpenTypeless、platx-ai/Talk、Flowtype 等）许可证**均未核实**，同样不要复制。

## 对 Distill 的设计建议

> 2026-12-14 补查后更新。界面设计见 `docs/mac-app/design.md`（已定稿），这里只保留仍有参考价值的结论。

- 录音默认「按一次开始、再按一次结束」，与 Typeless 现行做法和我们的 toggle 模式一致。Esc 取消由我们自己定义，Typeless 的 Esc 行为查不到。
- 浮层避开 Typeless 的话筒图标和居中对称波形。胶囊外形由用户选定，与它相同。
- 监听快捷键是否需要「输入监控」权限，在 Swift 技术验证时实测。
- 设置页参考 Typeless 的快捷键录入方式（点一下直接按键、可加第二组），并在麦克风选项旁放实时电平条。
- 词典做成「自动加入」与「手动」两个页签，并支持 CSV 导入；用户改正一个词即自动入库，对中文同音词尤其有用。
- 历史页提供保留时长（含「不保留」），并保持「先存历史再处理」的红线；超长录音提前倒计时、超限也不丢话。
- 主窗口侧栏按已确认方案（首页、历史、词典、整理模式、设置）做；可借 Wispr Flow 的 Home：设置提示卡 + 统计 + 按日期分组的历史。
- 依赖选型：Sparkle（更新）、GRDB（历史库）、sherpa-onnx（SPM 引入静态 xcframework）直接用；LaunchAtLogin-Modern 用系统 `SMAppService` 代替；Settings 库可不用，用 SwiftUI 自带窗口；KeyboardShortcuts 只用于「可录入的组合键」类设置。
- 许可证红线：VoiceInk 是 GPL-3.0，只看公开描述，不读源码、不复制；写入 `docs/design.md` 的依赖清单时注明每项的许可证与核实日期。
