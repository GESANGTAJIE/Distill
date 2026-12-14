/*
 * Recording overlay: the waveform's bars curl into a ring that spins while the model writes,
 * then the ring closes around a check mark.
 * Spec: docs/mac-app/design.md, section "录音浮层". Reference for the Swift port, not production code.
 */

const OV_BARS = 30;
const OV_PITCH = 5; // bar 2px + gap 3px
const OV_H = 28; // canvas height
const OV_SLOT = 32; // leading slot that holds the ring or an icon, same size as the round buttons
const OV_WAVE_X = 12; // the waveform starts further in than the slot, clear of the capsule's curve
const OV_WAVE_W = OV_WAVE_X + OV_BARS * OV_PITCH;
const OV_RING_R = 10;
const OV_ARC = 0.3; // share of the ring that is lit while spinning
const OV_TURN_MS = 1000;
const OV_SAMPLE_MS = 70;

const ovClock = (s) => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, "0")}`;

class Overlay {
  constructor(root, { onCancel, onFinish, onAction }) {
    root.innerHTML = `<div class="ov-in">
      <div class="ov-mark"><canvas></canvas>${icon("check-bold")}</div>
      <div class="ov-icon"></div>
      <div class="ov-label" role="status"></div>
      <div class="ov-time"></div>
      <button class="ov-action"></button>
      <button class="ov-btn ov-cancel" aria-label="取消">${icon("x-bold")}</button>
      <button class="ov-btn ov-finish" aria-label="结束并整理">${icon("check-bold")}</button></div>`;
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
    this.canvas.height = OV_H * dpr;
    this.ctx = this.canvas.getContext("2d");
    this.ctx.scale(dpr, dpr);
    this.ctx.lineCap = "round";

    const css = getComputedStyle(document.documentElement);
    this.colors = Object.fromEntries(["accent", "ov-text", "ov-ghost"].map((n) => [n, css.getPropertyValue(`--${n}`).trim()]));
    this.morphMs = parseFloat(css.getPropertyValue("--t-morph")) * 1000;
    this.levels = Array(OV_BARS).fill(0);
    this.morph = 0; // 0 waveform, 1 ring
    this.turn = 0; // rotation of the ring, in turns
    this.arc = OV_ARC;
    this.level = 0;
    this.lastSample = 0;
    this.reduced = matchMedia("(prefers-reduced-motion: reduce)");
    requestAnimationFrame((t) => this.frame(t));
  }

  /* view: { state, label, time?, icon?, done?, action?, quiet? }. null hides the overlay. */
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
      this.morph = this.turn = 0;
      this.arc = OV_ARC;
    }
    this.state = view.state;
    this.done = !!view.done;
    root.dataset.state = view.state;
    root.classList.toggle("quiet", !!view.quiet);
    root.classList.toggle("done", this.done);
    if (this.label.textContent !== view.label) this.label.textContent = view.label;
    this.time.textContent = view.time ?? "";
    this.action.textContent = view.action ?? "";
    if (changed) this.icon.innerHTML = view.icon ? icon(view.icon) : "";
    root.classList.add("shown");

    if (!wasShown) this.width = 0; // snap to the content on first frame
    if (wasShown && changed && !this.reduced.matches) {
      for (const el of [this.label, this.icon, this.action]) el.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 200 });
    }
  }

  frame(now) {
    const dt = Math.min(50, now - (this.prev ?? now));
    const still = this.reduced.matches;
    this.prev = now;
    if (this.state === "recording") {
      if (now - this.lastSample > OV_SAMPLE_MS) {
        this.levels.push(this.level);
        this.levels.shift();
        this.lastSample = now;
      }
    } else if (this.state) {
      this.morph = still ? 1 : Math.min(1, this.morph + dt / this.morphMs);
      if (!still) this.turn += dt / OV_TURN_MS;
      if (this.done) this.arc = still ? 1 : Math.min(1, this.arc + dt / 350);
    }
    if (this.state) {
      this.mark.style.width = `${this.draw()}px`;
      // The panel chases its content, so morph, label changes and hover all resize the same way
      const target = this.inner.offsetWidth + 2;
      this.width = !this.width || still ? target : this.width + (target - this.width) * (1 - Math.exp(-dt / 60));
      this.root.style.width = `${this.width}px`;
    }
    requestAnimationFrame((t) => this.frame(t));
  }

  /* Paints the bars and returns how wide they currently reach. */
  draw() {
    const { ctx, colors } = this;
    const mid = OV_H / 2;
    let right = OV_SLOT;
    ctx.clearRect(0, 0, OV_WAVE_W, OV_H);
    const bars = this.levels.map((level, i) => {
      // Bars leave one after another, so the line visibly curls up
      const local = Math.max(0, Math.min(1, this.morph * 1.5 - (i / OV_BARS) * 0.5));
      const u = local < 0.5 ? 2 * local * local : 1 - (-2 * local + 2) ** 2 / 2;
      const mix = (a, b) => a + (b - a) * u;
      const half = level * 11;
      const x = OV_WAVE_X + 1 + i * OV_PITCH;
      // On the ring each bar becomes a short chord; 30 of them with round caps read as one line
      const at = (k) => (k / OV_BARS + this.turn - 0.25) * 2 * Math.PI;
      const px = (k) => OV_SLOT / 2 + OV_RING_R * Math.cos(at(k));
      const py = (k) => mid + OV_RING_R * Math.sin(at(k));
      const lit = i >= OV_BARS * (1 - this.arc) - 0.01;
      // Colour changes late, so the curl stays bright until it closes
      const bar = i === OV_BARS - 1 ? "accent" : "ov-text";
      const color = `color-mix(in srgb, ${colors[lit ? "accent" : "ov-ghost"]} ${u ** 3 * 100}%, ${colors[bar]})`;
      return { lit, color, w: mix(2, 2.5), from: [mix(x, px(i)), mix(mid - half, py(i))], to: [mix(x, px(i + 1)), mix(mid + half, py(i + 1))] };
    });
    // Lit bars last, so their round caps sit on top of the track
    for (const b of [...bars.filter((b) => !b.lit), ...bars.filter((b) => b.lit)]) {
      ctx.strokeStyle = b.color;
      ctx.lineWidth = b.w;
      ctx.beginPath();
      ctx.moveTo(...b.from);
      ctx.lineTo(...b.to);
      ctx.stroke();
      right = Math.max(right, b.from[0] + 2, b.to[0] + 2);
    }
    return right;
  }
}
