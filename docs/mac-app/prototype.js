/*
 * Clickable prototype of the Distill Mac app. Throwaway design artefact, not production code.
 * Microphone, recognition and the language model are simulated. Nothing leaves this page.
 */

const $ = (sel, root = document) => root.querySelector(sel);
const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);

const MAX_SECONDS = 300;
const SILENCE = 0.02; // only drives the hint; quiet speech is still recognised. See design.md section 3
const NO_SIGNAL = 1e-4; // same limit as pipeline.py
const CHARS_PER_SECOND = 22; // about 15 tokens/s, a 7B model on an M1

const ICONS = {
  home: '<path d="M2.5 7L8 2.5 13.5 7v6.5h-11z"/>',
  history: '<circle cx="8" cy="8" r="5.5"/><path d="M8 5v3.2l2 1.3"/>',
  dict: '<path d="M3.5 2.5h9v11h-9zM6 5.5h4M6 8h4"/>',
  modes: '<path d="M6.5 4h3M4.5 8h7M2.5 12h11"/>',
  settings: '<path d="M2.5 5h6M11.5 5h2M2.5 11h2M7.5 11h6"/><circle cx="10" cy="5" r="1.5"/><circle cx="6" cy="11" r="1.5"/>',
  check: '<path d="M3 8.5l3.5 3.5L13 4.5"/>',
  x: '<path d="M4 4l8 8M12 4l-8 8"/>',
  warn: '<path d="M8 2.2L14.4 13.4H1.6z M8 6.4v3.4M8 11.4v.4"/>',
};
const icon = (n) => `<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" aria-hidden="true">${ICONS[n]}</svg>`;
const glyph = (size) =>
  `<svg class="glyph" width="${size}" height="${size}" viewBox="0 0 34 34" aria-hidden="true"><path class="top" d="M12 7h10v4H12z"/><path d="M6 15h22v4H6zM0 23h34v4H0z"/></svg>`;

const PAGES = { home: "首页", history: "历史", dict: "词典", modes: "整理模式", settings: "设置" };
const APPS = { distill: "Distill", chat: "聊天", term: "终端" };
const OTHER_APPS = ["聊天", "备忘录", "邮件"];
const STEPS = ["麦克风", "辅助功能", "模型", "试一次"];

function freshSetup() {
  return { mic: false, denied: false, heard: false, micAt: 0, access: false, bytes: 0, loading: false, tried: false };
}

const ui = {
  app: "distill",
  page: "home",
  step: null, // onboarding step, or null for the main window
  mode: "pyramid",
  autoSend: true,
  trigger: "AltRight",
  hold: false,
  mic: MICS[0],
  sounds: true,
  settings: { sendKey: "回车", restore: true, llm: "qwen2.5:7b", keep: "7 天", login: true, dock: true },
  ollama: true,
  access: true,
  records: DEMO_RECORDS.map((r) => ({ ...r })),
  picked: 8,
  showHeard: false,
  query: "",
  deleted: [],
  playing: null,
  previewMode: "pyramid",
  terms: ["Distill", "Claude", "Ollama", "Qwen", "金字塔原理"],
  pairs: [["克劳德", "Claude"], ["欧拉玛", "Ollama"]],
  theme: "dark",
  overrides: [{ app: "终端", mode: "default", send: "no", builtin: true }],
  setup: freshSetup(),
  chat: [["them", "新版首页现在到哪一步了？下周一要跟老板过一遍。"]],
  chatDraft: "",
  termDraft: "",
  practice: "",
};

/* ---------- Dictation, following the state machine in docs/design.md section 6 ---------- */

const dict = { phase: "idle", scenario: {}, flash: null, level: 0 };
const overlay = new Overlay($("#overlay"), { onCancel: cancelDictation, onFinish: finishDictation, onAction: overlayAction });
const triggerLabel = () => TRIGGERS[ui.trigger];
const elapsed = () => (performance.now() - dict.startedAt) / 1000 + (dict.scenario.from ?? 0);

function flash(state, label, seconds, extra = {}) {
  dict.phase = "idle";
  dict.flash = { view: { state, label, ...extra }, until: performance.now() + seconds * 1000 };
  if (extra.icon === "warn") tick("error");
}

function startDictation(scenario = {}) {
  closePop();
  if (dict.phase === "recognize" || dict.phase === "polish") {
    dict.busyUntil = performance.now() + 3000;
    return;
  }
  if (scenario.denied) return flash("denied", "没有麦克风权限", 6, { icon: "warn", action: "去打开" });
  const practising = ui.app === "distill" && ui.step === 3;
  const rotation = ["weekly", "review", "meeting", "ack"];
  dict.turn = (dict.turn ?? -1) + 1;
  Object.assign(dict, {
    phase: "recording",
    flash: null,
    scenario,
    speech: scenario.speech ?? (practising ? "weekly" : rotation[dict.turn % rotation.length]),
    target: practising ? "practice" : ui.app,
    startedAt: performance.now(),
    micShownAt: performance.now(),
    lastSound: performance.now(),
    silent: !!scenario.silent,
    level: 0, // idle loudness must not leak into the new recording
    peak: 0,
    busyUntil: 0,
    repressed: false,
  });
  tick("start");
}

function finishDictation() {
  if (dict.phase !== "recording") return;
  closePop();
  dict.seconds = elapsed();
  if (dict.seconds < 0.5) return flash("short", "太短了，没有录上", 3, { icon: "warn" });
  if (dict.peak < NO_SIGNAL) return flash("mute", "没录到声音，没有发送", 6, { icon: "warn", action: "查麦克风" });
  tick("stop");
  processSpeech();
}

function processSpeech() {
  dict.phase = "recognize";
  dict.flash = null;
  dict.phaseAt = performance.now();
  const speech = SPEECH[dict.speech];
  dict.record = {
    id: Math.max(0, ...ui.records.map((r) => r.id)) + 1,
    day: "今天", at: "15:20", app: dict.target === "practice" ? "Distill" : APPS[dict.target],
    speech: dict.speech, mode: modeFor(dict.target), secs: Math.round(dict.seconds), status: "整理中", pending: true,
  };
  dict.out = speech[dict.record.mode];
  dict.llmSeconds = dict.scenario.llm ?? dict.out.length / CHARS_PER_SECOND;
  if (dict.scenario.leave) dict.leaveTimer = setTimeout(() => openApp("term"), 900);
}

/* Drops the running job. The record keeps the original words and loses the polished text. */
function abandonJob() {
  clearTimeout(dict.leaveTimer);
  if (dict.phase === "recognize" || dict.phase === "polish") dict.record.status = "已取消";
  dict.phase = "idle";
}

function cancelDictation() {
  const wasRecording = dict.phase === "recording";
  if (dict.phase === "idle") return;
  closePop();
  const keep = wasRecording && dict.peak >= NO_SIGNAL && elapsed() >= 10;
  if (wasRecording) dict.seconds = elapsed();
  abandonJob();
  render();
  if (keep) flash("cancelled", "已取消", 6, { action: "恢复" });
  else flash("cancelled", "已取消", 1.5);
  overlay.progress = 0;
}

const overrideFor = (target) => ui.overrides.find((o) => o.app === APPS[target]);
const pick = (own, fallback) => (!own || own === "default" ? fallback : own);
const modeFor = (target) => pick(overrideFor(target)?.mode, ui.mode);
// A per-app choice wins over the global switch, as in Config.effective()
const sendsTo = (target) => pick(overrideFor(target)?.send, ui.autoSend ? "yes" : "no") === "yes";
const llmFails = () => dict.scenario.fail || (!ui.ollama && dict.record.mode !== "raw");

function deliver() {
  const { scenario, record, target } = dict;
  const warn = { icon: "warn" };
  const done = (status, ...args) => {
    record.status = status;
    flash(...args);
    render();
  };
  if (scenario.crash) return done("出错，原文已复制", "crash", "出错了，原文已复制，按 ⌘V 粘贴", 6, { ...warn, action: "查看" });
  if (dict.speech === "noise") return done("没有发送", "noise", "没听清，没有发送。原文在历史里", 6, { ...warn, action: "查看" });

  const failed = llmFails();
  const text = failed ? SPEECH[dict.speech].raw : dict.out;
  if (failed) record.mode = "raw";
  record.pending = false;
  overlay.progress = 1;

  if (target === "practice") {
    ui.practice = text;
    ui.setup.tried = true;
  } else if (ui.app !== target || target === "distill") {
    if (failed) return done("原文已复制", "fallback", "整理失败，原文已复制，按 ⌘V 粘贴", 4, warn);
    return done("已复制", "copied", "已复制，按 ⌘V 粘贴", 3, { icon: "copied" });
  }
  const send = !failed && target !== "practice" && sendsTo(target);
  if (target === "term") ui.termDraft += send ? `${text}\n~ % ` : text;
  else if (target === "chat") {
    ui.chatDraft += text;
    if (send) sendChat();
  }
  if (failed) return done("已粘贴原文", "fallback", "整理失败，已粘贴原文，没有发送", 4, warn);
  if (send) return done("已发送", "sent", `已发送到 ${APPS[target]}`, 1.5);
  if (target === "term") return done("已粘贴", "pasted", "已粘贴，终端里不自动发送", 3);
  done("已粘贴", "pasted", target === "practice" ? "已粘贴" : `已粘贴到 ${APPS[target]}`, 1.5);
}

function sendChat() {
  ui.chat.push(["me", ui.chatDraft.trim()]);
  ui.chatDraft = "";
}

function overlayAction(state) {
  if (state === "cancelled") return processSpeech();
  if (state === "recording") {
    return openPop($("#overlay .ov-action"), MICS.map((m) => item("ov-mic", m, m, m === ui.mic)).join(""), "above");
  }
  dict.flash = null;
  if (state === "denied") return acts["fix-mic"]();
  ui.step = null;
  openApp("distill");
  if (state === "noise" || state === "crash") { ui.page = "history"; ui.picked = dict.record.id; } else ui.page = "settings";
  render();
}

/* Simulated loudness: phrases with short pauses and syllable-rate movement. */
function loudness(now) {
  const t = now / 1000;
  const speaking = Math.sin(t * 1.7) + Math.sin(t * 0.63 + 1) > -0.9;
  if (!speaking) return 0.03 * Math.random();
  return Math.min(1, Math.abs(Math.sin(t * 13)) * 0.55 * (0.6 + 0.4 * Math.sin(t * 3.1)) + Math.random() * 0.35);
}

function step(now) {
  const sc = dict.scenario;
  dict.level += ((dict.silent && dict.phase === "recording" ? 0 : loudness(now)) - dict.level) * 0.45;

  if (dict.phase === "recording") {
    const secs = elapsed();
    const own = (now - dict.startedAt) / 1000;
    overlay.level = dict.level;
    dict.peak = Math.max(dict.peak, dict.level);
    if (dict.level > SILENCE) dict.lastSound = now;
    const left = MAX_SECONDS - secs;
    // Once someone has spoken, a pause is probably thinking
    const mute = now - dict.lastSound > (dict.peak > SILENCE ? 10000 : 3000);
    overlay.set({
      state: "recording",
      label: mute ? `没听到声音 · ${ui.mic}` : left <= 30 ? `还能说 ${Math.ceil(left)} 秒` : `${dict.target === "practice" ? "试一次" : `发到 ${APPS[dict.target]}`}${now - dict.micShownAt < 2000 ? ` · ${ui.mic}` : ""}`,
      time: ovClock(secs),
      action: mute ? "换麦克风" : "",
    });
    if (left <= 0 || (sc.auto && own >= sc.auto)) sc.esc ? cancelDictation() : finishDictation();
  } else if (dict.phase === "recognize") {
    overlay.set({ state: "recognize", label: now < dict.busyUntil ? "上一段还在整理" : "识别中" });
    if (now - dict.phaseAt > 400 + dict.seconds * 12) {
      if (sc.sttError) return nextFrame(flash("sttError", "识别出错，没有发送", 4, { icon: "warn" }));
      if (sc.empty) return nextFrame(flash("empty", "没识别到内容，没有发送", 3, { icon: "warn" }));
      // Saved before polishing, so nothing said is ever lost
      if (dict.target !== "practice") ui.records.unshift(dict.record);
      render();
      if (dict.record.mode === "raw" || dict.speech === "noise") deliver();
      else { dict.phase = "polish"; dict.phaseAt = now; }
    }
  } else if (dict.phase === "polish") {
    const secs = (now - dict.phaseAt) / 1000;
    const busy = now < dict.busyUntil;
    overlay.progress = Math.min(0.95, secs / dict.llmSeconds);
    overlay.set({ state: "polish", label: busy ? "上一段还在整理" : "整理中", time: `${Math.floor(secs)} 秒`, quiet: secs > 6 && !busy });
    if (sc.repress && !dict.repressed && secs > 1) {
      dict.repressed = true;
      startDictation();
    }
    if ((llmFails() || sc.crash) && secs > 1.2) deliver();
    else if (secs >= dict.llmSeconds) deliver();
  } else if (dict.flash) {
    overlay.set(dict.flash.view);
    if (now > dict.flash.until) dict.flash = null;
  } else {
    overlay.set(null);
  }

  for (const m of document.querySelectorAll("[data-meter]")) m.style.transform = `scaleX(${dict.level.toFixed(3)})`;
  if (ui.setup.loading) {
    ui.setup.bytes = Math.min(163, ui.setup.bytes + 0.45);
    if (ui.setup.bytes >= 163) ui.setup.loading = false;
    $("#dl-bar") && ($("#dl-bar").style.width = `${(ui.setup.bytes / 163) * 100}%`);
    $("#dl-text") && ($("#dl-text").textContent = `${Math.round(ui.setup.bytes)} / 163 MB`);
    if (!ui.setup.loading) render();
  }
  if (ui.playing) {
    const rec = ui.records.find((r) => r.id === ui.playing.id);
    const at = (now - ui.playing.from) / 1000;
    if (!rec || at > rec.secs) { ui.playing = null; render(); }
    else if ($("#play-time")) $("#play-time").textContent = `${ovClock(at)} / ${ovClock(rec.secs)}`;
  }
  if (ui.step === 0 && ui.setup.mic && !ui.setup.heard && dict.level > SILENCE && now - ui.setup.micAt > 1500) {
    ui.setup.heard = true;
    render();
  }
  nextFrame();
}
function nextFrame() {
  requestAnimationFrame(step);
}

/* Short filtered-noise ticks instead of tones (G Canvas sound rule). */
let audio;
function tick(kind) {
  if (!ui.sounds) return;
  audio ??= new AudioContext();
  const len = audio.sampleRate * 0.05;
  const buf = audio.createBuffer(1, len, audio.sampleRate);
  const data = buf.getChannelData(0);
  for (let i = 0; i < len; i++) data[i] = (Math.random() * 2 - 1) * Math.exp(-i / (len * 0.14));
  const src = audio.createBufferSource();
  const band = audio.createBiquadFilter();
  const gain = audio.createGain();
  src.buffer = buf;
  band.type = "bandpass";
  band.frequency.value = { start: 2400, stop: 1300, error: 600 }[kind];
  gain.gain.value = 0.25;
  src.connect(band).connect(gain).connect(audio.destination);
  src.start();
}

/* ---------- Views ---------- */

const toggle = (act, on, label, arg = "") =>
  `<button class="switch" role="switch" aria-checked="${on}" aria-label="${label}" data-act="${act}" data-arg="${arg}"></button>`;
const item = (act, arg, label, checked) =>
  `<button role="menuitemradio" aria-checked="${!!checked}" data-act="${act}" data-arg="${esc(arg)}">${esc(label)}</button>`;
const segmented = (act, options, current, label) =>
  `<div class="seg" role="group" aria-label="${label}">${Object.entries(options)
    .map(([k, v]) => `<button data-act="${act}" data-arg="${k}" aria-pressed="${k === current}">${v}</button>`).join("")}</div>`;
const modeLabels = Object.fromEntries(Object.entries(MODES).map(([k, v]) => [k, v.label]));
const selectBox = (act, options, current, label, arg = "") =>
  `<select data-change="${act}" data-arg="${arg}" aria-label="${label}">${Object.entries(options)
    .map(([k, v]) => `<option value="${esc(k)}" ${k === current ? "selected" : ""}>${esc(v)}</option>`).join("")}</select>`;
const same = (list) => Object.fromEntries(list.map((v) => [v, v]));

/* Empty until a job finishes, and stays empty when it was cancelled */
const finalOf = (r) => (r.pending ? "" : SPEECH[r.speech][r.mode]);
const recText = (r) => finalOf(r) || SPEECH[r.speech].heard;
/* First line of a multi-point pyramid result is the conclusion */
function marked(text, mode) {
  const [first, ...rest] = text.split("\n");
  return mode === "pyramid" && rest.length ? `<span class="concl">${esc(first)}</span>${esc(rest.join("\n"))}` : esc(text);
}

function notices() {
  const out = [];
  if (!ui.access) out.push(`<div class="notice">${icon("warn")}<p>没有「辅助功能」权限，快捷键和粘贴都用不了。</p><button class="btn" data-act="fix-access">去打开</button></div>`);
  if (!ui.ollama && ui.mode !== "raw") out.push(`<div class="notice">${icon("warn")}<p>Ollama 没有启动。现在说的话会直接粘贴原文，不整理也不发送。</p><button class="btn" data-act="fix-ollama">启动 Ollama</button></div>`);
  return out.join("");
}

const views = {
  home: () => `<section class="page" tabindex="-1">
    ${notices()}
    <h1 class="hero">按 <button class="key" data-act="start" title="开始录音">${triggerLabel()}</button> 开始说</h1>
    <p class="muted">${ui.hold ? "松开就结束。" : "再按一次结束，Esc 取消。"}整理好的话会${ui.autoSend ? "发" : "粘贴"}到你正在用的输入框。</p>
    <div class="quick">
      ${segmented("mode", modeLabels, ui.mode, "整理模式")}
      <label>自动发送 ${toggle("auto-send", ui.autoSend, "自动发送")}</label>
    </div>
    <div class="section">
      <div class="head"><h2>最近</h2><span class="caption num">这周说了 42 分钟，整理出 8,316 字</span></div>
      <ul class="rows recent" style="margin-top:8px">${ui.records.slice(0, 5).map((r) => `<li style="padding:0"><button data-act="open-record" data-arg="${r.id}">
        <span class="caption num">${r.day === "今天" ? "" : `${r.day} `}${r.at}</span><span class="ellipsis">${esc(recText(r).split("\n")[0])}</span><span class="caption">${r.app} · ${r.status}</span></button></li>`).join("")}</ul>
    </div></section>`,

  history: () => `<section class="page split" tabindex="-1">
    <div class="list">
      <div class="search"><input type="search" id="q" placeholder="搜索说过的话" aria-label="搜索历史" value="${esc(ui.query)}"></div>
      <div class="scroll" id="hist-list">${historyList()}</div>
      ${ui.deleted.length ? `<div class="undo"><span>已删除 ${ui.deleted.length} 条</span><button class="btn plain" data-act="undo">撤销</button></div>` : ""}
    </div>
    ${historyDetail()}</section>`,

  dict: () => `<section class="page" tabindex="-1">
    <h1>词典</h1>
    <p class="muted">总是写错的词，在这里纠正一次。</p>
    <div class="section"><h2>专有名词</h2><p class="caption">人名、产品名、行业词。整理时大模型会照这个写法改。</p>
      <div class="chips">${ui.terms.map((t, i) => `<span class="chip">${esc(t)}<button data-act="del-term" data-arg="${i}" aria-label="删除 ${esc(t)}">${icon("x")}</button></span>`).join("")}</div>
      <form class="add" data-form="term"><input type="text" id="new-term" placeholder="添加一个词" aria-label="添加专有名词"><button class="btn">添加</button></form></div>
    <div class="section"><h2>固定替换</h2><p class="caption">直接把左边换成右边，三种模式都生效。</p>
      ${ui.pairs.map(([a, b], i) => `<div class="pair"><span>${esc(a)}</span><span class="muted">→</span><span>${esc(b)}</span><button class="x" data-act="del-pair" data-arg="${i}" aria-label="删除替换 ${esc(a)}">${icon("x")}</button></div>`).join("")}
      <form class="add" data-form="pair"><input type="text" id="new-from" placeholder="听成了" aria-label="听成了"><input type="text" id="new-to" placeholder="应该是" aria-label="应该是"><button class="btn">添加</button></form></div></section>`,

  modes: () => {
    const m = ui.previewMode;
    const free = OTHER_APPS.filter((a) => !ui.overrides.some((o) => o.app === a));
    return `<section class="page" tabindex="-1">
    <h1>整理模式</h1>
    <p class="muted">同一段话，看看三种模式各会怎么改。</p>
    <div class="modebar">${segmented("preview-mode", modeLabels, m, "预览模式")}
      ${m === ui.mode ? '<span class="muted">当前默认</span>' : '<button class="btn primary" data-act="set-default">设为默认</button>'}</div>
    <p class="caption" style="margin-top:12px">${MODES[m].hint}</p>
    <div class="compare"><div><h3>你说的</h3><p class="read muted">${esc(SPEECH.weekly.heard)}</p></div>
      <div><h3>发出去的</h3><p class="read">${marked(SPEECH.weekly[m], m)}</p></div></div>
    <div class="section"><h2>单独设置某个 App</h2><p class="caption">单独设置优先于全局。没列出的 App 都跟随默认。</p>
      <div class="rows apps">${ui.overrides.map((o, i) => `<div class="row"><span class="grow">${o.app}${o.builtin ? '<span class="caption">　回车会执行命令，所以默认不自动发送</span>' : ""}</span>
        ${selectBox("ov-mode", { default: "默认模式", ...modeLabels }, o.mode, `${o.app}的整理模式`, i)}
        ${selectBox("ov-send", { ...(o.builtin ? {} : { default: "默认发送方式" }), yes: "自动发送", no: "不自动发送" }, o.send, `${o.app}的发送方式`, i)}
        ${o.builtin ? '<span class="x"></span>' : `<button class="x" data-act="del-app" data-arg="${i}" aria-label="移除 ${o.app} 的单独设置">${icon("x")}</button>`}</div>`).join("")}</div>
      ${free.length ? '<button class="btn" style="margin-top:12px" data-act="add-app" aria-haspopup="true">添加 App</button>' : ""}</div></section>`;
  },

  settings: () => {
    const s = ui.settings;
    const row = (label, control, hint = "") => `<div class="row"><div class="grow">${label}${hint ? `<div class="caption">${hint}</div>` : ""}</div>${control}</div>`;
    const group = (title, rows) => `<div class="section"><h2>${title}</h2><div class="rows">${rows.join("")}</div></div>`;
    const onoff = (key, label) => toggle("set-flag", s[key], label, key);
    return `<section class="page" tabindex="-1">
    ${notices()}
    <h1>设置</h1>
    ${group("快捷键", [
      row("录音键", selectBox("trigger", TRIGGERS, ui.trigger, "录音键")),
      row("怎么按", segmented("hold", { no: "按一下开始，再按一下结束", yes: "按住说话" }, ui.hold ? "yes" : "no", "录音方式")),
    ])}
    ${group("声音", [
      row("麦克风", `<span class="meter" aria-hidden="true"><i data-meter></i></span>${selectBox("mic", same(MICS), ui.mic, "麦克风")}`, "说话时电平条会动，就是选对了"),
      row("开始、结束和出错时播放提示音", toggle("sounds", ui.sounds, "提示音")),
    ])}
    ${group("发送", [
      row("自动发送", toggle("auto-send", ui.autoSend, "自动发送"), "粘贴后自动按发送键。终端和密码框除外"),
      row("发送键", selectBox("set-value", { 回车: "回车", "⌘ 回车": "⌘ 回车" }, s.sendKey, "发送键", "sendKey")),
      row("粘贴后恢复原来的剪贴板", onoff("restore", "恢复剪贴板")),
    ])}
    ${group("模型", [
      row("语音识别", '<span class="muted">SenseVoice，在本机运行</span>'),
      row("整理用的大模型", ui.ollama ? selectBox("set-value", same(["qwen2.5:7b", "qwen2.5:3b", "llama3.1:8b"]), s.llm, "大模型", "llm") : '<button class="btn" data-act="fix-ollama">启动 Ollama</button>', ui.ollama ? "通过 Ollama 运行" : "没有连上 Ollama"),
    ])}
    ${group("历史", [
      row("保留录音", selectBox("set-value", same(["不保留", "7 天", "30 天", "一直保留"]), s.keep, "保留录音", "keep"), "文字一直保留在本机，直到你删除"),
    ])}
    ${group("通用", [
      row("外观", segmented("theme", { system: "跟随系统", light: "浅色", dark: "深色" }, ui.theme, "外观")),
      row("登录时打开", onoff("login", "登录时打开")),
      row("在程序坞显示", onoff("dock", "在程序坞显示")),
      row("首次引导", '<button class="btn" data-act="onboard">重新走一遍</button>'),
    ])}</section>`;
  },
};

function historyList() {
  const q = ui.query.trim();
  const hits = ui.records.filter((r) => !q || recText(r).includes(q) || SPEECH[r.speech].heard.includes(q));
  if (!hits.length) return `<p class="empty">${q ? `没有找到「${esc(q)}」` : "还没有记录"}</p>`;
  return [...new Set(hits.map((r) => r.day))].map((day) => `<h2>${day}</h2>${hits.filter((r) => r.day === day).map((r) =>
    `<button class="item" data-act="pick" data-arg="${r.id}" aria-current="${r.id === ui.picked}"><p>${esc(recText(r).split("\n")[0])}</p><span class="caption"><span>${r.app}</span><span class="num">${r.at}</span></span></button>`).join("")}`).join("");
}

function historyDetail() {
  const r = ui.records.find((x) => x.id === ui.picked);
  if (!r) return `<div class="detail"><p class="empty">选一条记录，看整理结果和原文</p></div>`;
  const final = finalOf(r);
  const heard = ui.showHeard || !final;
  return `<div class="detail">
    <div>${final ? segmented("heard", { no: "整理后", yes: "原文" }, heard ? "yes" : "no", "显示内容") : '<span class="muted">原文</span>'}</div>
    <div class="read">${heard ? esc(SPEECH[r.speech].heard) : marked(final, r.mode)}</div>
    <dl class="meta"><dt>结果</dt><dd>${r.status}${r.speech === "noise" ? "，可能是背景声" : ""}</dd><dt>发到</dt><dd>${r.app}</dd>
      <dt>模式</dt><dd>${modeLabels[r.mode]}</dd><dt>时长</dt><dd class="num">${ovClock(r.secs)}</dd></dl>
    <div class="bar"><button class="btn" data-act="copy">复制</button>
      <button class="btn" data-act="repolish" aria-haspopup="true" ${SPEECH[r.speech].pyramid ? "" : "disabled"}>重新整理</button>
      <button class="btn num" data-act="play">${ui.playing ? '停止 <span id="play-time">0:00</span>' : "播放录音"}</button>
      <span class="spacer"></span><button class="btn danger" data-act="delete">删除</button></div></div>`;
}

const onboarding = [
  () => ({
    title: "先听听你的声音", body: "Distill 在你的 Mac 上识别语音，录音不会上传。", ready: ui.setup.heard,
    task: ui.setup.mic
      ? `<div class="rows"><div class="row"><div class="grow">${ui.setup.heard ? "听到了，可以继续" : "说句话，看电平条会不会动"}</div><span class="meter" style="width:180px" aria-hidden="true"><i data-meter></i></span></div>
         <div class="row"><div class="grow">不动的话，换一个麦克风</div>${selectBox("mic", same(MICS), ui.mic, "麦克风")}</div></div>`
      : ui.setup.denied
        ? '<button class="btn primary big" data-act="fix-mic">打开系统设置</button><p class="caption" style="margin-top:16px">刚才选了不允许，系统不会再问。在「隐私与安全性 → 麦克风」里打开 Distill</p>'
        : '<button class="btn primary big" data-act="ask-mic">允许使用麦克风</button>',
  }),
  () => ({
    title: "让它替你粘贴", body: "macOS 把这项权限叫「辅助功能」。有了它，Distill 才能听到快捷键，把文字放进你正在用的输入框。", ready: ui.setup.access,
    task: ui.setup.access
      ? "<p>已经打开，可以继续了。</p>"
      : `<button class="btn primary big" data-act="ask-access">打开系统设置</button><p class="caption" style="margin-top:16px">也可以自己去：系统设置 → 隐私与安全性 → 辅助功能 → 打开 Distill</p>`,
  }),
  () => ({
    title: "装好两个模型", body: "一个负责听，一个负责整理。都在本机运行，断网也能用。", ready: ui.setup.bytes >= 163,
    task: `<div class="rows"><div class="row"><div class="grow">语音识别 <span class="muted">SenseVoice</span>
        ${ui.setup.bytes && ui.setup.bytes < 163 ? `<div class="bar-track"><i id="dl-bar" style="width:${(ui.setup.bytes / 163) * 100}%"></i></div>` : ""}</div>
        <span class="caption num" id="dl-text">${ui.setup.bytes >= 163 ? "已安装" : ui.setup.bytes ? `${Math.round(ui.setup.bytes)} / 163 MB` : "163 MB"}</span>
        ${ui.setup.bytes >= 163 ? "" : `<button class="btn ${ui.setup.loading ? "" : "primary"}" data-act="download">${ui.setup.loading ? "暂停" : ui.setup.bytes ? "继续" : "下载"}</button>`}</div>
      <div class="row"><div class="grow">整理 <span class="muted">${ui.ollama ? ui.settings.llm : "需要 Ollama"}</span>
        ${ui.ollama ? "" : '<div class="caption">先不装也能用，会直接粘贴原话</div>'}</div>
        ${ui.ollama ? '<span class="caption">已在 Ollama 里找到</span>' : '<button class="btn" data-act="fix-ollama">启动 Ollama</button>'}</div></div>`,
  }),
  () => ({
    title: "随便说一段", body: "不用组织语言。说乱一点，看看它会变成什么。", ready: ui.setup.tried, last: true,
    task: `<textarea id="practice" aria-label="试一次" placeholder="整理好的话会出现在这里">${esc(ui.practice)}</textarea>
      <p style="margin-top:16px;display:flex;align-items:center;gap:8px">按 <button class="key" data-act="start">${triggerLabel()}</button> 开始，${ui.hold ? "松开结束" : "再按一次结束"}</p>`,
  }),
];

function windowHtml() {
  if (ui.step === null) {
    const nav = (k) => `<button data-act="page" data-arg="${k}" ${ui.page === k ? 'aria-current="page"' : ""}>${icon(k)}${PAGES[k]}</button>`;
    return `<aside class="side"><div class="lights"><i></i><i></i><i></i></div><nav aria-label="页面">${["home", "history", "dict", "modes"].map(nav).join("")}<span class="spacer"></span>${nav("settings")}</nav></aside>${views[ui.page]()}`;
  }
  const s = onboarding[ui.step]();
  return `<aside class="side"><div class="lights"><i></i><i></i><i></i></div><ol class="steps" style="list-style:none">${STEPS.map((t, i) =>
    `<li ${i === ui.step ? 'aria-current="step"' : ""}><i class="num">${i < ui.step ? icon("check") : i + 1}</i>${t}</li>`).join("")}</ol></aside>
    <section class="onb" tabindex="-1"><h1>${s.title}</h1><p>${s.body}</p><div class="task">${s.task}</div>
    <div class="foot"><button class="btn big ${s.ready ? "primary" : ""}" data-act="next" ${s.ready ? "" : "disabled"}>${s.last ? "开始使用" : "继续"}</button>
    ${ui.step ? '<button class="btn plain big" data-act="back">上一步</button>' : ""}${s.last && !s.ready ? '<button class="btn plain big" data-act="next">跳过</button>' : ""}</div></section>`;
}

/* ---------- Rendering ---------- */

function render() {
  const el = document.activeElement;
  const focusKey = focusSelector(el);
  const scroll = $(".page, .onb")?.scrollTop;
  const place = `${ui.page}/${ui.step}`;

  if (!$("#desk").children.length) {
    $("#desk").innerHTML = `<div class="window shell" id="w-distill"></div>
      <div class="window small chat" id="w-chat"><div class="lights"><i></i><i></i><i></i><b>聊天 · 林舟</b></div><div class="msgs" id="msgs" role="log"></div><textarea id="chat-input" aria-label="消息" placeholder="在这里按快捷键说话"></textarea></div>
      <div class="window small term" id="w-term"><div class="lights"><i></i><i></i><i></i><b>终端</b></div><pre id="term"></pre></div>`;
    $("#menubar-icon").innerHTML = glyph(16);
  }
  for (const k of Object.keys(APPS)) $(`#w-${k}`).classList.toggle("front", ui.app === k);
  $("#menubar-app").textContent = APPS[ui.app];
  $("#w-distill").innerHTML = windowHtml();
  $("#msgs").innerHTML = ui.chat.map(([who, t]) => `<div class="msg ${who}">${esc(t)}</div>`).join("");
  $("#msgs").scrollTop = 1e6;
  $("#chat-input").value = ui.chatDraft;
  $("#term").textContent = `~ % git status\nnothing to commit, working tree clean\n~ % ${ui.termDraft}`;
  $("#dock").innerHTML = Object.entries(APPS).filter(([k]) => k !== "distill" || ui.settings.dock).map(([k, v]) =>
    `<button data-act="app" data-arg="${k}" aria-label="${v}" aria-current="${ui.app === k}">${k === "distill" ? glyph(24) : v}</button>`).join("");
  renderBench();

  if (render.place === place && $(".page, .onb")) $(".page, .onb").scrollTop = scroll ?? 0;
  render.place = place;
  if (focusKey && !el.isConnected) {
    const again = $(focusKey);
    // The control is gone or disabled after this action: continue from the top of the page
    (again && !again.disabled ? again : $(".page, .onb"))?.focus({ preventScroll: true });
  }
}

function focusSelector(el) {
  if (el?.id) return `#${el.id}`;
  const { act, change, arg } = el?.dataset ?? {};
  if (!act && !change) return null;
  return `[data-${act ? "act" : "change"}="${act ?? change}"]${arg === undefined ? ":not([data-arg])" : `[data-arg="${CSS.escape(arg)}"]`}`;
}

function renderBench() {
  const at = ui.app !== "distill" ? ui.app : ui.step === null ? "main" : "onboard";
  const go = (k, v) => `<button class="go" data-act="go" data-arg="${k}" aria-current="${at === k}">${v}</button>`;
  $("#bench").innerHTML = `<b>评审台</b><p>用来切换场景，不是产品界面。键盘也能用：${triggerLabel()} 开始和结束，Esc 取消。</p>
    <h2>去哪里</h2>${go("onboard", "首次引导")}${go("main", "主窗口")}${go("chat", "在聊天里说话")}${go("term", "在终端里说话")}
    <h2>浮层状态，点一下自动演示</h2>${Object.entries(SCENARIOS).map(([k, s]) => `<button class="go" data-act="scenario" data-arg="${k}">${s.label}</button>`).join("")}
    <h2>对比</h2><p class="caption" style="padding:0 8px 4px">胶囊接近 Typeless 的形态，只用来对比</p>
    <label>外观 ${segmented("theme", { dark: "深", light: "浅" }, document.documentElement.dataset.theme, "外观")}</label>
    <label>浮层 ${segmented("ov-shape", { square: "直角", pill: "胶囊" }, $("#stage").dataset.ov ?? "square", "浮层形状")}</label>
    <h2>出问题时</h2>
    <label>Ollama 没启动 ${toggle("break-ollama", !ui.ollama, "Ollama 没启动")}</label>
    <label>缺辅助功能权限 ${toggle("break-access", !ui.access, "缺辅助功能权限")}</label>`;
}

function openPop(anchor, html, place) {
  const a = anchor.getBoundingClientRect();
  const s = $("#stage").getBoundingClientRect();
  $("#pop-layer").innerHTML = `<div class="pop" role="menu">${html}</div>`;
  const p = $(".pop");
  const left = Math.max(8, Math.min(a.left - s.left, s.width - p.offsetWidth - 8));
  const below = place !== "above" && a.bottom + p.offsetHeight + 8 < s.bottom;
  Object.assign(p.style, { left: `${left}px`, top: below ? `${a.bottom + 6 - s.top}px` : `${a.top - p.offsetHeight - 16 - s.top}px` });
  anchor.setAttribute("aria-expanded", "true");
  openPop.anchor = anchor;
  $("button", p)?.focus();
}
function closePop() {
  if (!$("#pop-layer").children.length) return false;
  // Hand focus back before removing the popover, so keyboard users keep their place
  if ($("#pop-layer").contains(document.activeElement) && openPop.anchor?.isConnected) openPop.anchor.focus({ preventScroll: true });
  $("#pop-layer").innerHTML = "";
  openPop.anchor?.removeAttribute?.("aria-expanded");
  return true;
}
/* Stand-in for the macOS permission dialog */
function askSystem(title, body, act, denyAct = "deny") {
  openPop.anchor = document.activeElement;
  $("#pop-layer").innerHTML = `<div class="scrim"><div class="dialog" role="alertdialog" aria-label="${title}"><h3>${title}</h3><p>${body}</p>
    <button class="btn primary" data-act="${act}">允许</button><button class="btn" data-act="${denyAct}">不允许</button></div></div>`;
  $(".dialog .btn").focus();
}

function openApp(app) {
  ui.app = app;
  render();
}

const systemDark = matchMedia("(prefers-color-scheme: dark)");
function applyTheme() {
  document.documentElement.dataset.theme = ui.theme !== "system" ? ui.theme : systemDark.matches ? "dark" : "light";
}
systemDark.addEventListener("change", applyTheme);

/* ---------- Actions ---------- */

const acts = {
  bench: () => $("#bench").classList.toggle("open"),
  app: (a) => openApp(a),
  page: (p) => { ui.page = p; ui.playing = null; render(); },
  go: (k) => {
    ui.step = k === "onboard" ? 0 : null;
    if (k === "onboard") { ui.setup = freshSetup(); ui.practice = ""; }
    openApp(k === "chat" || k === "term" ? k : "distill");
  },
  onboard: () => acts.go("onboard"),
  scenario: (k) => {
    const s = SCENARIOS[k];
    abandonJob();
    ui.chatDraft = ui.termDraft = "";
    openApp(s.app);
    $("#bench").classList.remove("open");
    startDictation(s);
  },
  start: () => (dict.phase === "recording" ? finishDictation() : startDictation()),
  mode: (m) => { ui.mode = m; render(); },
  "preview-mode": (m) => { ui.previewMode = m; render(); },
  "set-default": () => { ui.mode = ui.previewMode; render(); },
  "auto-send": () => { ui.autoSend = !ui.autoSend; render(); },
  sounds: () => { ui.sounds = !ui.sounds; render(); },
  "set-flag": (k) => { ui.settings[k] = !ui.settings[k]; render(); },
  hold: (v) => { ui.hold = v === "yes"; render(); },
  theme: (t) => { ui.theme = t; applyTheme(); render(); },
  "ov-shape": (v) => { $("#stage").dataset.ov = v; render(); },
  "break-ollama": () => { ui.ollama = !ui.ollama; render(); },
  "break-access": () => { ui.access = !ui.access; render(); },
  "fix-ollama": () => { ui.ollama = true; render(); },
  "fix-access": () => askSystem("Distill 想要控制这台电脑", "这里代替 macOS 的系统设置页面。", "grant-access"),
  "open-record": (id) => { ui.page = "history"; ui.picked = +id; ui.showHeard = false; render(); },
  pick: (id) => { ui.picked = +id; ui.showHeard = false; ui.playing = null; render(); },
  heard: (v) => { ui.showHeard = v === "yes"; render(); },
  copy: (_, el) => { el.textContent = "已复制"; setTimeout(() => el.isConnected && (el.textContent = "复制"), 1200); },
  repolish: (_, el) => openPop(el, Object.keys(MODES).map((m) => item("repolish-as", m, modeLabels[m], ui.records.find((r) => r.id === ui.picked).mode === m)).join("")),
  "repolish-as": (m) => { Object.assign(ui.records.find((r) => r.id === ui.picked), { mode: m, pending: false }); ui.showHeard = false; render(); },
  play: () => { ui.playing = ui.playing ? null : { id: ui.picked, from: performance.now() }; render(); },
  delete: () => {
    const i = ui.records.findIndex((r) => r.id === ui.picked);
    ui.deleted.push({ i, rec: ui.records[i] });
    ui.records.splice(i, 1);
    ui.picked = (ui.records[i] ?? ui.records[i - 1])?.id;
    clearTimeout(acts.timer);
    acts.timer = setTimeout(() => { ui.deleted = []; render(); }, 6000);
    render();
  },
  undo: () => {
    for (const { i, rec } of ui.deleted.reverse()) { ui.records.splice(i, 0, rec); ui.picked = rec.id; }
    ui.deleted = [];
    render();
  },
  "del-term": (i) => { ui.terms.splice(i, 1); render(); },
  "del-pair": (i) => { ui.pairs.splice(i, 1); render(); },
  "del-app": (i) => { ui.overrides.splice(i, 1); render(); },
  "add-app": (_, el) => openPop(el, OTHER_APPS.filter((a) => !ui.overrides.some((o) => o.app === a)).map((a) => item("add-app-as", a, a)).join("")),
  "add-app-as": (a) => { ui.overrides.push({ app: a, mode: "default", send: "default" }); render(); },
  "ov-mic": (m) => { ui.mic = m; dict.silent = false; dict.micShownAt = performance.now(); render(); },
  menu: (_, el) => {
    const busy = { recording: "正在录音", recognize: "识别中", polish: "整理中" }[dict.phase];
    openPop(el, `<p class="caption">${busy ?? (ui.access ? `按 ${triggerLabel()} 开始说` : "缺「辅助功能」权限")}</p><hr>
      ${Object.keys(MODES).map((m) => item("mode", m, modeLabels[m], ui.mode === m)).join("")}<hr>
      ${item("auto-send", "", "自动发送", ui.autoSend)}<hr>${item("go", "main", "打开 Distill")}${item("quit", "", "退出")}`);
  },
  quit: () => openApp("chat"),
  "ask-mic": () => askSystem("Distill 想要使用麦克风", "录音只在这台 Mac 上处理。", "grant-mic", "deny-mic"),
  "fix-mic": () => askSystem("允许 Distill 使用麦克风", "这里代替 macOS 的系统设置页面。", "grant-mic"),
  "deny-mic": () => { ui.setup.denied = true; render(); },
  "grant-mic": () => { ui.setup.mic = true; ui.setup.micAt = performance.now(); render(); },
  "ask-access": () => acts["fix-access"](),
  "grant-access": () => { ui.setup.access = ui.access = true; render(); },
  deny: () => {},
  download: () => { ui.setup.loading = !ui.setup.loading; ui.setup.bytes ||= 0.5; render(); },
  next: () => { ui.setup.loading = false; if (ui.step === 3) { ui.step = null; ui.page = "home"; } else ui.step++; render(); },
  back: () => { ui.step--; render(); },
};

const changes = {
  trigger: (v) => { ui.trigger = v; },
  mic: (v) => { ui.mic = v; ui.setup.heard = false; ui.setup.micAt = performance.now(); },
  "set-value": (v, k) => { ui.settings[k] = v; },
  "ov-mode": (v, i) => { ui.overrides[i].mode = v; },
  "ov-send": (v, i) => { ui.overrides[i].send = v; },
};

document.addEventListener("click", (e) => {
  const el = e.target.closest("[data-act]");
  const menuWasOpenHere = el && openPop.anchor === el && $(".pop");
  if (!e.target.closest(".ov-action")) closePop();
  if (el && !menuWasOpenHere) acts[el.dataset.act](el.dataset.arg, el);
});
document.addEventListener("change", (e) => {
  const { change, arg } = e.target.dataset;
  if (change) { changes[change](e.target.value, arg); render(); }
});
document.addEventListener("input", (e) => {
  if (e.target.id === "q") { ui.query = e.target.value; $("#hist-list").innerHTML = historyList(); }
  if (e.target.id === "chat-input") ui.chatDraft = e.target.value;
  if (e.target.id === "practice") ui.practice = e.target.value;
});
document.addEventListener("submit", (e) => {
  e.preventDefault();
  if (e.target.dataset.form === "term") {
    const v = $("#new-term").value.trim();
    if (v && !ui.terms.includes(v)) ui.terms.push(v);
  } else {
    const pair = [$("#new-from").value.trim(), $("#new-to").value.trim()];
    if (pair.every(Boolean)) ui.pairs.push(pair);
  }
  render();
});
document.addEventListener("keydown", (e) => {
  if (e.code === ui.trigger && !e.repeat) {
    e.preventDefault();
    dict.downAt = performance.now();
    if (dict.phase === "recording") finishDictation();
    else startDictation();
  } else if (e.key === "Escape") {
    if (!closePop()) cancelDictation();
  } else if (e.key === "Enter" && !e.shiftKey && e.target.id === "chat-input" && !e.isComposing) {
    e.preventDefault();
    if (ui.chatDraft.trim()) { sendChat(); render(); }
  }
});
document.addEventListener("keyup", (e) => {
  // Hold mode: a quick tap keeps recording hands-free, a longer press ends on release
  if (e.code === ui.trigger && ui.hold && dict.phase === "recording" && performance.now() - dict.downAt > 350) finishDictation();
});

render();
$("#overlay .ov-cancel").title = "取消（Esc）";
$("#overlay .ov-finish").title = "结束并整理（再按一次快捷键）";
requestAnimationFrame(step);
