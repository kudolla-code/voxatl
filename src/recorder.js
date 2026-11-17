/* Capture the processed output to a WAV take.

   The tap sits on the analyser node — after the whole chain, before the monitor
   gain — so the recording is the processed vocal at unity, not whatever the
   monitor knob happens to be. PCM is gathered in Float32 chunks and encoded to
   16-bit mono WAV on stop, which keeps the file openable anywhere. */

export function encodeWav(chunks, sampleRate) {
  let samples = 0;
  for (const c of chunks) samples += c.length;
  const buffer = new ArrayBuffer(44 + samples * 2);
  const view = new DataView(buffer);
  const str = (off, s) => {
    for (let i = 0; i < s.length; i++) view.setUint8(off + i, s.charCodeAt(i));
  };

  str(0, "RIFF");
  view.setUint32(4, 36 + samples * 2, true);
  str(8, "WAVE");
  str(12, "fmt ");
  view.setUint32(16, 16, true);          // PCM chunk size
  view.setUint16(20, 1, true);           // PCM
  view.setUint16(22, 1, true);           // mono
  view.setUint32(24, sampleRate, true);
  view.setUint32(28, sampleRate * 2, true); // byte rate
  view.setUint16(32, 2, true);           // block align
  view.setUint16(34, 16, true);          // bits per sample
  str(36, "data");
  view.setUint32(40, samples * 2, true);

  let off = 44;
  for (const c of chunks) {
    for (let i = 0; i < c.length; i++) {
      const s = c[i] < -1 ? -1 : c[i] > 1 ? 1 : c[i];
      view.setInt16(off, s < 0 ? s * 0x8000 : s * 0x7fff, true);
      off += 2;
    }
  }
  return new Blob([view], { type: "audio/wav" });
}

const WORKLET_URL = new URL("./dsp/recorder-worklet.js", import.meta.url).href;

export class Recorder {
  constructor(maxSeconds = 300) {
    this.maxSeconds = maxSeconds;
    this.chunks = [];
    this.samples = 0;
    this.active = false;
    this.sr = 48000;
    this.node = null;
    this._done = null;
  }

  get seconds() {
    return this.samples / this.sr;
  }

  async start(ctx, source) {
    if (this.active || !ctx || !source) return false;
    await ctx.audioWorklet.addModule(WORKLET_URL);
    this.sr = ctx.sampleRate;
    this.chunks = [];
    this.samples = 0;
    const node = new AudioWorkletNode(ctx, "take-recorder", {
      numberOfInputs: 1,
      numberOfOutputs: 1,
      outputChannelCount: [1],
    });
    node.port.onmessage = (e) => {
      const d = e.data;
      if (!d) return;
      if (d.type === "chunk") {
        if (this.samples >= this.maxSeconds * this.sr) return;
        this.chunks.push(d.data);
        this.samples += d.data.length;
      } else if (d.type === "done" && this._done) {
        this._done();
      }
    };
    // the node's output is silence (never written), but connecting it keeps the
    // graph pulling it — an output-less worklet can be pruned by the engine
    source.connect(node);
    node.connect(ctx.destination);
    this.node = node;
    this.active = true;
    return true;
  }

  async stop() {
    if (!this.active) return;
    this.active = false;
    const node = this.node;
    this.node = null;
    if (node) {
      const finished = new Promise((resolve) => { this._done = resolve; });
      try { node.port.postMessage({ type: "stop" }); } catch { /* gone */ }
      await Promise.race([finished, new Promise((r) => setTimeout(r, 200))]);
      this._done = null;
      try { node.port.onmessage = null; node.disconnect(); } catch { /* gone */ }
    }
  }

  toWav() {
    return encodeWav(this.chunks, this.sr);
  }

  clear() {
    this.chunks = [];
    this.samples = 0;
  }
}
