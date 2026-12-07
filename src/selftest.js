/* Offline verification of the DSP chain: renders test tones through the real
   AudioWorklet and measures the result. No microphone needed. */

const SR = 48000;
const WORKLET = new URL("./dsp/chain-worklet.js", import.meta.url).href;
const CHROMATIC = new Array(12).fill(1);
const C_MAJOR = [1, 0, 1, 0, 1, 1, 0, 1, 0, 1, 0, 1];

const flatBand = () => ({ freq: 1000, q: 1, gain: 0, thr: 0, ratio: 1, atk: 10, rel: 100, makeup: 0, on: true });

function baseParams(over = {}) {
  return {
    pitchOn: false,
    mask: CHROMATIC.slice(),
    strength: 1,
    retuneMs: 5,
    latencyMode: "low",
    deessOn: false,
    deessFreq: 6000,
    deessThr: -30,
    deessRange: 12,
    deessListen: false,
    mbOn: false,
    xf: [80, 320, 1200, 5200, 9000],
    bands: [flatBand(), flatBand(), flatBand(), flatBand(), flatBand(), flatBand()],
    oversample: 1,
    solo: -1,
    formantOn: false,
    formantSemis: 0,
    inGain: 0,
    outGain: 0,
    mix: 100,
    bypass: false,
    limiter: false,
    ...over,
  };
}

const tone = (freq, amp) => (l, r) => {
  for (let i = 0; i < l.length; i++) {
    const s = amp * Math.sin((2 * Math.PI * freq * i) / SR);
    l[i] = s;
    r[i] = s;
  }
};

/* voiced test signal: impulse train through a one-formant resonator */
const vowel = (f0, formant, amp = 0.25) => (l, r) => {
  const w = (2 * Math.PI * formant) / SR;
  const bw = Math.exp((-Math.PI * 70) / SR);
  const a1 = 2 * bw * Math.cos(w);
  const a2 = -bw * bw;
  // unity-peak-gain normalisation, otherwise the resonator is ~50 dB down
  const g = (1 - bw) * Math.sqrt(1 - 2 * bw * Math.cos(2 * w) + bw * bw);
  let y1 = 0, y2 = 0;
  let phase = 0;
  const inc = f0 / SR;
  for (let i = 0; i < l.length; i++) {
    phase += inc;
    let x = 0;
    if (phase >= 1) { phase -= 1; x = 1; }
    const y = g * x + a1 * y1 + a2 * y2;
    y2 = y1; y1 = y;
    l[i] = y * amp;
    r[i] = y * amp;
  }
};

/* frequency of the strongest partial in [lo, hi] */
function spectralPeak(buffer, from, to, lo, hi, step) {
  let best = -1, bestF = 0;
  for (let f = lo; f <= hi; f += step) {
    const a = ampAt(buffer, f, from, to);
    if (a > best) { best = a; bestF = f; }
  }
  return bestF;
}

const dualTone = (f1, a1, f2, a2) => (l, r) => {
  for (let i = 0; i < l.length; i++) {
    const s =
      a1 * Math.sin((2 * Math.PI * f1 * i) / SR) +
      a2 * Math.sin((2 * Math.PI * f2 * i) / SR);
    l[i] = s;
    r[i] = s;
  }
};

async function render(params, gen, seconds = 1.6, capture = false) {
  const len = Math.round(SR * seconds);
  const ctx = new OfflineAudioContext(2, len, SR);
  await ctx.audioWorklet.addModule(WORKLET);
  const node = new AudioWorkletNode(ctx, "vocal-chain", {
    numberOfInputs: 1,
    numberOfOutputs: 1,
    outputChannelCount: [2],
    processorOptions: { params },
  });
  const tele = [];
  node.port.onmessage = (e) => {
    if (capture && e.data && e.data.type === "telemetry") tele.push(e.data);
  };
  const buf = ctx.createBuffer(2, len, SR);
  gen(buf.getChannelData(0), buf.getChannelData(1));
  const src = ctx.createBufferSource();
  src.buffer = buf;
  src.connect(node);
  node.connect(ctx.destination);
  src.start(0);
  const out = await ctx.startRendering();
  if (capture) await new Promise((r) => setTimeout(r, 150));
  return { buf: out, tele };
}

/* amplitude of one frequency over [from, to) */
function ampAt(buffer, freq, from, to) {
  const d = buffer.getChannelData(0);
  const w = (2 * Math.PI * freq) / SR;
  const c = 2 * Math.cos(w);
  let s1 = 0, s2 = 0;
  for (let i = from; i < to; i++) {
    const s0 = d[i] + c * s1 - s2;
    s2 = s1;
    s1 = s0;
  }
  const power = s1 * s1 + s2 * s2 - c * s1 * s2;
  return (2 * Math.sqrt(Math.max(0, power))) / (to - from);
}

function f0At(buffer, from, to, fMin, fMax) {
  const d = buffer.getChannelData(0);
  let energy = 0;
  for (let i = from; i < to; i++) energy += d[i] * d[i];
  if (energy < 1e-6) return 0;
  const minLag = Math.floor(SR / fMax);
  const maxLag = Math.ceil(SR / fMin);
  let best = -1, bestLag = 0;
  const corr = new Float32Array(maxLag + 2);
  for (let lag = minLag; lag <= maxLag; lag++) {
    let acf = 0, m1 = 0, m2 = 0;
    for (let i = from; i < to - lag; i++) {
      const a = d[i], b = d[i + lag];
      acf += a * b;
      m1 += a * a;
      m2 += b * b;
    }
    const n = acf / Math.sqrt(Math.max(1e-12, m1 * m2));
    corr[lag] = n;
    if (n > best) { best = n; bestLag = lag; }
  }
  if (bestLag === 0) return 0;
  const y0 = corr[bestLag - 1], y1 = corr[bestLag], y2 = corr[bestLag + 1];
  const den = y0 - 2 * y1 + y2;
  const shift = den !== 0 ? Math.max(-0.5, Math.min(0.5, (0.5 * (y0 - y2)) / den)) : 0;
  return SR / (bestLag + shift);
}

function finite(buffer) {
  const d = buffer.getChannelData(0);
  for (let i = 0; i < d.length; i++) {
    if (!Number.isFinite(d[i]) || Math.abs(d[i]) > 1.5) return false;
  }
  return true;
}

const fmtDb = (x) => `${(20 * Math.log10(Math.max(x, 1e-9))).toFixed(1)} dB`;

export async function runDSPChecks() {
  const results = [];
  const add = (name, pass, detail) => results.push({ name, pass: !!pass, detail });
  const allFinite = { v: true };
  const track = (buf) => { if (!finite(buf)) allFinite.v = false; };

  const from = Math.round(SR * 0.7);
  const to = Math.round(SR * 1.45);

  /* 1 — auto-tune snaps an out-of-tune A4 (452 Hz) down to 440 Hz */
  const snapParams = baseParams({ pitchOn: true });
  const rSnap = await render(snapParams, tone(452, 0.35), 1.6, true);
  track(rSnap.buf);
  const fSnap = f0At(rSnap.buf, from, to, 380, 520);
  add(
    "auto-pitch snaps 452 Hz → A4 440 Hz",
    Math.abs(fSnap - 440) / 440 < 0.02,
    `output f0 ${fSnap.toFixed(1)} Hz`,
  );

  /* 1b — outside the key, the tuner follows the nearest note rather than the
     scale: 455 Hz is nearest A#4, and C major has no A#, so scale snapping used
     to pull it down to A4 */
  const rNearest = await render(
    baseParams({ pitchOn: true, mask: C_MAJOR.slice() }),
    tone(455, 0.35),
    1.6,
    true,
  );
  track(rNearest.buf);
  const fNearest = f0At(rNearest.buf, from, to, 420, 500);
  add(
    "auto-pitch follows 455 Hz to its nearest note A#4, not the key's A4",
    Math.abs(fNearest - 466.16) / 466.16 < 0.02,
    `output f0 ${fNearest.toFixed(1)} Hz`,
  );

  /* 2 — with the module off the tone passes untouched */
  const rBypass = await render(baseParams({ pitchOn: false }), tone(452, 0.35));
  track(rBypass.buf);
  const fByp = f0At(rBypass.buf, from, to, 380, 520);
  add(
    "pitch bypass keeps 452 Hz",
    Math.abs(fByp - 452) / 452 < 0.02,
    `output f0 ${fByp.toFixed(1)} Hz`,
  );

  /* 3 — split-band de-esser takes 7 kHz down, leaves the 300 Hz body */
  const sib = dualTone(300, 0.12, 7000, 0.45);
  const rDeOn = await render(
    baseParams({ deessOn: true, deessFreq: 6000, deessThr: -30, deessRange: 12 }),
    sib,
  );
  const rDeOff = await render(baseParams({ deessOn: false }), sib);
  track(rDeOn.buf);
  track(rDeOff.buf);
  const hiRatio = ampAt(rDeOn.buf, 7000, from, to) / Math.max(1e-9, ampAt(rDeOff.buf, 7000, from, to));
  const loRatio = ampAt(rDeOn.buf, 300, from, to) / Math.max(1e-9, ampAt(rDeOff.buf, 300, from, to));
  add("de-esser reduces 7 kHz sibilance", hiRatio < 0.8, `${fmtDb(hiRatio)} at 7 kHz`);
  add("de-esser leaves 300 Hz intact", Math.abs(loRatio - 1) < 0.12, `${fmtDb(loRatio)} at 300 Hz`);

  /* 3b — the live sibilance readout finds where the split band is hot */
  const rBiteA = await render(
    baseParams({ deessOn: true, deessFreq: 6000 }),
    dualTone(300, 0.1, 7000, 0.45),
    1.6,
    true,
  );
  const rBiteB = await render(
    baseParams({ deessOn: true, deessFreq: 6000 }),
    dualTone(300, 0.1, 10500, 0.45),
    1.6,
    true,
  );
  track(rBiteA.buf);
  track(rBiteB.buf);
  const biteOf = (r) => (r.tele.length ? r.tele[r.tele.length - 1].bite : 0);
  const biteA = biteOf(rBiteA);
  const biteB = biteOf(rBiteB);
  add("sibilance readout lands on a 7 kHz bite", Math.abs(biteA / 7000 - 1) < 0.12, `${(biteA / 1000).toFixed(2)} kHz`);
  add(
    "sibilance readout follows a 10.5 kHz bite",
    biteB > biteA * 1.25,
    `${(biteB / 1000).toFixed(2)} kHz vs ${(biteA / 1000).toFixed(2)} kHz`,
  );

  /* 4 — multiband: low band clamps a loud 80 Hz tone */
  const compLow = baseParams({
    mbOn: true,
    bands: [
      { thr: -40, ratio: 4, atk: 2, rel: 80, makeup: 0, on: true },
      flatBand(), flatBand(), flatBand(),
    ],
  });
  const rMbOn = await render(compLow, tone(80, 0.5));
  const rMbOff = await render(baseParams({ mbOn: true }), tone(80, 0.5));
  track(rMbOn.buf);
  track(rMbOff.buf);
  const lowRatio = ampAt(rMbOn.buf, 80, from, to) / Math.max(1e-9, ampAt(rMbOff.buf, 80, from, to));
  add("multiband compresses the low band", lowRatio < 0.85, `${fmtDb(lowRatio)} at 80 Hz`);

  /* 5 — bands that are not compressing stay transparent at 1 kHz */
  const rMidOn = await render(compLow, tone(1000, 0.25));
  const rMidOff = await render(baseParams({ mbOn: true }), tone(1000, 0.25));
  track(rMidOn.buf);
  track(rMidOff.buf);
  const midRatio = ampAt(rMidOn.buf, 1000, from, to) / Math.max(1e-9, ampAt(rMidOff.buf, 1000, from, to));
  add("multiband leaves other bands flat", Math.abs(midRatio - 1) < 0.08, `${fmtDb(midRatio)} at 1 kHz`);

  /* 5b — the LR4 crossover tree must sum back to unity gain */
  const rXoOn = await render(baseParams({ mbOn: true }), tone(1000, 0.25));
  const rXoOff = await render(baseParams({ mbOn: false }), tone(1000, 0.25));
  track(rXoOn.buf);
  track(rXoOff.buf);
  const xoRatio = ampAt(rXoOn.buf, 1000, from, to) / Math.max(1e-9, ampAt(rXoOff.buf, 1000, from, to));
  add("multiband crossover sums to unity", Math.abs(xoRatio - 1) < 0.06, `${fmtDb(xoRatio)} at 1 kHz`);

  /* 6 — 4x oversampling round trip is gain-transparent at 1 kHz */
  const rOs4 = await render(baseParams({ oversample: 4 }), tone(1000, 0.4));
  const rOs1 = await render(baseParams({ oversample: 1 }), tone(1000, 0.4));
  track(rOs4.buf);
  track(rOs1.buf);
  const osRatio = ampAt(rOs4.buf, 1000, from, to) / Math.max(1e-9, ampAt(rOs1.buf, 1000, from, to));
  add("4x oversampling is gain transparent", Math.abs(osRatio - 1) < 0.06, `${fmtDb(osRatio)} at 1 kHz`);

  /* 7 — telemetry: reported latency and detected pitch */
  const t = rSnap.tele;
  const lat = t.length ? t[t.length - 1].latMs : NaN;
  add(
    "worklet telemetry reports latency",
    t.length > 0 && lat > 5 && lat < 60,
    t.length ? `${lat.toFixed(1)} ms · ${t.length} frames · detected ${t[t.length - 1].f0.toFixed(1)} Hz` : "no telemetry",
  );

  /* 9 — 0% mix returns the dry signal, mid-delay, without a click */
  const rMix0 = await render(baseParams({ pitchOn: true, mix: 0 }), tone(452, 0.35));
  track(rMix0.buf);
  const fMix0 = f0At(rMix0.buf, from, to, 380, 520);
  const aMix0 = ampAt(rMix0.buf, 452, from, to);
  add(
    "0% mix returns the dry signal",
    Math.abs(fMix0 - 452) / 452 < 0.02 && Math.abs(aMix0 - 0.35) < 0.05,
    `f0 ${fMix0.toFixed(1)} Hz · ${aMix0.toFixed(3)} FS`,
  );

  /* 10 — bypass hands the dry signal through even with the chain engaged */
  const rBy = await render(baseParams({ pitchOn: true, bypass: true }), tone(452, 0.35));
  track(rBy.buf);
  const fBy = f0At(rBy.buf, from, to, 380, 520);
  add(
    "bypass passes the unprocessed signal",
    Math.abs(fBy - 452) / 452 < 0.02,
    `output f0 ${fBy.toFixed(1)} Hz`,
  );

  /* 11 — input and output trim scale the signal by exactly the dB asked for */
  const rRef = await render(baseParams({}), tone(500, 0.4));
  const rIn = await render(baseParams({ inGain: -6 }), tone(500, 0.4));
  const rOut = await render(baseParams({ outGain: -6 }), tone(500, 0.4));
  track(rRef.buf); track(rIn.buf); track(rOut.buf);
  const refAmp = Math.max(1e-9, ampAt(rRef.buf, 500, from, to));
  const inRatio = ampAt(rIn.buf, 500, from, to) / refAmp;
  const outRatio = ampAt(rOut.buf, 500, from, to) / refAmp;
  add("input trim -6 dB halves level", Math.abs(inRatio - 0.501) < 0.05, `${fmtDb(inRatio)}`);
  add("output trim -6 dB halves level", Math.abs(outRatio - 0.501) < 0.05, `${fmtDb(outRatio)}`);

  /* 12 — limiter holds the ceiling when the output trim would clip */
  const rLim = await render(baseParams({ limiter: true, outGain: 12 }), tone(1000, 0.6));
  track(rLim.buf);
  const ld = rLim.buf.getChannelData(0);
  let pk = 0;
  for (let i = from; i < to; i++) pk = Math.max(pk, Math.abs(ld[i]));
  add("limiter holds -1 dBFS ceiling", pk <= 0.9 && pk > 0.6, `peak ${pk.toFixed(3)} FS`);

  /* 13 — short-term loudness reads the level it is given, and scales with it */
  const rL1 = await render(baseParams({}), tone(1000, 0.4), 2.4, true);
  const rL2 = await render(baseParams({ outGain: -6 }), tone(1000, 0.4), 2.4, true);
  track(rL1.buf);
  track(rL2.buf);
  const l1 = rL1.tele.length ? rL1.tele[rL1.tele.length - 1].lufs : NaN;
  const l2 = rL2.tele.length ? rL2.tele[rL2.tele.length - 1].lufs : NaN;
  add("LUFS-S reads a 0.4 FS 1 kHz tone at -11.2", Math.abs(l1 + 11.2) < 1, `${l1.toFixed(1)} LUFS-S`);
  add("LUFS-S follows a 6 dB output trim", Math.abs(l1 - l2 - 6) < 0.6, `delta ${(l1 - l2).toFixed(2)} LU`);

  /* 14 — parametric EQ boosts a +6 dB bell at 1 kHz (0 dB bells are unity) */
  const rEqFlat = await render(baseParams({}), tone(1000, 0.15));
  track(rEqFlat.buf);
  const flatAmp = Math.max(1e-9, ampAt(rEqFlat.buf, 1000, from, to));
  const eqPlus = baseParams({
    bands: [{ ...flatBand(), freq: 1000, q: 1, gain: 6 }, flatBand(), flatBand(), flatBand()],
  });
  const rEqPlus = await render(eqPlus, tone(1000, 0.15));
  track(rEqPlus.buf);
  const boostDb = 20 * Math.log10(Math.max(1e-9, ampAt(rEqPlus.buf, 1000, from, to)) / flatAmp);
  add("EQ bell boosts +6 dB at 1 kHz", Math.abs(boostDb - 6) < 0.6, `${boostDb.toFixed(2)} dB`);

  /* 15 — EQ cut of -12 dB at 1 kHz leaves 100 Hz alone */
  const eqMinus = baseParams({
    bands: [{ ...flatBand(), freq: 1000, q: 1, gain: -12 }, flatBand(), flatBand(), flatBand()],
  });
  const rEqCut = await render(eqMinus, tone(1000, 0.15));
  const rEqLow = await render(eqMinus, tone(100, 0.3));
  const rLowRef = await render(baseParams({}), tone(100, 0.3));
  track(rEqCut.buf); track(rEqLow.buf); track(rLowRef.buf);
  const cutDb = 20 * Math.log10(Math.max(1e-9, ampAt(rEqCut.buf, 1000, from, to)) / flatAmp);
  const lowDb = 20 * Math.log10(
    Math.max(1e-9, ampAt(rEqLow.buf, 100, from, to)) /
    Math.max(1e-9, ampAt(rLowRef.buf, 100, from, to)),
  );
  add("EQ bell cuts -12 dB at 1 kHz", Math.abs(cutDb + 12) < 1.2, `${cutDb.toFixed(2)} dB`);
  add("EQ leaves 100 Hz alone", Math.abs(lowDb) < 0.5, `${lowDb.toFixed(2)} dB at 100 Hz`);

  /* 16 — solo isolates one band of the multiband split */
  // band 2 spans 80–320 Hz, so 160 Hz sits in its middle, clear of both crossover
  // slopes (the crossover shape itself is check 5b); 300 Hz would be only 20 Hz
  // from the 320 Hz split and read the LR4 knee rather than the band
  const soloBand = baseParams({ mbOn: true, solo: 1 });
  const fullBand = baseParams({ mbOn: true });
  const rSoloLow = await render(soloBand, tone(160, 0.4));
  const rSoloHi = await render(soloBand, tone(5000, 0.4));
  const rFullLow = await render(fullBand, tone(160, 0.4));
  const rFullHi = await render(fullBand, tone(5000, 0.4));
  track(rSoloLow.buf); track(rSoloHi.buf); track(rFullLow.buf); track(rFullHi.buf);
  const soloLowDb = 20 * Math.log10(
    Math.max(1e-9, ampAt(rSoloLow.buf, 160, from, to)) /
    Math.max(1e-9, ampAt(rFullLow.buf, 160, from, to)),
  );
  const soloHiDb = 20 * Math.log10(
    Math.max(1e-9, ampAt(rSoloHi.buf, 5000, from, to)) /
    Math.max(1e-9, ampAt(rFullHi.buf, 5000, from, to)),
  );
  add("solo passes its own band", Math.abs(soloLowDb) < 0.8, `${soloLowDb.toFixed(2)} dB at 160 Hz`);
  add("solo blocks the other bands", soloHiDb < -20, `${soloHiDb.toFixed(1)} dB at 5 kHz`);

  /* 17 — formant control moves the spectral envelope independently */
  const vow = vowel(120, 700);
  const rF0 = await render(baseParams({ formantOn: true, formantSemis: 0 }), vow);
  const rFUp = await render(baseParams({ formantOn: true, formantSemis: 12 }), vow);
  const rFDn = await render(baseParams({ formantOn: true, formantSemis: -12 }), vow);
  track(rF0.buf); track(rFUp.buf); track(rFDn.buf);
  const peak0 = spectralPeak(rF0.buf, from, to, 300, 2200, 20);
  const peakUp = spectralPeak(rFUp.buf, from, to, 400, 2600, 20);
  const peakDn = spectralPeak(rFDn.buf, from, to, 180, 1400, 20);
  add("formant 0 st keeps the 700 Hz peak", Math.abs(peak0 - 700) < 130, `${Math.round(peak0)} Hz`);
  add("formant +12 st pushes the peak up", peakUp > peak0 + 400, `${Math.round(peak0)} → ${Math.round(peakUp)} Hz`);
  add("formant -12 st pulls the peak down", peakDn < peak0 - 200, `${Math.round(peak0)} → ${Math.round(peakDn)} Hz`);

  /* 18 — the formant stage must not disturb tuning */
  const rFormSnap = await render(baseParams({ pitchOn: true, formantOn: true }), tone(452, 0.35));
  track(rFormSnap.buf);
  const fFormSnap = f0At(rFormSnap.buf, from, to, 380, 520);
  add(
    "tuning still lands on A4 with formants on",
    Math.abs(fFormSnap - 440) / 440 < 0.02,
    `output f0 ${fFormSnap.toFixed(1)} Hz`,
  );

  /* 13 — stability */
  add("no NaN / runaway output in any render", allFinite.v, "peak limit 1.5 FS");

  return results;
}
