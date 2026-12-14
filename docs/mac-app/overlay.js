/*
 * Recording overlay: the waveform's bars rearrange into a three-row pyramid while the model writes.
 * Spec: docs/mac-app/design.md, section "录音浮层". Reference for the Swift port, not production code.
 */

const OV_BARS = 30;
const OV_PITCH = 5; // bar 2px + gap 3px
const OV_WAVE_W = OV_BARS * OV_PITCH;
// Rows top to bottom: [bars in row, width]. The top row is the conclusion, drawn in accent.
const OV_ROWS = [[5, 10], [10, 22], [15, 34]];
const OV_MARK_W = 34;
const OV_SAMPLE_MS = 70;

const OV_ICONS = {
  cancel: '<path d="M4 4l8 8M12 4l-8 8"/>',
  finish: '<path d="M3 8.5l3.5 3.5L13 4.5"/>',
  warn: '<path d="M8 2.2L14.4 13.4H1.6z M8 6.4v3.4M8 11.4v.4"/>',
  copied: '<path d="M5.5 5.5h7v8h-7z M3.5 10.5v-8h7"/>',
};
const ovIcon = (name) =>
  `<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="miter">${OV_ICONS[name]}</svg>`;
const ovClock = (s) => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, "0")}`;

// Pyramid slot of each bar: x, y, w, h inside a 34x20 box, plus the fill order 0..1.
const OV_SLOTS = (() => {
  const slots = [];
  OV_ROWS.forEach(([count, width], row) => {
    for (let k = 0; k < count; k++) {
      const w = width / count;
      slots.push({ row, x: (OV_MARK_W - width) / 2 + k * w, y: row * 8, w, h: 4, order: (slots.length + 1) / OV_BARS });
    }
  });
  return slots;
})();

class Overlay {
  constructor(root, { onCancel, onFinish, onAction }) {
    root.innerHTML = `<div class="ov-in">
      <div class="ov-mark"><canvas></canvas></div>
      <div class="ov-icon"></div>
      <div class="ov-label" role="status"></div>
      <div class="ov-time"></div>
      <button class="ov-action"></button>
      <button class="ov-btn ov-cancel" aria-label="取消">${ovIcon("cancel")}</button>
      <button class="ov-btn ov-finish" aria-label="结束并整理">${ovIcon("finish")}</button></div>`;
    this.root = root;
    this.inner = root.querySelector(".ov-in");
    this.mark = root.querySelector(".ov-mark");
    this.canvas = root.querySelector("canvas");
    this.icon = root.querySelector(".ov-icon");
    this.label = root.querySelector(".ov-label");
    this.time = root.querySelector(".ov-time");
    this.action = root.querySelector(".ov-action");
    root.querySelector(".ov-cancel").onclick = onCancel;
    root.querySelector(".ov-finish").onclick = onFinish;
    this.action.onclick = () => onAction(this.state);

    const dpr = window.devicePixelRatio || 1;
    this.canvas.width = OV_WAVE_W * dpr;
    this.canvas.height = 24 * dpr;
    this.ctx = this.canvas.getContext("2d");
    this.ctx.scale(dpr, dpr);

    const css = getComputedStyle(document.documentElement);
    this.colors = Object.fromEntries(["accent", "ov-text", "ov-ghost"].map((n) => [n, css.getPropertyValue(`--${n}`).trim()]));
    this.morphMs = parseFloat(css.getPropertyValue("--t-morph")) * 1000;
    this.levels = Array(OV_BARS).fill(0);
    this.morph = 0; // 0 waveform, 1 pyramid
    this.fill = 0; // how much of the pyramid is lit
    this.progress = 0; // target for fill
    this.level = 0;
    this.lastSample = 0;
    this.reduced = matchMedia("(prefers-reduced-motion: reduce)");
    requestAnimationFrame((t) => this.frame(t));
  }

  /* view: { state, label, time?, icon?, action?, quiet? }. state null hides the overlay. */
  set(view) {
    const { root } = this;
    if (!view) {
      root.classList.remove("shown");
      this.state = null;
      return;
    }
    const wasShown = root.classList.contains("shown");
    const changed = view.state !== this.state;
    if (changed && view.state === "recording") {
      this.levels.fill(0);
      this.morph = this.fill = this.progress = 0;
    }
    this.state = view.state;
    root.dataset.state = view.state;
    root.classList.toggle("quiet", !!view.quiet);
    if (this.label.textContent !== view.label) this.label.textContent = view.label;
    this.time.textContent = view.time ?? "";
    this.action.textContent = view.action ?? "";
    if (changed) this.icon.innerHTML = view.icon ? ovIcon(view.icon) : "";
    root.classList.add("shown");

    if (!wasShown) this.width = 0; // snap to the content on first frame
    if (wasShown && changed && !this.reduced.matches) {
      for (const el of [this.label, this.icon, this.action]) el.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 200 });
    }
  }

  frame(now) {
    const dt = Math.min(50, now - (this.prev ?? now));
    this.prev = now;
    if (this.state === "recording") {
      if (now - this.lastSample > OV_SAMPLE_MS) {
        this.levels.push(this.level);
        this.levels.shift();
        this.lastSample = now;
      }
    } else if (this.state) {
      this.morph = this.reduced.matches ? 1 : Math.min(1, this.morph + dt / this.morphMs);
      this.fill += (this.progress - this.fill) * Math.min(1, dt / 140);
    }
    if (this.state) {
      this.mark.style.width = `${this.draw()}px`;
      // The panel chases its content, so morph, label changes and hover all resize the same way
      const target = this.inner.offsetWidth + 2;
      const jump = !this.width || this.reduced.matches;
      this.width = jump ? target : this.width + (target - this.width) * (1 - Math.exp(-dt / 60));
      this.root.style.width = `${this.width}px`;
    }
    requestAnimationFrame((t) => this.frame(t));
  }

  /* Paints the bars and returns how wide they currently reach. */
  draw() {
    const { ctx, colors } = this;
    let right = 0;
    ctx.clearRect(0, 0, OV_WAVE_W, 24);
    for (let i = 0; i < OV_BARS; i++) {
      const slot = OV_SLOTS[i];
      // Bars leave in order, so the conclusion row assembles first
      const local = Math.max(0, Math.min(1, this.morph * 1.5 - (i / OV_BARS) * 0.5));
      const u = local < 0.5 ? 2 * local * local : 1 - (-2 * local + 2) ** 2 / 2;
      const h = 2 + this.levels[i] * 22;
      const mix = (a, b) => a + (b - a) * u;
      const lit = this.fill >= slot.order - 0.5 / OV_BARS;
      const newest = i === OV_BARS - 1;
      if (u < 0.5) ctx.fillStyle = newest ? colors.accent : colors["ov-text"];
      else ctx.fillStyle = !lit ? colors["ov-ghost"] : slot.row === 0 ? colors.accent : colors["ov-text"];
      // The 0.4px overlap closes antialiasing seams once bars sit side by side in a row
      const x = mix(i * OV_PITCH, slot.x);
      const w = mix(2, slot.w + 0.4);
      right = Math.max(right, x + w);
      ctx.fillRect(x, mix((24 - h) / 2, slot.y + 2), w, mix(h, slot.h));
    }
    return right;
  }
}
