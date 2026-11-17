/* Yellow hardware knob: drag (shift = fine), wheel, double-click to reset. */

const clamp01 = (v) => (v < 0 ? 0 : v > 1 ? 1 : v);
const SWEEP = 270; // degrees

function polar(cx, cy, r, deg) {
  const rad = (deg * Math.PI) / 180;
  return [cx + r * Math.sin(rad), cy - r * Math.cos(rad)];
}

function arcPath(cx, cy, r, a0, a1) {
  const [x0, y0] = polar(cx, cy, r, a0);
  const [x1, y1] = polar(cx, cy, r, a1);
  const large = Math.abs(a1 - a0) > 180 ? 1 : 0;
  const sweep = a1 > a0 ? 1 : 0;
  return `M ${x0.toFixed(2)} ${y0.toFixed(2)} A ${r} ${r} 0 ${large} ${sweep} ${x1.toFixed(2)} ${y1.toFixed(2)}`;
}

export function makeKnob(opts) {
  const {
    label,
    min = 0,
    max = 1,
    value = min,
    step = 0.001,
    curve = "lin",
    unit = "",
    size = 54,
    color = "#ffd23d",
    fmt,
    onChange,
    def,
  } = opts;

  const toNorm = (v) => {
    const c = Math.min(Math.max(v, min), max);
    return curve === "log" ? Math.log(c / min) / Math.log(max / min) : (c - min) / (max - min);
  };
  const fromNorm = (n) => {
    const x = clamp01(n);
    const raw = curve === "log" ? min * Math.pow(max / min, x) : min + x * (max - min);
    const snapped = Math.round(raw / step) * step;
    return Math.min(Math.max(snapped, min), max);
  };

  const decimals = max - min >= 200 ? 0 : max - min >= 20 ? 1 : 2;
  const show = (v) =>
    fmt ? fmt(v) : `${v.toFixed(decimals)}${unit === "%" ? "" : unit}`;

  const el = document.createElement("div");
  el.className = "knob";
  el.style.setProperty("--knob-size", `${size}px`);
  el.style.setProperty("--knob-color", color);

  const dial = document.createElement("div");
  dial.className = "knob-dial";

  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  svg.setAttribute("viewBox", "0 0 100 100");
  svg.classList.add("knob-svg");

  const track = document.createElementNS("http://www.w3.org/2000/svg", "path");
  track.setAttribute("d", arcPath(50, 50, 44, -SWEEP / 2, SWEEP / 2));
  track.setAttribute("class", "knob-track");

  const fill = document.createElementNS("http://www.w3.org/2000/svg", "path");
  fill.setAttribute("class", "knob-fill");

  const ticks = document.createElementNS("http://www.w3.org/2000/svg", "g");
  ticks.setAttribute("class", "knob-ticks");
  for (let i = 0; i <= 10; i++) {
    const deg = -SWEEP / 2 + (SWEEP * i) / 10;
    const [ax, ay] = polar(50, 50, 37, deg);
    const [bx, by] = polar(50, 50, i % 5 === 0 ? 31 : 33.5, deg);
    const line = document.createElementNS("http://www.w3.org/2000/svg", "line");
    line.setAttribute("x1", ax.toFixed(2));
    line.setAttribute("y1", ay.toFixed(2));
    line.setAttribute("x2", bx.toFixed(2));
    line.setAttribute("y2", by.toFixed(2));
    ticks.appendChild(line);
  }

  svg.append(track, fill, ticks);
  dial.appendChild(svg);

  const body = document.createElement("div");
  body.className = "knob-body";
  const needle = document.createElement("div");
  needle.className = "knob-needle";
  body.appendChild(needle);
  dial.appendChild(body);
  el.appendChild(dial);

  const cap = document.createElement("div");
  cap.className = "knob-label";
  cap.textContent = label;
  el.appendChild(cap);

  const read = document.createElement("div");
  read.className = "knob-value";
  el.appendChild(read);

  el.setAttribute("role", "slider");
  el.setAttribute("aria-label", label);
  el.tabIndex = 0;

  let v = value;

  function render() {
    const n = toNorm(v);
    if (n <= 0.0001) {
      fill.setAttribute("d", "");
    } else {
      fill.setAttribute("d", arcPath(50, 50, 44, -SWEEP / 2, -SWEEP / 2 + SWEEP * n));
    }
    needle.style.transform = `rotate(${(-SWEEP / 2 + SWEEP * n).toFixed(2)}deg)`;
    read.textContent = show(v);
    el.setAttribute("aria-valuenow", String(v));
    el.setAttribute("aria-valuemin", String(min));
    el.setAttribute("aria-valuemax", String(max));
    el.setAttribute("aria-valuetext", show(v));
  }

  // Coarse ranges (e.g. KEY = 12 steps) need wheel/arrow input that can
  // always clear one step instead of snapping back to the same value.
  function nudge(deltaNorm, dir, big) {
    const fromSlider = fromNorm(toNorm(v) + deltaNorm);
    if (fromSlider !== v) { set(fromSlider); return; }
    set(fromNorm(toNorm(v + dir * step * (big ? 5 : 1))));
  }

  function set(next, silent) {
    const clamped = Math.min(Math.max(next, min), max);
    if (clamped === v) { render(); return; }
    v = clamped;
    render();
    if (!silent && onChange) onChange(v);
  }

  let dragging = false;
  let startY = 0;
  let startNorm = 0;

  el.addEventListener("pointerdown", (e) => {
    dragging = true;
    startY = e.clientY;
    startNorm = toNorm(v);
    try { el.setPointerCapture(e.pointerId); } catch { /* synthetic pointer */ }
    el.classList.add("is-dragging");
    e.preventDefault();
  });
  el.addEventListener("pointermove", (e) => {
    if (!dragging) return;
    const span = e.shiftKey ? 900 : 180;
    set(fromNorm(startNorm + (startY - e.clientY) / span), true);
    if (onChange) onChange(v);
  });
  const end = (e) => {
    if (!dragging) return;
    dragging = false;
    el.classList.remove("is-dragging");
    try { el.releasePointerCapture(e.pointerId); } catch { /* ignore */ }
  };
  el.addEventListener("pointerup", end);
  el.addEventListener("pointercancel", end);
  el.addEventListener("dblclick", () => {
    set(def !== undefined ? def : value, true);
    if (onChange) onChange(v);
  });
  el.addEventListener(
    "wheel",
    (e) => {
      e.preventDefault();
      const dir = e.deltaY < 0 ? 1 : -1;
      nudge(dir * (e.shiftKey ? 0.005 : 0.02), dir, e.shiftKey);
      if (onChange) onChange(v);
    },
    { passive: false },
  );
  el.addEventListener("keydown", (e) => {
    const big = e.shiftKey;
    if (e.key === "ArrowUp" || e.key === "ArrowRight") { nudge(big ? 0.05 : 0.01, 1, big); e.preventDefault(); }
    else if (e.key === "ArrowDown" || e.key === "ArrowLeft") { nudge(big ? -0.05 : -0.01, -1, big); e.preventDefault(); }
  });

  render();
  return { el, set, get: () => v };
}

/** Vertical channel-strip fader. Same input model as makeKnob. */
export function makeFader(opts) {
  const {
    label,
    min = 0,
    max = 1,
    value = min,
    step = 0.001,
    curve = "lin",
    unit = "",
    height = 66,
    color = "#ffd23d",
    fmt,
    onChange,
    def,
  } = opts;

  const toNorm = (v) => {
    const c = Math.min(Math.max(v, min), max);
    return curve === "log" ? Math.log(c / min) / Math.log(max / min) : (c - min) / (max - min);
  };
  const fromNorm = (n) => {
    const x = clamp01(n);
    const raw = curve === "log" ? min * Math.pow(max / min, x) : min + x * (max - min);
    const snapped = Math.round(raw / step) * step;
    return Math.min(Math.max(snapped, min), max);
  };

  const decimals = max - min >= 200 ? 0 : max - min >= 20 ? 1 : 2;
  const show = (v) => (fmt ? fmt(v) : `${v.toFixed(decimals)}${unit}`);

  const el = document.createElement("div");
  el.className = "fader";
  el.style.setProperty("--fader-h", `${height}px`);
  el.style.setProperty("--fader-color", color);
  el.tabIndex = 0;
  el.setAttribute("role", "slider");
  el.setAttribute("aria-label", label);

  const cap = document.createElement("div");
  cap.className = "fader-label";
  cap.textContent = label;

  const track = document.createElement("div");
  track.className = "fader-track";
  const fill = document.createElement("div");
  fill.className = "fader-fill";
  const ticks = document.createElement("div");
  ticks.className = "fader-ticks";
  const handle = document.createElement("div");
  handle.className = "fader-handle";
  track.append(fill, ticks, handle);

  const read = document.createElement("div");
  read.className = "fader-value";

  el.append(cap, track, read);

  let v = value;

  function render() {
    const n = toNorm(v);
    fill.style.height = `${(n * 100).toFixed(2)}%`;
    handle.style.bottom = `${(n * 100).toFixed(2)}%`;
    read.textContent = show(v);
    el.setAttribute("aria-valuenow", String(v));
    el.setAttribute("aria-valuetext", show(v));
    el.setAttribute("aria-valuemin", String(min));
    el.setAttribute("aria-valuemax", String(max));
  }

  function set(next, silent) {
    const clamped = Math.min(Math.max(next, min), max);
    if (clamped === v) { render(); return; }
    v = clamped;
    render();
    if (!silent && onChange) onChange(v);
  }

  // Coarse ranges (KEY is 12 steps) need discrete input that can always clear
  // one step; a normalised nudge of 1% rounds straight back to the same value.
  function nudge(deltaNorm, dir, big) {
    const viaNorm = fromNorm(toNorm(v) + deltaNorm);
    if (viaNorm !== v) { set(viaNorm); return; }
    set(fromNorm(toNorm(v + dir * step * (big ? 5 : 1))));
  }

  let dragging = false;
  const valueAt = (clientY) => {
    const r = track.getBoundingClientRect();
    return fromNorm(1 - (clientY - r.top) / Math.max(1, r.height));
  };

  track.addEventListener("pointerdown", (e) => {
    dragging = true;
    if (e.currentTarget.setPointerCapture) {
      try { e.currentTarget.setPointerCapture(e.pointerId); } catch { /* synthetic */ }
    }
    el.classList.add("is-dragging");
    set(valueAt(e.clientY), true);
    if (onChange) onChange(v);
    e.preventDefault();
  });
  track.addEventListener("pointermove", (e) => {
    if (!dragging) return;
    set(valueAt(e.clientY), true);
    if (onChange) onChange(v);
  });
  const end = (e) => {
    if (!dragging) return;
    dragging = false;
    el.classList.remove("is-dragging");
    try { track.releasePointerCapture(e.pointerId); } catch { /* ignore */ }
  };
  track.addEventListener("pointerup", end);
  track.addEventListener("pointercancel", end);

  el.addEventListener("dblclick", () => {
    set(def !== undefined ? def : value, true);
    if (onChange) onChange(v);
  });
  el.addEventListener(
    "wheel",
    (e) => {
      e.preventDefault();
      const dir = e.deltaY < 0 ? 1 : -1;
      nudge(dir * (e.shiftKey ? 0.004 : 0.018), dir, e.shiftKey);
      if (onChange) onChange(v);
    },
    { passive: false },
  );
  el.addEventListener("keydown", (e) => {
    const big = e.shiftKey;
    if (e.key === "ArrowUp" || e.key === "ArrowRight") {
      nudge(big ? 0.05 : 0.01, 1, big);
      if (onChange) onChange(v);
      e.preventDefault();
    } else if (e.key === "ArrowDown" || e.key === "ArrowLeft") {
      nudge(big ? -0.05 : -0.01, -1, big);
      if (onChange) onChange(v);
      e.preventDefault();
    }
  });

  render();
  return { el, set, get: () => v };
}

/** Small on/off toggle used across the panels. */
export function makeToggle(label, on, onChange, color = "#ffd23d") {
  const btn = document.createElement("button");
  btn.type = "button";
  btn.className = "toggle";
  btn.style.setProperty("--toggle-color", color);
  btn.innerHTML = `<span class="toggle-led"></span><span class="toggle-text"></span>`;
  btn.querySelector(".toggle-text").textContent = label;
  let state = on;
  const render = () => {
    btn.classList.toggle("is-on", state);
    btn.setAttribute("aria-pressed", state ? "true" : "false");
  };
  btn.addEventListener("click", () => {
    state = !state;
    render();
    if (onChange) onChange(state);
  });
  render();
  return { el: btn, get: () => state, set: (s) => { state = s; render(); } };
}

/** Labelled dropdown. */
export function makeSelect(label, options, value, onChange) {
  const wrap = document.createElement("label");
  wrap.className = "field";
  const cap = document.createElement("span");
  cap.className = "field-label";
  cap.textContent = label;
  const sel = document.createElement("select");
  sel.className = "field-select";
  for (const o of options) {
    const opt = document.createElement("option");
    opt.value = String(o.value);
    opt.textContent = o.label;
    sel.appendChild(opt);
  }
  sel.value = String(value);
  sel.addEventListener("change", () => onChange(sel.value));
  wrap.append(cap, sel);
  return { el: wrap, select: sel, set: (v) => { sel.value = String(v); } };
}
