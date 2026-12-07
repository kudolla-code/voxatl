/* VoxAtl — Vocal Suite: UI + audio engine wiring. */

import { makeFader, makeToggle, makeSelect } from "./ui/knob.js";
import { SpectrumAnalyser } from "./ui/analyzer.js";
import { NOTE_NAMES, scaleMask, detectKey, midiToNote } from "./ui/key.js";
import { PianoRoll } from "./ui/pianoroll.js";
import { EQDisplay } from "./ui/eqdisplay.js";
import { Recorder } from "./recorder.js";

const BAND_DEFS = [
  { name: "LOW", color: "#3a7bf5" },
  { name: "LO-MID", color: "#25cfc4" },
  { name: "HI-MID", color: "#ffd23d" },
  { name: "HIGH", color: "#ff7a4a" },
  { name: "TOP", color: "#a78bfa" },
  { name: "AIR", color: "#ff5ea8" },
];

const DEFAULTS = {
  pitchOn: true,
  key: 0,
  scale: "major",
  strength: 1,
  retuneMs: 12,
  formantOn: true,
  formantSemis: 0,
  latencyMode: "normal",
  deessOn: true,
  deessFreq: 6500,
  deessThr: -34,
  deessRange: 10,
  deessListen: false,
  mbOn: true,
  xf: [80, 320, 1200, 5200, 9000],
  bands: [
    { freq: 55, q: 0.7, gain: 0, thr: -26, ratio: 2.5, atk: 12, rel: 180, makeup: 0, on: true },
    { freq: 220, q: 1.0, gain: 0, thr: -28, ratio: 2.0, atk: 8, rel: 140, makeup: 0, on: true },
    { freq: 700, q: 1.0, gain: 0, thr: -30, ratio: 2.2, atk: 7, rel: 130, makeup: 0, on: true },
    { freq: 2200, q: 1.0, gain: 0, thr: -30, ratio: 2.5, atk: 5, rel: 120, makeup: 0, on: true },
    { freq: 6000, q: 0.8, gain: 0, thr: -32, ratio: 3.0, atk: 3, rel: 95, makeup: 0, on: true },
    { freq: 12000, q: 0.7, gain: 0, thr: -34, ratio: 3.0, atk: 3, rel: 90, makeup: 0, on: true },
  ],
  oversample: 2,
  solo: -1,
  inGain: 0,
  outGain: 0,
  mix: 100,
  bypass: false,
  limiter: true,
  monitor: 80,
  cueOn: false,
};

const clone = (o) => JSON.parse(JSON.stringify(o));
const params = clone(DEFAULTS);

const $ = (id) => document.getElementById(id);

const analyserUI = new SpectrumAnalyser($("spectrum"));
analyserUI.setLayout({
  xf: params.xf,
  colors: BAND_DEFS.map((b) => b.color),
});

/* --------------------------------------------------------------- plumbing */
let ctx = null;
let node = null;
let analyserNode = null;
let monitor = null;
let stream = null;
let engaged = false;

function payload() {
  return { ...params, mask: scaleMask(params.key, params.scale) };
}

function sendParams() {
  if (node) node.port.postMessage({ type: "params", params: payload() });
}

/* Every knob / toggle / select registers a silent setter, so a preset, an A/B
   swap or a recalled user preset can move the whole panel at once. */
const controls = [];
function faderIn(parent, opts, getV, setV) {
  const f = makeFader({
    ...opts,
    value: getV(),
    onChange: (v) => { setV(v); sendParams(); },
  });
  parent.appendChild(f.el);
  controls.push(() => f.set(getV(), true));
  return f;
}
function toggleIn(parent, label, getV, setV, color) {
  const t = makeToggle(label, getV(), (v) => { setV(v); sendParams(); }, color);
  parent.appendChild(t.el);
  controls.push(() => t.set(getV()));
  return t;
}
function selectIn(parent, label, options, getV, setV) {
  const s = makeSelect(label, options, getV(), (v) => { setV(v); sendParams(); });
  parent.appendChild(s.el);
  controls.push(() => s.set(getV()));
  return s;
}
function syncControls() {
  for (const c of controls) c();
}

/* ------------------------------------------------------------------- pitch */
const noteName = $("noteName");
const noteTarget = $("noteTarget");
const noteCents = $("noteCents");
const centsMarker = $("centsMarker");
const keyReadout = $("keyReadout");
const roll = new PianoRoll($("pianoroll"), { windowMs: 12000 });

/* remembered view: the roll's visual switches are the singer's setup rather
   than part of a preset — the dropout cue, whether the lock log is open, and
   the scale highlight are kept in their own key so a reload looks the way the
   last session was left (the EQ face works the same way) */
const VIEW_KEY = "voxatl.roll.view";
const view = { cue: null, log: null, scale: null };
try {
  const o = JSON.parse(localStorage.getItem(VIEW_KEY) || "null");
  if (o && typeof o === "object") {
    if (typeof o.cue === "boolean") view.cue = o.cue;
    if (typeof o.log === "boolean") view.log = o.log;
    if (typeof o.scale === "boolean") view.scale = o.scale;
  }
} catch { /* private mode or junk: keep the defaults */ }
function saveView() {
  try {
    localStorage.setItem(VIEW_KEY, JSON.stringify({
      cue: !!params.cueOn,
      log: !lockLogEl.hidden,
      scale: !!roll.showMask,
    }));
  } catch { /* private mode: keep it in memory only */ }
}
if (view.cue !== null) params.cueOn = view.cue;
if (view.scale !== null) roll.setMaskVisible(view.scale);

toggleIn($("maskToggle"), "SCALE", () => roll.showMask, (v) => {
  roll.setMaskVisible(v);
  saveView();
}).el.title = "scale highlight — gold on the in-key keys and lanes; off gives a plain keyboard, and the key still only breaks exact tuner ties";
roll.start();

let autoKey = null;

function updateKeyReadout() {
  keyReadout.textContent = `${NOTE_NAMES[params.key]} ${params.scale.toUpperCase()}`;
  roll.setScale(scaleMask(params.key, params.scale), params.key);
  renderRollTarget();
}

/* the formant as it reads in the strip header and in the copied sheet: bypassed
   says `off`, and the shift is quoted to one decimal because the fader steps in
   tenths of a semitone rather than whole ones */
function formantTxt() {
  if (!params.formantOn) return "off";
  const st = Number(params.formantSemis.toFixed(1));
  return `${st > 0 ? "+" : ""}${st} st`;
}

toggleIn($("pitchToggle"), "ON", () => params.pitchOn, (v) => { params.pitchOn = v; });
const formantTog = toggleIn($("formantToggle"), "KEEP", () => params.formantOn, (v) => {
  params.formantOn = v;
  renderRollTarget();
}, "#25cfc4");
formantTog.el.title = "preserve formants while retuning (adds ~21 ms latency)";

const pitchKnobs = $("pitchKnobs");
faderIn(pitchKnobs, {
  label: "KEY", min: 0, max: 11, step: 1, height: 32,
  fmt: (v) => NOTE_NAMES[Math.round(v)],
}, () => params.key, (v) => {
  params.key = Math.round(v);
  updateKeyReadout();
});
faderIn(pitchKnobs, {
  label: "RETUNE", min: 0.35, max: 200, step: 0.01, curve: "log", unit: " ms", height: 32,
}, () => params.retuneMs, (v) => { params.retuneMs = v; });
faderIn(pitchKnobs, {
  label: "STRENGTH", min: 0, max: 100, step: 1, unit: "%", height: 32,
}, () => params.strength * 100, (v) => { params.strength = v / 100; });
faderIn(pitchKnobs, {
  label: "FORMANT", min: -12, max: 12, step: 0.1, height: 32,
  fmt: (v) => `${v >= 0 ? "+" : ""}${v.toFixed(1)}`,
}, () => params.formantSemis, (v) => { params.formantSemis = v; renderRollTarget(); });

selectIn($("keySelects"), "SCALE", Object.keys({
  major: 1, minor: 1, chromatic: 1, dorian: 1, mixolydian: 1,
  "harmonic minor": 1, "penta major": 1, "penta minor": 1,
}).map((s) => ({ value: s, label: s.toUpperCase() })), () => params.scale, (v) => {
  params.scale = v;
  updateKeyReadout();
});

selectIn($("ioRows"), "LATENCY", [
  { value: "low", label: "LOW (10.7 ms)" },
  { value: "normal", label: "NORMAL (21.3 ms)" },
  { value: "high", label: "SMOOTH (42.7 ms)" },
], () => params.latencyMode, (v) => { params.latencyMode = v; });

selectIn($("ioRows"), "OVERSAMPLE", [
  { value: 1, label: "1x" },
  { value: 2, label: "2x" },
  { value: 4, label: "4x" },
], () => params.oversample, (v) => { params.oversample = Number(v); });

// dropout cue: a flash round the window edge, for when you are watching the DAW
const cueTog = toggleIn($("cueToggle"), "CUE", () => params.cueOn, (v) => { params.cueOn = v; saveView(); }, "#ffb066");
cueTog.el.title = "flash the window edge when tracking drops — silent and no vibration, so nothing reaches the take";

updateKeyReadout();

/* ----------------------------------------------------------------- de-ess */
toggleIn($("deessToggle"), "ON", () => params.deessOn, (v) => { params.deessOn = v; });

const sibLine = $("sibLine");
const sibVal = $("sibVal");
const sibBars = Array.from($("sibBars").children);

const deessFaders = $("deessFaders");
faderIn(deessFaders, {
  label: "FREQ", min: 2500, max: 12000, step: 10, curve: "log", height: 68,
  fmt: (v) => `${(v / 1000).toFixed(1)}k`,
}, () => params.deessFreq, (v) => { params.deessFreq = v; });
faderIn(deessFaders, {
  label: "THRESH", min: -60, max: 0, step: 0.5, unit: " dB", height: 68, color: "#9fe8dc",
}, () => params.deessThr, (v) => { params.deessThr = v; });
faderIn(deessFaders, {
  label: "RANGE", min: 0, max: 24, step: 0.5, unit: " dB", height: 68, color: "#a78bfa",
}, () => params.deessRange, (v) => { params.deessRange = v; });
toggleIn($("deessListen"), "LISTEN", () => params.deessListen, (v) => { params.deessListen = v; }, "#a78bfa");

/* -------------------------------------------------------------- dynamic eq */
const eq = new EQDisplay($("eqcanvas"), {
  params,
  colors: BAND_DEFS.map((b) => b.color),
  onChange: () => {
    sendParams();
    analyserUI.setLayout({ xf: params.xf });
    syncFace();
  },
  onSelect: () => renderFace(),
});
eq.start();

toggleIn($("mbToggle"), "ON", () => params.mbOn, (v) => { params.mbOn = v; });

/* collapse the face strip and give its height to the response curve */
const eqPanel = document.querySelector(".panel.eq");
const faceToggle = $("faceToggle");
const FACE_KEY = "voxatl.eq.face";
function setFaceOpen(open, { persist = true, remeasure = true } = {}) {
  eqPanel.classList.toggle("is-face-off", !open);
  faceToggle.classList.toggle("is-off", !open);
  faceToggle.setAttribute("aria-expanded", String(open));
  if (remeasure) eq.resize();
  if (persist) {
    try { localStorage.setItem(FACE_KEY, open ? "1" : "0"); } catch { /* private mode */ }
  }
}
faceToggle.addEventListener("click", () => setFaceOpen(faceToggle.classList.contains("is-off")));

// open the way it was left: the class goes on before the first paint so the
// strip does not flash open and then collapse, and the curve is re-measured
// once the collapsed layout exists
let faceWasOpen = true;
try { faceWasOpen = localStorage.getItem(FACE_KEY) !== "0"; } catch { /* private mode */ }
if (!faceWasOpen) {
  setFaceOpen(false, { persist: false, remeasure: false });
  setTimeout(() => eq.resize(), 0);
}

const eqChips = $("eqChips");
const chipEls = [];
BAND_DEFS.forEach((def, i) => {
  const b = document.createElement("button");
  b.type = "button";
  b.className = "eq-chip";
  b.style.setProperty("--c", def.color);
  b.innerHTML = `<span class="eq-dot"></span>${def.name}`;
  b.addEventListener("click", () => eq.select("band", i));
  eqChips.appendChild(b);
  chipEls.push({ kind: "band", index: i, el: b });
});

/* digital face — the same vertical faders as the rest of the rack ---------- */
const FACE = {
  band: [
    ["FREQ", "freq", 20, 20000, 5],
    ["GAIN", "gain", -18, 18, 0.1],
    ["Q", "q", 0.3, 6, 0.05],
    ["THRESH", "thr", -60, 0, 0.5],
    ["RATIO", "ratio", 1, 20, 0.1],
    ["ATTACK", "atk", 0.1, 120, 0.1],
    ["RELEASE", "rel", 5, 1200, 1],
    ["MAKEUP", "makeup", -12, 18, 0.5],
  ],
};

const eqFace = $("eqFace");
const FACE_DEF = { freq: 1000, gain: 0, q: 1.4, thr: -30, ratio: 3, atk: 8, rel: 120, range: 6, makeup: 0 };
let faceCells = [];
let faceGr = null;
let faceOn = null;

const currentTarget = () => params.bands[eq.sel.index];

function fmtVal(key, v) {
  if (key === "ratio") return `${v.toFixed(1)}:1`;
  if (key === "freq") return v >= 1000 ? `${(v / 1000).toFixed(2)} kHz` : `${Math.round(v)} Hz`;
  if (key === "atk" || key === "rel") return `${v < 100 ? v.toFixed(1) : Math.round(v)} ms`;
  if (key === "q") return v.toFixed(2);
  return `${v >= 0 ? "+" : ""}${v.toFixed(1)} dB`;
}

function commit() {
  sendParams();
  analyserUI.setLayout({ xf: params.xf });
  syncFace();
}

function renderFace() {
  eqFace.innerHTML = "";
  faceCells = [];
  const colour = BAND_DEFS[eq.sel.index].color;
  eqFace.style.setProperty("--c", colour);

  const stateCell = document.createElement("div");
  stateCell.className = "face-cell is-state";
  stateCell.innerHTML = `<span class="face-label">STATE</span>
    <div class="face-row"><button type="button" class="face-on"></button></div>`;
  const onBtn = stateCell.querySelector(".face-on");
  onBtn.addEventListener("click", () => {
    const t = currentTarget();
    t.on = !t.on;
    commit();
  });
  eqFace.appendChild(stateCell);
  faceOn = { btn: onBtn };

  for (const [label, key, min, max, step] of FACE[eq.sel.kind]) {
    const cell = document.createElement("div");
    cell.className = "face-cell";
    const fader = makeFader({
      label,
      min,
      max,
      step,
      curve: key === "freq" ? "log" : "lin",
      height: 26,
      color: colour,
      value: currentTarget()[key],
      def: FACE_DEF[key],
      fmt: (v) => fmtVal(key, v),
      onChange: (v) => {
        currentTarget()[key] = v;
        commit();
      },
    });
    cell.appendChild(fader.el);
    eqFace.appendChild(cell);
    faceCells.push({ key, fader });
  }

  const grCell = document.createElement("div");
  grCell.className = "face-cell is-gr";
  grCell.innerHTML = `<span class="face-label">GAIN REDUCTION</span>
    <div class="face-row"><span class="face-val">0.0 dB</span></div>
    <div class="face-bar"><i></i></div>`;
  eqFace.appendChild(grCell);
  faceGr = { valEl: grCell.querySelector(".face-val"), barEl: grCell.querySelector(".face-bar i") };
  syncFace();
}

function syncFace() {
  const target = currentTarget();
  for (const c of faceCells) c.fader.set(target[c.key], true);
  if (faceOn) {
    faceOn.btn.textContent = target.on ? "ON" : "OFF";
    faceOn.btn.classList.toggle("is-on", !!target.on);
  }
  for (const ch of chipEls) {
    ch.el.classList.toggle("is-sel", ch.kind === eq.sel.kind && ch.index === eq.sel.index);
  }
}

renderFace();

/* legend ------------------------------------------------------------------ */
const legend = $("legend");
for (const d of BAND_DEFS) {
  const chip = document.createElement("span");
  chip.className = "legend-chip";
  chip.style.setProperty("--c", d.color);
  chip.textContent = d.name;
  legend.appendChild(chip);
}

/* ----------------------------------------------------------------- master */
faderIn($("inGainKnob"), {
  label: "INPUT", min: -24, max: 24, step: 0.5, unit: " dB", height: 30,
}, () => params.inGain, (v) => { params.inGain = v; });
faderIn($("mixKnob"), {
  label: "MIX", min: 0, max: 100, step: 1, unit: "%", height: 30,
}, () => params.mix, (v) => { params.mix = v; });
faderIn($("outGainKnob"), {
  label: "OUTPUT", min: -24, max: 24, step: 0.5, unit: " dB", height: 30,
}, () => params.outGain, (v) => { params.outGain = v; });
faderIn($("monitorKnob"), {
  label: "MONITOR", min: 0, max: 100, step: 1, unit: "%", height: 30,
}, () => params.monitor, (v) => {
  params.monitor = v;
  if (monitor && ctx) monitor.gain.setTargetAtTime(v / 100, ctx.currentTime, 0.01);
});
toggleIn($("bypassToggle"), "BYPASS", () => params.bypass, (v) => {
  params.bypass = v;
}, "#ff7a4a");
toggleIn($("limiterToggle"), "LIMIT", () => params.limiter, (v) => { params.limiter = v; }, "#25cfc4");

/* ---------------------------------------------------------------- presets */
const PRESETS = {
  "NATURAL TUNE": {
    strength: 0.6, retuneMs: 35,
    cue: { flash: 800, hold: 2000 }, // a gentle voice gets a slow, wide cue
    deessThr: -30, deessRange: 6,
    bands: [{ thr: -22, ratio: 1.8 }, { thr: -24, ratio: 1.6 },
      { thr: -26, ratio: 1.8 }, { thr: -28, ratio: 2 }],
  },
  "HARD TUNE": {
    strength: 1, retuneMs: 1.2,
    cue: { flash: 500, hold: 1200 }, // and a hard one a snappy cue
    deessThr: -30, deessRange: 6,
    bands: [{ thr: -20, ratio: 2 }, { thr: -22, ratio: 2 },
      { thr: -24, ratio: 2 }, { thr: -26, ratio: 2 }],
  },
  "POP POLISH": {
    strength: 0.85, retuneMs: 10,
    cue: { flash: 600, hold: 1500 },
    deessFreq: 7000, deessThr: -36, deessRange: 11,
    bands: [{ freq: 120, q: 0.8, gain: -2, thr: -30, ratio: 3 },
      { freq: 400, q: 1.1, gain: 1.5, thr: -30, ratio: 2.5 },
      { freq: 3000, q: 1.0, gain: 2, thr: -28, ratio: 2.5 },
      { freq: 9000, q: 0.7, gain: 1, thr: -30, ratio: 3 }],
    outGain: -1,
  },
  BROADCAST: {
    strength: 0.7, retuneMs: 20,
    cue: { flash: 900, hold: 2400 }, // a long chain hides dropouts, so warn early and long
    deessFreq: 6200, deessThr: -40, deessRange: 14,
    bands: [{ freq: 100, q: 0.7, gain: -3, thr: -34, ratio: 4 },
      { freq: 300, q: 1.2, gain: 2, thr: -34, ratio: 3.5 },
      { freq: 2500, q: 1.0, gain: 2.5, thr: -34, ratio: 4 },
      { freq: 7000, q: 1.2, gain: -1.5, thr: -36, ratio: 4.5 }],
    outGain: -2,
  },
  ROBOT: {
    strength: 1, retuneMs: 0.4,
    cue: { flash: 300, hold: 1000 }, // a hard, quantised correction: the cue snaps too
    deessRange: 4,
  },
  WHISPER: {
    inGain: 10, strength: 0.5, retuneMs: 40,
    cue: { flash: 1100, hold: 2800 }, // a quiet voice needs the longest look at its cue

    deessFreq: 8000, deessThr: -38, deessRange: 8,
    bands: [{ freq: 110, q: 0.7, gain: -4, thr: -36, ratio: 2.5 },
      { freq: 350, q: 1.0, gain: 3, thr: -36, ratio: 2.5 },
      { freq: 3500, q: 0.8, gain: 2, thr: -36, ratio: 2.5 },
      { freq: 12000, q: 0.7, gain: 1, thr: -38, ratio: 3 }],
  },
  AIR: {
    cue: { flash: 700, hold: 1700 }, // bright and open, so the cue runs a little quicker
    bands: [{ freq: 90, q: 0.7, gain: -1, thr: -30, ratio: 2 },
      { freq: 500, q: 0.9, gain: -1.5, thr: -30, ratio: 2 },
      { freq: 4000, q: 0.7, gain: 1.5, thr: -30, ratio: 2 },
      { freq: 12000, q: 0.6, gain: 4, thr: -32, ratio: 2.5 }],
  },
};

const USER_KEY = "voxatl.preset.user";
/* Where the singer left the panel: the preset last picked and both sides of the
   A/B comparison. Remembered like the roll's visual switches, because they are
   the app's state rather than part of a preset. */
const PRESET_LAST_KEY = "voxatl.preset.last";
const AB_KEY = "voxatl.ab";
function rememberPreset(name) {
  try { localStorage.setItem(PRESET_LAST_KEY, name); } catch { /* private mode */ }
}
let userPreset = null;
try {
  const raw = localStorage.getItem(USER_KEY);
  if (raw) userPreset = JSON.parse(raw);
} catch { userPreset = null; }

function presetNames() {
  return ["INIT", ...Object.keys(PRESETS), ...(userPreset ? ["USER"] : [])];
}

function mergePreset(partial) {
  const next = clone(DEFAULTS);
  for (const [k, v] of Object.entries(partial || {})) {
    if (k === "bands") {
      v.forEach((b, i) => { if (next[k][i]) Object.assign(next[k][i], b); });
    } else if (k === "xf") {
      next.xf = v.slice();
    } else {
      next[k] = v;
    }
  }
  return next;
}

/* the roll header names the tuning target in the same words the lock log's
   summary uses, so the key and the formant need no dialog to be read */
function renderRollTarget() {
  const el = $("rollTarget");
  if (!el) return;
  el.textContent = `${NOTE_NAMES[params.key]} ${params.scale.toUpperCase()} \u00b7 formant ${formantTxt()}`;
}

function refresh() {
  renderRollTarget();
  syncControls();
  updateKeyReadout();
  analyserUI.setLayout({ xf: params.xf });
  syncFace();
  sendParams();
  if (monitor && ctx) monitor.gain.setTargetAtTime(params.monitor / 100, ctx.currentTime, 0.01);
}

/* a preset carries the cue speed as well as the audio settings: `cue` is its own
   field, stripped before the params merge so it never reaches the audio graph,
   and applied through the same setter the steppers use. Until the cue controls
   exist (the startup preset recall runs before them) the field is ignored —
   cue speed has its own remembered value and is restored with it. */
let cueReady = false;
function applyPreset(partial) {
  const { cue, ...rest } = partial || {};
  Object.assign(params, mergePreset(rest));
  if (cue && cueReady) {
    cueSpeed.flash = cue.flash;
    cueSpeed.hold = cue.hold;
    applyCueSpeed();
  }
  refresh();
}

const presetSel = makeSelect("PRESET", presetNames().map((n) => ({ value: n, label: n })), "INIT", (v) => {
  if (v === "USER") applyPreset(userPreset || {});
  else if (v === "INIT") applyPreset({ cue: { flash: CUE_FLASH_DEFAULT, hold: CUE_HOLD_DEFAULT } });
  else applyPreset(PRESETS[v] || {});
  // a preset is a whole setting recalled at once, so the preview plays again
  // with whatever timings it brought — the same answer a stepper click gives
  restartCuePreview();
  if (presetNames().includes(v)) rememberPreset(v); // never store a value the list does not have
});
$("presetSel").appendChild(presetSel.el);

/* the cue speed travels with a preset but the dropdown can only show its name,
   so the field says what each one carries before it is picked. The plate hangs
   off `.rack` rather than the field: the top bar clips its own overflow, and a
   plate inside it would be cut off at the bar's edge. Rows are built when the
   pointer arrives, so they always quote the presets as they are now. */
const presetTipEl = document.createElement("div");
presetTipEl.className = "preset-tip";
presetTipEl.hidden = true;
presetTipEl.setAttribute("aria-hidden", "true");
document.querySelector(".rack").appendChild(presetTipEl);
function presetTip() {
  const head = document.createElement("span");
  head.className = "pt-head";
  head.textContent = "CUE SPEED CARRIED BY EACH PRESET";
  presetTipEl.replaceChildren(head);
  for (const n of presetNames()) {
    const cue = n === "USER"
      ? null
      : n === "INIT"
        ? { flash: CUE_FLASH_DEFAULT, hold: CUE_HOLD_DEFAULT }
        : (PRESETS[n] || {}).cue;
    const row = document.createElement("span");
    row.className = "pt-row";
    const name = document.createElement("b");
    name.textContent = n;
    const val = document.createElement("i");
    val.textContent = n === "USER" ? "as saved" : cue ? `${cueMs(cue.flash)} / ${cueMs(cue.hold)}` : "\u2013";
    row.append(name, val);
    presetTipEl.appendChild(row);
  }
}
const presetTipShow = () => {
  presetTip();
  const r = presetSel.el.getBoundingClientRect();
  const rack = presetTipEl.parentElement.getBoundingClientRect();
  presetTipEl.style.left = `${Math.round(r.left - rack.left)}px`;
  presetTipEl.style.top = `${Math.round(r.bottom - rack.top + 7)}px`;
  presetTipEl.hidden = false;
};
const presetTipHide = () => { presetTipEl.hidden = true; };
presetSel.el.addEventListener("pointerenter", presetTipShow);
presetSel.el.addEventListener("pointerleave", presetTipHide);
presetSel.el.addEventListener("focusin", presetTipShow);
presetSel.el.addEventListener("focusout", () => { if (!presetSel.el.contains(document.activeElement)) presetTipHide(); });
presetSel.el.addEventListener("keydown", (e) => { if (e.key === "Escape") presetTipHide(); });

$("savePreset").addEventListener("click", () => {
  userPreset = { ...clone(params), cue: { flash: cueSpeed.flash, hold: cueSpeed.hold } };
  try {
    localStorage.setItem(USER_KEY, JSON.stringify(userPreset));
  } catch { /* private mode: keep it in memory only */ }
  if (![...presetSel.select.options].some((o) => o.value === "USER")) {
    const opt = document.createElement("option");
    opt.value = "USER";
    opt.textContent = "USER";
    presetSel.select.appendChild(opt);
  }
  presetSel.set("USER");
  rememberPreset("USER");
  $("savePreset").textContent = "SAVED";
  setTimeout(() => { $("savePreset").textContent = "SAVE"; }, 1200);
});

/* A/B compare: first press stores A, second stores B and recalls A, then it
   flip-flops, always keeping the settings you are leaving. */
const abBtn = $("abBtn");
let abA = null;
let abB = null;
let abLive = "A";

function saveAb() {
  try {
    localStorage.setItem(AB_KEY, JSON.stringify({ a: abA, b: abB, live: abLive }));
  } catch { /* private mode: keep it in memory */ }
}

abBtn.addEventListener("click", () => {
  const cur = clone(params);
  if (!abA) {
    abA = cur;
    abLive = "A";
    abBtn.textContent = "A";
    abBtn.classList.add("is-live");
    $("statusDetail").textContent = "A/B: A stored";
    saveAb();
    return;
  }
  if (!abB) {
    abB = cur;
    Object.assign(params, clone(abA));
    abLive = "A";
    abBtn.textContent = "A";
    abBtn.classList.add("is-live");
    refresh();
    $("statusDetail").textContent = "A/B: B stored, A live";
    saveAb();
    return;
  }
  if (abLive === "A") {
    abA = cur;
    Object.assign(params, clone(abB));
    abLive = "B";
  } else {
    abB = cur;
    Object.assign(params, clone(abA));
    abLive = "A";
  }
  abBtn.textContent = abLive;
  refresh();
  $("statusDetail").textContent = `A/B: ${abLive} live`;
  saveAb();
});

/* Put the panel back where it was left. The live A/B side wins when there is
   one — that is the sound that was on screen — and the preset dropdown still
   shows the preset that was picked, exactly as it did before the reload. */
(() => {
  let stored = null;
  try { stored = JSON.parse(localStorage.getItem(AB_KEY) || "null"); } catch { stored = null; }
  if (stored && stored.a && typeof stored.a === "object") {
    abA = stored.a;
    abB = stored.b && typeof stored.b === "object" ? stored.b : null;
    abLive = stored.live === "B" && abB ? "B" : "A";
    abBtn.textContent = abLive;
    abBtn.classList.add("is-live");
  }
  let last = null;
  try { last = localStorage.getItem(PRESET_LAST_KEY); } catch { last = null; }
  if (last && presetNames().includes(last)) presetSel.set(last);
  const live = abA ? (abLive === "B" ? abB : abA) : null;
  if (live) applyPreset(live);
  else if (last && last !== "INIT") applyPreset(last === "USER" ? userPreset || {} : PRESETS[last] || {});
})();

/* ------------------------------------------------------------------- audio */
async function engage() {
  try {
    if (ctx) {
      await ctx.resume();
      engaged = true;
      setStatus("LIVE");
      return;
    }
    $("statusText").textContent = "REQUESTING INPUT…";
    stream = await navigator.mediaDevices.getUserMedia({
      audio: {
        echoCancellation: false,
        noiseSuppression: false,
        autoGainControl: false,
        channelCount: 1,
      },
    });
    const AC = window.AudioContext || window.webkitAudioContext;
    ctx = new AC({ latencyHint: "interactive" });
    await ctx.audioWorklet.addModule("./src/dsp/chain-worklet.js");

    node = new AudioWorkletNode(ctx, "vocal-chain", {
      numberOfInputs: 1,
      numberOfOutputs: 1,
      outputChannelCount: [2],
      channelCount: 1,
      channelCountMode: "explicit",
      processorOptions: { params: payload() },
    });
    node.port.onmessage = onTelemetry;

    analyserNode = ctx.createAnalyser();
    analyserNode.fftSize = 4096;
    analyserNode.smoothingTimeConstant = 0.72;
    analyserNode.minDecibels = -90;

    monitor = ctx.createGain();
    monitor.gain.value = params.monitor / 100;

    const src = ctx.createMediaStreamSource(stream);
    src.connect(node);
    node.connect(analyserNode);
    analyserNode.connect(monitor);
    monitor.connect(ctx.destination);

    analyserUI.attach(analyserNode, ctx.sampleRate);
    eq.attach(analyserNode, ctx.sampleRate);
    engaged = true;
    setStatus("LIVE");
    $("srBadge").textContent = `${(ctx.sampleRate / 1000).toFixed(1)} kHz`;
  } catch (err) {
    setStatus("ERROR", err && err.message ? err.message : String(err));
  }
}

function disengage() {
  // a take in progress is abandoned here; stopping it with the REC button is
  // what writes the file
  if (recorder.active) {
    recorder.stop().catch(() => {});
    clearInterval(recTimer);
    recBtn.classList.remove("is-rec");
    recBtn.textContent = "REC";
  }
  if (stream) for (const t of stream.getTracks()) t.stop();
  if (ctx) ctx.close();
  ctx = null; node = null; analyserNode = null; monitor = null; stream = null;
  engaged = false;
  analyserUI.analyser = null;
  eq.analyser = null;
  roll.reset();
  setStatus("IDLE");
  noteName.textContent = "—";
}

function setStatus(text, detail) {
  $("statusText").textContent = text;
  $("statusText").classList.toggle("is-live", text === "LIVE");
  // the ENGAGE chip turns red for exactly as long as the pill says LIVE
  $("engageBtn").classList.toggle("is-live", text === "LIVE");
  $("statusDetail").textContent = detail || (engaged ? "monitor through headphones" : "microphone off");
}

/* ------------------------------------------------------- peak hold + LUFS */
const holds = { in: { v: 0, at: 0, el: null }, out: { v: 0, at: 0, el: null } };
let lastTeleAt = 0;

const toDb = (v) => (v > 0.000001 ? Math.max(-60, 20 * Math.log10(v)) : -Infinity);
const dbText = (v) => (Number.isFinite(v) ? v.toFixed(1) : "–");

function updateHold(key, peak) {
  const h = holds[key];
  if (!h.el) {
    h.el = $(`${key}Hold`);
    h.val = $(`${key}HoldVal`);
  }
  const now = performance.now();
  const dt = lastTeleAt ? (now - lastTeleAt) / 1000 : 0.1;
  if (peak >= h.v) {
    h.v = peak;
    h.at = now;
  } else if (now - h.at > 1200) {
    h.v = Math.max(peak, h.v * Math.pow(10, (-20 * dt) / 20));
  }
  h.el.style.left = `${Math.min(100, h.v * 100)}%`;
  h.el.classList.toggle("is-on", h.v > 0.0015);
  h.val.textContent = h.v > 0.0015 ? dbText(toDb(h.v)) : "–";
}

/* Live sibilance position shown under the FREQ fader: the frequency the split
   band is hottest at, plus how that energy splits across the band's three
   sub-ranges. Idle when the de-esser is not actually reducing. */
function updateSib(gr, biteHz, shares) {
  const biting = gr > 0.15 && biteHz > 0;
  sibLine.classList.toggle("is-biting", biting);
  sibVal.textContent = biting ? `${(biteHz / 1000).toFixed(1)}k` : "–";
  if (Array.isArray(shares)) {
    for (let i = 0; i < sibBars.length; i++) {
      sibBars[i].style.setProperty("--p", `${Math.round((shares[i] || 0) * 100)}%`);
    }
  }
}

function updateLufs(v) {
  const el = $("lufsVal");
  if (typeof v !== "number" || v <= -69.9) {
    el.textContent = "–";
    el.classList.remove("is-hot", "is-quiet");
    return;
  }
  el.textContent = v.toFixed(1);
  el.classList.toggle("is-hot", v > -9);
  el.classList.toggle("is-quiet", v < -34);
}

/* -------------------------------------------------------------- telemetry */
function onTelemetry(ev) {
  const d = ev.data;
  if (!d || d.type !== "telemetry") return;

  analyserUI.setGR(d.gr);
  eq.setGR(d.gr);

  if (d.conf > 0.55 && d.f0 > 0) {
    noteName.textContent = midiToNote(d.midi);
    noteName.classList.add("is-live");
    const cents = Math.max(-50, Math.min(50, d.cents));
    centsMarker.style.transform = `translateX(${(cents / 50) * 50}%)`;
    noteCents.textContent = `${cents >= 0 ? "+" : ""}${cents.toFixed(0)} c`;
    noteCents.classList.toggle("is-off", Math.abs(cents) > 8);
    noteTarget.textContent = `target ${midiToNote(d.note)}`;
  } else {
    noteName.classList.remove("is-live");
    noteTarget.textContent = "target —";
    noteCents.textContent = "—";
    centsMarker.style.transform = "translateX(0%)";
  }

  if (faceGr) {
    const g = d.gr[eq.sel.index] || 0;
    faceGr.valEl.textContent = `${g >= 0.05 ? "-" : ""}${g.toFixed(1)} dB`;
    faceGr.barEl.style.width = `${Math.min(100, (g / 24) * 100)}%`;
  }

  const deessPct = Math.min(100, (d.deessGr / 24) * 100);
  $("deessBar").style.width = `${deessPct}%`;
  $("deessVal").textContent = d.deessGr >= 0.05 ? `-${d.deessGr.toFixed(1)}` : "0.0";

  updateSib(d.deessGr, d.bite, d.sib);

  $("inMeter").style.width = `${Math.min(100, d.inPeak * 100)}%`;
  $("outMeter").style.width = `${Math.min(100, d.outPeak * 100)}%`;
  $("outMeter").classList.toggle("is-hot", d.outPeak > 0.97);

  updateHold("in", d.inPeak);
  updateHold("out", d.outPeak);
  updateLufs(d.lufs);

  const lim = d.limGr || 0;
  $("limVal").textContent = lim.toFixed(1);
  $("limVal").classList.toggle("is-active", lim < -0.1);

  lastTeleAt = performance.now();
  const lat = (ctx ? (ctx.baseLatency + (ctx.outputLatency || 0)) * 1000 : 0) + d.latMs;
  $("latBadge").textContent = `${lat.toFixed(1)} ms`;
  $("osBadge").textContent = `${d.os}× OS`;

  roll.push(d);
  updateTrackFig(updateRollState(), d.conf > 0.5 ? d.midi : undefined);
  updateLockDbg();
  updateLiveCents(d);
  const meta = $("rollMeta");
  if (d.conf > 0.55 && d.f0 > 0) {
    meta.textContent = `${midiToNote(d.midi)} · ${d.cents >= 0 ? "+" : ""}${d.cents.toFixed(0)} c → ${midiToNote(d.note)} · ${d.f0.toFixed(1)} Hz`;
    meta.classList.add("is-live");
  } else {
    meta.textContent = "F2 – G5 · 12 s window";
    meta.classList.remove("is-live");
  }
  if (autoKey) {
    for (let i = 0; i < 12; i++) autoKey.accum[i] += d.chroma[i];
  }
}

/* the roll header says why the key highlight is greyed out (unpitched input),
   using the same rule the roll itself dims with */
const rollState = $("rollState");
const ROLL_STATE_OUT = 420; // ms to clear — the veil's own release ramp
let rollStateFlashT = 0;
let rollStateRiseT = 0;
let rollStateOutT = 0;
let rollStateOn = false;

/* the tag is the words for what the veil does to the keyboard, so it arrives and
   leaves on the veil's ramps (200 ms in, 420 ms out, instant under reduced
   motion) and only leaves the layout once its box has collapsed — one motion
   for the whole state change instead of a tag that snaps on ahead of it */
function setRollState(on) {
  clearTimeout(rollStateOutT);
  if (on) {
    if (rollState.hidden || rollState.classList.contains("is-out")) {
      rollState.hidden = false;
      rollState.classList.remove("is-in");
      rollState.classList.add("is-out");
      void rollState.offsetWidth; // paint collapsed, then grow in
    }
    rollState.classList.remove("is-out");
    rollState.classList.add("is-in");
    return;
  }
  if (rollState.hidden) return;
  rollState.classList.remove("is-in");
  rollState.classList.add("is-out");
  clearTimeout(rollStateRiseT);
  rollStateOutT = setTimeout(() => {
    rollState.hidden = true;
    rollState.classList.remove("is-out", "is-new", "is-flaring");
  }, ROLL_STATE_OUT);
}

function updateRollState() {
  const phase = roll.phaseAt ? roll.phaseAt() : "idle";
  const breathy = phase === "breathy";
  const appearing = breathy && !rollStateOn;
  rollStateOn = breathy;
  setRollState(breathy);
  rollState.classList.toggle("is-breathy", breathy);
  // one flash on the rising edge only: while the tag stays up it must sit quiet,
  // otherwise it would blink at telemetry rate
  if (appearing) {
    rollState.classList.remove("is-new", "is-flaring");
    void rollState.offsetWidth; // restart the animation on a quick re-appearance
    rollState.classList.add("is-new");
    clearTimeout(rollStateRiseT);
    clearTimeout(rollStateFlashT);
    // two halves of one flare, on the follower's own ramps: the bloom first, then
    // the release, so the tag arrives over 150 ms and lets go over 520 rather than
    // starting at full amber and cutting at the end of a fixed 700 ms
    rollStateRiseT = setTimeout(() => { rollState.classList.add("is-flaring"); }, 150);
    rollStateFlashT = setTimeout(() => rollState.classList.remove("is-new", "is-flaring"), 670);
  }
  return phase;
}

/* tracking stability: every dropout to breathy counts once, and the share of
   tracked singing time that actually stayed locked is the stability figure.
   The totals are kept in localStorage, so a rating carries over between takes
   and reloads until RESET clears it. */
const TRACK_KEY = "voxatl.track.stats";
const trackFig = $("trackFig");
const trackReg = $("trackReg");
const trackReset = $("trackReset");
/* A dropout is filed under the register of the last pitch that tracked, so the
   question "do I break down low or high?" has a number. Chest voice ends around
   B3 for most singers, the passaggio sits with it, head voice starts at F♯4. */
const REGS = [
  { label: "LOW", range: "… B3", max: 59 },
  { label: "MID", range: "C4 – F4", max: 65 },
  { label: "HIGH", range: "F♯4 …", max: 127 },
];

/* The two boundaries are the singer's, not the app's: chest voice hands over to
   mix at a different note for every voice, and so does the top. They are kept
   in their own key, so RESET clears the counts and leaves your splits alone. */
const SPLIT_KEY = "voxatl.track.splits";
const SPLIT_MIN = 36; // C2
const SPLIT_MAX = 84; // C6, the ends of the range the detector covers
const SPLITS_DEFAULT = { lo: 59, hi: 65 }; // B3 / F4: chest | mix | head
const splits = { ...SPLITS_DEFAULT };
const splitLoNote = $("splitLoNote");
const splitHiNote = $("splitHiNote");

function applySplits() {
  const lo = splits.lo, hi = splits.hi;
  REGS[0].max = lo;
  REGS[1].max = hi;
  REGS[2].max = 127;
  REGS[0].range = `… ${midiToNote(lo)}`;
  REGS[1].range = `${midiToNote(lo + 1)} – ${midiToNote(hi)}`;
  REGS[2].range = `${midiToNote(hi + 1)} …`;
  splitLoNote.textContent = midiToNote(lo);
  splitHiNote.textContent = midiToNote(hi);
  // stop at the neighbour rather than letting a boundary cross it, so a bucket
  // can never be empty
  $("splitLoDown").disabled = lo <= SPLIT_MIN;
  $("splitLoUp").disabled = lo >= hi - 1;
  $("splitHiDown").disabled = hi <= lo + 1;
  $("splitHiUp").disabled = hi >= SPLIT_MAX;
  try { localStorage.setItem(SPLIT_KEY, JSON.stringify(splits)); } catch { /* private mode */ }
  if (!trackFig.hidden) renderTrackFig();
}

function nudgeSplit(which, delta) {
  const lo = splits.lo, hi = splits.hi;
  if (which === "lo") splits.lo = Math.max(SPLIT_MIN, Math.min(hi - 1, lo + delta));
  else splits.hi = Math.max(lo + 1, Math.min(SPLIT_MAX, hi + delta));
  applySplits();
}

for (const [id, which, delta] of [
  ["splitLoDown", "lo", -1], ["splitLoUp", "lo", 1],
  ["splitHiDown", "hi", -1], ["splitHiUp", "hi", 1],
]) {
  $(id).addEventListener("click", () => nudgeSplit(which, delta));
}

try {
  const o = JSON.parse(localStorage.getItem(SPLIT_KEY) || "null");
  if (o && Number.isFinite(o.lo) && Number.isFinite(o.hi) && o.hi > o.lo) {
    splits.lo = Math.max(SPLIT_MIN, Math.min(SPLIT_MAX - 1, Math.round(o.lo)));
    splits.hi = Math.max(splits.lo + 1, Math.min(SPLIT_MAX, Math.round(o.hi)));
  }
} catch { /* private mode or junk: keep the defaults */ }
applySplits();

/* Flash settle: how long a new target has to hold before the key flashes. The
   110 ms default sits above half a typical vibrato period, but a fast narrow
   vibrato dithers the tuner faster and a slow wide one slower, so the window
   is a stepper the singer can set — shorter for a fast trill, longer for a wide
   slow vibrato, in 20 ms steps. */
const SETTLE_KEY = "voxatl.roll.settle";
const SETTLE_MIN = 60;
const SETTLE_MAX = 240;
const SETTLE_STEP = 10;
const SETTLE_DEFAULT = 110;
const settleVal = $("settleVal");

function applySettle(ms) {
  const v = Math.max(SETTLE_MIN, Math.min(SETTLE_MAX, Math.round(ms / SETTLE_STEP) * SETTLE_STEP));
  roll.flashSettle = v;
  settleVal.textContent = `${v} ms`;
  $("settleDown").disabled = v <= SETTLE_MIN;
  $("settleUp").disabled = v >= SETTLE_MAX;
  try { localStorage.setItem(SETTLE_KEY, String(v)); } catch { /* private mode */ }
}

for (const [id, delta] of [["settleDown", -SETTLE_STEP], ["settleUp", SETTLE_STEP]]) {
  $(id).addEventListener("click", () => applySettle(roll.flashSettle + delta));
}

let storedSettle = NaN;
try { storedSettle = Number(localStorage.getItem(SETTLE_KEY)); } catch { /* private mode */ }
applySettle(Number.isFinite(storedSettle) && storedSettle > 0 ? storedSettle : roll.flashSettle);
/* dropout cue: silent by design (no beep, no navigator.vibrate), so it can run
   during a take without the mic or the singer hearing it */
const dropCueEl = $("dropCue");
/* A hold that never finds the pitch again is its own event: the cue fires on the
   way into breathy, and once more if the stretch passes a second without
   locking, so a note that simply does not come back still says so. The second
   one is the same edge arriving slowly — a ~60 ms flash the first time, a ramp
   over two thirds of a second for the hold — so a stuck note settles onto the
   take instead of reading as one more dropout. */
const HOLD_CUE_MS = 1000;
/* Both cue shapes are steppable, independently: the flash is how long the quick
   cue takes to rise and fade, the hold is the slower ramp a stuck note gets.
   The keyframes are percentage-based, so the hold's attack stays fractionally
   slower whatever the two are set to. Kept out of the presets because it is
   how the singer wants to be told, not part of the sound. */
const CUE_SPEED_KEY = "voxatl.cue.speed";
const CUE_FLASH_MIN = 200;
const CUE_FLASH_MAX = 1200;
const CUE_HOLD_MIN = 600;
const CUE_HOLD_MAX = 3000;
const CUE_STEP = 100;
const CUE_FLASH_DEFAULT = 600;
const CUE_HOLD_DEFAULT = 1500;
const cueSpeed = { flash: CUE_FLASH_DEFAULT, hold: CUE_HOLD_DEFAULT }; // on the 100 ms grid the steppers use
const cueMs = (ms) => (ms >= 1000 ? `${(ms / 1000).toFixed(1)} s` : `${ms} ms`);

/* the two cue shapes drawn at their speeds on one time axis scaled to the
   longer of them, so the spike and the ramp can be compared without waiting
   for a dropout to hear them — 10% attack for the flash, 45% for the hold.
   `travel` is how far through the axis the replay has got (0–1): the whole
   shape is drawn faint and the part already played is drawn bright, with a head
   at the edge's current strength. null draws them finished and still. */
const CUE_PREVIEW_REST = 900; // ms the finished shapes sit before replaying
let cuePrevRaf = 0;
let cuePrevPhase = 0;
let cuePrevLast = 0;
const cueMotion = () => !(window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches);

function drawCuePreview(travel = null) {
  const cv = $("cuePreview");
  if (!cv) return;
  const dpr = Math.min(2, window.devicePixelRatio || 1);
  const w = 92, h = 18, mid = h / 2;
  if (cv.width !== Math.round(w * dpr)) {
    cv.width = Math.round(w * dpr);
    cv.height = Math.round(h * dpr);
  }
  const ctx = cv.getContext("2d");
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, w, h);
  const span = Math.max(cueSpeed.flash, cueSpeed.hold);
  const lane = (yBase, top, ms, attack, ink, faint, base) => {
    const x1 = (ms / span) * w;
    const xa = Math.max(1, x1 * attack);
    // the keyframes: 0 → full at `attack` → 0 at the end
    const level = (f) => (f <= attack ? f / attack : (1 - f) / (1 - attack));
    ctx.fillStyle = base;
    ctx.fillRect(0, yBase, w, 0.6);
    const shape = () => {
      ctx.beginPath();
      ctx.moveTo(0, yBase);
      ctx.lineTo(xa, top);
      ctx.lineTo(Math.max(xa + 0.8, x1), yBase);
    };
    shape();
    ctx.strokeStyle = travel === null ? ink : faint;
    ctx.lineWidth = 1;
    ctx.lineJoin = "round";
    ctx.stroke();
    if (travel === null) {
      // the peak is where the edge is at full strength: the whole point of the
      // difference between the two
      ctx.fillStyle = ink;
      ctx.fillRect(Math.round(xa), top - 0.5, 1.4, 1.4);
      return;
    }
    const u = Math.max(0, Math.min(1, travel));
    ctx.beginPath();
    for (let i = 0; i <= 20; i++) {
      const f = (u * i) / 20;
      const x = f * x1;
      const y = yBase - level(f) * (yBase - top);
      if (i) ctx.lineTo(x, y); else ctx.moveTo(x, y);
    }
    ctx.strokeStyle = ink;
    ctx.lineWidth = 1.2;
    ctx.stroke();
    // the head: the strength of the edge at this instant of the replay
    ctx.fillStyle = ink;
    ctx.beginPath();
    ctx.arc(u * x1, yBase - level(u) * (yBase - top), 1.2, 0, Math.PI * 2);
    ctx.fill();
  };
  lane(mid - 0.5, 2, cueSpeed.flash, 0.1, "rgba(255, 246, 201, 0.9)", "rgba(255, 246, 201, 0.26)", "rgba(30, 78, 106, 0.7)");
  lane(h - 0.5, mid + 3.5, cueSpeed.hold, 0.45, "rgba(255, 176, 102, 0.95)", "rgba(255, 176, 102, 0.28)", "rgba(30, 78, 106, 0.7)");
}

/* replay: one pass over the axis at the real speeds, a pause, then again. Under
   reduced motion there is no replay at all — the shapes just sit there finished */
function cuePreviewTick(ts) {
  cuePrevRaf = 0;
  if (!cueMotion()) { drawCuePreview(); return; }
  const span = Math.max(cueSpeed.flash, cueSpeed.hold);
  if (!cuePrevLast) cuePrevLast = ts;
  cuePrevPhase += Math.min(64, ts - cuePrevLast); // a hidden tab must not jump the cycle
  cuePrevLast = ts;
  const cycle = span + CUE_PREVIEW_REST;
  if (cuePrevPhase >= cycle) cuePrevPhase -= cycle;
  drawCuePreview(cuePrevPhase >= span ? null : cuePrevPhase / span);
  cuePrevRaf = requestAnimationFrame(cuePreviewTick);
}

function startCuePreview() {
  if (cuePrevRaf || !cueMotion()) {
    drawCuePreview();
    return;
  }
  cuePrevLast = 0;
  cuePrevRaf = requestAnimationFrame(cuePreviewTick);
}

/* a new speed shows itself at once: the replay restarts from the beginning (and
   paints its first frame straight away, so the change is visible even before the
   next animation frame) rather than waiting for the current cycle to end */
function restartCuePreview() {
  cuePrevPhase = 0;
  cuePrevLast = 0;
  if (!cueMotion()) {
    drawCuePreview();
    return;
  }
  drawCuePreview(0);
  if (!cuePrevRaf) cuePrevRaf = requestAnimationFrame(cuePreviewTick);
}

const cueMq = window.matchMedia ? window.matchMedia("(prefers-reduced-motion: reduce)") : null;
if (cueMq) {
  const repick = () => {
    cancelAnimationFrame(cuePrevRaf);
    cuePrevRaf = 0;
    cuePrevPhase = 0;
    cuePrevLast = 0;
    startCuePreview();
  };
  if (cueMq.addEventListener) cueMq.addEventListener("change", repick);
  else if (cueMq.addListener) cueMq.addListener(repick);
}

function applyCueSpeed(save = true) {
  cueSpeed.flash = Math.max(CUE_FLASH_MIN, Math.min(CUE_FLASH_MAX, Math.round(cueSpeed.flash / CUE_STEP) * CUE_STEP));
  cueSpeed.hold = Math.max(CUE_HOLD_MIN, Math.min(CUE_HOLD_MAX, Math.round(cueSpeed.hold / CUE_STEP) * CUE_STEP));
  dropCueEl.style.setProperty("--cue-flash", `${cueSpeed.flash}ms`);
  dropCueEl.style.setProperty("--cue-hold", `${cueSpeed.hold}ms`);
  $("cueFlashVal").textContent = cueMs(cueSpeed.flash);
  $("cueHoldVal").textContent = cueMs(cueSpeed.hold);
  $("cueFlashDown").disabled = cueSpeed.flash <= CUE_FLASH_MIN;
  $("cueFlashUp").disabled = cueSpeed.flash >= CUE_FLASH_MAX;
  $("cueHoldDown").disabled = cueSpeed.hold <= CUE_HOLD_MIN;
  $("cueHoldUp").disabled = cueSpeed.hold >= CUE_HOLD_MAX;
  drawCuePreview();
  if (!save) return;
  try { localStorage.setItem(CUE_SPEED_KEY, JSON.stringify(cueSpeed)); } catch { /* private mode */ }
}

for (const [id, key, delta] of [
  ["cueFlashDown", "flash", -CUE_STEP], ["cueFlashUp", "flash", CUE_STEP],
  ["cueHoldDown", "hold", -CUE_STEP], ["cueHoldUp", "hold", CUE_STEP],
]) {
  $(id).addEventListener("click", () => {
    cueSpeed[key] += delta;
    applyCueSpeed();
    restartCuePreview();
  });
}

try {
  const o = JSON.parse(localStorage.getItem(CUE_SPEED_KEY) || "null");
  if (o && Number.isFinite(o.flash)) cueSpeed.flash = o.flash;
  if (o && Number.isFinite(o.hold)) cueSpeed.hold = o.hold;
} catch { /* private mode or junk: keep the defaults */ }
applyCueSpeed(false);
cueReady = true; // from here a preset's cue speed can be applied
startCuePreview();

/* a new visitor should see the shapes move without touching a stepper: the
   replay (re)starts the first time the panel is actually on screen, so a window
   where it sits below the fold gets its pass when it is scrolled to instead of
   spending it before anyone saw it. Reduced motion is left as it is — the
   resting shapes are already drawn and nothing replays there. */
const cueSeen = $("cuePreview");
if (cueSeen && "IntersectionObserver" in window) {
  const cueIO = new IntersectionObserver((entries) => {
    if (!entries.some((e) => e.isIntersecting)) return;
    cueIO.disconnect(); // once is the whole point
    if (cueMotion()) restartCuePreview();
  }, { threshold: 0.5 });
  cueIO.observe(cueSeen);
}

let dropCueT = 0;
function fireDropCue(held = false) {
  if (!params.cueOn || !dropCueEl) return;
  dropCueEl.classList.remove("is-firing");
  dropCueEl.classList.toggle("is-hold", held);
  void dropCueEl.offsetWidth; // restart the pulse if two drops land close
  dropCueEl.classList.add("is-firing");
  clearTimeout(dropCueT);
  dropCueT = setTimeout(() => {
    dropCueEl.classList.remove("is-firing", "is-hold");
  }, held ? cueSpeed.hold + 100 : cueSpeed.flash + 80);
}

const track = {
  drops: 0, sung: 0, locked: 0, last: 0, phase: "idle", saved: 0,
  midi: 0,
  // drops filed under the note being sung when tracking let go, so the two
  // passaggi show up as clusters of drops and the splits can be learned
  noteDrops: Object.create(null),
  breathyAt: 0,   // when the current breathy stretch started (0 while locked)
  cueHeld: false, // the long-hold cue has already fired for this stretch
  regDrops: [0, 0, 0],
  regSung: [0, 0, 0],
  regLocked: [0, 0, 0],
};

function regIndex(midi) {
  if (!(midi > 0)) return -1;
  for (let i = 0; i < REGS.length; i++) if (midi <= REGS[i].max) return i;
  return REGS.length - 1;
}

/* ----------------------------------------------------------- learn splits */
/* Every dropout is filed under the note that was being sung when tracking let
   go, so the two places a voice actually breaks show up as bunches of drops.
   The boundaries go just below the two widest gaps between those notes — a gap
   is where the drops stop and start again, i.e. where one register's trouble
   ends and the next one's begins — and the second boundary is only ever placed
   above the first, so the three buckets stay in order. */
const LEARN_MIN_DROPS = 3;
const splitLearn = $("splitLearn");

function noteDropList() {
  const out = [];
  for (const k in track.noteDrops) {
    const n = Number(k), c = track.noteDrops[k];
    if (Number.isFinite(n) && c > 0 && n >= SPLIT_MIN && n <= SPLIT_MAX) out.push([n, c]);
  }
  return out.sort((a, b) => a[0] - b[0]);
}

function updateLearnBtn() {
  const pts = noteDropList();
  let total = 0;
  for (const p of pts) total += p[1];
  const ok = pts.length >= 2 && total >= LEARN_MIN_DROPS;
  splitLearn.disabled = !ok;
  splitLearn.title = ok
    ? `learn my splits — ${total} drop${total === 1 ? "" : "s"} filed between ${midiToNote(pts[0][0])} and ${midiToNote(pts[pts.length - 1][0])}; both boundaries go just below where the drops cluster`
    : `learn my splits — needs a few dropouts first (${total} filed so far), then it places both boundaries just below where the drops have been happening`;
}

function learnSplits() {
  const pts = noteDropList();
  let total = 0;
  for (const p of pts) total += p[1];
  if (!pts.length || total < LEARN_MIN_DROPS) return false;
  const clampEdge = (v) => Math.max(SPLIT_MIN + 2, Math.min(SPLIT_MAX - 2, v));
  // a gap between neighbouring drop notes is where one register's trouble stops
  // and the next one's starts; the widest, busiest gap is the top break
  const gaps = [];
  for (let i = 0; i < pts.length - 1; i++) {
    gaps.push({ i, w: pts[i][1] + pts[i + 1][1], span: pts[i + 1][0] - pts[i][0] });
  }
  const better = (a, b) => (a.span !== b.span ? a.span > b.span : a.w !== b.w ? a.w > b.w : a.i > b.i);
  const top = gaps.reduce((a, b) => (better(a, b) ? a : b));
  let hi = clampEdge(pts[top.i + 1][0] - 1);
  // the lower break is the widest gap that still sits above the first one
  const below = gaps.filter((g) => pts[g.i + 1][0] <= hi);
  let lo = below.length
    ? clampEdge(pts[below.reduce((a, b) => (better(a, b) ? a : b)).i + 1][0] - 1)
    : clampEdge(pts[0][0] - 1);
  if (lo >= hi) lo = hi - 1;
  splits.lo = Math.max(SPLIT_MIN + 1, Math.min(hi - 1, lo));
  splits.hi = Math.max(splits.lo + 1, Math.min(SPLIT_MAX, hi));
  // leave the lesson on the strip for a few seconds: the notes the drops landed
  // on and the two edges they produced, so the new splits explain themselves
  roll.showLearned({ notes: pts.map(([n, c]) => [n, c]), lo: splits.lo, hi: splits.hi, total });
  applySplits();
  updateLearnBtn();
  return true;
}

splitLearn.addEventListener("click", () => { learnSplits(); });

function loadTrack() {
  try {
    const o = JSON.parse(localStorage.getItem(TRACK_KEY) || "null");
    if (!o) return;
    if (o.noteDrops && typeof o.noteDrops === "object") {
      track.noteDrops = Object.create(null);
      for (const k in o.noteDrops) {
        const n = Number(k), c = Number(o.noteDrops[k]);
        if (Number.isFinite(n) && n >= 0 && n <= 127 && Number.isFinite(c) && c > 0) {
          track.noteDrops[n] = Math.round(c);
        }
      }
    }
    if (Number.isFinite(o.drops)) track.drops = Math.max(0, Math.round(o.drops));
    if (Number.isFinite(o.sung)) track.sung = Math.max(0, o.sung);
    if (Number.isFinite(o.locked)) track.locked = Math.min(track.sung, Math.max(0, o.locked));
    for (const key of ["regDrops", "regSung", "regLocked"]) {
      const v = o[key];
      if (!Array.isArray(v)) continue;
      for (let i = 0; i < REGS.length; i++) {
        if (Number.isFinite(v[i])) track[key][i] = Math.max(0, v[i]);
      }
    }
  } catch { /* private mode or junk: start from zero */ }
}

function saveTrack() {
  track.saved = performance.now();
  try {
    localStorage.setItem(TRACK_KEY, JSON.stringify({
      drops: track.drops,
      sung: Math.round(track.sung),
      locked: Math.round(track.locked),
      regDrops: track.regDrops, regSung: track.regSung, regLocked: track.regLocked,
      noteDrops: track.noteDrops,
    }));
  } catch { /* private mode: keep it in memory only */ }
}

function renderTrackFig() {
  trackFig.hidden = track.sung < 800;
  trackReg.hidden = trackFig.hidden;
  trackReset.hidden = trackFig.hidden;
  if (trackFig.hidden) return track;
  const pct = Math.round((track.locked / track.sung) * 100);
  trackFig.textContent = `${track.drops} ${track.drops === 1 ? "drop" : "drops"} · ${pct}%`;
  const span = track.sung < 60000
    ? `${(track.sung / 1000).toFixed(1)} s`
    : `${(track.sung / 60000).toFixed(1)} min`;
  trackFig.title = `${track.drops} dropout${track.drops === 1 ? "" : "s"} in ${span} of tracked singing (${pct}% of it locked) · counted across reloads`;
  trackFig.classList.toggle("is-warn", pct < 90);

  trackReg.textContent = REGS.map((r, i) => `${r.label} ${track.regDrops[i]}`).join(" · ");
  trackReg.title = REGS.map((r, i) => {
    const s = track.regSung[i];
    const d = track.regDrops[i];
    const share = s > 200 ? `${Math.round((track.regLocked[i] / s) * 100)}% locked over ${(s / 1000).toFixed(1)} s` : "not sung yet";
    return `${r.label} (${r.range}) ${d} drop${d === 1 ? "" : "s"} · ${share}`;
  }).join("\n");
  return track;
}

function updateTrackFig(phase, midi) {
  const now = performance.now();
  if (Number.isFinite(midi) && midi > 0) track.midi = midi;
  const reg = regIndex(track.midi);
  const dt = track.last ? Math.min(250, now - track.last) : 0;
  // the sample that falls into breathy is singing time but not locked time, so
  // a register with a dropout can never read 100%
  if (track.phase === "locked" && phase !== "breathy") {
    track.locked += dt;
    if (reg >= 0) track.regLocked[reg] += dt;
  }
  if (track.phase === "locked" || track.phase === "breathy") {
    track.sung += dt;
    if (reg >= 0) track.regSung[reg] += dt;
    // this session's singing time, and how much of it was spent inside a wide
    // vibrato — the lock log's wide-vib count needs a denominator, and a
    // session figure keeps numerator and denominator from different lifetimes
    vibShare.sung += dt;
    const swing = vibratoP2P();
    if (swing !== null && swing >= VIB_WIDE) vibShare.wide += dt;
    if (phase === "locked" && reg >= 0 && roll.crestWarm > crestReg[reg]) crestReg[reg] = roll.crestWarm;
  }
  if (phase === "breathy" && track.phase !== "breathy") {
    track.drops++;
    if (reg >= 0) track.regDrops[reg]++;
    const at = Math.round(track.midi);
    if (at > 0) track.noteDrops[at] = (track.noteDrops[at] || 0) + 1;
    updateLearnBtn();
    track.breathyAt = now;
    track.cueHeld = false;
    fireDropCue();
  } else if (phase === "breathy" && !track.cueHeld && now - track.breathyAt >= HOLD_CUE_MS) {
    // same hold, a second in and still unpitched — one more cue, no more drops
    track.cueHeld = true;
    fireDropCue(true);
  } else if (phase !== "breathy") {
    track.breathyAt = 0;
    track.cueHeld = false;
  }
  track.last = now;
  track.phase = phase;
  // one write a second is enough for a figure that moves at telemetry rate
  if (now - track.saved > 1000) saveTrack();
  return renderTrackFig();
}

trackReset.addEventListener("click", () => {
  track.drops = 0;
  track.sung = 0;
  track.locked = 0;
  track.last = 0;
  track.phase = "idle";
  track.regDrops.fill(0);
  track.regSung.fill(0);
  track.regLocked.fill(0);
  track.noteDrops = Object.create(null);
  track.breathyAt = 0;
  track.cueHeld = false;
  vibShare.sung = 0;
  vibShare.wide = 0;
  crestReg.fill(0);
  trackFig.classList.remove("is-warn");
  saveTrack();
  renderTrackFig();
  updateLearnBtn();
});

loadTrack();
renderTrackFig();
updateLearnBtn();
// leaving or hiding the tab is the last chance to write the current totals
window.addEventListener("pagehide", saveTrack);
document.addEventListener("visibilitychange", () => { if (document.hidden) saveTrack(); });

/* live chip: the correction on the note being sung right now, in the same
   signed cents as the lock chip, so the two can be compared at a glance. It
   also holds a peak: a fast vibrato swing is gone before the eye lands on it,
   so the widest point of the last moment stays on the chip until the voice
   comes back in from it. */
const liveCents = $("liveCents");
const LIVE_PEAK_HOLD = 900; // ms a new extreme stays readable
const LIVE_PEAK_GAP = 2;    // cents the peak must beat the live value by to show
const LIVE_PEAK_DWELL = 320; // ms PK stays up once it appears, so it cannot blink
let livePeakC = 0;
let livePeakAt = 0;
let livePeakNote = null;
let livePeakShown = 0;

/* vibrato size: peak-to-peak of the live correction over the last second, taken
   from the same telemetry the NOW chip rides. It is sampled continuously rather
   than only while the lock log is open, so opening the log after a phrase can
   still quote the swing that phrase had. */
const VIB_WINDOW_MS = 1000;
const VIB_STALE_MS = 1500; // older than this and the swing is history, not vibrato
const VIB_WIDE = 30; // p-p cents from which a lock is marked as taken inside a vibrato
const vibRing = [];
function pushVibrato(t, c) {
  vibRing.push({ t, c });
  const cut = t - VIB_WINDOW_MS;
  let drop = 0;
  while (drop < vibRing.length && vibRing[drop].t < cut) drop++;
  if (drop) vibRing.splice(0, drop);
}
function vibratoP2P() {
  const n = vibRing.length;
  if (n < 4) return null; // a couple of frames is not a swing
  if (performance.now() - vibRing[n - 1].t > VIB_STALE_MS) return null;
  let lo = Infinity, hi = -Infinity;
  for (let i = 0; i < n; i++) {
    const c = vibRing[i].c;
    if (c < lo) lo = c;
    if (c > hi) hi = c;
  }
  return hi - lo;
}

function updateLiveCents(d) {
  const on = d.conf > 0.55 && d.f0 > 0 && Number.isFinite(d.cents);
  liveCents.hidden = !on;
  if (!on) {
    liveCents.classList.remove("is-sharp", "is-flat", "is-peak");
    livePeakC = 0;
    livePeakAt = 0;
    livePeakNote = null;
    livePeakShown = 0;
    return;
  }
  const now = performance.now();
  const c = Math.round(d.cents);
  pushVibrato(now, c);
  // a peak was measured against its own target: a new note starts over
  const note = Number.isFinite(d.note) ? Math.round(d.note) : livePeakNote;
  if (note !== livePeakNote) {
    livePeakC = 0;
    livePeakAt = 0;
    livePeakShown = 0;
    livePeakNote = note;
  }
  // once the hold runs out the old extreme is let go, otherwise a peak from a
  // louder passage would sit there blocking every later, smaller swing
  if (now - livePeakAt >= LIVE_PEAK_HOLD) {
    livePeakC = c;
    livePeakAt = now;
  }
  if (Math.abs(c) >= Math.abs(livePeakC)) {
    livePeakC = c;
    livePeakAt = now;
  }
  const fresh = now - livePeakAt < LIVE_PEAK_HOLD;
  // a vibrato swing re-crosses the gap every cycle; without a dwell the label
  // would flip NOW/PK at telemetry rate, so PK latches for a moment once shown
  if (fresh && Math.abs(livePeakC) > Math.abs(c) + LIVE_PEAK_GAP) livePeakShown = now + LIVE_PEAK_DWELL;
  const holding = fresh && (Math.abs(livePeakC) > Math.abs(c) + LIVE_PEAK_GAP || now < livePeakShown);
  const shown = holding ? livePeakC : c;
  liveCents.textContent = `${holding ? "PK" : "NOW"} ${shown > 0 ? "+" : shown < 0 ? "-" : ""}${Math.abs(shown)} c`;
  liveCents.classList.toggle("is-peak", holding);
  liveCents.classList.toggle("is-sharp", shown > 25);
  liveCents.classList.toggle("is-flat", shown < -25);
}

/* debug chip: the two numbers that could drive the lock flash — how far the
   voice was pulled (cents) and how far the note moved (semitones) */
const lockDbg = $("lockDbg");
function updateLockDbg() {
  const l = roll.lastLock;
  if (!l) {
    lockDbg.hidden = true;
    return null;
  }
  logLock(l);
  const sign = l.cents > 0 ? "+" : l.cents < 0 ? "-" : "";
  lockDbg.textContent = `${sign}${Math.abs(l.cents)} c · ${l.jump === null ? "–" : `${l.jump} st`}`;
  lockDbg.hidden = false;
  return l;
}

/* lock log: every lock of the take, so the cents / interval comparison can be
   read afterwards instead of caught live as the header chip goes by. Kept in
   memory and only painted when the panel is open. */
const lockLogBtn = $("lockLogBtn");
const lockLogEl = $("lockLog");
const lockLogBody = $("lockLogBody");
const lockLogCount = $("lockLogCount");
const lockLogSum = $("lockLogSum");
const lockLogLegend = $("lockLogLegend");
/* hovering a legend item points at the figures it describes: the line wears one
   state class at a time and the spans that match pick up a plate, so "median
   sharp" or "bold = 60% or more" answers which of the three that is */
for (const item of lockLogLegend.querySelectorAll("[data-hl]")) {
  const cls = `is-hl-${item.dataset.hl}`;
  item.addEventListener("pointerenter", () => {
    for (const c of [...lockLogSum.classList]) if (c.startsWith("is-hl-")) lockLogSum.classList.remove(c);
    lockLogSum.classList.add(cls);
  });
  item.addEventListener("pointerleave", () => lockLogSum.classList.remove(cls));
}
const LOCK_LOG_MAX = 400;
const lockLog = [];
let lockSeen = null;
/* session singing time and the part of it spent in a wide vibrato — one
   lifetime for both sides of the share, so it cannot mix a session numerator
   with the running totals the stability figure keeps across reloads */
const vibShare = { sung: 0, wide: 0 };
/* the warmest halo crest each register has produced, sampled from the strip: a
   wide miss up top and one down low reach different crests, and the register line
   is the only place the two can be compared side by side */
const crestReg = [0, 0, 0];

function logLock(l) {
  if (l === lockSeen) return;
  lockSeen = l;
  // the swing going into the lock, so a row can be read as "this note was 20 c
  // off inside a wide vibrato" rather than the same error held dead still
  lockLog.push({ t: Date.now(), note: l.note, cents: l.cents, jump: l.jump, vib: vibratoP2P() });
  if (lockLog.length > LOCK_LOG_MAX) lockLog.shift();
  if (!lockLogEl.hidden) renderLockLog();
}

function fmtElapsed(ms) {
  const s = Math.max(0, ms) / 1000;
  if (s < 60) return `${s.toFixed(1)} s`;
  return `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, "0")}`;
}

/* the take in one line: how many locks, the typical correction — the median, so
   one wild note cannot move the figure — and the widest interval it jumped */
function medianOf(xs) {
  const s = [...xs].sort((a, b) => a - b);
  const m = s.length >> 1;
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
}

const fmtCents = (v) => `${v > 0 ? "+" : v < 0 ? "-" : ""}${Math.abs(Math.round(v))} c`;

/* the same corrections split by the register they were sung in, so "am I flat
   all over or only up top?" has an answer. Buckets follow the SPLITS steppers. */
function registerBuckets() {
  const b = [[], [], []];
  for (const e of lockLog) {
    const r = regIndex(e.note);
    if (r >= 0) b[r].push(e.cents);
  }
  return REGS.map((reg, i) => ({ label: reg.label, n: b[i].length, med: b[i].length ? medianOf(b[i]) : null, warm: crestReg[i] }));
}

/* the bucket's median, its lock count, and the warmest crest its halo has
   breathed — so `LOW -20 c (2, 78%)` reads as two locks, flat, with a wide miss
   that takes the halo most of the way to ember */
const regText = (b) => `${b.label} ${b.med === null ? "\u2013" : `${fmtCents(b.med)} (${b.n}${b.warm > 0.02 ? `, ${Math.round(b.warm * 100)}%` : ""})`}`;

function lockRegisterSummary() {
  return registerBuckets().map(regText).join(" \u00b7 ");
}

/* a register's own figure wears its direction and how bad it is: the same
   blue-flat / amber-sharp reading as the table rows, faded in on the 0–50 cent
   curve the correction tag uses, and put in bold once it is a real habit rather
   than a few stray cents */
const REG_NEUTRAL = [109, 146, 166];
function regInk(med) {
  if (med === null) return `rgb(${REG_NEUTRAL.join(", ")})`;
  const k = Math.pow(Math.min(1, Math.abs(med) / 50), 0.7);
  const acc = med > 0 ? [255, 176, 102] : [127, 179, 255];
  const c = REG_NEUTRAL.map((n, i) => Math.round(n + (acc[i] - n) * k));
  return `rgb(${c[0]}, ${c[1]}, ${c[2]})`;
}

/* the crest figure wears its own heat: the same cream→ember walk the halo's ink
   takes as a miss widens, read on the halo's own scale (a crest starts at 25%,
   just inside the warning edge, and reaches 100% at the deep ember) — so the
   register that reaches furthest toward ember is the one the eye finds first */
function crestInk(warm) {
  const k = Math.pow(Math.max(0, Math.min(1, (warm - 0.25) / 0.75)), 0.8);
  const a = [255, 217, 176];
  const b = [255, 138, 74];
  const c = a.map((n, i) => Math.round(n + (b[i] - n) * k));
  return `rgb(${c[0]}, ${c[1]}, ${c[2]})`;
}

function lockLogSummary() {
  const n = lockLog.length;
  if (!n) return "";
  const med = medianOf(lockLog.map((e) => e.cents));
  const medTxt = fmtCents(med);
  let jump = 0;
  for (const e of lockLog) if (e.jump !== null && Math.abs(e.jump) > jump) jump = Math.abs(e.jump);
  // how wide the correction is swinging right now: a wide vibrato and a wobble
  // look the same in a single row, so the summary quotes the last second
  const vib = vibratoP2P();
  const vibTxt = vib === null ? "\u2013" : `${Math.round(vib)} c p-p`;
  // how many of the take's locks were taken inside a wide vibrato — the same
  // 30 c p-p line the rows are marked at — so a vibrato-heavy take says so in
  // one figure instead of counting ember edges down the table
  let wide = 0;
  for (const e of lockLog) if (e.vib !== null && e.vib >= VIB_WIDE) wide++;
  // of this session's singing, how much was inside a wide vibrato: the wide
  // count above is a number of locks, and this is what it was a share of
  const shareTxt = vibShare.sung >= 800 ? `${Math.round((vibShare.wide / vibShare.sung) * 100)}% in vib` : "\u2013";
  // what the take is being tuned to, named in the live view as well as the copied
  // sheet: the same cents mean a different note once the key moves, the formant
  // shifts the voice without moving its pitch, and the A/B side says which sound
  // the numbers belong to
  const target = `${NOTE_NAMES[params.key]} ${params.scale.toUpperCase()}`
    + ` \u00b7 formant ${formantTxt()}`
    + ` \u00b7 slot ${abA || abB ? abLive : "\u2013"}`;
  return `${target} \u00b7 ${n} lock${n === 1 ? "" : "s"} \u00b7 ${wide} wide-vib \u00b7 ${shareTxt} \u00b7 median ${medTxt} \u00b7 biggest jump ${jump ? `${jump} st` : "\u2013"} \u00b7 vibrato ${vibTxt}`;
}

/* the vibrato figure is live, so the summary is redrawn on a 4 Hz clock while
   the log is open — fast enough to read as a swing, slow enough not to paint at
   telemetry rate — and the clock stops when the dialog closes */
let lockSumClock = 0;

/* two lines: the take as a whole, then the same corrections per register */
function renderLockSum() {
  if (!lockLog.length) {
    lockLogSum.replaceChildren();
    return;
  }
  const line = (text, cls) => {
    const d = document.createElement("div");
    if (cls) d.className = cls;
    d.textContent = text;
    return d;
  };
  const reg = line("", "lock-log-sum-reg");
  registerBuckets().forEach((b, i) => {
    if (i) reg.append(document.createTextNode(" \u00b7 "));
    // the bucket is built from two spans so the median and the crest can wear
    // different inks: direction on one, heat on the other
    const s = document.createElement("span");
    const warm = b.med !== null && b.warm > 0.02;
    s.textContent = b.med === null ? `${b.label} \u2013` : `${b.label} ${fmtCents(b.med)} (${b.n}${warm ? "," : ")"}`;
    s.style.color = regInk(b.med);
    // the marker classes name what each figure *is*, so the legend can point at
    // the ones it describes without reading colours back out of the inline ink
    s.className = ["hl-med", b.med !== null && b.med > 0 ? "is-sharp" : "is-flat", b.med !== null && Math.abs(b.med) >= 25 ? "is-poor" : ""].filter(Boolean).join(" ");
    reg.append(s);
    if (warm) {
      const crest = document.createElement("span");
      crest.textContent = `${Math.round(b.warm * 100)}%`;
      crest.style.color = crestInk(b.warm);
      // bold at the same place the halo would be visibly hot, as a wide median
      // is bold past 25 cents: the two figures agree about what stands out
      crest.className = b.warm >= 0.6 ? "hl-crest is-hot" : "hl-crest";
      reg.append(document.createTextNode(" "), crest, document.createTextNode(")"));
    }
  });
  lockLogSum.replaceChildren(line(lockLogSummary()), reg);
}

function refreshLockSummary() {
  if (lockLogEl.hidden) return;
  renderLockSum();
}
function setSummaryClock(on) {
  clearInterval(lockSumClock);
  lockSumClock = on ? setInterval(refreshLockSummary, 250) : 0;
}

/* the IO rows as their own select labels name them, for the copied sheet */
const LATENCY_NAMES = { low: "LOW 10.7 ms", normal: "NORMAL 21.3 ms", high: "SMOOTH 42.7 ms" };

/* the table as text: the summary line first, then a tab separated table with its
   own header row, in the order shown, so a paste into a spreadsheet lands in
   columns and a paste into notes keeps the rows straight */
function lockLogTSV() {
  const t0 = lockLog.length ? lockLog[0].t : 0;
  // the per-register breakdown as plain numbers with a header of its own, so a
  // paste lands in columns that sort rather than in one cell holding the whole
  // coloured line — a register with no locks leaves its cells empty
  const rows = [
    ["SUMMARY", lockLogSummary()],
    // what the tuner was snapping to: a take's cents mean nothing without it, and
    // the same correction is a different note once the key is moved
    ["KEY", NOTE_NAMES[params.key], params.scale.toUpperCase()],
    // the formant shift moves where the voice sits without moving its pitch, so a
    // take's timbre is only reproducible if it travels with the key
    ["FORMANT", params.formantOn ? "ON" : "OFF", formantTxt()],
    // how hard the correction was pulling: the same cents read differently at 5 ms
    // of glide and at 120, so the speed and depth belong with the key
    ["RETUNE", `${Math.round(params.retuneMs)} ms`, `${Math.round(params.strength * 100)}%`],
    // the chain itself: oversampling and the latency mode decide how much of the
    // correction's own detail survives, so a pasted take says which one it ran
    ["CHAIN", `${params.oversample}x`, LATENCY_NAMES[params.latencyMode] || params.latencyMode],
    // the dynamics, which shape the take as much as the tuner does: without them a
    // pasted correction could belong to a voice that was compressed harder
    ["DEESS", params.deessOn ? "ON" : "OFF", `${(params.deessFreq / 1000).toFixed(1)}k`, `${params.deessThr} dB`, `${params.deessRange} dB`],
    ["COMP", params.mbOn ? "ON" : "OFF", params.bands.map((b) => b.thr).join(" / "), params.bands.map((b) => b.ratio).join(" / ")],
    ["COMP XO", params.xf.map((f) => Math.round(f)).join(" / ")],
    // the split points themselves, so a pasted take says where the six bands
    // were divided rather than only how hard each one was pushed
    ["TRIM", `${params.inGain > 0 ? "+" : ""}${params.inGain} dB in`, `${params.outGain > 0 ? "+" : ""}${params.outGain} dB out`, `${params.mix}% mix`],
    // where the buckets were drawn: without this a pasted take cannot be
    // compared with another one, since LOW/MID/HIGH mean different notes
    ["SPLITS", `LOW ≤ ${midiToNote(splits.lo)}`, splits.hi - splits.lo < 2 ? "MID –" : `MID ${midiToNote(splits.lo + 1)}–${midiToNote(splits.hi - 1)}`, `HIGH ≥ ${midiToNote(splits.hi)}`],
    ["REGISTER", "MEDIAN C", "LOCKS", "CREST %"],
    ...registerBuckets().map((b) => [
      b.label,
      b.med === null ? "" : Number.isInteger(b.med) ? String(b.med) : b.med.toFixed(1),
      String(b.n),
      b.warm > 0.02 ? String(Math.round(b.warm * 100)) : "",
    ]),
    ["TIME", "NOTE", "CORR", "MOVE", "VIB"],
  ];
  for (let i = lockLog.length - 1; i >= 0; i--) {
    const e = lockLog[i];
    rows.push([
      fmtElapsed(e.t - t0),
      midiToNote(e.note),
      `${e.cents > 0 ? "+" : ""}${e.cents} c`,
      e.jump === null ? "\u2013" : `${e.jump} st`,
      e.vib == null ? "\u2013" : `${Math.round(e.vib)} c`,
    ]);
  }
  return rows.map((r) => r.join("\t")).join("\n");
}

function renderLockLog() {
  const n = lockLog.length;
  lockLogCount.textContent = `${n} lock${n === 1 ? "" : "s"}`;
  renderLockSum();
  lockLogSum.hidden = !n;
  lockLogLegend.hidden = !n; // the legend explains a line that does not exist yet
  $("lockLogCopy").disabled = !n;
  lockLogBody.replaceChildren();
  if (!n) {
    const empty = document.createElement("div");
    empty.className = "lock-log-empty";
    empty.textContent = "no locks yet — engage the mic and sing a phrase";
    lockLogBody.appendChild(empty);
    return;
  }
  const table = document.createElement("table");
  table.className = "lock-table";
  const headRow = table.createTHead().insertRow();
  for (const col of ["TIME", "NOTE", "CORR", "MOVE", "VIB"]) {
    const th = document.createElement("th");
    th.textContent = col;
    if (col === "VIB") th.title = "peak-to-peak cents of the correction over the second leading into the lock — a wide figure means the note was locked inside a vibrato, not from a dead-left start";
    headRow.appendChild(th);
  }
  const body = table.createTBody();
  const t0 = lockLog[0].t;
  // newest first: after a take the last phrase is the one being judged
  for (let i = n - 1; i >= 0; i--) {
    const e = lockLog[i];
    const row = body.insertRow();
    const dir = e.cents < -25 ? "is-flat" : e.cents > 25 ? "is-sharp" : "";
    // a lock caught inside a wide vibrato, marked so those rows can be picked
    // out of the take without reading every VIB cell
    const wideVib = e.vib !== null && e.vib >= VIB_WIDE;
    row.className = [dir, wideVib ? "is-vib" : ""].filter(Boolean).join(" ");
    if (wideVib) row.title = `locked inside a ${Math.round(e.vib)} c peak-to-peak vibrato`;
    const cells = [
      fmtElapsed(e.t - t0),
      midiToNote(e.note),
      `${e.cents > 0 ? "+" : ""}${e.cents} c`,
      e.jump === null ? "–" : `${e.jump} st`,
      e.vib == null ? "–" : `${Math.round(e.vib)} c`,
    ];
    for (const v of cells) {
      const td = row.insertCell();
      td.textContent = v;
    }
  }
  lockLogBody.appendChild(table);
}

function setLockLog(open) {
  lockLogEl.hidden = !open;
  lockLogBtn.classList.toggle("is-live", open);
  if (open) renderLockLog();
  setSummaryClock(open);
  saveView();
}

lockLogBtn.addEventListener("click", () => setLockLog(lockLogEl.hidden));
$("lockLogClose").addEventListener("click", () => setLockLog(false));

/* copy: the async clipboard where it is allowed, a selection fallback where it
   is not, and the button itself says which happened */
const lockLogCopy = $("lockLogCopy");
let copyT = 0;
lockLogCopy.addEventListener("click", async () => {
  const text = lockLogTSV();
  let ok = false;
  try {
    if (navigator.clipboard && navigator.clipboard.writeText) {
      await navigator.clipboard.writeText(text);
      ok = true;
    }
  } catch { ok = false; }
  if (!ok) {
    const ta = document.createElement("textarea");
    ta.value = text;
    ta.style.cssText = "position:fixed;top:0;left:0;opacity:0;pointer-events:none";
    document.body.appendChild(ta);
    ta.select();
    try { ok = document.execCommand("copy"); } catch { ok = false; }
    ta.remove();
  }
  lockLogCopy.textContent = ok ? "COPIED" : "NO CLIPBOARD";
  lockLogCopy.classList.toggle("is-ok", ok);
  clearTimeout(copyT);
  copyT = setTimeout(() => {
    lockLogCopy.textContent = "COPY";
    lockLogCopy.classList.remove("is-ok");
  }, 1200);
});
$("lockLogClear").addEventListener("click", () => {
  lockLog.length = 0;
  lockSeen = roll.lastLock; // do not re-log the lock that is already on screen
  renderLockLog();
});
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape" && !lockLogEl.hidden) setLockLog(false);
});
if (view.log === true) setLockLog(true);

/* ---------------------------------------------------------------- auto key */
$("autoKeyBtn").addEventListener("click", () => {
  if (autoKey) return;
  autoKey = { accum: new Float32Array(12) };
  $("autoKeyBtn").classList.add("is-rec");
  $("autoKeyBtn").textContent = "LISTENING…";
  setTimeout(() => {
    const res = detectKey(autoKey ? autoKey.accum : new Float32Array(12));
    autoKey = null;
    $("autoKeyBtn").classList.remove("is-rec");
    $("autoKeyBtn").textContent = "AUTO KEY";
    if (res.candidates.length === 0) {
      keyReadout.textContent = "NO PITCH";
      return;
    }
    params.key = res.root;
    params.scale = res.mode;
    refresh();
    keyReadout.dataset.candidates = res.candidates.map((c) => c.label).join(" · ");
    keyReadout.title = `detected: ${res.candidates.map((c) => c.label).join(" / ")}`;
  }, 4000);
});

/* --------------------------------------------------------------- recording */
const recorder = new Recorder();
const recBtn = $("recBtn");
const recTime = $("recTime");
const recSave = $("recSave");
let recTimer = 0;

const mmss = (sec) => {
  const m = Math.floor(sec / 60);
  const s = Math.floor(sec % 60);
  return `${m}:${String(s).padStart(2, "0")}`;
};

async function startTake() {
  if (!(await recorder.start(ctx, analyserNode))) return false;
  recBtn.classList.add("is-rec");
  recBtn.textContent = "STOP";
  recTime.textContent = "0:00";
  recSave.hidden = true;
  clearInterval(recTimer);
  recTimer = setInterval(() => {
    recTime.textContent = mmss(recorder.seconds);
    if (!recorder.active) clearInterval(recTimer);
  }, 200);
  return true;
}

async function stopTake() {
  if (!recorder.active) return null;
  await recorder.stop();
  clearInterval(recTimer);
  recBtn.classList.remove("is-rec");
  recBtn.textContent = "REC";
  recTime.textContent = mmss(recorder.seconds);
  if (recorder.seconds < 0.05) return null;
  const blob = recorder.toWav();
  const url = URL.createObjectURL(blob);
  const stamp = new Date().toISOString().slice(0, 16).replace(/[:T]/g, "-");
  const name = `voxatl-take-${stamp}.wav`;
  recSave.href = url;
  recSave.download = name;
  recSave.hidden = false;
  const a = document.createElement("a");
  a.href = url;
  a.download = name;
  document.body.appendChild(a);
  a.click();
  a.remove();
  return { url, name, seconds: recorder.seconds, bytes: blob.size };
}

recBtn.addEventListener("click", async () => {
  if (recorder.active) {
    const take = await stopTake();
    if (take) setStatus("IDLE", `saved ${take.name} · ${take.seconds.toFixed(1)} s`);
    return;
  }
  if (!engaged || !analyserNode) {
    setStatus("IDLE", "engage the microphone before recording");
    return;
  }
  if (await startTake()) setStatus("LIVE", "recording the processed vocal");
});

/* ----------------------------------------------------------------- master */
$("engageBtn").addEventListener("click", () => {
  if (engaged) return;
  engage();
});
$("stopBtn").addEventListener("click", () => disengage());

/* shortcuts: space = engage/stop, B = bypass, L = limiter. They are for the empty
   panel, not for a control that has the focus: Space is how a focused button or
   toggle is pressed, and swallowing it here made every button unreachable by
   keyboard — one press engaged the microphone instead of activating what was
   under the focus ring */
window.addEventListener("keydown", (e) => {
  const t = e.target;
  const tag = (t && t.tagName) || "";
  if (tag === "SELECT" || tag === "INPUT" || tag === "TEXTAREA") return;
  if (t && t.closest && t.closest("button, a[href], [role='slider'], [tabindex]:not([tabindex='-1']), [contenteditable='']")) return;
  if (e.code === "Space") {
    e.preventDefault();
    engaged ? disengage() : engage();
  } else if (e.key === "b" || e.key === "B") {
    params.bypass = !params.bypass;
    syncControls();
    sendParams();
  } else if (e.key === "l" || e.key === "L") {
    params.limiter = !params.limiter;
    syncControls();
    sendParams();
  }
});

/* ------------------------------------------------------------- reset view */
/* one click back to the defaults, in place: each remembered control is put back
   through the same setters the UI itself uses (so the visuals, the stored value
   and the audio all agree) instead of reloading the page — the take in progress,
   its lock log and the audio graph are left running. A saved USER preset and the
   run's stability totals are data, not view, so they stay: the track RESET clears
   the totals, presets are overwritten by saving another. */
const VIEW_KEYS = [
  "voxatl.roll.view",     // SCALE / CUE / lock-log open
  "voxatl.roll.settle",   // settle stepper
  "voxatl.track.splits",  // register edges
  "voxatl.cue.speed",     // flash and hold durations
  "voxatl.eq.face",       // face collapsed
  "voxatl.preset.last",   // the preset a reload reopens
  "voxatl.ab",            // A/B slots and the live side
];
function resetView() {
  // the ones with no live control: forget them outright, so the next reload
  // opens the defaults
  for (const k of ["voxatl.preset.last", "voxatl.ab"]) {
    try { localStorage.removeItem(k); } catch { /* private mode: nothing was saved anyway */ }
  }
  // switches
  params.cueOn = false;
  roll.setMaskVisible(true);
  setLockLog(false);
  // steppers
  applySettle(SETTLE_DEFAULT);
  splits.lo = SPLITS_DEFAULT.lo;
  splits.hi = SPLITS_DEFAULT.hi;
  applySplits();
  cueSpeed.flash = CUE_FLASH_DEFAULT;
  cueSpeed.hold = CUE_HOLD_DEFAULT;
  applyCueSpeed();
  // the restored timings play themselves, the way a stepper click does: a reset
  // that silently puts the shapes back to 600 ms / 1.5 s leaves the change unseen
  restartCuePreview();
  // the EQ face, back open with its height given to the curve again
  setFaceOpen(true);
  // every toggle and select redraws from the state just set
  syncControls();
  sendParams();
}
/* the click lands silently — no reload, so nothing else moves on screen — so
   the button says so for a moment, the way COPY does */
/* everything RESET puts back, read as one string, so the click can tell whether
   it had anything to do — a view that was already at its defaults is a different
   answer ("NO CHANGES") from one that was reset ("RESET OK"), and the button
   says which instead of claiming work it did not do */
function viewSig(useDefaults = false) {
  const store = (k) => { try { return localStorage.getItem(k) || ""; } catch { return ""; } };
  return [
    (useDefaults ? false : params.cueOn) ? 1 : 0,
    (useDefaults ? true : roll.showMask) ? 1 : 0,
    useDefaults ? 0 : (lockLogEl.hidden ? 0 : 1),
    useDefaults ? SETTLE_DEFAULT : roll.flashSettle,
    useDefaults ? SPLITS_DEFAULT.lo : splits.lo,
    useDefaults ? SPLITS_DEFAULT.hi : splits.hi,
    useDefaults ? CUE_FLASH_DEFAULT : cueSpeed.flash,
    useDefaults ? CUE_HOLD_DEFAULT : cueSpeed.hold,
    (useDefaults ? true : !eqPanel.classList.contains("is-face-off")) ? 1 : 0,
    useDefaults ? "" : store("voxatl.preset.last"),
    useDefaults ? "" : store("voxatl.ab"),
  ].join("|");
}

/* the tooltip answers the same question the click does, before the click: it is
   recomputed as the pointer arrives, so it names the work that is actually
   waiting rather than promising a reset that would do nothing */
const RESET_TIP = "put every remembered panel setting back to its default in place, without reloading, so a take in progress keeps running; a saved USER preset and the run's stability totals stay";
const RESET_TIP_CLEAN = "nothing is off its default — this click would change nothing, and the button would say NO CHANGES. Scale, cue and lock-log switches, settle, splits, cue speed, EQ face, last preset and A/B slots are all already where a reset would put them";
const resetBtn = $("resetView");
/* what a reset would actually undo, named: the tooltip says which settings are
   off their defaults rather than only that something is, so the hover answers
   "what is waiting" and not just "yes, something" */
function viewDrift() {
  const store = (k) => { try { return localStorage.getItem(k) || ""; } catch { return ""; } };
  const d = [];
  if (params.cueOn) d.push("CUE on");
  if (!roll.showMask) d.push("scale highlight off");
  if (!lockLogEl.hidden) d.push("lock log open");
  if (roll.flashSettle !== SETTLE_DEFAULT) d.push(`settle ${roll.flashSettle} ms`);
  if (splits.lo !== SPLITS_DEFAULT.lo || splits.hi !== SPLITS_DEFAULT.hi) d.push(`splits \u2039${midiToNote(splits.lo)}\u203a \u00b7 \u2039${midiToNote(splits.hi)}\u203a`);
  if (cueSpeed.flash !== CUE_FLASH_DEFAULT || cueSpeed.hold !== CUE_HOLD_DEFAULT) d.push(`cue ${cueMs(cueSpeed.flash)} / ${cueMs(cueSpeed.hold)}`);
  if (eqPanel.classList.contains("is-face-off")) d.push("EQ face closed");
  if (store("voxatl.preset.last")) d.push("last preset");
  if (store("voxatl.ab")) d.push("A/B slots");
  return d;
}
const resetTipEl = $("resetTip");
function resetTip() {
  const drift = viewDrift();
  const frag = document.createDocumentFragment();
  const lead = document.createElement("span");
  lead.className = "rt-lead";
  lead.textContent = drift.length ? RESET_TIP : RESET_TIP_CLEAN;
  frag.append(lead);
  if (drift.length) {
    const head = document.createElement("span");
    head.className = "rt-head";
    head.textContent = "waiting to be reset";
    frag.append(head);
    for (const d of drift) {
      const item = document.createElement("span");
      item.className = "rt-item";
      item.textContent = d; // one per line, so a long list stays readable
      frag.append(item);
    }
  }
  resetTipEl.replaceChildren(frag);
}
const tipShow = () => { resetTip(); resetTipEl.hidden = false; };
const tipHide = () => { resetTipEl.hidden = true; };
for (const ev of ["pointerenter", "touchstart"]) resetBtn.addEventListener(ev, tipShow, { passive: true });
/* Keyboard focus only: a mouse click focuses a button too, and there the pointer
   is already over it and the click answers for itself. The modality is tracked by
   hand — a key press marks keyboard, a pointer press marks pointer — rather than
   left to :focus-visible, so the ring and the tooltip cannot disagree about who
   put the focus there. One delegated pair gives **every** button the same ring,
   so tabbing through the rack and the footer is never invisible. */
let keyFocus = false;
// `.knob` is in the list for the kit rather than the panel: no knob is mounted
// today (the EQ reads every exact value on its digital face), but a control that
// can take the focus should never be the one without a ring
const RING_SEL = ".btn, .fader, .toggle, .split-btn, .knob, .eq-chip, .face-toggle, .face-on, .track-reset, .field-select";
const ringFor = (el, on) => {
  if (el && el.matches && el.matches(RING_SEL)) el.classList.toggle("is-keyfocus", !!on);
};
addEventListener("keydown", () => { keyFocus = true; }, true);
addEventListener("focusin", (e) => ringFor(e.target, keyFocus), true);
addEventListener("focusout", (e) => ringFor(e.target, false), true);
addEventListener("pointerdown", () => {
  keyFocus = false;
  // a pointer means no keyboard ring is owed to anything, including a button
  // that was focused a moment ago and has not had its focusout yet
  for (const el of document.querySelectorAll(".is-keyfocus")) el.classList.remove("is-keyfocus");
}, true);
resetBtn.addEventListener("focus", () => { if (keyFocus) tipShow(); });
resetBtn.addEventListener("blur", () => { resetBtn.classList.remove("is-keyfocus"); tipHide(); });
resetBtn.addEventListener("pointerleave", tipHide);
window.addEventListener("keydown", (e) => { if (e.key === "Escape") tipHide(); });
resetTip();

let resetT = 0;
resetBtn.addEventListener("click", () => {
  // measured either side of the reset, so no field has to be listed twice
  const before = viewSig();
  resetView();
  resetTip(); // the next hover has nothing left to do
  resetTipEl.hidden = true; // the button's own answer is the reply to this click
  const btn = resetBtn;
  btn.textContent = viewSig() === before ? "NO CHANGES" : "RESET OK";
  btn.classList.add("is-ok");
  clearTimeout(resetT);
  resetT = setTimeout(() => {
    btn.textContent = "RESET VIEW";
    btn.classList.remove("is-ok");
  }, 1300);
});

/* --------------------------------------------------------------- self test */
const testOut = $("testOut");
$("testBtn").addEventListener("click", async () => {
  testOut.textContent = "running offline DSP checks…";
  testOut.classList.add("is-busy");
  try {
    const { runDSPChecks } = await import("./selftest.js");
    const results = await runDSPChecks();
    const failed = results.filter((r) => !r.pass);
    testOut.classList.toggle("is-busy", false);
    testOut.classList.toggle("is-fail", failed.length > 0);
    testOut.innerHTML = results
      .map((r) => `<span class="${r.pass ? "ok" : "bad"}">${r.pass ? "PASS" : "FAIL"}</span> ${r.name} <em>${r.detail}</em>`)
      .join("<br>");
  } catch (err) {
    testOut.classList.remove("is-busy");
    testOut.classList.add("is-fail");
    testOut.textContent = `self-test error: ${err && err.message ? err.message : err}`;
  }
});

/* ------------------------------------------------------- plug-in provenance */
/* The app is packaged with the hash of the editor sources its plug-ins were built
   from (Contents/Resources/Editor-SHA.txt), and its own server compares that with
   the hash baked into each plug-in installed on this Mac. `ok: false` means a host
   will load a different build than the one this panel shipped beside. The answer
   is absent in development (`tools/serve-panel.py` has no such record) and when
   `ok` is null there is nothing to compare, so both stay quiet. */
function paintPluginNotice(answer) {
  const notice = $("pluginNotice");
  const detail = $("pluginNoticeDetail");
  if (!notice || !detail) return;
  if (!answer || answer.ok !== false) {
    notice.hidden = true;      // installed, or nothing to compare: stay quiet
    return;
  }
  const words = {
    "current": "this build",
    "other-sources": "built from other sources",
    "missing": "not installed",
  };
  detail.textContent =
    answer.plugins.map((row) => `${row.name} ${words[row.state] || row.state}`).join(" · ") +
    " — reinstall with Install Plug-Ins.command in this image.";
  notice.hidden = false;
}

let pluginCheck = 0;
async function refreshPluginNotice() {
  const run = ++pluginCheck;   // only the newest answer may paint
  let answer = null;
  try {
    const response = await fetch("./__plugin-status.json", { cache: "no-store" });
    if (response.ok) answer = await response.json();
  } catch (error) {
    answer = null;             // no such endpoint: not served by the app
  }
  if (run !== pluginCheck) return;
  paintPluginNotice(answer);
}
refreshPluginNotice();

/* The server pushes: `/__plugin-events` is a stream that carries the status now,
   and again the moment a bundle is replaced, so a panel left open shows an
   install as it finishes rather than on a timer. The browser reconnects a broken
   stream by itself; asking again on `focus`/`visibilitychange` is the belt to
   that braces — a laptop that slept through the change still gets the truth when
   its owner comes back. Development is served without the endpoint, where the
   stream simply fails and nothing is painted. */
function followPluginStatus() {
  if (typeof EventSource !== "function") return false;
  const events = new EventSource("./__plugin-events");
  events.addEventListener("status", (event) => {
    try {
      paintPluginNotice(JSON.parse(event.data));
    } catch (error) {
      /* a malformed event leaves the last answer in place */
    }
  });
  return true;
}
document.addEventListener("visibilitychange", () => {
  if (!document.hidden) refreshPluginNotice();
});
window.addEventListener("focus", () => refreshPluginNotice());
followPluginStatus();

setStatus("IDLE");
window.__voxatl = {
  params,
  analyserUI,
  roll,
  eq,
  recorder,
  startTake,
  stopTake,
  updateHold,
  updateLufs,
  updateSib,
  updateRollState,
  updateLockDbg,
  onTelemetry,
  updateTrackFig,
  track,
  applyPreset,
  presets: () => Object.keys(PRESETS),
  setParam: (k, v) => { params[k] = v; refresh(); },
  cuePreviewFrame: (f) => drawCuePreview(f),
  cuePreviewRestart: restartCuePreview,
  get node() { return node; },
};
