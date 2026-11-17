/* Capture sink: accumulates the processed signal and posts it to the main
   thread in 8192-sample chunks (transferred, not copied twice). A "stop"
   message flushes the partial buffer and answers with "done", so a take ends
   on the exact sample rather than up to 8192 samples early. */

class TakeRecorder extends AudioWorkletProcessor {
  constructor() {
    super();
    this.buf = new Float32Array(8192);
    this.fill = 0;
    this.running = true;
    this.port.onmessage = (e) => {
      if (e.data && e.data.type === "stop") {
        this.flush();
        this.running = false;
        this.port.postMessage({ type: "done", samples: this.fill });
      }
    };
  }

  flush() {
    if (this.fill === 0) return;
    const chunk = this.buf.slice(0, this.fill);
    this.port.postMessage({ type: "chunk", data: chunk }, [chunk.buffer]);
    this.fill = 0;
  }

  process(inputs) {
    if (!this.running) return true;
    const ch = inputs[0] && inputs[0][0];
    if (ch) {
      let i = 0;
      while (i < ch.length) {
        const n = Math.min(ch.length - i, this.buf.length - this.fill);
        this.buf.set(ch.subarray(i, i + n), this.fill);
        this.fill += n;
        i += n;
        if (this.fill === this.buf.length) this.flush();
      }
    }
    return true;
  }
}

registerProcessor("take-recorder", TakeRecorder);
