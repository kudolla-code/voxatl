/* Key / scale helpers: pitch-class masks and Krumhansl-Schmuckler key finding. */

export const NOTE_NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];

export const SCALES = {
  chromatic: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11],
  major: [0, 2, 4, 5, 7, 9, 11],
  minor: [0, 2, 3, 5, 7, 8, 10],
  "harmonic minor": [0, 2, 3, 5, 7, 8, 11],
  dorian: [0, 2, 3, 5, 7, 9, 10],
  mixolydian: [0, 2, 4, 5, 7, 9, 10],
  "penta major": [0, 2, 4, 7, 9],
  "penta minor": [0, 3, 5, 7, 10],
};

export function scaleMask(root, scale) {
  const steps = SCALES[scale] || SCALES.major;
  const mask = new Array(12).fill(0);
  for (const s of steps) mask[(root + s) % 12] = 1;
  return mask;
}

const MAJOR_PROFILE = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88];
const MINOR_PROFILE = [6.33, 2.68, 3.52, 5.38, 2.6, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17];

function correlate(chroma, profile) {
  const n = 12;
  let mc = 0, mp = 0;
  for (let i = 0; i < n; i++) { mc += chroma[i]; mp += profile[i]; }
  mc /= n; mp /= n;
  let num = 0, dc = 0, dp = 0;
  for (let i = 0; i < n; i++) {
    const a = chroma[i] - mc, b = profile[i] - mp;
    num += a * b; dc += a * a; dp += b * b;
  }
  if (dc <= 1e-12 || dp <= 1e-12) return 0;
  return num / Math.sqrt(dc * dp);
}

/** Estimate key from a 12-bin chroma histogram. */
export function detectKey(chroma) {
  const cands = [];
  const total = chroma.reduce((a, b) => a + b, 0);
  if (total < 1e-6) return { root: 0, mode: "major", score: 0, candidates: [] };

  for (let root = 0; root < 12; root++) {
    const rotated = Array.from({ length: 12 }, (_, i) => chroma[(root + i) % 12]);
    cands.push({ root, mode: "major", score: correlate(rotated, MAJOR_PROFILE) });
    cands.push({ root, mode: "minor", score: correlate(rotated, MINOR_PROFILE) });
  }
  cands.sort((a, b) => b.score - a.score);
  const best = cands[0];
  return {
    root: best.root,
    mode: best.mode,
    score: best.score,
    candidates: cands.slice(0, 3).map((c) => ({
      label: `${NOTE_NAMES[c.root]} ${c.mode === "major" ? "MAJ" : "MIN"}`,
      score: c.score,
    })),
  };
}

export function midiToNote(midi) {
  if (!Number.isFinite(midi)) return "—";
  const m = Math.round(midi);
  return `${NOTE_NAMES[((m % 12) + 12) % 12]}${Math.floor(m / 12) - 1}`;
}
