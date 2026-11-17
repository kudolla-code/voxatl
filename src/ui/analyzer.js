/* Colour spectrum analyser: log-frequency magnitude plot with per-band colour
   zones and live gain-reduction shading (the "C6" look). */

const F_MIN = 20;
const F_MAX = 20000;
const DB_MIN = -90;
const DB_MAX = 0;

export class SpectrumAnalyser {
  constructor(canvas) {
    this.canvas = canvas;
    this.ctx = canvas.getContext("2d");
    this.analyser = null;
    this.bins = new Float32Array(1024);
    this.xf = [80, 320, 1200, 5200, 9000];
    this.colors = ["#3a7bf5", "#25cfc4", "#ffd23d", "#ff7a4a", "#a78bfa", "#ff5ea8"];
    this.gr = [0, 0, 0, 0, 0, 0];
    this.sr = 48000;
    this.w = 0;
    this.h = 0;
    this.running = false;
    this._raf = 0;
    this._resizeBound = () => this.resize();
    window.addEventListener("resize", this._resizeBound);
    this.resize();
  }

  attach(analyser, sampleRate) {
    this.analyser = analyser;
    if (sampleRate) this.sr = sampleRate;
    if (!this.running) {
      this.running = true;
      const loop = () => {
        this.draw();
        this._raf = requestAnimationFrame(loop);
      };
      this._raf = requestAnimationFrame(loop);
    }
  }

  setLayout({ xf, colors }) {
    if (xf) this.xf = xf.slice();
    if (colors) this.colors = colors.slice();
  }

  setGR(gr) {
    if (gr) for (let i = 0; i < 6; i++) this.gr[i] += ((gr[i] || 0) - this.gr[i]) * 0.35;
  }

  resize() {
    const rect = this.canvas.getBoundingClientRect();
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    this.w = Math.max(320, Math.round(rect.width));
    this.h = Math.max(120, Math.round(rect.height));
    this.canvas.width = Math.round(this.w * dpr);
    this.canvas.height = Math.round(this.h * dpr);
    this.ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  }

  _fx(f) {
    return (Math.log(Math.min(Math.max(f, F_MIN), F_MAX) / F_MIN) / Math.log(F_MAX / F_MIN)) * this.w;
  }

  draw() {
    const ctx = this.ctx;
    const w = this.w, h = this.h;
    const top = 10, bottom = 20;
    const ph = h - top - bottom;
    const yFor = (db) => top + (1 - (Math.min(Math.max(db, DB_MIN), DB_MAX) - DB_MIN) / (DB_MAX - DB_MIN)) * ph;

    ctx.clearRect(0, 0, w, h);

    const bg = ctx.createLinearGradient(0, 0, 0, h);
    bg.addColorStop(0, "#04141f");
    bg.addColorStop(1, "#020c14");
    ctx.fillStyle = bg;
    ctx.fillRect(0, 0, w, h);

    // band zones ---------------------------------------------------------
    const edges = [F_MIN, ...this.xf, F_MAX];
    for (let i = 0; i < 4; i++) {
      const xa = this._fx(edges[i]);
      const xb = this._fx(edges[i + 1]);
      ctx.fillStyle = this.colors[i];
      ctx.globalAlpha = 0.07;
      ctx.fillRect(xa, top, Math.max(0, xb - xa), ph);
      ctx.globalAlpha = 0.35;
      ctx.fillRect(xa, top, Math.max(0, xb - xa), 1.5);
      ctx.globalAlpha = 1;
    }

    // grid ---------------------------------------------------------------
    ctx.strokeStyle = "rgba(46, 120, 158, 0.22)";
    ctx.lineWidth = 1;
    ctx.font = "9px ui-monospace, SFMono-Regular, Menlo, monospace";
    ctx.fillStyle = "#4d7d99";
    for (let db = 0; db >= DB_MIN; db -= 18) {
      const y = yFor(db);
      ctx.beginPath();
      ctx.moveTo(0, y + 0.5);
      ctx.lineTo(w, y + 0.5);
      ctx.stroke();
      ctx.fillText(`${db}`, 3, y - 2);
    }
    const freqTicks = [50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000];
    for (const f of freqTicks) {
      const x = this._fx(f);
      ctx.beginPath();
      ctx.moveTo(x + 0.5, top);
      ctx.lineTo(x + 0.5, top + ph);
      ctx.stroke();
      const label = f >= 1000 ? `${f / 1000}k` : `${f}`;
      ctx.fillText(label, x + 2, h - 6);
    }

    // crossovers ---------------------------------------------------------
    ctx.setLineDash([3, 4]);
    for (let i = 0; i < this.xf.length; i++) {
      const x = this._fx(this.xf[i]);
      ctx.strokeStyle = this.colors[Math.min(i, this.colors.length - 1)];
      ctx.globalAlpha = 0.5;
      ctx.beginPath();
      ctx.moveTo(x, top);
      ctx.lineTo(x, top + ph);
      ctx.stroke();
      ctx.globalAlpha = 1;
    }
    ctx.setLineDash([]);

    // spectrum -----------------------------------------------------------
    if (!this.analyser) {
      ctx.fillStyle = "rgba(120, 180, 210, 0.45)";
      ctx.font = "11px ui-monospace, Menlo, monospace";
      ctx.fillText("ENGAGE INPUT TO ANALYSE", 12, top + ph / 2);
      return;
    }

    const bins = this.analyser.frequencyBinCount;
    if (this.bins.length !== bins) this.bins = new Float32Array(bins);
    this.analyser.getFloatFrequencyData(this.bins);

    const grad = ctx.createLinearGradient(0, 0, w, 0);
    grad.addColorStop(0.0, "#2a63ff");
    grad.addColorStop(0.22, "#25cfc4");
    grad.addColorStop(0.48, "#9ff07a");
    grad.addColorStop(0.66, "#ffd23d");
    grad.addColorStop(0.86, "#ff7a4a");
    grad.addColorStop(1.0, "#ff3d6e");

    const path = new Path2D();
    let started = false;
    const yCache = new Float32Array(w);
    let lastX = 0;
    let lastY = top + ph;
    for (let i = 1; i < bins; i++) {
      const f = (i * this.sr) / 2 / bins;
      if (f < F_MIN) continue;
      if (f > F_MAX) break;
      const x = this._fx(f);
      const y = yFor(this.bins[i]);
      if (!started) { path.moveTo(x, y); started = true; } else path.lineTo(x, y);
      const xi = Math.min(w - 1, Math.max(0, Math.round(x)));
      for (let k = lastX; k <= xi; k++) yCache[k] = y;
      lastX = xi + 1;
      lastY = y;
    }
    if (!started) return;
    for (let k = lastX; k < w; k++) yCache[k] = lastY;

    // gain reduction shading, drawn under the curve per band
    for (let b = 0; b < 4; b++) {
      const grPx = (this.gr[b] / 90) * ph;
      if (grPx < 0.6) continue;
      const xa = Math.max(0, this._fx(edges[b]));
      const xb = Math.min(w, this._fx(edges[b + 1]));
      ctx.fillStyle = this.colors[b];
      ctx.globalAlpha = 0.28;
      for (let x = Math.floor(xa); x < xb; x += 1) {
        const y = yCache[x];
        if (!y) continue;
        ctx.fillRect(x, y, 1, grPx);
      }
      ctx.globalAlpha = 1;
    }

    const fillPath = new Path2D(path);
    fillPath.lineTo(this._fx(F_MAX), top + ph);
    fillPath.lineTo(this._fx(F_MIN), top + ph);
    fillPath.closePath();
    ctx.globalAlpha = 0.28;
    ctx.fillStyle = grad;
    ctx.fill(fillPath);
    ctx.globalAlpha = 1;

    ctx.strokeStyle = grad;
    ctx.lineWidth = 1.6;
    ctx.shadowColor = "rgba(120, 220, 255, 0.35)";
    ctx.shadowBlur = 8;
    ctx.stroke(path);
    ctx.shadowBlur = 0;
  }
}
