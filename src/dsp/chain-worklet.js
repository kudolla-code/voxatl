/* ============================================================================
   VoxAtl — Vocal Suite · DSP chain (AudioWorkletProcessor)
   ----------------------------------------------------------------------------
   Signal flow
     input ─▶ pitch detector ─▶ auto-tune shifter ─▶ de-esser (split band)
           ─▶ [ oversampling 2x / 4x ] ─▶ 4-band comp + 2 floating bands
           ─▶ output
   Every stage is stereo-linked (one detector drives both channels), zero
   allocation inside the audio callback, and coefficients only recompute when
   a control actually moves.
   ========================================================================== */

const PI = Math.PI;
const TAU = PI * 2;
const Q_BT = Math.SQRT1_2; // Butterworth Q -> LR4 when cascaded

const clamp = (v, a, b) => (v < a ? a : v > b ? b : v);
const dbToGain = (db) => Math.pow(10, db * 0.05);
const gainToDb = (g) => 20 * Math.log10(Math.max(g, 1e-9));

/* ------------------------------------------------------------------ biquad */
class Biquad {
  constructor() {
    this.b0 = 1; this.b1 = 0; this.b2 = 0; this.a1 = 0; this.a2 = 0;
    this.z1 = 0; this.z2 = 0;
    this.stamp = "";
  }
  _set(b0, b1, b2, a0, a1, a2, stamp) {
    if (stamp === this.stamp) return;
    this.stamp = stamp;
    this.b0 = b0 / a0; this.b1 = b1 / a0; this.b2 = b2 / a0;
    this.a1 = a1 / a0; this.a2 = a2 / a0;
  }
  lowpass(f, sr, q = Q_BT) {
    const w = TAU * clamp(f, 10, sr * 0.49) / sr, cw = Math.cos(w), sw = Math.sin(w);
    const al = sw / (2 * q);
    this._set((1 - cw) / 2, 1 - cw, (1 - cw) / 2, 1 + al, -2 * cw, 1 - al, `lp${f}|${sr}|${q}`);
  }
  highpass(f, sr, q = Q_BT) {
    const w = TAU * clamp(f, 10, sr * 0.49) / sr, cw = Math.cos(w), sw = Math.sin(w);
    const al = sw / (2 * q);
    this._set((1 + cw) / 2, -(1 + cw), (1 + cw) / 2, 1 + al, -2 * cw, 1 - al, `hp${f}|${sr}|${q}`);
  }
  bandpass(f, sr, q) {
    const w = TAU * clamp(f, 10, sr * 0.49) / sr, cw = Math.cos(w), sw = Math.sin(w);
    const al = sw / (2 * clamp(q, 0.1, 20));
    this._set(al, 0, -al, 1 + al, -2 * cw, 1 - al, `bp${f}|${sr}|${q}`);
  }
  highShelf(f, sr, gainDb, q) {
    const w = TAU * clamp(f, 10, sr * 0.49) / sr, cw = Math.cos(w), sw = Math.sin(w);
    const A = Math.pow(10, clamp(gainDb, -24, 24) / 40);
    const al = sw / (2 * clamp(q, 0.1, 20));
    const sq = 2 * Math.sqrt(A) * al;
    this._set(
      A * ((A + 1) + (A - 1) * cw + sq),
      -2 * A * ((A - 1) + (A + 1) * cw),
      A * ((A + 1) + (A - 1) * cw - sq),
      (A + 1) - (A - 1) * cw + sq,
      2 * ((A - 1) - (A + 1) * cw),
      (A + 1) - (A - 1) * cw - sq,
      `hs${f}|${sr}|${gainDb}|${q}`,
    );
  }
  peaking(f, sr, q, gainDb) {
    const w = TAU * clamp(f, 10, sr * 0.49) / sr, cw = Math.cos(w), sw = Math.sin(w);
    const A = Math.pow(10, clamp(gainDb, -24, 24) / 40);
    const al = sw / (2 * clamp(q, 0.1, 20));
    // RBJ peaking EQ; at 0 dB this is exactly unity (b == a), so a flat band
    // costs nothing but its phase
    this._set(1 + al * A, -2 * cw, 1 - al * A, 1 + al / A, -2 * cw, 1 - al / A,
      `pk${f}|${sr}|${q}|${gainDb}`);
  }
  process(x) {
    const y = this.b0 * x + this.z1;
    this.z1 = this.b1 * x - this.a1 * y + this.z2;
    this.z2 = this.b2 * x - this.a2 * y;
    return y;
  }
  reset() { this.z1 = 0; this.z2 = 0; }
}

/* ------------------------------------------------------------- envelope */
class Env {
  constructor() { this.env = 0; this.att = 0.9; this.rel = 0.999; }
  setTimes(atkMs, relMs, sr) {
    const a = Math.max(0.05, atkMs) * 0.001 * sr;
    const r = Math.max(1, relMs) * 0.001 * sr;
    this.att = Math.exp(-1 / Math.max(1, a));
    this.rel = Math.exp(-1 / Math.max(1, r));
  }
  process(x) {
    const a = Math.abs(x);
    this.env = a > this.env
      ? this.att * this.env + (1 - this.att) * a
      : this.rel * this.env + (1 - this.rel) * a;
    if (this.env < 1e-12) this.env = 0;
    return this.env;
  }
}

/* --------------------------------------------- Linkwitz-Riley 4th order */
class LR4Chan {
  constructor() {
    this.h1 = new Biquad(); this.h2 = new Biquad();
    this.l1 = new Biquad(); this.l2 = new Biquad();
  }
  set(f, sr) {
    this.h1.highpass(f, sr); this.h2.highpass(f, sr);
    this.l1.lowpass(f, sr); this.l2.lowpass(f, sr);
  }
  hp(x) { return this.h2.process(this.h1.process(x)); }
  lp(x) { return this.l2.process(this.l1.process(x)); }
  reset() { this.h1.reset(); this.h2.reset(); this.l1.reset(); this.l2.reset(); }
}

/* ------------------------------------------------- halfband FIR / 2x OS */
function designHalfband(N) {
  const h = new Float32Array(N);
  const c = (N - 1) / 2;
  let sum = 0;
  for (let k = 0; k < N; k++) {
    const x = k - c;
    const sinc = x === 0 ? 0.5 : Math.sin(PI * 0.5 * x) / (PI * x); // cutoff fs/4 of 2x rate
    const w = 0.42 - 0.5 * Math.cos(TAU * k / (N - 1)) + 0.08 * Math.cos(2 * TAU * k / (N - 1)); // Blackman
    h[k] = sinc * w;
    sum += h[k];
  }
  // Unity DC gain for the (up or down) path; interpolation scales by 2 separately.
  for (let k = 0; k < N; k++) h[k] /= sum;
  return h;
}

class HalfbandUp {
  constructor() {
    this.N = 31;
    this.h = designHalfband(this.N);
    this.hist = new Float32Array(64);
    this.i = 0;
    this.o0 = 0; this.o1 = 0;
  }
  process(x) {
    this.hist[this.i & 63] = x;
    let e = 0, o = 0;
    for (let m = 0; m < 16; m++) e += this.h[2 * m] * this.hist[(this.i - m) & 63];
    for (let m = 0; m < 15; m++) o += this.h[2 * m + 1] * this.hist[(this.i - m) & 63];
    this.i++;
    this.o0 = e * 2; // zero-stuffing halves the level
    this.o1 = o * 2;
  }
}

class HalfbandDown {
  constructor() {
    this.N = 31;
    this.h = designHalfband(this.N);
    this.hist = new Float32Array(64);
    this.i = 0;
  }
  process(v0, v1) {
    this.hist[this.i & 63] = v0; this.i++;
    this.hist[this.i & 63] = v1; this.i++;
    const base = this.i - 2; // the even-phase sample of this pair
    let y = 0;
    for (let k = 0; k < this.N; k++) y += this.h[k] * this.hist[(base - k) & 63];
    return y;
  }
}

/* --------------------------------------------------------------- de-esser */
class DeEsser {
  constructor(sr) {
    this.sr = sr;
    this.split = [new LR4Chan(), new LR4Chan()];
    this.env = new Env();
    this.on = true;
    this.stereoLink = true;
    this.cfg = null;
    this.grDb = 0;
    this.outL = 0; this.outR = 0;
    this.listen = false;
    // where the sibilance sits: three sub-bands of the split signal, tracked so
    // the FREQ fader can show the frequency the de-esser is actually biting
    // the sub-band split runs two ways: a biquad bank when there is no frame
    // spectrum to borrow (formant stage off), and — normally — the spectrum the
    // formant stage has already transformed, so one forward FFT per channel
    // serves the envelope and this readout together
    this.band = [0, 1, 2, 3].map(() => [new Biquad(), new Biquad()]);
    this.shared = false;
    this.bandE = [0, 0, 0, 0];
    this.bandC = [0, 0, 0, 0];
    this.bandBeta = 0.01;
    this.biteHz = 0;
    this.sib = [0, 0, 0, 0];
    this.configure(sr, { freq: 6500, thr: -34, range: 12, atk: 0.4, rel: 55, on: true, listen: false });
  }
  /* switch the sub-band tracking between the biquad bank and the borrowed
     spectrum; zeroing on the way keeps the two from mixing scale or history */
  setShared(v) {
    if (!!v === this.shared) return;
    this.shared = !!v;
    this.bandE.fill(0);
    for (const pair of this.band) for (const b of pair) b.reset();
    this.biteHz = 0;
    this.sib = [0, 0, 0, 0];
  }

  /* sibilance bands from a frame spectrum: the four centres sit at ×1.15, ×1.6,
     ×2.2 and ×3.0 of the crossover, so a half-octave window round each is the
     same split the biquads made, read off bins that cost nothing extra */
  readSpectrum(reL, imL, reR, imR, n, hop, sr) {
    if (!this.on) return;
    const half = (n >> 1) + 1;
    const binHz = sr / n;
    const beta = 1 - Math.exp(-hop / (0.07 * sr));
    for (let i = 0; i < 4; i++) {
      const f = this.bandC[i];
      const k0 = Math.max(1, Math.min(half - 1, Math.round(f / binHz)));
      // one octave wide and tapered from the centre, so neighbouring bands
      // overlap the way the biquad skirts did and turning FORMANT off does not
      // reshape the reading — just moves where it comes from
      const lo = Math.max(1, Math.round(f * 0.7071 / binHz));
      const hi = Math.min(half - 1, Math.round(f * 1.4142 / binHz));
      const span = Math.max(1, hi - lo + 1);
      let sum = 0;
      for (let k = lo; k <= hi; k++) {
        const wgt = 1 - Math.abs(k - k0) / span;
        sum += wgt * (reL[k] * reL[k] + imL[k] * imL[k] + reR[k] * reR[k] + imR[k] * imR[k]);
      }
      this.bandE[i] += (sum - this.bandE[i]) * beta;
    }
  }

  configure(sr, p) {
    this.sr = sr;
    for (const s of this.split) s.set(p.freq, sr);
    this.env.setTimes(p.atk, p.rel, sr);
    this.on = !!p.on;
    this.listen = !!p.listen;
    this.freq = p.freq; this.thr = p.thr; this.range = p.range;
    this.stamp = `${p.freq}|${sr}`;
    const top = sr * 0.45;
    const rel = [1.15, 1.6, 2.2, 3.0];
    for (let i = 0; i < 4; i++) {
      this.bandC[i] = Math.min(top, p.freq * rel[i]);
      for (let c = 0; c < 2; c++) this.band[i][c].bandpass(this.bandC[i], sr, 2.6);
    }
    this.bandBeta = 1 - Math.exp(-1 / (0.07 * sr));
    this.bandE.fill(0);
    this.biteHz = 0;
    this.sib = [0, 0, 0, 0];
  }

  /* weighted centre of the energy inside the split band, plus its distribution */
  updateBite() {
    const e = this.bandE, c = this.bandC;
    const sum = e[0] + e[1] + e[2] + e[3];
    if (sum < 1e-12) { this.biteHz = 0; this.sib = [0, 0, 0, 0]; return; }
    let wl = 0;
    this.sib = new Array(4);
    for (let i = 0; i < 4; i++) {
      this.sib[i] = e[i] / sum;
      wl += this.sib[i] * Math.log(c[i]);
    }
    this.biteHz = Math.exp(wl);
  }
  processFrame(l, r) {
    if (!this.on) { this.outL = l; this.outR = r; this.grDb *= 0.9; return; }
    const hpL = this.split[0].hp(l), hpR = this.split[1].hp(r);
    const lpL = this.split[0].lp(l), lpR = this.split[1].lp(r);

    if (!this.shared) {
      for (let i = 0; i < 4; i++) {
        const bl = this.band[i][0].process(hpL);
        const br = this.band[i][1].process(hpR);
        this.bandE[i] += (bl * bl + br * br - this.bandE[i]) * this.bandBeta;
      }
    }
    const e = this.env.process(Math.max(Math.abs(hpL), Math.abs(hpR)));
    const level = gainToDb(e);
    let gr = 0;
    if (level > this.thr) gr = Math.min((level - this.thr) * (1 - 1 / 8), this.range);
    this.grDb = gr;
    const g = dbToGain(-gr);
    if (this.listen) { this.outL = hpL * g * 2; this.outR = hpR * g * 2; return; }
    this.outL = lpL + hpL * g;
    this.outR = lpR + hpR * g;
  }
  reset() { for (const s of this.split) s.reset(); this.env.env = 0; }
}

/* ------------------------------------------------------ multiband C6-ish */
class Multiband {
  constructor(sr) {
    this.sr = sr;
    this.on = true;
    this.split = [];
    for (let i = 0; i < 5; i++) this.split.push([new LR4Chan(), new LR4Chan()]);
    this.env = [];
    for (let i = 0; i < 6; i++) this.env.push(new Env());
    this.bands = [
      { thr: -26, ratio: 2.5, atk: 12, rel: 180, makeup: 0, on: true },
      { thr: -28, ratio: 2.0, atk: 8, rel: 140, makeup: 0, on: true },
      { thr: -30, ratio: 2.2, atk: 7, rel: 130, makeup: 0, on: true },
      { thr: -30, ratio: 2.5, atk: 5, rel: 120, makeup: 0, on: true },
      { thr: -32, ratio: 3.0, atk: 3, rel: 95, makeup: 0, on: true },
      { thr: -34, ratio: 3.0, atk: 3, rel: 90, makeup: 0, on: true },
    ];
    this.grDb = [0, 0, 0, 0, 0, 0];
    // preallocated band buffers: this runs at the oversampled rate, so an
    // array literal per frame would be one garbage allocation every sample
    this.bxL = new Float64Array(6); this.bxR = new Float64Array(6);
    // Deliberately invalid until the first configure() so the crossover
    // coefficients are always built before audio flows through them.
    this.xf = [-1, -1, -1, -1, -1];
    this.sr = 0;
    this.ready = false;
    this.solo = -1;
    this.outL = 0; this.outR = 0;
  }
  configure(sr, p) {
    let xfChanged = false;
    for (let i = 0; i < 5; i++) if (p.xf[i] !== this.xf[i]) xfChanged = true;
    const srChanged = !this.ready || sr !== this.sr || xfChanged;
    this.sr = sr;
    this.ready = true;
    if (srChanged) {
      this.xf = p.xf.slice();
      for (let i = 0; i < 5; i++) for (let c = 0; c < 2; c++) this.split[i][c].set(this.xf[i], sr);
    }
    this.on = !!p.on;
    this.solo = Number.isFinite(p.solo) && p.solo >= 0 && p.solo < 6 ? p.solo : -1;
    for (let i = 0; i < 6; i++) {
      const b = p.bands[i];
      const ratio = Math.max(1, b.ratio);
      this.bands[i] = {
        thr: b.thr, ratio, atk: b.atk, rel: b.rel, makeup: b.makeup, on: !!b.on,
        // linear forms of the constants, so the per-frame path needs no pow()
        thrLin: Math.pow(10, b.thr * 0.05), makeupLin: dbToGain(b.makeup), k: 1 - 1 / ratio,
      };
      this.env[i].setTimes(b.atk, b.rel, sr);
    }
  }
  processFrame(l, r) {
    if (!this.on && this.solo < 0) {
      this.outL = l; this.outR = r;
      for (let i = 0; i < 6; i++) this.grDb[i] = 0;
      return;
    }
    const solo = this.solo;

    // LR4 splits in series: lo | b2 | b3 | b4 | b5 | hi
    const sL = this.split;
    let rl = l, rr = r;
    const xl = this.bxL, xr = this.bxR;
    for (let i = 0; i < 5; i++) {
      xl[i] = sL[i][0].lp(rl);
      xr[i] = sL[i][1].lp(rr);
      rl = sL[i][0].hp(rl);
      rr = sL[i][1].hp(rr);
    }
    xl[5] = rl;
    xr[5] = rr;

    let outL = 0, outR = 0;
    for (let i = 0; i < 6; i++) {
      const b = this.bands[i];
      const pass = solo < 0 || solo === i;
      if (!b.on) {
        this.grDb[i] *= 0.85;
        if (pass) { outL += xl[i]; outR += xr[i]; }
        continue;
      }
      const e = this.env[i].process(Math.max(Math.abs(xl[i]), Math.abs(xr[i])));
      // 20*log10(e) - thr, without the log when the band is under threshold
      let gr = 0;
      if (e > b.thrLin) gr = 8.685889638065035 * Math.log(e / b.thrLin) * b.k;
      this.grDb[i] = gr;
      const g = gr > 0 ? b.makeupLin * Math.exp(-0.11512925464970229 * gr) : b.makeupLin;
      if (pass) { outL += xl[i] * g; outR += xr[i] * g; }
    }

    this.outL = outL;
    this.outR = outR;
  }
  reset() {
    for (const pair of this.split) for (const s of pair) s.reset();
    for (const e of this.env) e.env = 0;
    for (let i = 0; i < 6; i++) this.grDb[i] = 0;
  }
}

/* ---------------------------------------------------------- pitch detect */
/* (the radix-2 FFT class further down is reused for the autocorrelation) */
class PitchDetector {
  constructor(sr) {
    this.sr = sr;
    this.size = 8192;
    this.ring = new Float32Array(this.size);
    this.w = 0;
    this.filled = 0;
    this.win = 1024;       // per-channel window after decimation
    this.dec = 2;
    this.minF = 65;
    this.maxF = 1050;
    this.x = new Float32Array(this.win);
    this.sq = new Float64Array(this.win + 1); // running energy, filled per analysis
    this.nsdf = new Float32Array(520);
    // autocorrelation by FFT: zero-padded to 2× the window so the circular
    // correlation of the padded frame is the linear one the NSDF wants
    this.fftN = 2048;
    this.fre = new Float32Array(this.fftN);
    this.fim = new Float32Array(this.fftN);
    this.fft = new FFT(this.fftN);
    this.peaks = new Float32Array(64);
    this.nPeaks = 0;
    this.f0 = 0;
    this.conf = 0;
    this.holdCount = 0;
  }
  push(mono) {
    this.ring[this.w & (this.size - 1)] = mono;
    this.w++;
    if (this.filled < this.size) this.filled++;
  }
  analyse() {
    const n = this.win, dec = this.dec, ring = this.ring, mask = this.size - 1;
    const start = this.w - 64 - n * dec;
    if (start < 0) return { f0: this.f0, conf: 0 };
    for (let i = 0; i < n; i++) {
      const idx = start + i * dec;
      this.x[i] = 0.5 * (ring[idx & mask] + ring[(idx + 1) & mask]);
    }
    let mean = 0;
    for (let i = 0; i < n; i++) mean += this.x[i];
    mean /= n;
    let energy = 0;
    for (let i = 0; i < n; i++) { this.x[i] -= mean; energy += this.x[i] * this.x[i]; }
    if (energy < 1e-9) { this.conf = 0; return { f0: this.f0, conf: 0 }; }

    const srD = this.sr / dec;
    const minLag = Math.max(2, Math.floor(srD / this.maxF));
    const maxLag = Math.min(n - 2, Math.ceil(srD / this.minF));
    const nsdf = this.nsdf;

    // autocorrelation by FFT instead of one correlating sum per lag: pad the
    // frame to 2048 with zeros, take the power spectrum, and transform back —
    // r[lag] is then exactly Σ x[i]·x[i+lag] for lag < 1024, for two FFTs
    // rather than ~350 strided dot products. The NSDF's normaliser stays two
    // running-energy lookups.
    const sq = this.sq;
    const x = this.x;
    sq[0] = 0;
    for (let i = 0; i < n; i++) sq[i + 1] = sq[i] + x[i] * x[i];
    const total = sq[n];

    const N = this.fftN, re = this.fre, im = this.fim;
    for (let i = 0; i < n; i++) { re[i] = x[i]; im[i] = 0; }
    re.fill(0, n);
    im.fill(0, n);
    this.fft.transform(re, im, false);
    for (let i = 0; i < N; i++) {
      const a = re[i], b = im[i];
      re[i] = a * a + b * b;
      im[i] = 0;
    }
    // inverse transform is normalised by 1/N, so re[lag] is the correlation
    this.fft.transform(re, im, true);
    for (let lag = minLag; lag <= maxLag; lag++) {
      const lim = n - lag;
      const acf = re[lag];
      const m = sq[lim] + total - sq[lag];
      nsdf[lag] = m > 1e-12 ? (2 * acf) / m : 0;
    }

    // Collect local maxima, keep the highest, then prefer the earliest
    // peak that is close to it (kills octave-down errors).
    let best = 0, bestLag = 0;
    this.nPeaks = 0;
    for (let lag = minLag + 1; lag < maxLag; lag++) {
      const v = nsdf[lag];
      if (v > nsdf[lag - 1] && v >= nsdf[lag + 1]) {
        if (v > best) { best = v; bestLag = lag; }
        if (this.nPeaks < this.peaks.length) { this.peaks[this.nPeaks * 2] = lag; this.peaks[this.nPeaks * 2 + 1] = v; this.nPeaks++; }
      }
    }
    if (best < 0.45) { this.conf = 0; return { f0: this.f0, conf: 0 }; }

    let chosen = bestLag;
    for (let i = 0; i < this.nPeaks; i++) {
      const lag = this.peaks[i * 2], v = this.peaks[i * 2 + 1];
      if (v >= best * 0.9) { chosen = lag; break; }
    }

    const y0 = nsdf[chosen - 1], y1 = nsdf[chosen], y2 = nsdf[chosen + 1];
    const den = y0 - 2 * y1 + y2;
    let shift = den !== 0 ? (0.5 * (y0 - y2)) / den : 0;
    shift = clamp(shift, -0.5, 0.5);
    const lagF = chosen + shift;
    const f0 = srD / lagF;

    if (f0 < this.minF * 0.9 || f0 > this.maxF * 1.15) { this.conf = 0; return { f0: this.f0, conf: 0 }; }

    // Light smoothing; jitter below ~1 cent is inaudible but stabler snaps.
    this.f0 = this.f0 > 0 && Math.abs(12 * Math.log2(f0 / this.f0)) < 2
      ? this.f0 * 0.6 + f0 * 0.4
      : f0;
    this.conf = clamp(best, 0, 1);
    return { f0: this.f0, conf: this.conf };
  }
}

/* ------------------------------------------------------------- tuner math */
class Tuner {
  constructor() {
    this.corrCents = 0;
    this.lastTarget = null;
    this.ratio = 1;
    this.ratioSmooth = 1;
    this.noteFloat = 0;
    this.target = 0;
    this.cents = 0;
    this.active = false;
  }
  snap(f0, mask, strength, retuneMs, hopSec) {
    if (!(f0 > 0)) { this.active = false; return; }
    const nf = 69 + 12 * Math.log2(f0 / 440);
    this.noteFloat = nf;
    const base = Math.round(nf);
    let target = base;
    // Walk outwards in semitones and take the first pitch class the scale allows.
    for (let off = 0; off <= 6; off++) {
      let found = null;
      for (const s of off === 0 ? [0] : [-off, off]) {
        const pc = ((base + s) % 12 + 12) % 12;
        if (mask[pc] > 0.5) { found = base + s; break; }
      }
      if (found !== null) { target = found; break; }
    }
    // Hysteresis: keep the note we are on unless the new one is clearly closer
    // (0.12 semitone), and never past the midpoint: the half-semitone gate is
    // what sets the switch, so the target follows the nearer note.
    if (this.lastTarget !== null && target !== this.lastTarget) {
      const dNew = Math.abs(target - nf);
      const dOld = Math.abs(this.lastTarget - nf);
      if (dNew > dOld - 0.12 && dOld <= 0.5) target = this.lastTarget;
    }
    this.lastTarget = target;
    this.target = target;
    const cents = (nf - target) * 100;
    this.cents = cents;
    const wanted = -cents * clamp(strength, 0, 1);
    const tau = Math.max(retuneMs, 0.35) * 0.001;
    const k = 1 - Math.exp(-hopSec / tau);
    this.corrCents += (wanted - this.corrCents) * k;
    this.active = Math.abs(this.corrCents) > 0.5;
  }
  release(hopSec) {
    const k = 1 - Math.exp(-hopSec / 0.12);
    this.corrCents += (0 - this.corrCents) * k;
    this.active = false;
    this.lastTarget = null;
  }
  currentRatio() { return Math.pow(2, this.corrCents / 1200); }
}

/* -------------------------------------------------------- granular shifter */
class PitchShifter {
  constructor(sr) {
    this.sr = sr;
    this.size = 8192;
    this.bufL = new Float32Array(this.size);
    this.bufR = new Float32Array(this.size);
    this.w = 0;
    this.phase = 0;
    this.grain = 1024;
    this.grainTarget = 1024;
    this.ratio = 1;
    this.ratioTarget = 1;
    this.stereoLink = true;
  }
  setGrain(n) { this.grainTarget = clamp(n, 128, 2048); }
  _read(buf, d) {
    const mask = this.size - 1;
    let idx = this.w - d;
    idx = ((idx % this.size) + this.size) % this.size;
    const i0 = Math.floor(idx);
    const fr = idx - i0;
    const a = buf[i0 & mask];
    const b = buf[(i0 + 1) & mask];
    return a + (b - a) * fr;
  }
  process(l, r) {
    const mask = this.size - 1;
    this.bufL[this.w & mask] = l;
    this.bufR[this.w & mask] = r;

    this.grain += (this.grainTarget - this.grain) * 0.0006;
    // 0.006 per sample is a ~3.5 ms constant at 48 kHz: short enough that the
    // retune setting itself is what you hear, long enough to smooth the hop's
    // step. The old 0.0012 added ~17 ms to every setting, so 0.35 ms read as
    // a slow glide instead of a snap.
    this.ratio += (this.ratioTarget - this.ratio) * 0.006;

    const D = this.grain;
    const p = this.phase;
    const d1 = p * D;
    const d2 = ((p + 0.5) % 1) * D;
    const w1 = Math.sin(PI * p);
    const w2 = Math.cos(PI * p);
    const g1 = w1 * w1, g2 = w2 * w2; // g1 + g2 == 1

    let outL = g1 * this._read(this.bufL, d1) + g2 * this._read(this.bufL, d2);
    let outR = g1 * this._read(this.bufR, d1) + g2 * this._read(this.bufR, d2);

    this.phase = p + (1 - this.ratio) / D;
    if (this.phase >= 1) this.phase -= 1;
    else if (this.phase < 0) this.phase += 1;

    this.w++;
    this.outL = outL;
    this.outR = outR;
  }
  reset() { this.bufL.fill(0); this.bufR.fill(0); this.phase = 0; }
}

/* ------------------------------------------------------------ main node */
const DEFAULTS = {
  pitchOn: true,
  mask: [1, 0, 1, 0, 1, 1, 0, 1, 0, 1, 0, 1], // C major
  strength: 1,
  retuneMs: 12,
  latencyMode: "normal",
  deessOn: true,
  deessFreq: 6500,
  deessThr: -34,
  deessRange: 10,
  deessListen: false,
  mbOn: true,
  xf: [80, 320, 1200, 5200, 9000],
  bands: [
    { thr: -26, ratio: 2.5, atk: 12, rel: 180, makeup: 0, on: true },
    { thr: -28, ratio: 2.0, atk: 8, rel: 140, makeup: 0, on: true },
    { thr: -30, ratio: 2.2, atk: 7, rel: 130, makeup: 0, on: true },
    { thr: -30, ratio: 2.5, atk: 5, rel: 120, makeup: 0, on: true },
    { thr: -32, ratio: 3.0, atk: 3, rel: 95, makeup: 0, on: true },
    { thr: -34, ratio: 3.0, atk: 3, rel: 90, makeup: 0, on: true },
  ],
  oversample: 2,
  inGain: 0,
  outGain: 0,
  mix: 100,
  bypass: false,
  limiter: true,
};

function mergeParams(base, patch) {
  if (!patch) return base;
  const out = { ...base, ...patch };
  out.mask = patch.mask ? patch.mask.slice() : base.mask.slice();
  out.xf = patch.xf ? patch.xf.slice() : base.xf.slice();
  // always the full six: a patch that names fewer bands leaves the rest at the
  // base's values rather than shrinking the array the audio thread indexes
  out.bands = Array.from({ length: (base.bands || DEFAULTS.bands).length }, (_, i) => {
    const def = (base.bands || DEFAULTS.bands)[i] || DEFAULTS.bands[i];
    const b = patch.bands && patch.bands[i];
    return b ? { ...def, ...b } : { ...def };
  });
  return out;
}

/* ------------------------------------------------------------- fft (radix 2) */
class FFT {
  constructor(n) {
    this.n = n;
    this.bits = Math.round(Math.log(n) / Math.LN2);
    this.rev = new Uint16Array(n);
    for (let i = 0; i < n; i++) {
      let x = i, r = 0;
      for (let b = 0; b < this.bits; b++) { r = (r << 1) | (x & 1); x >>= 1; }
      this.rev[i] = r;
    }
    this.cos = new Float32Array(n / 2);
    this.sin = new Float32Array(n / 2);
    for (let i = 0; i < n / 2; i++) {
      this.cos[i] = Math.cos((-TAU * i) / n);
      this.sin[i] = Math.sin((-TAU * i) / n);
    }
  }
  transform(re, im, inverse) {
    const n = this.n;
    for (let i = 0; i < n; i++) {
      const j = this.rev[i];
      if (j > i) {
        let t = re[i]; re[i] = re[j]; re[j] = t;
        t = im[i]; im[i] = im[j]; im[j] = t;
      }
    }
    for (let len = 2; len <= n; len <<= 1) {
      const half = len >> 1;
      const step = n / len;
      for (let i = 0; i < n; i += len) {
        for (let k = 0; k < half; k++) {
          const ang = k * step;
          const c = this.cos[ang];
          const s = inverse ? -this.sin[ang] : this.sin[ang];
          const a = i + k, b = a + half;
          const tr = re[b] * c - im[b] * s;
          const ti = re[b] * s + im[b] * c;
          re[b] = re[a] - tr; im[b] = im[a] - ti;
          re[a] += tr; im[a] += ti;
        }
      }
    }
    if (inverse) {
      const s = 1 / n;
      for (let i = 0; i < n; i++) { re[i] *= s; im[i] *= s; }
    }
  }
}

/* --------------------------------------------------- formant preservation */
/* STFT envelope warp: the granular shifter moves formants along with the
   pitch, so the cepstrally-smoothed spectral envelope is re-read at f / factor
   and used as a real, phase-preserving gain. factor = 2^(semis/12) / ratio, so
   1/ratio cancels the shifter's own formant movement (preservation) and the
   semitone setting moves them independently. */
class FormantStage {
  constructor(sr) {
    const n = sr >= 88200 ? 2048 : 1024;
    this.n = n;
    this.mask = n - 1;
    this.hop = n >> 2;
    this.half = (n >> 1) + 1;
    this.sr = sr;
    this.fft = new FFT(n);
    this.win = new Float32Array(n);
    for (let i = 0; i < n; i++) this.win[i] = 0.5 - 0.5 * Math.cos((TAU * i) / n);
    this.frameL = new Float32Array(n);
    this.frameR = new Float32Array(n);
    this.accL = new Float32Array(n);
    this.accR = new Float32Array(n);
    this.reM = new Float32Array(n); this.imM = new Float32Array(n); // mono, for the envelope
    this.reL = new Float32Array(n); this.imL = new Float32Array(n);
    this.reR = new Float32Array(n); this.imR = new Float32Array(n);
    this.sink = null; // spectral reader (the de-esser's sibilance bands)
    this.mag = new Float32Array(this.half);
    this.logMag = new Float32Array(this.half);
    this.env = new Float32Array(this.half);
    this.envTmp = new Float32Array(this.half);
    this.gain = new Float32Array(this.half).fill(1);
    this.factor = 1;
    this.lifter = Math.max(12, Math.round(n / 24));
    this.olaScale = 1 / 1.5;
    this.w = 0;
    this.fill = 0;
    this.latency = n;
    this.outL = 0; this.outR = 0;
  }
  reset() {
    this.frameL.fill(0); this.frameR.fill(0);
    this.accL.fill(0); this.accR.fill(0);
    this.gain.fill(1);
    this.w = 0;
    this.fill = 0;
  }
  step(l, r) {
    const n = this.n;
    this.frameL[this.fill] = l;
    this.frameR[this.fill] = r;
    this.fill++;
    this.w++;
    if (this.fill === n) {
      this._frame();
      this.frameL.copyWithin(0, this.hop);
      this.frameR.copyWithin(0, this.hop);
      this.fill = n - this.hop;
    }
    const idx = (this.w - n) & this.mask;
    this.outL = this.accL[idx];
    this.outR = this.accR[idx];
    this.accL[idx] = 0;
    this.accR[idx] = 0;
  }
  _frame() {
    const n = this.n, half = this.half, win = this.win;
    // one forward transform per channel, and the mono spectrum the envelope
    // reads is the mean of the two — a linear operation on the spectra, so the
    // separate mono transform this stage used to run is now free. The same two
    // spectra are the frame's only spectrum, so the de-esser borrows them too.
    const lr = this.reL, li = this.imL, rr = this.reR, ri = this.imR;
    for (let i = 0; i < n; i++) {
      lr[i] = this.frameL[i] * win[i]; li[i] = 0;
      rr[i] = this.frameR[i] * win[i]; ri[i] = 0;
    }
    this.fft.transform(lr, li, false);
    this.fft.transform(rr, ri, false);
    const re = this.reM, im = this.imM, mag = this.mag;
    for (let k = 0; k < half; k++) {
      re[k] = 0.5 * (lr[k] + rr[k]);
      im[k] = 0.5 * (li[k] + ri[k]);
      mag[k] = Math.sqrt(re[k] * re[k] + im[k] * im[k]);
    }
    if (this.sink) this.sink.readSpectrum(lr, li, rr, ri, n, this.hop, this.sr);

    // Spectral envelope by peak picking: a sliding maximum follows the formant
    // peaks whether or not a harmonic lands on them (a cepstral envelope at
    // this FFT size smears a 700 Hz formant across ~12 bins and cannot shift it).
    const W = 5;
    // one log per bin, not one per (bin, window tap): the sliding maximum only
    // needs comparisons, and this loop runs ~190 times a second
    const lm = this.logMag;
    for (let k = 0; k < half; k++) lm[k] = Math.log(this.mag[k] + 1e-9);
    for (let k = 0; k < half; k++) {
      const a = k > W ? k - W : 0;
      const b = k + W < half - 1 ? k + W : half - 1;
      let m = -30;
      for (let j = a; j <= b; j++) {
        const v = lm[j];
        if (v > m) m = v;
      }
      this.env[k] = m;
    }
    const tmp = this.envTmp;
    for (let pass = 0; pass < 2; pass++) {
      for (let k = 0; k < half; k++) {
        const l = this.env[Math.max(0, k - 1)];
        const c = this.env[k];
        const r = this.env[Math.min(half - 1, k + 1)];
        tmp[k] = 0.25 * l + 0.5 * c + 0.25 * r;
      }
      this.env.set(tmp);
    }

    // re-read the envelope at f / factor (formants move opposite to the warp)
    const F = clamp(this.factor, 0.25, 4);
    for (let k = 1; k < half; k++) {
      const src = k / F;
      const i0 = src | 0;
      let v;
      if (i0 < 1) v = this.env[1];
      else if (i0 >= half - 1) v = this.env[half - 1];
      else v = this.env[i0] + (this.env[i0 + 1] - this.env[i0]) * (src - i0);
      const g = Math.exp(clamp(v - this.env[k], -2.5, 2.5));
      this.gain[k] = this.gain[k] * 0.4 + g * 0.6;
    }
    this.gain[0] = this.gain[1];
    this.gain[half - 1] = this.gain[half - 2];

    // the gain is applied to the spectra just taken, so each channel needs one
    // inverse transform and nothing else
    this._apply(lr, li, this.accL);
    this._apply(rr, ri, this.accR);
  }
  _apply(re, im, acc) {
    const n = this.n, half = this.half, win = this.win;
    for (let k = 0; k < half; k++) { re[k] *= this.gain[k]; im[k] *= this.gain[k]; }
    for (let k = 1; k < half; k++) { re[n - k] = re[k]; im[n - k] = -im[k]; }
    this.fft.transform(re, im, true);
    const base = (this.w - n) & this.mask;
    for (let i = 0; i < n; i++) acc[(base + i) & this.mask] += re[i] * win[i] * this.olaScale;
  }
}

class VocalChainProcessor extends AudioWorkletProcessor {
  constructor(options) {
    super();
    const sr = sampleRate;
    this.sr = sr;
    this.p = mergeParams(DEFAULTS, options && options.processorOptions && options.processorOptions.params);

    this.detect = new PitchDetector(sr);
    this.tuner = new Tuner();
    this.shifter = new PitchShifter(sr);
    this.deess = new DeEsser(sr);
    // K-weighting for the short-term loudness readout (BS.1770 filters, derived
    // at the running sample rate rather than hard-coding the 48 kHz table)
    this.kStage1 = [new Biquad(), new Biquad()];
    this.kStage2 = [new Biquad(), new Biquad()];
    for (let c = 0; c < 2; c++) {
      this.kStage1[c].highShelf(1681.974450955533, sr, 3.999843853973347, 0.7071752369554196);
      this.kStage2[c].highpass(38.13547087602444, sr, 0.5003270373238773);
    }
    this.kRing = new Float32Array(1200);
    this.kRingN = new Float32Array(1200);
    this.kPos = 0;
    this.kEnergy = 0;
    this.kCount = 0;
    this.kBlock = 0;
    this.lufs = -70;

    this.formant = new FormantStage(sr);
    this.formantActive = false;
    this.formantSemis = 0;
    this.peqL = Array.from({ length: 6 }, () => new Biquad());
    this.peqR = Array.from({ length: 6 }, () => new Biquad());
    this.peqOn = [false, false, false, false, false, false]; // a 0 dB bell is exactly unity
    this.mb = new Multiband(sr);
    this.os = this.p.oversample >= 4 ? 4 : this.p.oversample >= 2 ? 2 : 1;

    // oversampling state (per channel)
    this.up = [[new HalfbandUp(), new HalfbandUp()], [new HalfbandUp(), new HalfbandUp()]];
    this.down = [[new HalfbandDown(), new HalfbandDown()], [new HalfbandDown(), new HalfbandDown()]];

    this.hop = 512;
    this.sinceAnal = 0;
    this.f0 = 0;
    this.conf = 0;
    this.chroma = new Float32Array(12);
    this.blockCount = 0;
    this.teleEvery = 8; // blocks (8 * 128 frames ≈ 21 ms @48k)
    this.inPeak = 0;
    this.outPeak = 0;
    this.mono = 0;
    this.osL = 0; this.osR = 0;
    this.li = new Float32Array(4); this.ri = new Float32Array(4);
    this.oL = new Float32Array(4); this.oR = new Float32Array(4);
    // latency-aligned dry path for mix / bypass
    this.dryL = new Float32Array(8192);
    this.dryR = new Float32Array(8192);
    this.dryMask = 8191;
    this.dryIdx = 0;
    // output limiter
    this.limGain = 1;
    this.limGr = 0;
    this.dropHops = 0;
    this.inGainLin = 1;
    this.outGainLin = 1;
    this.mixW = 1;
    this.setParams(this.p, true);
    this.port.onmessage = (e) => {
      const d = e.data || {};
      if (d.type === "params") this.setParams(mergeParams(this.p, d.params));
      else if (d.type === "reset") this.resetAll();
    };
  }

  setParams(p, init) {
    this.p = p;
    this.shifter.stereoLink = true;
    const sr = this.sr;
    this.deess.configure(sr, {
      freq: p.deessFreq, thr: p.deessThr, range: p.deessRange,
      atk: 0.4, rel: 55, on: p.deessOn !== false,
      listen: p.deessListen,
    });
    const os = p.oversample >= 4 ? 4 : p.oversample >= 2 ? 2 : 1;
    if (os !== this.os) {
      this.os = os;
      this.up = [[new HalfbandUp(), new HalfbandUp()], [new HalfbandUp(), new HalfbandUp()]];
      this.down = [[new HalfbandDown(), new HalfbandDown()], [new HalfbandDown(), new HalfbandDown()]];
    }
    this.mb.configure(sr * this.os, {
      on: p.mbOn, xf: p.xf, bands: p.bands,
      solo: Number.isFinite(p.solo) ? p.solo : -1,
    });
    // static parametric EQ: one peaking bell per band, before the compressor
    for (let i = 0; i < 6; i++) {
      const b = (p.bands && p.bands[i]) || {};
      const f = Number.isFinite(b.freq) ? b.freq : 1000;
      const q = Number.isFinite(b.q) ? b.q : 1;
      const g = Number.isFinite(b.gain) ? b.gain : 0;
      this.peqL[i].peaking(f, sr, q, g);
      this.peqR[i].peaking(f, sr, q, g);
      this.peqOn[i] = b.on !== false && Math.abs(g) > 0.01;
    }
    this.formantActive = p.formantOn !== false;
    // the de-esser's sibilance bands ride the formant stage's frame spectrum
    // while it is running, and fall back to its own biquads when it is not
    this.deess.setShared(this.formantActive);
    this.formant.sink = this.formantActive ? this.deess : null;
    this.formantSemis = Number.isFinite(p.formantSemis) ? clamp(p.formantSemis, -12, 12) : 0;
    if (!this.formantActive) this.formant.reset();
    this.inGainLin = dbToGain(clamp(p.inGain ?? 0, -24, 24));
    this.outGainLin = dbToGain(clamp(p.outGain ?? 0, -24, 24));
    this.mixW = clamp((p.mix ?? 100) / 100, 0, 1);
    const lat = p.latencyMode === "low" ? 512 : p.latencyMode === "high" ? 2048 : 1024;
    this.shifter.setGrain(Math.round(lat * (sr / 48000)));
    this.hop = Math.round(512 * (sr / 48000));
    if (init) this.shifter.grain = this.shifter.grainTarget;
  }

  resetAll() {
    this.detect.ring.fill(0);
    this.detect.filled = 0;
    this.shifter.reset();
    this.deess.reset();
    for (let i = 0; i < 6; i++) { this.peqL[i].reset(); this.peqR[i].reset(); }
    this.formant.reset();
    this.mb.reset();
    this.tuner.corrCents = 0;
    this.chroma.fill(0);
    for (const s of this.kStage1) s.reset();
    for (const s of this.kStage2) s.reset();
    this.kRing.fill(0);
    this.kRingN.fill(0);
    this.kEnergy = 0;
    this.kCount = 0;
    this.kBlock = 0;
    this.lufs = -70;
    this.deess.bandE.fill(0);
    this.deess.biteHz = 0;
    this.deess.sib = [0, 0, 0, 0];
  }

  /* oversampled multiband helper (writes this.osL / this.osR, no allocation) */
  runMultiband(l, r) {
    const os = this.os;
    if (os === 1) {
      this.mb.processFrame(l, r);
      this.osL = this.mb.outL; this.osR = this.mb.outR;
      return;
    }
    const uL = this.up[0], uR = this.up[1];
    if (os === 2) {
      uL[0].process(l); uR[0].process(r);
      const l0 = uL[0].o0, l1 = uL[0].o1, r0 = uR[0].o0, r1 = uR[0].o1;
      this.mb.processFrame(l0, r0);
      const aL = this.mb.outL, aR = this.mb.outR;
      this.mb.processFrame(l1, r1);
      const bL = this.mb.outL, bR = this.mb.outR;
      this.osL = this.down[0][0].process(aL, bL);
      this.osR = this.down[1][0].process(aR, bR);
      return;
    }
    // 4x
    uL[0].process(l); uR[0].process(r);
    const p0 = uL[0].o0, p1 = uL[0].o1, q0 = uR[0].o0, q1 = uR[0].o1;
    uL[1].process(p0); const l0 = uL[1].o0, l1 = uL[1].o1;
    uL[1].process(p1); const l2 = uL[1].o0, l3 = uL[1].o1;
    uR[1].process(q0); const r0 = uR[1].o0, r1 = uR[1].o1;
    uR[1].process(q1); const r2 = uR[1].o0, r3 = uR[1].o1;
    this.li[0] = l0; this.li[1] = l1; this.li[2] = l2; this.li[3] = l3;
    this.ri[0] = r0; this.ri[1] = r1; this.ri[2] = r2; this.ri[3] = r3;
    for (let i = 0; i < 4; i++) {
      this.mb.processFrame(this.li[i], this.ri[i]);
      this.oL[i] = this.mb.outL;
      this.oR[i] = this.mb.outR;
    }
    const tL0 = this.down[0][1].process(this.oL[0], this.oL[1]);
    const tL1 = this.down[0][1].process(this.oL[2], this.oL[3]);
    const tR0 = this.down[1][1].process(this.oR[0], this.oR[1]);
    const tR1 = this.down[1][1].process(this.oR[2], this.oR[3]);
    this.osL = this.down[0][0].process(tL0, tL1);
    this.osR = this.down[1][0].process(tR0, tR1);
  }

  process(inputs, outputs) {
    const out = outputs[0];
    const inp = inputs[0];
    const blocks = out[0].length;
    const hasIn = inp && inp.length > 0 && inp[0] && inp[0].length === blocks;

    if (!hasIn) {
      for (let c = 0; c < out.length; c++) out[c].fill(0);
      return true;
    }

    const inL = inp[0];
    const inR = inp.length > 1 ? inp[1] : inp[0];
    const outL = out[0];
    const outR = out.length > 1 ? out[1] : out[0];

    const hopSec = this.hop / this.sr;
    const p = this.p;

    for (let i = 0; i < blocks; i++) {
      let l = inL[i];
      let r = inR[i];
      if (!Number.isFinite(l)) l = 0;
      if (!Number.isFinite(r)) r = 0;

      // input trim
      l *= this.inGainLin;
      r *= this.inGainLin;
      const inAbs = Math.max(Math.abs(l), Math.abs(r));
      if (inAbs > this.inPeak) this.inPeak = inAbs;

      // dry path, delayed by the shifter's latency so mix/bypass stay aligned
      const dmask = this.dryMask;
      this.dryL[this.dryIdx & dmask] = l;
      this.dryR[this.dryIdx & dmask] = r;
      const di = this.dryIdx - (this.shifter.grain + 1 + (this.formantActive ? this.formant.latency : 0));
      const di0 = Math.floor(di);
      const dfr = di - di0;
      const dL = this.dryL[di0 & dmask] + (this.dryL[(di0 + 1) & dmask] - this.dryL[di0 & dmask]) * dfr;
      const dR = this.dryR[di0 & dmask] + (this.dryR[(di0 + 1) & dmask] - this.dryR[di0 & dmask]) * dfr;
      this.dryIdx++;

      // ---- pitch analysis at the analysis hop
      this.detect.push(0.5 * (l + r));
      this.sinceAnal++;
      if (this.sinceAnal >= this.hop) {
        this.sinceAnal = 0;
        const res = this.detect.analyse();
        this.f0 = res.f0;
        this.conf = res.conf;
        if (res.conf > 0.58 && p.pitchOn) {
          this.dropHops = 0;
          this.tuner.snap(res.f0, p.mask, p.strength, p.retuneMs, hopSec);
          this.shifter.ratioTarget = this.tuner.currentRatio();
          if (res.conf > 0.7) {
            const pc = ((Math.round(this.tuner.noteFloat) % 12) + 12) % 12;
            for (let k = 0; k < 12; k++) this.chroma[k] *= 0.995;
            this.chroma[pc] += res.conf;
          }
        } else if (res.conf > 0.58) {
          this.shifter.ratioTarget = 1;
          this.tuner.release(hopSec);
        } else if (this.dropHops < 7) {
          // brief unvoiced moment inside a note (consonant, breath): hold the
          // current correction instead of releasing it and gliding back in.
          this.dropHops++;
        } else {
          this.tuner.release(hopSec);
          this.shifter.ratioTarget = 1;
        }
        if (!p.pitchOn) this.shifter.ratioTarget = 1;
      }

      // ---- auto tune
      if (p.pitchOn) {
        this.shifter.process(l, r);
        l = this.shifter.outL;
        r = this.shifter.outR;
      }

      // ---- de-esser
      this.deess.processFrame(l, r);
      l = this.deess.outL;
      r = this.deess.outR;

      // ---- formant preservation / shift (STFT envelope warp)
      if (this.formantActive) {
        this.formant.factor = Math.pow(2, this.formantSemis / 12) /
          Math.max(0.3, p.pitchOn ? this.shifter.ratio : 1);
        this.formant.step(l, r);
        l = this.formant.outL;
        r = this.formant.outR;
      }

      // ---- static parametric EQ (bands at 0 dB are skipped: they are unity)
      for (let k = 0; k < 4; k++) {
        if (!this.peqOn[k]) continue;
        l = this.peqL[k].process(l);
        r = this.peqR[k].process(r);
      }

      // ---- multiband (oversampled)
      this.runMultiband(l, r);
      l = this.osL;
      r = this.osR;

      // ---- safety
      if (!Number.isFinite(l) || !Number.isFinite(r)) {
        l = 0; r = 0;
        this.deess.reset(); this.mb.reset();
      }

      // ---- dry/wet, bypass, output trim, limiter
      if (p.bypass) { l = dL; r = dR; }
      const mw = this.mixW;
      if (mw < 1) {
        l = l * mw + dL * (1 - mw);
        r = r * mw + dR * (1 - mw);
      }
      l *= this.outGainLin;
      r *= this.outGainLin;

      if (p.limiter) {
        const peak = Math.max(Math.abs(l), Math.abs(r));
        if (peak > 1e-6) {
          const tgt = peak > 0.891 ? 0.891 / peak : 1;
          if (tgt < this.limGain) this.limGain = tgt;
          else this.limGain += (1 - this.limGain) * 0.0007;
        }
        l *= this.limGain;
        r *= this.limGain;
        this.limGr = gainToDb(this.limGain);
      } else {
        this.limGr = 0;
      }

      l = clamp(l, -1, 1);
      r = clamp(r, -1, 1);

      // K-weighted energy for the short-term loudness reading
      const kl = this.kStage2[0].process(this.kStage1[0].process(l));
      const kr = this.kStage2[1].process(this.kStage1[1].process(r));
      this.kBlock += kl * kl + kr * kr;

      const oAbs = Math.max(Math.abs(l), Math.abs(r));
      if (oAbs > this.outPeak) this.outPeak = oAbs;

      outL[i] = l;
      if (outR !== outL) outR[i] = r;
    }

    // 3 s short-term loudness over a ring of per-block energies
    const slot = this.kPos % this.kRing.length;
    this.kEnergy += this.kBlock - this.kRing[slot];
    this.kRing[slot] = this.kBlock;
    this.kCount += blocks - this.kRingN[slot];
    this.kRingN[slot] = blocks;
    this.kPos++;
    this.kBlock = 0;
    const meanSq = this.kCount > this.sr * 0.1 ? this.kEnergy / (this.kCount * 2) : 0;
    this.lufs = meanSq > 1e-12 ? Math.max(-70, -0.691 + 10 * Math.log10(meanSq)) : -70;

    this.blockCount++;
    if (this.blockCount % this.teleEvery === 0) {
      this.deess.updateBite();
      const midi = this.tuner.noteFloat;
      this.port.postMessage({
        type: "telemetry",
        f0: this.f0,
        conf: this.conf,
        midi: midi,
        note: this.tuner.target,
        cents: this.tuner.cents,
        corr: this.tuner.corrCents,
        ratio: this.shifter.ratio,
        gr: this.mb.grDb.slice(),
        deessGr: this.deess.grDb,
        bite: this.deess.biteHz,
        sib: this.deess.sib.slice(),
        inPeak: this.inPeak,
        outPeak: this.outPeak,
        chroma: Array.from(this.chroma),
        latMs: (this.shifter.grain + blocks + (this.formantActive ? this.formant.latency : 0)) / this.sr * 1000,
        os: this.os,
        limGr: this.limGr,
        lufs: this.lufs,
      });
      this.inPeak *= 0.6;
      this.outPeak *= 0.6;
      for (let k = 0; k < 12; k++) this.chroma[k] *= 0.94;
    }
    return true;
  }
}

registerProcessor("vocal-chain", VocalChainProcessor);
