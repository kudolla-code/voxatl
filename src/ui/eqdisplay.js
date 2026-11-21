/* Parametric EQ display in the FabFilter Pro-Q idiom: one live spectrum and a
   summed response curve built from six peaking bells, one per compressor band.
   Drag a node for frequency + gain, wheel for Q, drag one of the five crossover
   ticks along the bottom to move a split. No knobs — every exact value is read
   (and nudged) on the digital face. */

const F_MIN = 20;
const F_MAX = 20000;
const DB_TOP = 18;
const DB_BOTTOM = -42;
const TAU = Math.PI * 2;

const clamp = (v, a, b) => (v < a ? a : v > b ? b : v);
const XOVER_RANGES = [[40, 500], [150, 2500], [600, 6000], [2500, 12000], [5000, 16000]];

/** magnitude of the RBJ peaking biquad at f, in dB (same maths as the worklet) */
function peakDb(f, sr, f0, q, gainDb) {
  const centre = Number.isFinite(f0) ? f0 : 1000;
  const qq = Number.isFinite(q) ? q : 1;
  const gain = Number.isFinite(gainDb) ? gainDb : 0;
  const w0 = (TAU * clamp(centre, 10, sr * 0.49)) / sr;
  const cw = Math.cos(w0);
  const sw = Math.sin(w0);
  const A = Math.pow(10, clamp(gain, -24, 24) / 40);
  const al = sw / (2 * clamp(qq, 0.1, 20));
  const b0 = 1 + al * A, b1 = -2 * cw, b2 = 1 - al * A;
  const a0 = 1 + al / A, a1 = -2 * cw, a2 = 1 - al / A;

  const w = (TAU * clamp(f, 1, sr * 0.49)) / sr;
  const c1 = Math.cos(w), s1 = Math.sin(w);
  const c2 = Math.cos(2 * w), s2 = Math.sin(2 * w);
  const numRe = b0 + b1 * c1 + b2 * c2;
  const numIm = -(b1 * s1 + b2 * s2);
  const denRe = a0 + a1 * c1 + a2 * c2;
  const denIm = -(a1 * s1 + a2 * s2);
  const mag = Math.hypot(numRe, numIm) / Math.max(1e-9, Math.hypot(denRe, denIm));
  return 20 * Math.log10(Math.max(1e-9, mag));
}

export class EQDisplay {
  constructor(canvas, opts) {
    this.canvas = canvas;
    this.ctx = canvas.getContext("2d");
    this.params = opts.params;
    this.colors = opts.colors;
    this.onChange = opts.onChange || (() => {});
    this.onSelect = opts.onSelect || (() => {});
    this.sel = { kind: "band", index: 0 };
    this.analyser = null;
    this.sr = 48000;
    this.bins = new Float32Array(2048);
    this.gr = [0, 0, 0, 0, 0, 0];
    this.handles = [];
    this.drag = null;
    this.w = 0;
    this.h = 0;
    this._raf = 0;
    // the wrapper is sized by everything around it (panel header, face strip),
    // and those only settle after this runs — so the constructor measure is
    // always a couple of pixels stale. Measure again as the layout lands, and
    // keep watching, instead of trusting the first number.
    const settle = () => this.resize();
    this.resize();
    if (document.readyState === "complete") setTimeout(settle, 0);
    else window.addEventListener("load", settle, { once: true });
    if (document.fonts && document.fonts.ready) document.fonts.ready.then(settle).catch(() => {});
    if (typeof ResizeObserver !== "undefined") {
      this._ro = new ResizeObserver(settle);
      this._ro.observe(this.canvas);
    }
    window.addEventListener("resize", settle);
    document.addEventListener("visibilitychange", settle);
    this._bind();
  }

  attach(analyser, sr) {
    this.analyser = analyser;
    if (sr) this.sr = sr;
  }

  setGR(gr) {
    if (gr) for (let i = 0; i < 6; i++) this.gr[i] += ((gr[i] || 0) - this.gr[i]) * 0.4;
  }

  select(kind, index) {
    this.sel = { kind, index };
    this.onSelect(this.sel);
  }

  start() {
    const loop = () => {
      this.draw();
      this._raf = requestAnimationFrame(loop);
    };
    this._raf = requestAnimationFrame(loop);
  }

  resize() {
    const rect = this.canvas.getBoundingClientRect();
    // nothing to measure yet (hidden panel, pre-layout): keep the size we have
    // and let the observer call back once the wrapper has a real box
    if (rect.width < 1 || rect.height < 1) return;
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    this.w = Math.max(280, Math.round(rect.width));
    this.h = Math.max(90, Math.round(rect.height));
    this.canvas.width = Math.round(this.w * dpr);
    this.canvas.height = Math.round(this.h * dpr);
    this.ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  }

  _fx(f) {
    return (Math.log(clamp(f, F_MIN, F_MAX) / F_MIN) / Math.log(F_MAX / F_MIN)) * this.w;
  }
  _invx(x) {
    return F_MIN * Math.pow(F_MAX / F_MIN, clamp(x / this.w, 0, 1));
  }
  _fy(db) {
    return ((DB_TOP - clamp(db, DB_BOTTOM, DB_TOP)) / (DB_TOP - DB_BOTTOM)) * this.h;
  }
  _invy(y) {
    return DB_TOP - clamp(y / this.h, 0, 1) * (DB_TOP - DB_BOTTOM);
  }

  /** summed static response of the four peaking bells, in dB */
  responseAt(f) {
    let db = 0;
    for (const b of this.params.bands) {
      if (b.on === false || !b.gain) continue;
      db += peakDb(f, this.sr, b.freq, b.q ?? 1, b.gain);
    }
    return db;
  }

  edges() {
    return [F_MIN, ...this.params.xf, F_MAX];
  }

  draw() {
    const ctx = this.ctx;
    const w = this.w;
    const h = this.h;
    const p = this.params;
    const edges = this.edges();

    ctx.clearRect(0, 0, w, h);
    const bg = ctx.createLinearGradient(0, 0, 0, h);
    bg.addColorStop(0, "#04141f");
    bg.addColorStop(1, "#020b12");
    ctx.fillStyle = bg;
    ctx.fillRect(0, 0, w, h);

    // grid ---------------------------------------------------------------
    ctx.lineWidth = 1;
    ctx.font = "9px ui-monospace, Menlo, monospace";
    const rows = [18, 12, 6, 0, -6, -12, -18, -24, -30];
    for (const db of rows) {
      const y = this._fy(db);
      const zero = db === 0;
      ctx.strokeStyle = zero ? "rgba(150, 212, 240, 0.55)" : "rgba(64, 132, 172, 0.30)";
      ctx.beginPath();
      ctx.moveTo(0, y + 0.5);
      ctx.lineTo(w, y + 0.5);
      ctx.stroke();
      ctx.fillStyle = zero ? "#a9cfe3" : "#6b93ab";
      ctx.fillText(zero ? "0 dB" : `${db > 0 ? "+" : ""}${db}`, 3, y - 2);
    }
    for (const f of [50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000]) {
      const x = this._fx(f);
      ctx.strokeStyle = "rgba(64, 132, 172, 0.30)";
      ctx.beginPath();
      ctx.moveTo(x + 0.5, 0);
      ctx.lineTo(x + 0.5, h);
      ctx.stroke();
      ctx.fillStyle = "#6b93ab";
      ctx.fillText(f >= 1000 ? `${f / 1000}k` : `${f}`, x + 2, h - 3);
    }

    // spectrum -----------------------------------------------------------
    if (this.analyser) {
      const n = this.analyser.frequencyBinCount;
      if (this.bins.length !== n) this.bins = new Float32Array(n);
      this.analyser.getFloatFrequencyData(this.bins);
      const grad = ctx.createLinearGradient(0, 0, w, 0);
      grad.addColorStop(0, "#2a63ff");
      grad.addColorStop(0.35, "#25cfc4");
      grad.addColorStop(0.7, "#ffd23d");
      grad.addColorStop(1, "#ff7a4a");
      const path = new Path2D();
      let started = false;
      for (let i = 1; i < n; i++) {
        const f = (i * this.sr) / 2 / n;
        if (f < F_MIN || f > F_MAX) continue;
        const x = this._fx(f);
        const y = this._fy(this.bins[i]);
        if (!started) { path.moveTo(x, y); started = true; } else path.lineTo(x, y);
      }
      if (started) {
        const fill = new Path2D(path);
        fill.lineTo(w, h);
        fill.lineTo(0, h);
        fill.closePath();
        ctx.globalAlpha = 0.2;
        ctx.fillStyle = grad;
        ctx.fill(fill);
        ctx.globalAlpha = 0.75;
        ctx.lineWidth = 1.2;
        ctx.strokeStyle = grad;
        ctx.stroke(path);
        ctx.globalAlpha = 1;
      }
    }

    // summed response curve ----------------------------------------------
    const steps = Math.max(80, Math.min(320, Math.round(w / 3)));
    const pts = [];
    for (let i = 0; i <= steps; i++) {
      const x = (i / steps) * w;
      pts.push({ x, db: this.responseAt(this._invx(x)) });
    }

    // dynamic reduction hanging below the curve, per band zone
    for (let i = 0; i < 6; i++) {
      const g = Math.min(24, this.gr[i]);
      if (g <= 0.15) continue;
      const xa = this._fx(edges[i]);
      const xb = this._fx(edges[i + 1]);
      ctx.save();
      ctx.beginPath();
      ctx.rect(xa, 0, Math.max(0, xb - xa), h);
      ctx.clip();
      const grad = ctx.createLinearGradient(0, this._fy(0), 0, this._fy(-18));
      grad.addColorStop(0, this.colors[i]);
      grad.addColorStop(1, "transparent");
      ctx.globalAlpha = 0.22 + Math.min(0.3, g / 60);
      ctx.fillStyle = grad;
      const yTop = this._fy(0);
      ctx.fillRect(xa, yTop, Math.max(0, xb - xa), this._fy(-g) - yTop);
      ctx.restore();
    }

    // fill between the curve and the 0 dB line
    const zeroY = this._fy(0);
    ctx.beginPath();
    ctx.moveTo(pts[0].x, zeroY);
    for (const pt of pts) ctx.lineTo(pt.x, this._fy(pt.db));
    ctx.lineTo(pts[pts.length - 1].x, zeroY);
    ctx.closePath();
    const fillGrad = ctx.createLinearGradient(0, 0, 0, h);
    fillGrad.addColorStop(0, "rgba(255, 210, 61, 0.26)");
    fillGrad.addColorStop(0.5, "rgba(37, 207, 196, 0.16)");
    fillGrad.addColorStop(1, "rgba(58, 123, 245, 0.22)");
    ctx.fillStyle = fillGrad;
    ctx.fill();

    const curve = new Path2D();
    for (let i = 0; i < pts.length; i++) {
      const y = this._fy(pts[i].db);
      if (i === 0) curve.moveTo(pts[i].x, y); else curve.lineTo(pts[i].x, y);
    }
    // a dark casing under the bright line, so the curve keeps its edge where it
    // crosses the spectrum instead of disappearing into it
    ctx.strokeStyle = "rgba(3, 14, 22, 0.85)";
    ctx.lineWidth = 5;
    ctx.lineJoin = "round";
    ctx.stroke(curve);
    ctx.strokeStyle = "#fff2b0";
    ctx.lineWidth = 2.4;
    ctx.shadowColor = "rgba(255, 210, 61, 0.6)";
    ctx.shadowBlur = 8;
    ctx.stroke(curve);
    ctx.shadowBlur = 0;

    // crossover ticks along the bottom (they set the compressor splits) ---
    this.handles = [];
    for (let i = 0; i < 5; i++) {
      const x = this._fx(edges[i + 1]);
      ctx.strokeStyle = "rgba(150, 200, 226, 0.7)";
      ctx.setLineDash([2, 4]);
      ctx.beginPath();
      ctx.moveTo(x + 0.5, 0);
      ctx.lineTo(x + 0.5, h - 12);
      ctx.stroke();
      ctx.setLineDash([]);
      ctx.beginPath();
      ctx.moveTo(x - 4, h - 12);
      ctx.lineTo(x + 4, h - 12);
      ctx.lineTo(x, h - 5);
      ctx.closePath();
      ctx.fillStyle = "rgba(170, 216, 240, 0.95)";
      ctx.fill();
      this.handles.push({ kind: "xf", index: i, x, y: h - 9, r: 9 });
    }

    // band nodes on the curve --------------------------------------------
    for (let i = 0; i < 6; i++) {
      const b = p.bands[i];
      const colour = this.colors[i];
      const picked = this.sel.kind === "band" && this.sel.index === i;
      const x = this._fx(b.freq);
      const y = this._fy(this.responseAt(b.freq));
      ctx.globalAlpha = b.on === false ? 0.55 : 1;
      this._node(x, y, colour, picked, 9);
      this.handles.push({ kind: "band", index: i, x, y, r: 11 });
      ctx.globalAlpha = 1;
    }

    // solo isolation -----------------------------------------------------
    if (typeof p.solo === "number" && p.solo >= 0 && p.solo < 4) {
      const xa = this._fx(edges[p.solo]);
      const xb = this._fx(edges[p.solo + 1]);
      ctx.fillStyle = "rgba(2, 8, 13, 0.6)";
      ctx.fillRect(0, 0, Math.max(0, xa), h);
      ctx.fillRect(xb, 0, Math.max(0, w - xb), h);
      ctx.strokeStyle = this.colors[p.solo];
      ctx.lineWidth = 1.4;
      ctx.setLineDash([5, 4]);
      ctx.beginPath();
      ctx.moveTo(xa, 0); ctx.lineTo(xa, h);
      ctx.moveTo(xb, 0); ctx.lineTo(xb, h);
      ctx.stroke();
      ctx.setLineDash([]);
      ctx.font = "9px ui-monospace, Menlo, monospace";
      const label = `SOLO ${p.solo + 1}`;
      const tw = ctx.measureText(label).width + 12;
      const bx = clamp((xa + xb) / 2 - tw / 2, 4, w - tw - 4);
      ctx.fillStyle = this.colors[p.solo];
      ctx.fillRect(bx, 5, tw, 14);
      ctx.fillStyle = "#04121c";
      ctx.fillText(label, bx + 6, 15);
    }

    // selected readout ---------------------------------------------------
    const s = this.sel;
    const node = this.handles.find((hd) => hd.kind === s.kind && hd.index === s.index);
    if (node) {
      const colour = this.colors[s.index];
      const t = p.bands[s.index];
      const hz = t.freq >= 1000 ? `${(t.freq / 1000).toFixed(2)} kHz` : `${Math.round(t.freq)} Hz`;
      const label = `BAND ${s.index + 1} · ${hz} · ${t.gain >= 0 ? "+" : ""}${(t.gain ?? 0).toFixed(1)} dB · Q ${(t.q ?? 1).toFixed(2)}`;
      ctx.font = "9px ui-monospace, Menlo, monospace";
      const tw = ctx.measureText(label).width + 12;
      const tx = clamp(node.x - tw / 2, 4, w - tw - 4);
      const ty = clamp(node.y - 28, 4, h - 22);
      ctx.fillStyle = "rgba(3, 16, 24, 0.88)";
      ctx.strokeStyle = colour;
      ctx.lineWidth = 1;
      ctx.beginPath();
      ctx.rect(tx, ty, tw, 17);
      ctx.fill();
      ctx.stroke();
      ctx.fillStyle = "#e8f4fb";
      ctx.fillText(label, tx + 6, ty + 12);
    }
  }

  _node(x, y, colour, picked, r) {
    const ctx = this.ctx;
    ctx.beginPath();
    ctx.arc(x, y, picked ? r + 2 : r, 0, Math.PI * 2);
    ctx.fillStyle = "rgba(3, 14, 22, 0.94)";
    ctx.fill();
    // dark casing outside the ring: a node sits on the spectrum as often as not
    ctx.lineWidth = picked ? 4.6 : 4;
    ctx.strokeStyle = "rgba(3, 14, 22, 0.9)";
    ctx.stroke();
    ctx.lineWidth = picked ? 2.4 : 2;
    ctx.strokeStyle = colour;
    ctx.shadowColor = colour;
    ctx.shadowBlur = picked ? 10 : 4;
    ctx.stroke();
    ctx.shadowBlur = 0;
    ctx.beginPath();
    ctx.arc(x, y, Math.max(1.4, r * 0.3), 0, Math.PI * 2);
    ctx.fillStyle = colour;
    ctx.fill();
  }

  _bind() {
    const canvas = this.canvas;
    const pos = (e) => {
      const r = canvas.getBoundingClientRect();
      return { x: e.clientX - r.left, y: e.clientY - r.top };
    };
    const nearest = (mx, my) => {
      let best = null;
      let bestD = 20;
      for (const hd of this.handles) {
        const d = Math.hypot(hd.x - mx, hd.y - my);
        if (d < bestD) { bestD = d; best = hd; }
      }
      return best;
    };

    canvas.addEventListener("pointerdown", (e) => {
      const { x, y } = pos(e);
      const hd = nearest(x, y);
      if (!hd) return;
      this.drag = { ...hd, ox: x, oy: y };
      this.select(hd.kind, hd.index);
      try { canvas.setPointerCapture(e.pointerId); } catch { /* synthetic */ }
      e.preventDefault();
    });

    canvas.addEventListener("pointermove", (e) => {
      const { x, y } = pos(e);
      if (!this.drag) {
        canvas.style.cursor = nearest(x, y) ? "grab" : "crosshair";
        return;
      }
      const p = this.params;
      const d = this.drag;
      if (d.kind === "band") {
        const b = p.bands[d.index];
        b.freq = Math.round(clamp(this._invx(x), 20, 20000));
        b.gain = Math.round(clamp(this._invy(y), -18, 18) * 10) / 10;
      } else if (d.kind === "xf") {
        const i = d.index;
        const lo = Math.max(XOVER_RANGES[i][0], i > 0 ? p.xf[i - 1] * 1.35 : 30);
        const hi = Math.min(XOVER_RANGES[i][1], i < 4 ? p.xf[i + 1] / 1.35 : 20000);
        p.xf[i] = Math.round(clamp(this._invx(x), lo, Math.max(lo + 1, hi)));
      }
      this.onChange();
    });

    // double-click a band node to solo its frequency range (and again to leave)
    canvas.addEventListener("dblclick", (e) => {
      const { x, y } = pos(e);
      const hd = nearest(x, y);
      if (!hd || hd.kind !== "band") return;
      this.params.solo = this.params.solo === hd.index ? -1 : hd.index;
      this.select("band", hd.index);
      this.onChange();
    });

    const end = () => { this.drag = null; };
    canvas.addEventListener("pointerup", end);
    canvas.addEventListener("pointercancel", end);

    canvas.addEventListener(
      "wheel",
      (e) => {
        const { x, y } = pos(e);
        const hd = nearest(x, y);
        if (!hd || hd.kind === "xf") return;
        e.preventDefault();
        const target = this.params.bands[hd.index];
        target.q = clamp(Math.round(((target.q ?? 1) + (e.deltaY < 0 ? 0.1 : -0.1)) * 100) / 100, 0.3, 6);
        this.select(hd.kind, hd.index);
        this.onChange();
      },
      { passive: false },
    );
  }
}

export { XOVER_RANGES };
