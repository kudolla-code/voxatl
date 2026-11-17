#!/usr/bin/env python3
"""Measures the panel's document width against its viewport at a set of widths.

The panel is a fixed 900 px rack that folds down to a phone. Below about 310 px
the rack's rows are wider than the panels they sit in, and a row can only
overflow outwards: four 44 px faders and a 76 px select, the cue steppers and
their preview, four master fields and their toggles. Each of those, unwrapped,
pushed the whole page sideways — 288 px of document in a 240 px window — and
because the panel is served from the app there is no browser chrome to show it:
the last column of controls is simply off screen and unreachable.

So the property worth holding is one number per width: the document's
`scrollWidth` must equal its viewport's `clientWidth`. This walks a list of
widths through that, in a real layout engine, and names the elements that break
it when they do:

A second fault fits inside the first and is invisible to it: a control cut off by
a box of its own — a button whose label runs past a panel with `overflow: hidden`
— clips nothing outwards, so the page never grows and the control is simply
unreachable, at every width. Each width therefore also lists every control that
sticks out of the nearest ancestor that hides its overflow (`hidden` or `clip`;
`auto` is not reported, because a scrollbar reaches those), naming the control,
the box that cuts it and by how many pixels:

    python3 tools/layout_check.py                 # the default widths
    python3 tools/layout_check.py --widths 240,320,1100
    python3 tools/layout_check.py --chrome /path/to/chrome
    python3 tools/layout_check.py --selftest      # prove the clipping report fires

`--selftest` plants that fault in a measured copy — the panel's own STOP button,
made wider than the bar that already hides its overflow — and fails unless the
report names it while the document stays the width of the window. A report that
can no longer see a planted clipped control is a report that would pass a real
one, so the packaging run calls this after the sweep.

Each width is an iframe the size of that viewport, which is what makes the media
queries in the panel answer for that width rather than for the window this check
happens to run in. Chrome is asked to load a small page served from this tree —
same origin as the panel, so the iframe's document is readable — and the results
come back to this script over a local HTTP request, not by scraping a dump: the
page reports when it has measured, so nothing depends on how long `--dump-dom`
waits.

Exit status is 1 when any width scrolls sideways or clips a control, 2 when the
check cannot run.
"""
import argparse
import http.server
import json
import pathlib
import shutil
import socket
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parent.parent

# 240 is the narrowest window worth supporting (a 240 px screenshot column);
# 300–320 is where the rack's rows stop fitting; 860/861 straddle the layout's
# own breakpoint, so a row that wraps on the wrong side of it is caught; 1100 is
# the rack at its designed size and 1240 a wide window around it.
DEFAULT_WIDTHS = (240, 300, 320, 375, 430, 768, 860, 861, 1100, 1240)

# The self-test's fault, produced on demand: the panel's own STOP button made
# wider than the bar that already hides its overflow (`.topbar` has
# `overflow: hidden`), so the control is cut off while the page stays exactly as
# wide as the window. That is the one failure the width check cannot see, and the
# self-test exists so the check cannot quietly stop seeing it either. Nothing is
# written to the panel: the rule is injected into the measured iframe.
PROBE_CSS = "#stopBtn { min-width: 560px; }"
PROBE_CONTROL = "#stopBtn"
PROBE_WIDTHS = (240, 375, 1100)

CHROME_CANDIDATES = (
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Chromium.app/Contents/MacOS/Chromium",
    "/Applications/Google Chrome Canary.app/Contents/MacOS/Google Chrome Canary",
    "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
    "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
    str(pathlib.Path.home() / "Applications/Google Chrome.app/Contents/MacOS/Google Chrome"),
    "/usr/bin/google-chrome",
    "/usr/bin/chromium",
)

CHECK_PAGE = """<!doctype html>
<meta charset="utf-8">
<title>layout check</title>
<body style="margin:0">
<script>
(async () => {
  const query = new URLSearchParams(location.search);
  const widths = JSON.parse(query.get('widths'));
  const probe = query.get('probe');
  const probeControl = query.get('control');
  const report = [];
  const label = (el) => (el.id ? '#' + el.id
    : (typeof el.className === 'string' && el.className.trim())
      ? el.className.trim().split(/\\s+/)[0] : el.tagName.toLowerCase());
  // The thing a user can aim at: a button, a field, a link, or one of the
  // panel's own controls marked as such. Its text is part of the name, because
  // ".btn" alone does not say which of the twenty-five was cut.
  const CONTROL = 'button, input, select, textarea, a[href], [role="button"], '
    + '[role="slider"], [role="switch"], [role="tab"], [tabindex]:not([tabindex="-1"])';
  const name = (el) => {
    const full = (el.getAttribute('aria-label') || el.textContent || '')
      .replace(/\\s+/g, ' ').trim();
    const text = full.length > 24 ? full.slice(0, 24) + '\u2026' : full;
    return label(el) + (text ? ' "' + text + '"' : '');
  };
  // A control is clipped when a box it sits in is cut off by a box that hides
  // what leaves it. overflow:auto would only need a scroll, so it is not
  // reported: the deficit this catches is the one nobody can scroll to.
  const clippedBy = (doc, el) => {
    const box = el.getBoundingClientRect();
    if (box.width < 1 || box.height < 1) return null;
    if (doc.defaultView.getComputedStyle(el).visibility === 'hidden') return null;
    for (let panel = el.parentElement; panel && panel !== doc.documentElement;
         panel = panel.parentElement) {
      const style = doc.defaultView.getComputedStyle(panel);
      const hidX = style.overflowX === 'hidden' || style.overflowX === 'clip';
      const hidY = style.overflowY === 'hidden' || style.overflowY === 'clip';
      if (!hidX && !hidY) continue;
      const edge = panel.getBoundingClientRect();
      const left = edge.left + (parseFloat(style.borderLeftWidth) || 0);
      const right = edge.right - (parseFloat(style.borderRightWidth) || 0);
      const top = edge.top + (parseFloat(style.borderTopWidth) || 0);
      const bottom = edge.bottom - (parseFloat(style.borderBottomWidth) || 0);
      const past = [];
      if (hidX && box.left < left - 0.5) past.push(Math.round(left - box.left) + 'px past its left edge');
      if (hidX && box.right > right + 0.5) past.push(Math.round(box.right - right) + 'px past its right edge');
      if (hidY && box.top < top - 0.5) past.push(Math.round(top - box.top) + 'px above its top');
      if (hidY && box.bottom > bottom + 0.5) past.push(Math.round(box.bottom - bottom) + 'px below its bottom');
      if (past.length) return label(panel) + ', ' + past.join(' and ');
    }
    return null;
  };
  for (const width of widths) {
    const frame = document.createElement('iframe');
    frame.style.cssText = 'display:block;border:0;width:' + width + 'px;height:900px';
    frame.src = '/index.html?layout=' + width;
    document.body.appendChild(frame);
    await new Promise((done) => {
      frame.addEventListener('load', done, {once: true});
      setTimeout(done, 10000);  // a page that never loads must not hang the run
    });
    // one paint for layout, then a turn for the panel's own script to size what
    // it sizes: the faders and the keyroll are placed after the first frame
    await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
    await new Promise((done) => setTimeout(done, 250));
    const doc = frame.contentDocument;
    if (probe) {
      // a rule, not an edit: the panel in this tree is never touched
      const style = doc.createElement('style');
      style.id = '__layout-probe';
      style.textContent = probe;
      doc.head.appendChild(style);
      await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
      await new Promise((done) => setTimeout(done, 120));
    }
    const root = doc.documentElement;
    const viewport = root.clientWidth;
    const past = [...doc.querySelectorAll('body *')].filter((el) => {
      const box = el.getBoundingClientRect();
      return box.width > 1 && box.right > viewport + 0.5;
    });
    const clipped = [];
    for (const control of doc.querySelectorAll(CONTROL)) {
      const where = clippedBy(doc, control);
      if (where) clipped.push(name(control) + ' \u2192 ' + where);
    }
    report.push({
      width,
      probed: Boolean(probe),
      hasProbeControl: Boolean(probe && doc.querySelector(probeControl)),
      viewport,
      scrollWidth: root.scrollWidth,
      offenders: [...new Set(past.map((el) => label(el) + '\u2192'
        + Math.round(el.getBoundingClientRect().right)))].slice(0, 6),
      clipped: [...new Set(clipped)].slice(0, 6),
    });
    frame.remove();
  }
  const body = JSON.stringify(report);
  await fetch('/__layout-result', {method: 'POST', body});
})();
</script>
"""


def find_chrome(explicit=None):
    for candidate in ([explicit] if explicit else []) + [
        str(p) for p in CHROME_CANDIDATES
    ]:
        if candidate and pathlib.Path(candidate).exists():
            return candidate
    return None


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


class Handler(http.server.SimpleHTTPRequestHandler):
    """The tree, plus the check page and the one endpoint it reports to."""

    result = None
    done = threading.Event()

    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(ROOT), **kwargs)

    def do_GET(self):
        if urllib.parse.urlparse(self.path).path == "/__layout-check.html":
            body = CHECK_PAGE.encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        super().do_GET()

    def do_POST(self):
        if urllib.parse.urlparse(self.path).path != "/__layout-result":
            self.send_error(404)
            return
        length = int(self.headers.get("Content-Length") or 0)
        Handler.result = json.loads(self.rfile.read(length) or b"[]")
        self.send_response(204)
        self.end_headers()
        Handler.done.set()

    def log_message(self, *args):
        pass  # the request log is noise when a single page is loaded


def measure(chrome, widths, timeout, probe=None, control=None):
    port = free_port()
    server = socketserver.ThreadingTCPServer(("127.0.0.1", port), Handler)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    profile = tempfile.mkdtemp(prefix="voxatl-layout-")
    page = "http://127.0.0.1:%d/__layout-check.html?widths=%s" % (
        port, urllib.parse.quote(json.dumps(list(widths))))
    if probe:
        page += "&probe=%s&control=%s" % (urllib.parse.quote(probe),
                                          urllib.parse.quote(control or ""))
    flags = [
        chrome,
        "--headless=new",
        "--disable-gpu",
        "--no-first-run",
        "--no-default-browser-check",
        "--disable-background-networking",
        "--disable-extensions",
        "--user-data-dir=" + profile,
        # the iframes are the measurement; this window only holds them
        "--window-size=%d,1000" % (max(widths) + 40),
        page,
    ]
    browser = subprocess.Popen(flags, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        if not Handler.done.wait(timeout):
            raise TimeoutError("the check page did not report within %d s" % timeout)
        return Handler.result
    finally:
        browser.terminate()
        try:
            browser.wait(timeout=10)
        except subprocess.TimeoutExpired:
            browser.kill()
        server.shutdown()
        server.server_close()
        shutil.rmtree(profile, ignore_errors=True)


def selftest(chrome, timeout):
    """Require the clipping report to fire on a fault planted in the real panel.

    A check that passes is not evidence that it can fail. This plants the fault
    the panel is capable of — its STOP button, made too wide for the bar that
    hides its overflow — and insists on three things: the control is still in the
    panel (so the probe is not aiming at nothing), at least one width reports it
    clipped, and the document stayed the width of the window at those widths (so
    the ordinary sideways check could not have been the one to notice). Anything
    less and the check has stopped being able to see the fault it was extended for.
    """
    try:
        report = measure(chrome, PROBE_WIDTHS, timeout, probe=PROBE_CSS,
                         control=PROBE_CONTROL)
    except TimeoutError as late:
        print("layout probe    %s" % late, file=sys.stderr)
        return 2
    missing = [row["width"] for row in report if not row.get("hasProbeControl")]
    if missing:
        print("layout probe    %s is not in the panel at %s px, so the self-test aims at "
              "nothing" % (PROBE_CONTROL, ", ".join(str(w) for w in missing)), file=sys.stderr)
        return 1
    hits = [(row["width"], item) for row in report
            for item in row.get("clipped") or [] if item.startswith(PROBE_CONTROL)]
    if not hits:
        print("layout probe    the probe clipped %s and the check did not report it: "
              "the clipping report is not working" % PROBE_CONTROL, file=sys.stderr)
        return 1
    scrolled = [row["width"] for row in report
                if any(item.startswith(PROBE_CONTROL) for item in row.get("clipped") or [])
                and row["scrollWidth"] > row["viewport"]]
    if scrolled:
        print("layout probe    the probe only widened the document at %s px; the clipping "
              "report was not what fired" % ", ".join(str(w) for w in scrolled),
              file=sys.stderr)
        return 1
    width, item = hits[0]
    print("layout probe    %s, at %d px (document %d = viewport) — the clipping report "
          "still fires" % (item, width, dict(report_rows(report))[width]))
    return 0


def report_rows(report):
    for row in report:
        yield row["width"], row["scrollWidth"]


def main(argv):
    parser = argparse.ArgumentParser(add_help=True, description=__doc__.strip().splitlines()[0])
    parser.add_argument("--widths", default="",
                        help="comma-separated CSS widths (default: %s)"
                             % ",".join(str(w) for w in DEFAULT_WIDTHS))
    parser.add_argument("--chrome", default=None, help="browser to run headless")
    parser.add_argument("--timeout", type=int, default=120, help="seconds to wait for the report")
    parser.add_argument("--selftest", action="store_true",
                        help="prove the clipping report still fires, by clipping the panel's "
                             "own STOP button in a measured copy")
    args = parser.parse_args(argv[1:])

    widths = ([int(w) for w in args.widths.split(",") if w.strip()] or list(DEFAULT_WIDTHS))
    chrome = find_chrome(args.chrome)
    if chrome is None:
        print("layout   no Chromium found: pass --chrome or set CHROME", file=sys.stderr)
        return 2
    # No window: every width is measured in a headless browser, so this check needs
    # no window server and takes the same path on a build machine. Said out loud, in
    # the shape the test binaries use, so the build can assert it rather than trust it.
    print("layout   headless browser, no window server needed: the panel is measured "
          "in a page, not in a window")
    if args.selftest:
        return selftest(chrome, args.timeout)
    try:
        report = measure(chrome, widths, args.timeout)
    except TimeoutError as late:
        print("layout   %s" % late, file=sys.stderr)
        return 2

    failures = []
    clipped_at = []
    for row in report:
        scrolled = row["scrollWidth"] > row["viewport"]
        cut = row.get("clipped") or []
        if scrolled:
            note = "document %d > viewport %d%s" % (
                row["scrollWidth"], row["viewport"],
                ("  (" + ", ".join(row["offenders"]) + ")") if row["offenders"] else "")
        else:
            note = "document %d = viewport" % row["scrollWidth"]
        if cut:
            note += ", %d control(s) clipped by their panel" % len(cut)
        print("layout   %4d px  %s" % (row["width"], note))
        for item in cut:
            print("layout             %s" % item)
        if scrolled:
            failures.append(row["width"])
        if cut:
            clipped_at.append(row["width"])

    # Two different faults, reported apart: a page that grows sideways moves
    # everything with it, while a clipped control stays where it is and is cut —
    # neither a scrollbar nor a wider window brings it back. Both fail the check.
    if failures:
        print("\nlayout   %d of %d width(s) scroll sideways: %s"
              % (len(failures), len(report), ", ".join(str(w) for w in failures)),
              file=sys.stderr)
        print("layout   a row is wider than the panel it sits in — let it wrap or give up "
              "width there, rather than letting the page grow.", file=sys.stderr)
    if clipped_at:
        print("\nlayout   %d of %d width(s) clip a control: %s"
              % (len(clipped_at), len(report), ", ".join(str(w) for w in clipped_at)),
              file=sys.stderr)
        print("layout   a control is cut by a box that hides what leaves it, so it cannot "
              "be reached — give the panel room, let the row wrap, or stop hiding the "
              "overflow.", file=sys.stderr)
    if failures or clipped_at:
        return 1

    print("layout   %d widths, %d–%d px: document width == viewport and no control "
          "clipped by its panel at any of them"
          % (len(report), report[0]["width"], report[-1]["width"]))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
