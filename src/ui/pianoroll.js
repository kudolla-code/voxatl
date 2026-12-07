/* Piano roll with a horizontal keyboard along the bottom (Melodyne-style):
   pitch runs vertically, time runs left to right, and the keys read left→right
       as a real piano. Gold keys = notes in the chosen key/scale, blue = outside it,
    ember tick = the key's tonic, white outline = the note being sung, ember
    outline = the note it is being tuned to, and a white→ember arc joins the two
    whenever they are different keys. */

const BLACK = new Set([1, 3, 6, 8, 10]);
const NOTE = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];
// the keyboard is a real 88-key piano, not the current lane range stretched
// across the strip: a narrow take would otherwise make every white key huge
const KEY_LOW = 21;   // A0
const KEY_HIGH = 108; // C8

const pcOf = (m) => ((m % 12) + 12) % 12;

/* In-key gold, one shade per tonic. The three stops get a hue offset taken
   from the key's position on the circle of fifths — C stays exactly the gold
   the rack has always used, closely related keys sit close together, and all
   twelve are distinct — so the keyboard (and the legend, which paints from
   these same stops) shows the key you are in. */
const GOLD_NATURAL = [[47.5, 88, 55], [46, 100, 62], [48.5, 99, 77]];
const GOLD_STEP = 1.6; // hue degrees per fifth, so gold stays gold
const hslToRgb = (h, s, l) => {
  const c = (1 - Math.abs((2 * l) / 100 - 1)) * (s / 100);
  const hp = ((((h % 360) + 360) % 360) / 60);
  const x = c * (1 - Math.abs((hp % 2) - 1));
  const [r, g, b] = hp < 1 ? [c, x, 0] : hp < 2 ? [x, c, 0] : hp < 3 ? [0, c, x]
    : hp < 4 ? [0, x, c] : hp < 5 ? [x, 0, c] : [c, 0, x];
  const m = l / 100 - c / 2;
  return [r, g, b].map((v) => Math.round((v + m) * 255));
};
// #ff8a4a in HSL: the strip's ember, for the target trace, its key and the
// connector. It turns the opposite way to the gold, so however far a key walks
// the hue circle the two traces keep — and widen — their distance apart.
const EMBER = [21.2, 100, 64.5];
// the closest the two traces' hues may ever sit: below this the gold and the
// ember read as the same orange rather than as two sides of a correction
const EMBER_MIN_GAP = 23; // degrees, with a little room over the 8-bit rounding of the result
const goldStops = (root) => {
  const fifths = (root * 7) % 12; // C 0, G 1, D 2 … F 11
  const shift = (fifths <= 5 ? fifths : fifths - 12) * GOLD_STEP;
  const mk = (stops) => stops.map(([h, s, l]) => `hsl(${(h + shift).toFixed(1)} ${s}% ${l}%)`);
  // the middle stop is the shade the keyboard reads as "gold", so the lanes
  // and the tonic grid line are painted from that same colour
  const mid = GOLD_NATURAL[1];
  const goldHue = mid[0] + shift;
  // the ember counter-rotates — but never far enough to meet the gold: on the
  // flat side of the circle a full counter-rotation would walk the ember up to
  // the gold's own orange (F# put them 5.7° apart), so the ember is held at a
  // fixed minimum hue distance and simply goes redder instead
  const emberHue = Math.min(EMBER[0] - shift, goldHue - EMBER_MIN_GAP);
  return {
    nat: mk(GOLD_NATURAL),
    tint: hslToRgb(goldHue, mid[1], mid[2]),
    ember: hslToRgb(emberHue, EMBER[1], EMBER[2]),
  };
};

const goldCss = (c, a = 1) => `rgba(${c[0]}, ${c[1]}, ${c[2]}, ${a})`;
/* the key's gold lifted toward cream: the highlight that has to stay legible
   over the dark lanes without becoming a white line of its own */
const paleOf = (c, k) => [
  Math.round(c[0] + (255 - c[0]) * k),
  Math.round(c[1] + (250 - c[1]) * k),
  Math.round(c[2] + (234 - c[2]) * k),
];

function roundRect(ctx, x, y, w, h, r) {
  const rr = Math.min(r, h / 2, w / 2);
  ctx.beginPath();
  ctx.moveTo(x + rr, y);
  ctx.arcTo(x + w, y, x + w, y + h, rr);
  ctx.arcTo(x + w, y + h, x, y + h, rr);
  ctx.arcTo(x, y + h, x, y, rr);
  ctx.arcTo(x, y, x + w, y, rr);
  ctx.closePath();
}

export class PianoRoll {
  constructor(canvas, opts = {}) {
    this.canvas = canvas;
    this.ctx = canvas.getContext("2d");
    this.low = opts.lowMidi ?? 41; // F2
    this.high = opts.highMidi ?? 79; // G5
    this.windowMs = opts.windowMs ?? 8000;
    this.mask = new Array(12).fill(1);
    this.showMask = true; // paint the in-key highlight (keys, lanes, tonic row)
    this.root = 0;
    this.gold = goldStops(0);
    this.live = null;
    this.hist = [];
    this.held = null;      // last locked note, kept for a short while
    this.peak = 0;         // input level, so silence can clear the highlight
    this.lastPush = 0;
    this.flashT = 0;       // lock flash timestamp
    this.flashA = 0;       // its eased strength, so the bloom fades instead of cutting
    this.flashAt = 0;
    this.flashNote = null;
    this.flashJump = null; // interval (semitones) that triggered the flash
    this.lastLock = null;  // { note, cents, jump } of the most recent lock
    // flash debounce: vibrato sitting on a note boundary dithers the target
    // between two keys every few tens of ms, which would re-fire the flash (and
    // spam the lock log) indefinitely. A new note only flashes once it has held
    // for flashSettle — longer than a vibrato half-cycle, short enough to feel
    // immediate — so a boundary wobble never gets a flash of its own.
    this.flashSettle = 110; // ms a new target must survive before it flashes
    this.pendingFlash = null; // { note, t, cents } candidate awaiting settle
    // big-miss breathing on the halo: out at WARN_ON, back in at WARN_OFF, so a
    // correction parked on the line cannot chatter the pulse on and off
    this.WARN_ON = 35;   // cents
    this.WARN_OFF = 26;  // cents
    this.WARN_DEPTH = 0.15;     // swing at the warn edge
    this.WARN_DEPTH_MAX = 0.3;  // swing half a semitone out
    this.WARN_FULL = 50;        // cents where urgency tops out
    this.WARN_HZ = 0.0105; // rad/ms ≈ 1.7 Hz at the warn edge
    this.WARN_HZ_SLOW = 0.0075; // rad/ms ≈ 1.2 Hz once the miss is half a semitone
    this.warnPhase = 0; // accumulated, so a changing rate never jumps the phase
    this.warnLast = 0;
    this.warnRateK = 0; // the rate's own urgency, which lags the miss
    this.warnRateAt = 0;
    this.heatK = 0; // the halo's warmth, on the same follower
    this.heatAt = 0;
    this.glowK = 0; // and its brightness
    this.glowAt = 0;
    this.crestWarm = 0; // how far a crest would carry the ink toward deep ember
    this.warnOn = false;
    // tune-in: inside a couple of cents the note is in tune and the halo goes
    // quiet, so a note you have actually hit is not left with a permanent
    // smudge; it eases back over the next few cents rather than switching at a
    // line, which would strobe while the voice sits on the threshold
    this.TUNE_CENTS = 2.5;
    this.TUNE_RAMP = 4;
    // the tracking-loss veil eases in and out instead of snapping: it goes up
    // faster than it comes down, because losing the pitch is the thing worth
    // noticing and getting it back should feel like relief. State lives here so
    // a dropout that flickers at telemetry rate still reads as one fade.
    this.veil = 0;        // 0..1, what is actually painted
    this.veilAt = 0;      // last frame time, for the ramp
    this.VEIL_IN = 200;   // ms to full veil
    this.VEIL_OUT = 420;  // ms to clear
    this.reduceMotion = !!(window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches);
    // LEARN leaves its working visible for a moment: the notes the drops actually
    // landed on, and the two edges it set from them
    this.learnMark = null;
    this.learnAt = 0;
    this.LEARN_HOLD = 3200; // ms at full strength
    this.LEARN_FADE = 900;  // ms to clear
    // a long look at the drop bars: while the pointer is over the overlay it
    // stays at full strength instead of running its hold out
    this.learnRect = null;
    this.learnHover = false;
    this.learnA = 0; // the overlay's eased strength, so it settles rather than snaps
    this.learnAAt = 0;
    this.w = 0;
    this.h = 0;
    this.running = false;
    this.legendHits = [];
    // the strip is a flex item sized by the rack around it, and the panel header
    // and fonts only settle after this runs — so the constructor's measure is
    // often a couple of pixels stale. Measure again as the layout lands, and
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
    // the legend lives inside the canvas, so hovering it means hit-testing and
    // putting the explanation on the canvas title (a native tooltip)
    this.canvas.addEventListener("mousemove", (e) => {
      const box = this.canvas.getBoundingClientRect();
      const x = e.clientX - box.left;
      const y = e.clientY - box.top;
      const hit = this.legendHits.find((h) => x >= h.x && x <= h.x + h.w && y >= h.y && y <= h.y + h.h);
      // holding the LEARN overlay open: same idea, its own rect
      const lr = this.learnRect;
      const overLearn = !!(this.learnMark && lr
        && x >= lr.x && x <= lr.x + lr.w && y >= lr.y && y <= lr.y + lr.h);
      this.learnHover = overLearn;
      if (overLearn) this.learnAt = performance.now();
      const next = hit ? hit.title
        : overLearn ? "what LEARN read: one bar per note the drops landed on, length by count — move away and it fades"
        : "";
      if (this.canvas.title !== next) this.canvas.title = next;
      this.canvas.style.cursor = hit ? "help" : "";
    });
    this.canvas.addEventListener("mouseleave", () => {
      this.canvas.title = "";
      this.canvas.style.cursor = "";
      this.learnHover = false;
    });
  }

  /** scale highlight on/off: the mask still breaks exact tuner ties, this only
      hides the gold that marks the in-key notes */
  setMaskVisible(v) {
    this.showMask = !!v;
  }

  /** what the last LEARN read: [[midi, drops], …] plus the edges it chose */
  showLearned(mark) {
    this.learnMark = mark && mark.notes && mark.notes.length ? mark : null;
    this.learnAt = performance.now();
  }

  setScale(mask, root = 0) {
    this.mask = mask && mask.length === 12 ? mask : new Array(12).fill(1);
    this.root = ((root % 12) + 12) % 12;
    this.gold = goldStops(this.root);
  }

  push(d) {
    if (!d) return;
    const t = performance.now();
    this.peak = Number.isFinite(d.inPeak) ? d.inPeak : 0;
    this.lastPush = t;
    if (d.conf >= 0.5 && Number.isFinite(d.midi)) {
      this.live = { midi: d.midi, conf: d.conf, t, target: d.note };
      // a new locked note (not every vibrato wobble) fires the keyboard flash
      const prev = this.held && Number.isFinite(this.held.target)
        ? Math.round(this.held.target)
        : null;
      const changed = Number.isFinite(d.note)
        && (!this.held || Math.round(d.note) !== prev);
      this.held = { midi: d.midi, target: d.note, t };
      if (changed) {
        // don't flash yet: hold the candidate and see whether it survives
        this.pendingFlash = {
          note: Math.round(d.note),
          t,
          cents: Number.isFinite(d.midi) ? Math.round((d.midi - d.note) * 100) : 0,
        };
      }
      const p = this.pendingFlash;
      if (p && p.note === this.flashNote) {
        // back onto the note that is already lit: this is boundary wobble
        this.pendingFlash = null;
      } else if (p && t - p.t >= this.flashSettle) {
        this.pendingFlash = null;
        // how far the lock moved musically: drives the flash. The *size of the
        // correction* is the halo instead (see the sustained glow in draw()).
        this.flashJump = this.flashNote === null ? null : Math.abs(p.note - this.flashNote);
        this.flashT = t;
        this.flashNote = p.note;
        // what drove this flash, for comparing the two candidate drivers live:
        // cents = how far the voice was pulled, jump = how big the note move was
        this.lastLock = { note: p.note, cents: p.cents, jump: this.flashJump };
      }
    } else {
      this.pendingFlash = null; // lost the pitch: no candidate survives the gap
    }
    this.hist.push({ t, midi: d.midi, target: d.note, conf: d.conf });
    if (this.hist.length > 900) this.hist.splice(0, this.hist.length - 900);
  }

  /** Halo breathing for a wide miss: 1 while the correction is small, and a
      gentle ~1.7 Hz swell of the glow once it passes WARN_ON cents. It keeps
      going while the drift stays out there and stops at WARN_OFF, so a badly
      flat note keeps saying so while you look elsewhere. Reduced motion gets a
      steady lift instead of a pulse. */
  haloPulse(now, offCents) {
    if (this.warnOn) {
      if (offCents < this.WARN_OFF) {
        this.warnOn = false;
        this.warnRateK = 0; // nothing is breathing, so nothing to ease
      }
    } else if (offCents > this.WARN_ON) {
      this.warnOn = true;
    }
    // the breathing returns both its strength and where it is in the swell:
    // the halo reads the second to carry heat, not only brightness
    if (!this.warnOn) return { k: 1, swell: 0, hz: 0 };
    // urgency follows the size of the miss: a note 36 cents out breathes gently
    // and one half a semitone out breathes twice as deep, so the halo says how
    // bad it is as well as that it is bad
    const k = Math.max(0, Math.min(1, (offCents - this.WARN_ON) / (this.WARN_FULL - this.WARN_ON)));
    // a steady lift under reduced motion: no swell, so no heat it would carry,
    // and nothing to ease either — the lift only changes when the miss does
    if (this.reduceMotion) return { k: 1 + this.WARN_DEPTH + (this.WARN_DEPTH_MAX - this.WARN_DEPTH) * k, swell: 0, hz: 0 };
    // a note that is nowhere near the target should read as settled, not as a
    // flutter: the breath eases from ~1.7 Hz at the edge to ~1.2 Hz at half a
    // semitone, so size buys patience as well as depth. The phase is accumulated
    // rather than computed from the clock, otherwise the rate change would jump
    // the wave whenever it crossed a threshold.
    // the rate has inertia, and lets go of a wide miss slowly: a note that pulls
    // back from half a semitone to the warn edge would otherwise snap the breath
    // from slow back to fast on the very frame the cents crossed — the one thing
    // that makes a settling note look like a twitch. A widening miss is answered
    // at once (150 ms — the breath should slow as the note goes out), while the
    // climb back to the fast flutter is eased over about half a second (520 ms).
    const dt = Math.min(64, Math.max(0, now - (this.warnRateAt || now)));
    this.warnRateAt = now;
    const tau = k > this.warnRateK ? 150 : 520;
    this.warnRateK += (k - this.warnRateK) * (1 - Math.exp(-dt / tau));
    const hz = this.WARN_HZ + (this.WARN_HZ_SLOW - this.WARN_HZ) * this.warnRateK;
    // the depth rides the same follower as the rate: a note that pulls back from
    // half a semitone would otherwise drop from a 30% swing to 15% on the very
    // frame the cents cross, so the breath would lose its size before it had
    // slowed. One inertia for both, which is also why the breath reads as one
    // thing settling rather than two things changing at once.
    const depth = this.WARN_DEPTH + (this.WARN_DEPTH_MAX - this.WARN_DEPTH) * this.warnRateK;
    if (!this.warnLast) this.warnLast = now;
    this.warnPhase += Math.min(64, now - this.warnLast) * hz;
    this.warnLast = now;
    const s = Math.sin(this.warnPhase);
    return { k: 1 + depth * s, swell: (s + 1) / 2, hz: +((hz * 1000) / (Math.PI * 2)).toFixed(2) };
  }

  /** The halo's colour heat, eased like its breathing: a miss that resolves back
      from half a semitone should lose its ember over about half a second rather
      than on the frame the cents cross, while a widening miss warms at once. */
  followGlow(now, target) {
    const dt = Math.min(64, Math.max(0, now - (this.glowAt || now)));
    this.glowAt = now;
    const tau = target > this.glowK ? 150 : 520;
    this.glowK += (target - this.glowK) * (1 - Math.exp(-dt / tau));
    return this.glowK;
  }

  /** The LEARN overlay's strength, eased the same way as everything else that
      appears and leaves on the strip: 150 ms arriving, 520 ms letting go, so the
      caption settles into place and its last light fades out instead of ending
      on the frame the fade timer runs out. */
  followLearn(now, target) {
    const dt = Math.min(64, Math.max(0, now - (this.learnAAt || now)));
    this.learnAAt = now;
    const tau = target > this.learnA ? 150 : 520;
    this.learnA += (target - this.learnA) * (1 - Math.exp(-dt / tau));
    return this.learnA;
  }

  /** The lock flash gets the same inertia as the halo's heat and glow: a new
      lock blooms over ~150 ms instead of popping to full strength on the frame
      it fires, and when the bloom is cut — by the next lock of a fast vibrato,
      or by its own 480 ms envelope running out — it lets go over ~520 ms rather
      than vanishing between one frame and the next. */
  followFlash(now, target) {
    const dt = Math.min(64, Math.max(0, now - (this.flashAt || now)));
    this.flashAt = now;
    const tau = target > this.flashA ? 150 : 520;
    this.flashA += (target - this.flashA) * (1 - Math.exp(-dt / tau));
    return this.flashA;
  }

  followHeat(now, target) {
    const dt = Math.min(64, Math.max(0, now - (this.heatAt || now)));
    this.heatAt = now;
    const tau = target > this.heatK ? 150 : 520;
    this.heatK += (target - this.heatK) * (1 - Math.exp(-dt / tau));
    return this.heatK;
  }

  /** "locked" while a pitch is tracked, "breathy" while a note is still shown
      but the input is unpitched or stale (the highlight is dimmed), "idle" when
      there is nothing to show. One rule, used by draw() and by the header. */
  phaseAt(now = performance.now()) {
    const pitched = !!this.live && now - this.live.t < 300;
    const held = this.held && now - this.held.t < 1400 && this.peak > 0.012;
    const midi = pitched ? this.live.midi : (held ? this.held.midi : null);
    if (midi === null || !Number.isFinite(midi)) return "idle";
    return pitched ? "locked" : "breathy";
  }

  reset() {
    this.veil = 0;
    this.veilAt = 0;
    this.hist.length = 0;
    this.live = null;
    this.held = null;
    this.peak = 0;
    this.flashT = 0;
    this.flashA = 0; // the bloom is cleared outright, not eased away by a reset
    this.flashAt = 0;
    this.flashNote = null;
    this.flashJump = null;
    this.lastLock = null;
    this.pendingFlash = null;
    this.warnOn = false;
  }

  resize() {
    const rect = this.canvas.getBoundingClientRect();
    // nothing to measure yet (hidden panel, pre-layout): keep the size we have
    // and let the observer call back once the canvas has a real box
    if (rect.width < 1 || rect.height < 1) return;
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    this.w = Math.max(240, Math.round(rect.width));
    this.h = Math.max(90, Math.round(rect.height));
    this.canvas.width = Math.round(this.w * dpr);
    this.canvas.height = Math.round(this.h * dpr);
    this.ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  }

  start() {
    if (this.running) return;
    this.running = true;
    const loop = () => {
      this.draw();
      requestAnimationFrame(loop);
    };
    requestAnimationFrame(loop);
  }

  draw() {
    const ctx = this.ctx;
    const w = this.w;
    const h = this.h;
    const rows = this.high - this.low + 1;
    const keysH = Math.round(Math.min(58, Math.max(40, h * 0.32)));
    const rollH = h - keysH - 3;
    const rowH = rollH / rows;
    const keysTop = rollH + 3;
    // the ember side of the strip: target trace, its key, the connector and the
    // halo's hot end, all from the key's own (counter-rotated) ember
    const em = this.gold.ember;
    const yFor = (m) => (this.high - m) * rowH;
    const now = performance.now();

    ctx.clearRect(0, 0, w, h);
    const bg = ctx.createLinearGradient(0, 0, 0, h);
    bg.addColorStop(0, "#04141f");
    bg.addColorStop(1, "#031019");
    ctx.fillStyle = bg;
    ctx.fillRect(0, 0, w, h);

    // lanes ---------------------------------------------------------------
    for (let m = this.high; m >= this.low; m--) {
      const y = yFor(m);
      const pc = pcOf(m);
      const inScale = this.showMask && this.mask[pc] > 0.5;
      // the scale mask's rows are painted from the key's own gold, so the lanes
      // and the keyboard below them are the same colour and the strip reads as
      // one key instead of a gold keyboard under a fixed-yellow grid
      const g = this.gold.tint;
      ctx.fillStyle = inScale ? `rgba(${g[0]}, ${g[1]}, ${g[2]}, 0.055)` : "rgba(58, 123, 245, 0.055)";
      ctx.fillRect(0, y, w, rowH);
      // the tonic row is the strip's spine: gold, with C kept as a softer tick
      // for finding your octaves when the key is not C
      ctx.fillStyle = this.showMask && pc === this.root
        ? `rgba(${g[0]}, ${g[1]}, ${g[2]}, 0.3)`
        : pc === 0 ? "rgba(120, 180, 210, 0.22)" : "rgba(28, 74, 102, 0.16)";
      ctx.fillRect(0, y + rowH - 1, w, 1);
    }

    // live input row ------------------------------------------------------
    const phase = this.phaseAt(now);
    const pitched = phase === "locked";
    const liveMidi = phase === "idle" ? null : (pitched ? this.live.midi : this.held.midi);
    const liveNote = liveMidi === null ? null : Math.round(liveMidi);
    // full strength while a pitch is locked, ghosted while the input is only
    // breathy / unpitched, gone once it is silent
    const dim = pitched ? 1 : (liveNote !== null ? 0.34 : 0);
    const src = pitched ? this.live : (liveNote !== null ? this.held : null);
    const tRaw = src && Number.isFinite(src.target) ? Math.round(src.target) : null;
    const targetNote = tRaw !== null && tRaw >= this.low && tRaw <= this.high ? tRaw : null;
    // the flash's envelope runs on the shared follower: 150 ms to bloom, 520 ms
    // to let go, so a vibrato stopping mid-flash does not cut the light off
    const flashRaw = this.flashT ? Math.max(0, 1 - (now - this.flashT) / 480) : 0;
    const flashA = this.reduceMotion ? flashRaw : this.followFlash(now, flashRaw);
    const flashNote = this.flashNote;
    // Lock strength: a semitone step is a soft bloom, a fifth a clear pulse,
    // an octave leap blazes. Full strength at an octave.
    const flashK = this.flashJump === null
      ? 0.6
      : Math.pow(Math.min(1, Math.abs(this.flashJump) / 12), 0.55);
    if (liveNote !== null && liveNote >= this.low && liveNote <= this.high && dim > 0.02) {
      ctx.save();
      ctx.globalAlpha = dim;
      const y = yFor(liveNote);
      // the row the voice is on glows in the key's gold, like the lane it sits on
      const kg = this.gold.tint;
      const glow = ctx.createLinearGradient(0, 0, w, 0);
      glow.addColorStop(0, goldCss(kg, 0.05));
      glow.addColorStop(0.6, goldCss(kg, 0.15));
      glow.addColorStop(1, goldCss(kg, 0.32));
      ctx.fillStyle = glow;
      ctx.fillRect(0, y, w, Math.max(1.5, rowH));
      ctx.fillStyle = goldCss(paleOf(kg, 0.62), 0.5);
      ctx.fillRect(0, y, w, 1);
      ctx.restore();
    }

    // pitch history -------------------------------------------------------
    const xFor = (t) => w - ((now - t) / this.windowMs) * w;

    ctx.save();
    ctx.beginPath();
    ctx.rect(0, 0, w, rollH);
    ctx.clip();

    ctx.lineWidth = 1;
    ctx.strokeStyle = goldCss(em, 0.6);
    ctx.beginPath();
    let pen = false;
    for (const p of this.hist) {
      if (p.conf < 0.5 || !Number.isFinite(p.target)) { pen = false; continue; }
      const x = xFor(p.t);
      const y = yFor(p.target) + rowH / 2;
      if (!pen) { ctx.moveTo(x, y); pen = true; } else ctx.lineTo(x, y);
    }
    ctx.stroke();

    ctx.lineWidth = 2;
    ctx.lineJoin = "round";
    ctx.lineCap = "round";
    // the sung trace and its bloom are painted from the key's own gold (C is the
    // plain gold, so nothing changes there; a key change recolours the trace)
    const gold = this.gold.tint;
    ctx.strokeStyle = goldCss(gold);
    ctx.shadowColor = goldCss(gold, 0.5);
    ctx.shadowBlur = 6;
    ctx.beginPath();
    pen = false;
    for (const p of this.hist) {
      if (p.conf < 0.5 || !Number.isFinite(p.midi)) { pen = false; continue; }
      const x = xFor(p.t);
      const y = yFor(p.midi) + rowH / 2;
      if (!pen) { ctx.moveTo(x, y); pen = true; } else ctx.lineTo(x, y);
    }
    ctx.stroke();
    ctx.shadowBlur = 0;
    ctx.restore();

    // playhead ------------------------------------------------------------
    const last = this.hist.length ? this.hist[this.hist.length - 1] : null;
    const live = last && last.conf >= 0.5 && now - last.t < 250;
    ctx.fillStyle = live ? goldCss(gold) : "rgba(90, 140, 170, 0.5)";
    ctx.fillRect(w - 1.5, 0, 1.5, rollH);
    if (live) {
      const y = yFor(last.midi) + rowH / 2;
      ctx.fillStyle = goldCss(paleOf(gold, 0.8));
      ctx.beginPath();
      ctx.arc(w - 4, y, 2.6, 0, Math.PI * 2);
      ctx.fill();
    }

    // note ruler ----------------------------------------------------------
    const gut = 36;
    const fade = ctx.createLinearGradient(0, 0, gut + 10, 0);
    fade.addColorStop(0, "rgba(3, 15, 23, 0.97)");
    fade.addColorStop(0.72, "rgba(3, 15, 23, 0.9)");
    fade.addColorStop(1, "rgba(3, 15, 23, 0)");
    ctx.fillStyle = fade;
    ctx.fillRect(0, 0, gut + 10, rollH);

    ctx.font = "8px ui-monospace, Menlo, monospace";
    ctx.textAlign = "right";
    ctx.textBaseline = "middle";
    for (let m = this.low; m <= this.high; m++) {
      const y = yFor(m) + rowH / 2;
      const isC = pcOf(m) === 0;
      ctx.fillStyle = isC ? "rgba(150, 200, 225, 0.8)" : "rgba(92, 143, 172, 0.45)";
      ctx.fillRect(gut - (isC ? 9 : 4), y - 0.5, isC ? 9 : 4, 1);
      if (isC) {
        ctx.fillStyle = "rgba(190, 228, 245, 0.98)";
        ctx.fillText(`${NOTE[0]}${Math.floor(m / 12) - 1}`, gut - 12, y);
      }
    }
    ctx.fillStyle = "rgba(30, 78, 106, 0.85)";
    ctx.fillRect(gut, 0, 1, rollH);

    // the sung note gets its exact name pinned on the ruler as the trace passes
    if (liveNote !== null && liveNote >= this.low && liveNote <= this.high) {
      const y = yFor(liveNote) + rowH / 2;
      const label = `${NOTE[pcOf(liveNote)]}${Math.floor(liveNote / 12) - 1}`;
      ctx.save();
      ctx.globalAlpha = dim;
      ctx.font = "8px ui-monospace, Menlo, monospace";
      const bw = ctx.measureText(label).width + 10;
      const bh = 11;
      // the ruler's tag is painted from the key's gold like the keys and lanes,
      // so the strip has no note label left in a fixed yellow
      const tint = this.gold.tint;
      roundRect(ctx, 2, y - bh / 2, bw, bh, 3);
      ctx.fillStyle = `rgba(${tint[0]}, ${tint[1]}, ${tint[2]}, 0.94)`;
      ctx.fill();
      ctx.restore();
      ctx.fillStyle = "rgba(6, 19, 27, 0.92)";
      ctx.textAlign = "left";
      ctx.fillText(label, 7, y + 0.5);
      // tick into the roll so the row is unmistakable
      ctx.save();
      ctx.globalAlpha = dim;
      ctx.fillStyle = `rgba(${tint[0]}, ${tint[1]}, ${tint[2]}, 0.7)`;
      ctx.fillRect(gut + 1, y - 0.5, 6, 1);
      ctx.restore();
    }
    ctx.textAlign = "left";
    ctx.textBaseline = "alphabetic";

    // horizontal keyboard -------------------------------------------------
    let naturals = 0;
    for (let m = KEY_LOW; m <= KEY_HIGH; m++) if (!BLACK.has(pcOf(m))) naturals++;
    const natW = w / naturals;
    const natX = new Map();
    let ax = 0;
    for (let m = KEY_LOW; m <= KEY_HIGH; m++) {
      if (BLACK.has(pcOf(m))) continue;
      natX.set(m, ax);
      ax += natW;
    }

    // in-key gold carries the tonic's hue, so it is rebuilt per key; the legend
    // below paints from the same stops instead of its own hard-coded gold
    const keyGrad = (gold, black, y0 = keysTop, y1 = h) => {
      const g = ctx.createLinearGradient(0, y0, 0, y1);
      if (black) {
        // accidentals are near-black with the key/scale colour only on the rim;
        // painting their whole face blue was what made the keyboard read as a
        // row of blocks instead of a piano
        g.addColorStop(0, gold ? "#3a2d0f" : "#132433");
        g.addColorStop(0.55, gold ? "#1b1407" : "#09141e");
        g.addColorStop(1, gold ? "#080502" : "#02070c");
      } else if (gold) {
        const st = this.gold.nat;
        g.addColorStop(0, st[0]);
        g.addColorStop(0.55, st[1]);
        g.addColorStop(1, st[2]);
      } else {
        g.addColorStop(0, "#24549b");
        g.addColorStop(0.55, "#2c62b8");
        g.addColorStop(1, "#5b93ea");
      }
      return g;
    };

    // top-rounded, square-fronted natural; a real white key is not a capsule
    const naturalKey = (x, y, w, h) => {
      const r = Math.min(2.2, w / 3);
      ctx.beginPath();
      ctx.moveTo(x + r, y);
      ctx.lineTo(x + w - r, y);
      ctx.quadraticCurveTo(x + w, y, x + w, y + r);
      ctx.lineTo(x + w, y + h);
      ctx.lineTo(x, y + h);
      ctx.lineTo(x, y + r);
      ctx.quadraticCurveTo(x, y, x + r, y);
      ctx.closePath();
    };

    // the accidental is slightly narrower at the front and rounded at the back
    const accidentalKey = (x, y, w, h) => {
      const r = Math.min(2.2, w / 3);
      ctx.beginPath();
      ctx.moveTo(x + r, y);
      ctx.lineTo(x + w - r, y);
      ctx.quadraticCurveTo(x + w, y, x + w, y + r);
      ctx.lineTo(x + w * 0.92, y + h);
      ctx.lineTo(x + w * 0.08, y + h);
      ctx.lineTo(x, y + r);
      ctx.quadraticCurveTo(x, y, x + r, y);
      ctx.closePath();
    };

    // naturals first
    for (const [m, x0] of natX) {
      const pc = pcOf(m);
      const gold = this.showMask && this.mask[pc] > 0.5;
      const isRoot = pc === this.root;
      const inRange = m >= this.low && m <= this.high;
      ctx.save();
      ctx.globalAlpha = inRange ? 1 : 0.48;
      ctx.fillStyle = keyGrad(gold, false);
      naturalKey(x0 + 0.7, keysTop, Math.max(1, natW - 1.4), keysH - 1);
      ctx.fill();
      // ivory rather than a solid paint chip: the key/scale colour still reads,
      // but the natural looks like a key you could play
      ctx.fillStyle = gold ? "rgba(255, 248, 228, 0.28)" : "rgba(225, 240, 255, 0.28)";
      naturalKey(x0 + 0.7, keysTop, Math.max(1, natW - 1.4), keysH - 1);
      ctx.fill();

      ctx.strokeStyle = "rgba(4, 18, 28, 0.55)";
      ctx.lineWidth = 1;
      ctx.stroke();

      // the lit back edge and the darker front lip give the key depth
      ctx.fillStyle = gold ? "rgba(255, 250, 232, 0.34)" : "rgba(228, 243, 255, 0.25)";
      ctx.fillRect(x0 + 1.7, keysTop + 1, Math.max(1, natW - 3.4), 1);
      ctx.fillStyle = "rgba(3, 12, 19, 0.24)";
      ctx.fillRect(x0 + 1.2, keysTop + keysH - 3, Math.max(1, natW - 2.4), 1);

      if (isRoot) {
        ctx.fillStyle = goldCss(em);
        ctx.fillRect(x0 + 2, h - 3, Math.max(2, natW - 4), 2.5);
      }
      if (pc === 0 && natW > 10) {
        ctx.font = `${natW > 18 ? 7.5 : 6.5}px ui-monospace, Menlo, monospace`;
        ctx.textAlign = "center";
        ctx.fillStyle = gold ? "rgba(6, 20, 28, 0.72)" : "rgba(215, 238, 250, 0.8)";
        ctx.fillText(`${NOTE[0]}${Math.floor(m / 12) - 1}`, x0 + natW / 2, h - 8);
        ctx.textAlign = "left";
      }
      ctx.restore();
    }

    // accidentals on top
    for (let m = KEY_LOW; m <= KEY_HIGH; m++) {
      const pc = pcOf(m);
      if (!BLACK.has(pc)) continue;
      const base = natX.get(m - 1);
      if (base === undefined) continue;
      const bw = natW * 0.58;
      const bx = base + natW - bw / 2;
      const gold = this.showMask && this.mask[pc] > 0.5;
      const inRange = m >= this.low && m <= this.high;
      const bh = keysH * 0.64;
      ctx.save();
      ctx.globalAlpha = inRange ? 1 : 0.48;
      // a little shadow on the neighbouring naturals sells the raised accidental
      ctx.fillStyle = "rgba(0, 0, 0, 0.28)";
      roundRect(ctx, bx + 1, keysTop + 1.5, bw, bh, 2.5);
      ctx.fill();
      ctx.fillStyle = keyGrad(gold, true);
      accidentalKey(bx, keysTop, bw, bh);
      ctx.fill();
      ctx.strokeStyle = gold ? "rgba(230, 194, 90, 0.8)" : "rgba(104, 155, 214, 0.78)";
      ctx.lineWidth = 0.8;
      ctx.stroke();
      ctx.fillStyle = "rgba(255, 255, 255, 0.14)";
      ctx.fillRect(bx + 2, keysTop + 1, Math.max(1, bw - 4), 1);
      if (pc === this.root) {
        ctx.fillStyle = goldCss(em);
        ctx.fillRect(bx + 2, keysTop + bh - 2.5, Math.max(2, bw - 4), 2);
      }
      ctx.restore();
    }

    // input / target / lock overlays, drawn last so an accidental key cannot
    // clip a natural's outline, and all at once alpha so they can be ghosted
    const markFor = (m) => {
      if (m === null || m < this.low || m > this.high) return null;
      const black = BLACK.has(pcOf(m));
      if (black) {
        const base = natX.get(m - 1);
        if (base === undefined) return null;
        const bw = natW * 0.58;
        return { x0: base + natW - bw / 2, w0: bw, h0: keysH * 0.64, black };
      }
      if (!natX.has(m)) return null;
      return { x0: natX.get(m), w0: Math.max(1, natW - 1.4), h0: keysH - 1, black };
    };

    // the connector's arrowhead is staged here and painted after the key
    // outlines, so the target key's ember border cannot sit over it
    let arrowTri = null;

    // sung → target connector: when the note being sung and the note the tuner
    // is pulling it to are different keys, a thin arc between them makes the
    // correction obvious at a glance (white at the sung end, ember at the target)
    if (dim > 0.02 && liveNote !== null && targetNote !== null && liveNote !== targetNote) {
      const a = markFor(liveNote);
      const b = markFor(targetNote);
      if (a && b) {
        const ax = a.x0 + a.w0 / 2;
        const ay = keysTop + a.h0 / 2;
        const bx = b.x0 + b.w0 / 2;
        const by = keysTop + b.h0 / 2;
        const grad = ctx.createLinearGradient(ax, ay, bx, by);
        grad.addColorStop(0, "rgba(255, 246, 201, 0.9)");
        grad.addColorStop(1, goldCss(em, 0.95));
        ctx.save();
        ctx.globalAlpha = dim * 0.85;
        ctx.strokeStyle = grad;
        ctx.lineWidth = 1.1;
        ctx.shadowColor = goldCss(em, 0.5);
        ctx.shadowBlur = 4;
        ctx.beginPath();
        ctx.moveTo(ax, ay);
        const midX = (ax + bx) / 2;
        ctx.bezierCurveTo(midX, ay, midX, by, bx, by);
        ctx.stroke();

        // arrowhead where the arc lands, aimed along its own approach, so the
        // end that is the target (and therefore which way to correct) is never
        // in doubt — the sung end stays plain
        const at = (t) => {
          const u = 1 - t;
          return {
            x: u * u * u * ax + 3 * u * u * t * midX + 3 * u * t * t * midX + t * t * t * bx,
            y: u * u * u * ay + 3 * u * u * t * ay + 3 * u * t * t * by + t * t * t * by,
          };
        };
        const near = at(0.88);
        const ang = Math.atan2(by - near.y, bx - near.x);
        // head size follows the span: a semitone keeps a small head so it cannot
        // swamp a short arc, an octave gets a bold one that reads across the keys
        const headK = Math.pow(Math.min(1, Math.abs(targetNote - liveNote) / 12), 0.6);
        const headLen = 5.4 + 5 * headK;
        const headHalf = 2.3 + 2.4 * headK;
        const ux = Math.cos(ang), uy = Math.sin(ang);
        arrowTri = [
          { x: bx, y: by },
          { x: bx - headLen * ux + headHalf * uy, y: by - headLen * uy - headHalf * ux },
          { x: bx - headLen * ux - headHalf * uy, y: by - headLen * uy + headHalf * ux },
        ];
        ctx.restore();
      }
    }

    // sustained lock strength: while a note is tracked the target key keeps a
    // faint halo sized by how far the voice sits from it in cents, so the
    // weight of the correction stays visible in the gap between lock flashes
    if (pitched && targetNote !== null && Number.isFinite(liveMidi)) {
      const tk = markFor(targetNote);
      const tgt = Number.isFinite(this.held.target) ? this.held.target : targetNote;
      const offCents = Math.abs(liveMidi - tgt) * 100;
      // log scale, normalised so 50 cents is full: a 5-cent drift already shows
      // a quarter of the halo while a wide miss saturates instead of ballooning
      const glowRaw = Math.min(1, Math.log1p(offCents / 6) / Math.log1p(50 / 6));
      const tuneIn = Math.max(0, Math.min(1, (offCents - this.TUNE_CENTS) / this.TUNE_RAMP));
      // the distance-driven brightness has the breathing's inertia, so a miss that
      // resolves fades its glow over about half a second instead of dropping it on
      // the frame the cents cross; the tune-in gate stays instantaneous and
      // multiplies after the follower, so coming into tune still shuts the halo
      // off at the line rather than leaving a fading smudge on a note that is hit
      const glowK = this.reduceMotion ? glowRaw : this.followGlow(now, glowRaw);
      const glow = glowK * tuneIn;
      if (tk && glow > 0.015) {
        // direction of the correction: warm above the note, cool below, mixed
        // from the neutral cream by how far off it is, so a vibrato that
        // crosses the note does not strobe between the two colours
        const dir = liveMidi - tgt;
        // the correction tag's own heat curve — 0 at the note, ember at half a
        // semitone — so the halo warms on the same ramp and a wide miss glows
        // the tag's ember instead of staying a mild amber or blue. Above the
        // note the halo takes the tag's ink outright; below it keeps the cool
        // blue and is warmed toward that same ember, so direction survives until
        // the miss is wide enough that "very wrong" is the whole message.
        // the heat has the breathing's inertia: resolving lets the ember go over
        // about half a second instead of dropping the tint on the frame the cents
        // cross, while a wider miss warms straight away. Reduced motion takes the
        // raw value, since there is no animation there to smooth.
        const heatRaw = Math.min(1, offCents / 50);
        const heat = this.reduceMotion ? heatRaw : this.followHeat(now, heatRaw);
        const hot = em;
        // cream → blue by 7.5 cents rather than 10: the old ramp was still a third
        // of the way from cream at 4 cents, and a third of the way from cream to
        // blue is a pale grey-blue haze that says nothing about direction. Reaching
        // the blue sooner keeps the fringe reading as cool, while the ramp itself
        // stays smooth so a vibrato crossing the note still fades instead of
        // switching (it cannot strobe).
        const mix = Math.min(1, offCents / 7.5);
        const warmInk = [255, 217, 176]; // the tag's resting cream ink
        // the cool side is a fixed blue, which is why it needs no clamp of its
        // own: the key gold only spans 36.5°–54.1° of hue, so measured over all
        // twelve keys the ink stays 127°–170° away from that key's gold and at
        // least ΔE 39 anywhere it is drawn. The ember, which does walk with the
        // key, is the side that had to be held back (23° / ΔE 41).
        const cool = [96, 152, 255];
        // below the note the last stretch of the way to ember is taken slightly
        // early: a straight ramp still held a fifth of its blue at 40 cents, so at
        // the widest misses the halo sat mauve against an ember that was nearly
        // there already. The lean is added only past 25 cents and grows to 15% of
        // the ramp at half a semitone, so nothing near the note moves and the two
        // sides still meet exactly at the ember. The breathing crest takes the
        // same lean, so a wide miss breathes its way to ember sooner as well as
        // resting hotter.
        const lean = 0.15 * Math.max(0, heat - 0.5) * 2;
        const heatInk = dir > 0 ? heat : Math.min(1, heat + lean);
        const rgb = (dir > 0 ? warmInk : [255, 246, 201]).map((c, i) => {
          const base = dir > 0 ? c : c + (cool[i] - c) * mix;
          return Math.round(base + (hot[i] - base) * heatInk);
        });
        // breathing that only kicks in for a wide miss, so the halo carries a
        // warning without stealing attention from a note that is nearly there
        const { k: pulse, swell } = this.haloPulse(now, offCents);
        // …and the swell carries heat with it: at its crest the ink is pushed
        // deeper into ember, so a very wide miss breathes warmer, not just
        // brighter, and settles back on the way down
        const deep = [255, 104, 44];
        // how warm the crest of this breath would be, 0–1, published for the
        // register breakdown: the halo shows one note at a time, so "how hot does
        // it breathe down low versus up top" has to be collected per register
        this.crestWarm = Math.min(1, 0.25 + 0.45 * heat + lean);
        const breath = swell * this.crestWarm;
        const ink = rgb.map((c, i) => Math.round(c + (deep[i] - c) * breath)).join(", ");
        ctx.save();
        ctx.globalAlpha = (0.22 + 0.5 * glow) * pulse * Math.max(0, 1 - flashA);
        ctx.fillStyle = `rgba(${ink}, ${Math.min(1, (0.05 + 0.13 * glow) * pulse).toFixed(3)})`;
        roundRect(ctx, tk.x0 - 1.5, keysTop - 1, tk.w0 + 3, Math.min(keysH + 1, tk.h0 + 2), 3);
        ctx.fill();
        ctx.strokeStyle = `rgba(${ink}, ${Math.min(1, (0.3 + 0.55 * glow) * pulse).toFixed(2)})`;
        ctx.lineWidth = 1.2;
        ctx.shadowColor = `rgba(${ink}, ${Math.min(1, (0.2 + 0.7 * glow) * pulse).toFixed(2)})`;
        ctx.shadowBlur = 5 + 16 * glow * pulse;
        roundRect(ctx, tk.x0 - 1.5, keysTop - 1, tk.w0 + 3, Math.min(keysH + 1, tk.h0 + 2), 3);
        ctx.stroke();
        ctx.restore();
      } else if (!this.reduceMotion) {
        // nothing is drawn, so nothing is warm or bright: the next halo starts
        // cool and faint, then warms and brightens into its miss
        this.crestWarm = 0;
        this.heatK = 0;
        this.heatAt = 0;
        this.glowK = 0;
        this.glowAt = 0;
      }
    }

    for (const m of [liveNote, targetNote]) {
      const k = markFor(m);
      if (!k || dim <= 0.02) continue;
      const pad = k.black ? 1.2 : 1.4;
      ctx.save();
      ctx.globalAlpha = dim;
      if (m === liveNote) {
        ctx.fillStyle = "rgba(255, 255, 255, 0.16)";
        roundRect(ctx, k.x0 + (k.black ? 0 : 0.7), keysTop, k.w0, k.h0, 2);
        ctx.fill();
        ctx.strokeStyle = "#fff6c9";
        ctx.lineWidth = 1.8;
        ctx.shadowColor = "rgba(255, 246, 201, 0.9)";
        ctx.shadowBlur = 8;
        roundRect(ctx, k.x0 + pad, keysTop + 1, Math.max(1, k.w0 - pad * 2), Math.max(1, k.h0 - pad), 2);
        ctx.stroke();
        ctx.shadowBlur = 0;
        if (!k.black && k.w0 > 34) {
          ctx.font = "9px ui-monospace, Menlo, monospace";
          ctx.textAlign = "center";
          ctx.fillStyle = "rgba(6, 20, 28, 0.85)";
          ctx.fillText(`${NOTE[pcOf(m)]}${Math.floor(m / 12) - 1}`, k.x0 + k.w0 / 2, keysTop + keysH * 0.55);
          ctx.textAlign = "left";
        }
      }
      if (m === targetNote) {
        ctx.strokeStyle = goldCss(em);
        ctx.lineWidth = 1.6;
        ctx.shadowColor = goldCss(em, 0.85);
        ctx.shadowBlur = 7;
        roundRect(ctx, k.x0 + pad + 1, keysTop + 2, Math.max(1, k.w0 - (pad + 1) * 2), Math.max(1, k.h0 - 4), 2);
        ctx.stroke();
        ctx.shadowBlur = 0;
        ctx.fillStyle = goldCss(em);
        ctx.fillRect(k.x0 + pad + 2, keysTop + 2, Math.max(2, k.w0 - (pad + 2) * 2), 2);
      }
      ctx.restore();
    }

    // arrowhead last of the key overlays: the ember head marks which end of the
    // connector is the target, and must stay above that key's own outline
    if (arrowTri) {
      ctx.save();
      ctx.globalAlpha = dim * 0.85;
      ctx.fillStyle = goldCss(em);
      ctx.shadowColor = goldCss(em, 0.55);
      ctx.shadowBlur = 4;
      ctx.beginPath();
      ctx.moveTo(arrowTri[0].x, arrowTri[0].y);
      ctx.lineTo(arrowTri[1].x, arrowTri[1].y);
      ctx.lineTo(arrowTri[2].x, arrowTri[2].y);
      ctx.closePath();
      ctx.fill();
      ctx.restore();
    }

    // caption for the correction, in one tag: the span in semitones and the
    // cents you are off, on the arc's midpoint. On the same key there is no
    // interval to name and no connector to sit on, so the tag rides the target
    // key and says the one thing left to do — the cents that land you on it
    if (dim > 0.02 && liveNote !== null && targetNote !== null && Number.isFinite(liveMidi)) {
      const tk = markFor(targetNote);
      if (tk) {
        const span = Math.abs(targetNote - liveNote);
        // cents are always the detune from the note the voice is nearest, so
        // the number stays inside ±50 cents even when the target is another note
        const cents = Math.round((liveMidi - liveNote) * 100);
        // type size follows what the tag is telling you: on a real interval that
        // is the span, on the same key it is the size of the correction — so a
        // note 50 cents out is set as large as an octave leap, not shrunk to the
        // smallest type because there was no interval to measure
        const sizeK = span === 0 ? Math.min(1, Math.abs(cents) / 50) : Math.min(1, span / 12);
        const fs = 7 + 3 * Math.pow(sizeK, 0.6);
        const boxH = fs + 4.5;
        // same key: the span is always 0, so drop it and lead with the
        // correction — signed the way you have to move, so a voice 20 c sharp
        // reads -20 c — which is the detune with its sign flipped
        const corr = Math.round((targetNote - liveMidi) * 100);
        const sgn = (n) => (n > 0 ? "+" : n < 0 ? "-" : "");
        const label = span === 0
          ? `${sgn(corr)}${Math.abs(corr)} c`
          : `${span} st \u00b7 ${sgn(cents)}${Math.abs(cents)} c`;
        ctx.save();
        ctx.globalAlpha = dim * 0.85;
        ctx.font = `${fs.toFixed(1)}px ui-monospace, Menlo, monospace`;
        ctx.textAlign = "center";
        ctx.textBaseline = "middle";
        const tw = ctx.measureText(label).width;
        const bxc = tk.x0 + tk.w0 / 2;
        let cx = bxc;
        // no arc: sit above the key so the key's own name stays readable
        let cy = Math.max(boxH / 2 + 2, keysTop - (boxH / 2 + 5));
        if (span > 0) {
          const a = markFor(liveNote);
          if (a) {
            const axc = a.x0 + a.w0 / 2;
            const arcMidY = (keysTop + a.h0 / 2 + keysTop + tk.h0 / 2) / 2;
            cx = (axc + bxc) / 2;
            // a short arc is narrower than this tag, so lift it clear rather
            // than hiding the connector under its own caption
            cy = Math.abs(bxc - axc) < tw + 12
              ? Math.max(boxH / 2 + 2, arcMidY - (boxH / 2 + 3))
              : arcMidY;
          }
        }
        // on the same key the tag heats up as the miss grows, on the very curve
        // the type uses — so a note half a semitone out is both bigger and
        // hotter, and the plate behind it warms with them. A real interval keeps
        // the neutral cream: there the span is already the message.
        const heat = span === 0 ? sizeK : 0;
        const lerp = (a, b) => Math.round(a + (b - a) * heat);
        ctx.fillStyle = `rgba(${lerp(4, 46)}, ${lerp(16, 20)}, ${lerp(24, 10)}, ${(0.82 + 0.06 * heat).toFixed(2)})`;
        roundRect(ctx, cx - tw / 2 - 3.5, cy - boxH / 2, tw + 7, boxH, 3);
        ctx.fill();
        ctx.strokeStyle = `rgba(255, ${lerp(178, em[1])}, ${lerp(106, em[2])}, ${(0.5 + 0.4 * heat).toFixed(2)})`;
        ctx.lineWidth = 0.8;
        ctx.stroke();
        ctx.fillStyle = `rgb(255, ${lerp(217, em[1])}, ${lerp(176, em[2])})`;
        ctx.fillText(label, cx, cy + 0.4);
        ctx.restore();
      }
    }

    // what LEARN read: one bar per note that dropped, its length the number of
    // drops, with the two edges it set drawn across them — so the strip shows
    // where the lesson came from instead of just jumping the splits
    if (this.learnMark) {
      if (this.learnHover) this.learnAt = now;
      const age = now - this.learnAt;
      // the envelope is still the hold and the fade, but its strength runs on the
      // shared follower: the caption arrives over ~150 ms and the last of it lets
      // go over ~520 ms, so a lesson never ends on the frame a timer runs out
      const env = this.reduceMotion ? 1 : age < this.LEARN_HOLD ? 1 : Math.max(0, 1 - (age - this.LEARN_HOLD) / this.LEARN_FADE);
      const alpha = this.reduceMotion
        ? (age > this.LEARN_HOLD + this.LEARN_FADE ? 0 : 1)
        : this.followLearn(now, env);
      // gone once the eased strength is, not once the timer says so — and never
      // on the way in, when the strength is still climbing from zero
      const gone = this.reduceMotion ? age > this.LEARN_HOLD + this.LEARN_FADE : age > this.LEARN_HOLD && this.learnA < 0.02;
      if (gone) {
        this.learnMark = null;
        this.learnRect = null;
      } else {
        const m = this.learnMark;
        const x0 = gut + 8;
        const maxLen = Math.min(118, w * 0.11);
        let maxC = 1;
        for (const p of m.notes) if (p[1] > maxC) maxC = p[1];
        const t = this.gold.tint;
        const name = (mm) => `${NOTE[pcOf(mm)]}${Math.floor(mm / 12) - 1}`;
        const mix = (a, b, k) => Math.round(a + (b - a) * k);
        ctx.save();
        ctx.globalAlpha = Math.max(0, alpha) * 0.92;
        ctx.font = "7px ui-monospace, Menlo, monospace";
        ctx.textBaseline = "middle";
        ctx.textAlign = "left";
        // the plate keeps the bars readable over whatever the trace is doing
        ctx.fillStyle = "rgba(3, 15, 23, 0.82)";
        const top = yFor(m.notes[m.notes.length - 1][0]) - rowH;
        const bot = yFor(m.notes[0][0]) + rowH * 2;
        // a floor on the plate's height keeps a one-note cluster readable and
        // gives the pointer something to aim at when it wants to hold it open
        const plateY = Math.max(1, top);
        const plateH = Math.max(22, Math.min(rollH - 2, bot) - plateY);
        roundRect(ctx, x0 - 4, plateY, maxLen + 46, plateH, 3);
        ctx.fill();
        this.learnRect = { x: x0 - 8, y: plateY - 6, w: maxLen + 54, h: plateH + 12 };
        ctx.fillStyle = `rgba(${t[0]}, ${t[1]}, ${t[2]}, 0.9)`;
        ctx.fillText(`LEARNED FROM ${m.total} DROP${m.total === 1 ? "" : "S"}`, x0, Math.max(8, top) + 6);
        for (const [mm, c] of m.notes) {
          const y = yFor(mm) + rowH / 2;
          const len = Math.max(3, (c / maxC) * maxLen);
          ctx.globalAlpha = Math.max(0, alpha) * (0.28 + 0.62 * (c / maxC));
          ctx.fillStyle = `rgb(255, ${mix(150, 96, c / maxC)}, ${mix(88, 74, c / maxC)})`;
          ctx.fillRect(x0, y - Math.max(1, rowH * 0.3), len, Math.max(2, rowH * 0.6));
        }
        for (const edge of [m.lo, m.hi]) {
          const y = yFor(edge) + rowH / 2;
          ctx.globalAlpha = Math.max(0, alpha) * 0.95;
          ctx.fillStyle = `rgba(${t[0]}, ${t[1]}, ${t[2]}, 0.9)`;
          ctx.fillRect(x0 - 2, y - 0.5, maxLen + 8, 1);
          ctx.fillText(name(edge), x0 + maxLen + 10, y);
        }
        ctx.restore();
      }
    }

    // tracking loss: with nothing pitched to follow, the whole keyboard sinks a
    // touch, so the strip reads as "not tracking" from across the room without
    // reading the header at all. The veil goes under the lock flash, so a note
    // coming back still pulses through it.
    const veilGoal = phase === "breathy" ? 1 : 0;
    if (this.reduceMotion) {
      this.veil = veilGoal; // no fade for a viewer who asked for no motion
    } else {
      const dt = this.veilAt ? Math.min(120, now - this.veilAt) : 0;
      const step = dt / (veilGoal > this.veil ? this.VEIL_IN : this.VEIL_OUT);
      this.veil = veilGoal > this.veil
        ? Math.min(veilGoal, this.veil + step)
        : Math.max(veilGoal, this.veil - step);
    }
    this.veilAt = now;
    if (this.veil > 0.004) {
      ctx.fillStyle = `rgba(2, 11, 18, ${(0.28 * this.veil).toFixed(3)})`;
      ctx.fillRect(0, keysTop - 1, w, h - keysTop + 1);
    }

    // lock flash: the target key blazes white for ~0.5 s when a note locks
    const fk = flashA > 0.01 ? markFor(flashNote) : null;
    if (fk) {
      ctx.save();
      ctx.globalAlpha = Math.min(1, flashA * (0.45 + 0.55 * flashK));
      ctx.fillStyle = `rgba(255, 255, 255, ${(0.26 + 0.5 * flashK).toFixed(3)})`;
      roundRect(ctx, fk.x0, keysTop, fk.w0, fk.h0, 2);
      ctx.fill();
      ctx.strokeStyle = "#fff6c9";
      ctx.lineWidth = 1 + 1.6 * flashK;
      ctx.shadowColor = `rgba(255, 246, 201, ${(0.15 + 0.85 * flashK).toFixed(2)})`;
      ctx.shadowBlur = 6 + 18 * flashK;
      roundRect(ctx, fk.x0 + 0.6, keysTop + 0.6, Math.max(1, fk.w0 - 1.2), Math.max(1, fk.h0 - 1.2), 2);
      ctx.stroke();
      ctx.restore();
    }

    // seam between roll and keys
    ctx.fillStyle = "rgba(20, 60, 84, 0.9)";
    ctx.fillRect(0, keysTop - 2, w, 1);

    // legend, painted into the roll itself so it costs no layout height -------
    ctx.save();
    ctx.font = "7px ui-monospace, Menlo, monospace";
    ctx.textAlign = "left";
    ctx.textBaseline = "middle";
    // each entry carries the one-line explanation its hover title shows
    const legend = [
      ["SUNG", "sung", "sung pitch — the trace of what you sang, before correction"],
      ["TARGET", "target", "target — the note the tuner is pulling the voice to"],
      ["IN KEY", "inkey", "in key — a note in the current key and scale, shown in the key's own gold"],
      ["OUT OF KEY", "out", "out of key — a note outside the current key and scale"],
      ["RULER TAG", "tag", "ruler tag — the note name pinned to the ruler while the trace passes it"],
    ];
    const hits = [];
    const sw = 7, nameGap = 4, itemGap = 10, padX = 6, padY = 4;
    let boxW = padX * 2 - itemGap;
    for (const [label] of legend) boxW += sw + nameGap + ctx.measureText(label).width + itemGap;
    const boxH = sw + padY * 2;
    const lx = gut + 6;
    const ly = 4;
    ctx.fillStyle = "rgba(3, 18, 27, 0.76)";
    roundRect(ctx, lx, ly, boxW, boxH, 3);
    ctx.fill();
    ctx.strokeStyle = "rgba(30, 78, 106, 0.65)";
    ctx.lineWidth = 1;
    ctx.stroke();
    let lcx = lx + padX;
    const lcy = ly + boxH / 2;
    for (const [label, kind, title] of legend) {
      const sy = lcy - sw / 2;
      const startX = lcx;
      roundRect(ctx, lcx, sy, sw, sw, 2);
      if (kind === "sung") {
        ctx.fillStyle = "rgba(255, 255, 255, 0.16)";
        ctx.fill();
        ctx.strokeStyle = "#fff6c9";
        ctx.lineWidth = 1.1;
        ctx.stroke();
      } else if (kind === "target") {
        ctx.fillStyle = goldCss(em, 0.14);
        ctx.fill();
        ctx.strokeStyle = goldCss(em);
        ctx.lineWidth = 1.1;
        ctx.stroke();
      } else if (kind === "inkey" || kind === "out") {
        // swatch is painted from the very same gradient the keys use
        ctx.fillStyle = keyGrad(kind === "inkey", false, sy, sy + sw);
        ctx.fill();
      } else {
        // the ruler tag swatch is the tag itself, so it takes the same gold
        const tint = this.gold.tint;
        ctx.fillStyle = `rgba(${tint[0]}, ${tint[1]}, ${tint[2]}, 0.94)`;
        ctx.fill();
        ctx.fillStyle = "rgba(6, 19, 27, 0.6)";
        ctx.fillRect(lcx + 2, lcy - 0.5, sw - 4, 1);
      }
      lcx += sw + nameGap;
      ctx.fillStyle = "#6d92a6";
      ctx.fillText(label, lcx, lcy + 0.5);
      lcx += ctx.measureText(label).width + itemGap;
      hits.push({ x: startX - 2, y: sy - 3, w: lcx - itemGap - startX + 3, h: sw + 6, title });
    }
    ctx.restore();
    // hover targets for the native tooltip (see the pointer handler in ctor)
    this.legendHits = hits;
  }
}
