/* ============================================================================
   Renders the browser chain headlessly, so its output can be compared with the
   plug-in's sample for sample.

   The AudioWorklet script is a plain script with no imports, so it runs in
   JavaScriptCore's shell with three shims in place of the worklet globals. The
   input is generated here and written out as text; the C++ test reads that same
   file, so both chains see identical samples rather than two attempts at the
   same waveform.

   Usage:  see native/Tests/render_compare.sh, which loads this script from the
           repo root. jsc's shell has no argv, so the run arrives in globals:
           __OUT__ (required), __PROFILE__, or __PRESET__+__RATE__+__OS__ with
           __CASES__ naming the file render_compare --write-cases wrote.
   Writes: <out-dir>/input.txt, <out-dir>/web.txt       (one "L R" pair per line)
   ========================================================================== */

const OUT_DIR = typeof globalThis.__OUT__ === "string" ? globalThis.__OUT__ : "/tmp/vx-render";
// the rate is part of the configuration, not of the comparison: the factory
// program cases render the same rates as the golden audio half
const SR = Number.isFinite(globalThis.__RATE__) ? globalThis.__RATE__ : 48000;
const BLOCK = 128;

globalThis.sampleRate = SR;
globalThis.currentFrame = 0;
let Registered = null;
globalThis.registerProcessor = (name, cls) => { Registered = cls; };
globalThis.AudioWorkletProcessor = class {
  constructor() { this.port = { postMessage() {}, onmessage: null }; }
};

load("src/dsp/chain-worklet.js");
if (!Registered) throw new Error("the worklet never called registerProcessor");

/* A sung vowel: 220 Hz with a 5.5 Hz vibrato, three harmonics, a noise floor
   from an integer LCG, and short fades so the chain does not start on a step.
   A pitched, dynamic signal is what exercises the detector, the shifter, the
   de-esser and the compressor at once. */
function makeInput() {
  const l = new Float32Array(FRAMES);
  const r = new Float32Array(FRAMES);
  let phase = 0;
  let seed = 12345;
  for (let n = 0; n < FRAMES; n++) {
    const f0 = 220 * (1 + 0.012 * Math.sin((2 * Math.PI * 5.5 * n) / SR));
    phase += (2 * Math.PI * f0) / SR;
    let v = 0.22 * Math.sin(phase)
          + 0.08 * Math.sin(2 * phase)
          + 0.04 * Math.sin(3 * phase)
          + 0.02 * Math.sin(4 * phase);
    seed = (Math.imul(seed, 1103515245) + 12345) & 0x7fffffff;
    v += (seed / 0x3fffffff - 1) * 0.004;
    const env = Math.min(1, n / (0.05 * SR)) * Math.min(1, (FRAMES - 1 - n) / (0.05 * SR));
    l[n] = v * env;
    r[n] = v * env * 0.98;
  }
  return [l, r];
}

/* Diagnostic profiles, so a mismatch can be traced to a stage: "bypass" is the
   dry path alone, "nopitch" drops the shifter, "bare" leaves trims and limiter.
   The C++ side reads the same profile name; a name neither knows fails rather
   than comparing the panel's defaults against themselves. */
const PROFILE = typeof globalThis.__PROFILE__ === "string" ? globalThis.__PROFILE__ : "default";
const PROFILES = {
  bypass: { bypass: true },
  nopitch: { pitchOn: false },
  noformant: { formantOn: false },
  nostrength: { strength: 0 },
  nobands: { pitchOn: false, bands: [{ on: false }, { on: false }, { on: false },
    { on: false }, { on: false }, { on: false }] },
  nomb: { pitchOn: false, mbOn: false },
  bare: { pitchOn: false, deessOn: false, mbOn: false },
};

/* A factory program is not transcribed here: render_compare.cpp writes the
   programs from FactoryPresets.h in this processor's parameter shape, along with
   the render length the golden audio half uses, so the web render of "Lead
   Vocal" is the same program over the same signal. */
const PRESET = typeof globalThis.__PRESET__ === "string" ? globalThis.__PRESET__ : "";
const CASES_FILE = typeof globalThis.__CASES__ === "string" ? globalThis.__CASES__ : "";
const OS = Number.isFinite(globalThis.__OS__) ? globalThis.__OS__ : 2;

let OVERRIDES = PROFILE === "default" ? {} : PROFILES[PROFILE];
let seconds = 2.0;                     // the diagnostic profiles' length
if (PRESET) {
  const cases = JSON.parse(readFile(CASES_FILE));
  const program = cases.programs[PRESET];
  if (!program) throw new Error("no factory program named " + PRESET + " in " + CASES_FILE);
  OVERRIDES = { ...program, oversample: OS };
  seconds = cases.seconds;
}
if (!OVERRIDES) throw new Error("no diagnostic profile named " + PROFILE);

const FRAMES = Math.round(SR * seconds);
const [inL, inR] = makeInput();
const outL = new Float32Array(FRAMES);
const outR = new Float32Array(FRAMES);

const proc = new Registered({ processorOptions: { params: OVERRIDES } });
for (let start = 0; start < FRAMES; start += BLOCK) {
  // a rate can leave a partial quantum at the end (44.1 kHz over 0.4 s), and a
  // subarray past the end throws
  const n = Math.min(BLOCK, FRAMES - start);
  const il = inL.subarray(start, start + n);
  const ir = inR.subarray(start, start + n);
  const ol = new Float32Array(n);
  const or = new Float32Array(n);
  proc.process([[il, ir]], [[ol, or]]);
  outL.set(ol, start);
  outR.set(or, start);
}

function writeStereo(name, a, b) {
  let text = "";
  for (let n = 0; n < FRAMES; n++) {
    text += a[n].toPrecision(9) + " " + b[n].toPrecision(9) + "\n";
  }
  writeFile(OUT_DIR + "/" + name, text);
}

writeStereo("input.txt", inL, inR);
writeStereo("web.txt", outL, outR);

let peak = 0;
for (let n = 0; n < FRAMES; n++) peak = Math.max(peak, Math.abs(outL[n]), Math.abs(outR[n]));
const label = PRESET ? PRESET + " @" + SR + " Hz, " + OS + "x" : PROFILE;
print("web chain: " + label + ", " + FRAMES + " frames @ " + SR + " Hz, peak " + peak.toFixed(4));
