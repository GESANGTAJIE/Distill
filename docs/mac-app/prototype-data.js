/* Demo content for the prototype. Adapted from src/distill/data/samples.json; no real user data. */

const MODES = {
  pyramid: { label: "金字塔整理", hint: "先说结论，再分点支撑。只有一件事时不分点。" },
  clean: { label: "仅润色", hint: "去口头禅、改错字、加标点，顺序不变。" },
  raw: { label: "原话直出", hint: "只删开头的语气词，不经过大模型，最快。" },
};

const SPEECH = {
  weekly: {
    heard: "呃跟大家同步一下这周的进展啊，就是那个新版本的首页改版基本上做完了，然后呢，设计稿那边还有两个页面没出，大概下周二能给到，还有就是那个性能问题，我们查了一下主要是图片太大了，已经在压缩了，然后下周的话我打算先把剩下两个页面做完，再做一轮测试，嗯，大概就是这些",
    pyramid: "新版首页改版基本完成，下周收尾并测试。\n1. 设计稿：还有两个页面没出，大概下周二给到。\n2. 性能：主要是图片太大，已经在压缩。\n3. 下周：先做完剩下两个页面，再做一轮测试。",
    clean: "跟大家同步一下这周的进展。新版本的首页改版基本上做完了，设计稿那边还有两个页面没出，大概下周二能给到。性能问题我们查了一下，主要是图片太大了，已经在压缩了。下周我打算先把剩下两个页面做完，再做一轮测试。",
    raw: "跟大家同步一下这周的进展啊，就是那个新版本的首页改版基本上做完了，然后呢，设计稿那边还有两个页面没出，大概下周二能给到，还有就是那个性能问题，我们查了一下主要是图片太大了，已经在压缩了，然后下周的话我打算先把剩下两个页面做完，再做一轮测试，大概就是这些",
  },
  review: {
    heard: "那个PR我review了一下，整体没啥问题，就是有两个地方要改一下，一个是那个API的timeout设得太短了，才三秒，建议改成十秒，另一个是那个retry的逻辑没有加backoff，容易把下游打挂",
    pyramid: "PR整体没问题，有两个地方要改。\n1. API的timeout太短，只有三秒，建议改成十秒。\n2. retry的逻辑没有加backoff，容易把下游打挂。",
    clean: "PR我review了一下，整体没啥问题，就是有两个地方要改一下：一个是API的timeout设得太短了，才三秒，建议改成十秒；另一个是retry的逻辑没有加backoff，容易把下游打挂。",
    raw: "那个PR我review了一下，整体没啥问题，就是有两个地方要改一下，一个是那个API的timeout设得太短了，才三秒，建议改成十秒，另一个是那个retry的逻辑没有加backoff，容易把下游打挂",
  },
  meeting: {
    heard: "明天下午三点，不对，是四点，在三楼的那个大会议室开会，记得带上电脑，哦对了，还有上次的那个报价单",
    pyramid: "明天下午四点在三楼大会议室开会，记得带上电脑和上次的报价单。",
    clean: "明天下午四点，在三楼的大会议室开会，记得带上电脑，还有上次的报价单。",
    raw: "明天下午三点，不对，是四点，在三楼的那个大会议室开会，记得带上电脑，哦对了，还有上次的那个报价单",
  },
  ack: {
    heard: "嗯好的好的，那就这么定了啊，我晚点把文件发你",
    pyramid: "好的，那就这么定了，我晚点把文件发你。",
    clean: "好的，那就这么定了，我晚点把文件发你。",
    raw: "好的好的，那就这么定了啊，我晚点把文件发你",
  },
  todo: {
    heard: "帮我记一下啊今天要干的事儿，第一个是给王总回个邮件，然后要把那个合同再看一遍，呃还有下午要去银行办个事，对了晚上还得给我妈打个电话",
    pyramid: "帮我记一下今天要做的四件事。\n1. 给王总回邮件。\n2. 把合同再看一遍。\n3. 下午去银行办事。\n4. 晚上给我妈打电话。",
    clean: "帮我记一下今天要干的事儿：第一个是给王总回个邮件，然后要把合同再看一遍，下午要去银行办个事，晚上还得给我妈打个电话。",
    raw: "帮我记一下啊今天要干的事儿，第一个是给王总回个邮件，然后要把那个合同再看一遍，呃还有下午要去银行办个事，对了晚上还得给我妈打个电话",
  },
  noise: { heard: "那边那边。", pyramid: "", clean: "", raw: "" },
};

const DEMO_RECORDS = [
  { id: 8, day: "今天", at: "14:52", app: "聊天", speech: "review", mode: "pyramid", secs: 21, status: "已发送" },
  { id: 7, day: "今天", at: "11:08", app: "备忘录", speech: "todo", mode: "pyramid", secs: 18, status: "已粘贴" },
  { id: 6, day: "今天", at: "10:31", app: "聊天", speech: "ack", mode: "clean", secs: 5, status: "已发送" },
  { id: 5, day: "昨天", at: "18:40", app: "聊天", speech: "noise", mode: "pyramid", secs: 29, status: "没有发送" },
  { id: 4, day: "昨天", at: "16:15", app: "邮件", speech: "weekly", mode: "pyramid", secs: 34, status: "已粘贴" },
  { id: 3, day: "昨天", at: "09:22", app: "聊天", speech: "meeting", mode: "pyramid", secs: 12, status: "已发送" },
];

const MICS = ["MacBook Pro 麦克风", "USB 麦克风", "耳机麦克风"];
const TRIGGERS = { AltRight: "右⌥", MetaRight: "右⌘", ControlRight: "右⌃", F13: "F13" };

/* Each scenario starts recording by itself so every overlay state is one click away. */
const SCENARIOS = {
  sent: { label: "已发送", app: "chat", speech: "weekly", auto: 4 },
  long: { label: "3 分钟的长录音", app: "chat", speech: "weekly", from: 178, auto: 3, llm: 24 },
  silent: { label: "没听到声音", app: "chat", speech: "meeting", silent: true },
  limit: { label: "快到上限", app: "chat", speech: "weekly", from: 271 },
  cancel: { label: "说了很久，误按 Esc", app: "chat", speech: "weekly", from: 92, auto: 3, esc: true },
  terminal: { label: "在终端里说", app: "term", speech: "review", auto: 3 },
  switched: { label: "整理时切走了窗口", app: "chat", speech: "review", auto: 3, leave: true },
  busy: { label: "整理时又按了一下", app: "chat", speech: "weekly", auto: 3, llm: 6, repress: true },
  fallback: { label: "大模型出错", app: "chat", speech: "review", auto: 3, fail: true },
  failedLeft: { label: "大模型出错，又切走了窗口", app: "chat", speech: "review", auto: 3, fail: true, leave: true },
  crash: { label: "处理出错，有原文", app: "chat", speech: "review", auto: 3, crash: true },
  sttError: { label: "识别出错", app: "chat", speech: "review", auto: 3, sttError: true },
  mute: { label: "全程没有声音", app: "chat", speech: "meeting", silent: true, auto: 5 },
  empty: { label: "没识别出文字", app: "chat", speech: "ack", auto: 3, empty: true },
  noise: { label: "只录到背景声", app: "chat", speech: "noise", from: 26, auto: 3 },
  short: { label: "按得太快", app: "chat", speech: "ack", auto: 0.3 },
  denied: { label: "没有麦克风权限", app: "chat", denied: true },
};
