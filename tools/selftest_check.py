#!/usr/bin/env python3
"""Run the panel's own self-test in a headless browser, for the build to read.

The panel's footer has a RUN SELF-TEST button: it renders tones through the real
`AudioWorklet` in an `OfflineAudioContext` and measures what comes back — pitch
snap, de-esser, compression, crossover unity, oversampling gain, LUFS and so on.
The README quotes its size, and until now that figure was only *counted* in
`src/selftest.js`; nothing ever ran the checks outside someone clicking the
button. A suite that is counted but never run is a number about code, not about
the chain.

This loads the panel's own module in headless Chrome — the same `runDSPChecks()`
the button calls, with the same worklet — and reports what it measured:

    python3 tools/selftest_check.py                 # the tree's own panel
    python3 tools/selftest_check.py --root DIR      # another copy of it
    python3 tools/selftest_check.py --app BUNDLE    # the copy inside a built app
    python3 tools/selftest_check.py --chrome /path/to/chrome

`--app` runs the panel the app itself serves (`Contents/Resources/app`) and, before
running it, asks the app's own server for the modules and stylesheet on disk there.
The tree can be right while the copy in the bundle is stale — that is the whole
point of a bundle — so the packaged copy is measured, not assumed.

It prints one line, `N checks, M failures`, which is the shape the README quotes
and the counts guard reads. Exit 1 when any check fails (naming them), 2 when the
run cannot happen at all — no Chromium, or a page that never reports.
"""
import argparse
import http.server
import json
import pathlib
import socketserver
import subprocess
import urllib.error
import urllib.request
import sys
import tempfile
import threading
import time
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parent.parent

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

PAGE = """<!doctype html>
<meta charset="utf-8">
<title>panel self-test</title>
<body style="margin:0">
<script type="module">
(async () => {
  const report = (payload) => fetch('/__selftest-result', {method: 'POST', body: JSON.stringify(payload)});
  try {
    const { runDSPChecks } = await import('/src/selftest.js');
    const results = await runDSPChecks();
    const failed = results.filter((row) => !row.pass);
    await report({
      total: results.length,
      failures: failed.length,
      failed: failed.map((row) => `${row.name}: ${row.detail}`),
    });
  } catch (error) {
    // a module that will not load, a worklet that will not start, a render that
    // throws: all of them mean the suite did not run, which is not a pass
    await report({error: String((error && error.stack) || error)});
  }
})();
</script>
"""


def find_chrome(explicit=None):
    for candidate in ([explicit] if explicit else []) + [str(p) for p in CHROME_CANDIDATES]:
        if candidate and pathlib.Path(candidate).exists():
            return candidate
    return None


def free_port():
    import socket
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


class Handler(http.server.SimpleHTTPRequestHandler):
    result = None
    done = threading.Event()

    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(Handler.root), **kwargs)

    def do_GET(self):
        if urllib.parse.urlparse(self.path).path == "/__selftest.html":
            body = PAGE.encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        super().do_GET()

    def do_POST(self):
        if urllib.parse.urlparse(self.path).path != "/__selftest-result":
            self.send_error(404)
            return
        length = int(self.headers.get("Content-Length") or 0)
        Handler.result = json.loads(self.rfile.read(length) or b"{}")
        self.send_response(204)
        self.end_headers()
        Handler.done.set()

    def log_message(self, *args):
        pass


def run(chrome, root, timeout):
    Handler.root = root
    Handler.result = None
    Handler.done = threading.Event()
    port = free_port()
    server = socketserver.ThreadingTCPServer(("127.0.0.1", port), Handler)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    profile = tempfile.mkdtemp(prefix="voxatl-selftest-")
    page = "http://127.0.0.1:%d/__selftest.html" % port
    flags = [
        chrome,
        "--headless=new",
        "--disable-gpu",
        "--no-first-run",
        "--no-default-browser-check",
        "--disable-background-networking",
        "--disable-extensions",
        # offline rendering needs no device, and a headless Chrome that waits for
        # one would hang here instead of measuring
        "--autoplay-policy=no-user-gesture-required",
        "--mute-audio",
        "--user-data-dir=" + profile,
        "--window-size=900,900",
        page,
    ]
    browser = subprocess.Popen(flags, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        if not Handler.done.wait(timeout):
            raise TimeoutError("the self-test did not report within %d s" % timeout)
        return Handler.result
    finally:
        browser.terminate()
        try:
            browser.wait(timeout=10)
        except subprocess.TimeoutExpired:
            browser.kill()
        server.shutdown()
        server.server_close()


# What the app is asked for before its copy of the panel is run: the page, the
# self-test module, the worklet it renders through, and the stylesheet the panel
# draws with. Served bytes that differ from the ones on disk mean the app is not
# handing out the panel this check is about to measure.
SERVED = ("index.html", "src/selftest.js", "src/app.js", "styles/app.css")


def served_bytes(port, relative, timeout=2.0):
    with urllib.request.urlopen("http://127.0.0.1:%d/%s" % (port, relative), timeout=timeout) as reply:
        return reply.read()


def check_served(app, panel):
    """Start the app's own server on its panel copy and compare what it serves."""
    serve = app / "Contents" / "Resources" / "serve.py"
    if not serve.is_file():
        return ["%s has no Contents/Resources/serve.py" % app]
    port = free_port()
    server = subprocess.Popen([sys.executable, str(serve), str(port), str(panel)],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    problems = []
    try:
        deadline = time.time() + 15
        ready = False
        while time.time() < deadline and not ready:
            if server.poll() is not None:
                return ["%s stopped before it answered" % serve]
            try:
                served_bytes(port, "index.html")
                ready = True
            except (urllib.error.URLError, ConnectionError, OSError):
                time.sleep(0.1)
        if not ready:
            return ["%s did not answer within 15 s" % serve]
        for relative in SERVED:
            on_disk = panel / relative
            try:
                served = served_bytes(port, relative)
            except (urllib.error.URLError, OSError) as missing:
                problems.append("the app's server does not serve %s (%s)" % (relative, missing))
                continue
            if not on_disk.is_file():
                problems.append("%s is not in the panel copy" % relative)
            elif served != on_disk.read_bytes():
                problems.append("the app serves %s differently from the copy on disk" % relative)
    finally:
        server.terminate()
        try:
            server.wait(timeout=10)
        except subprocess.TimeoutExpired:
            server.kill()
    return problems


def main(argv):
    parser = argparse.ArgumentParser(add_help=True, description=__doc__.strip().splitlines()[0])
    parser.add_argument("--root", default=str(ROOT), help="the tree whose panel to run (default: this one)")
    parser.add_argument("--app", default=None,
                        help="the panel copy inside a built app bundle (Contents/Resources/app)")
    parser.add_argument("--chrome", default=None, help="browser to run headless")
    parser.add_argument("--timeout", type=int, default=180, help="seconds to wait for the checks")
    args = parser.parse_args(argv[1:])

    if args.app:
        app = pathlib.Path(args.app).resolve()
        root = app / "Contents" / "Resources" / "app"
        if not (root / "src" / "selftest.js").exists():
            print("selftest   %s carries no Contents/Resources/app/src/selftest.js" % app, file=sys.stderr)
            return 2
        served_problems = check_served(app, root)
        for problem in served_problems:
            print("selftest   %s" % problem, file=sys.stderr)
        if served_problems:
            print("selftest   the app does not serve the panel that was measured", file=sys.stderr)
            return 1
        print("selftest   the app's own server hands out this copy of the panel", file=sys.stderr)
    else:
        root = pathlib.Path(args.root).resolve()
        if not (root / "src" / "selftest.js").exists():
            print("selftest   %s has no src/selftest.js" % root, file=sys.stderr)
            return 2
    chrome = find_chrome(args.chrome)
    if chrome is None:
        print("selftest   no Chromium found: pass --chrome or set CHROME", file=sys.stderr)
        return 2
    # No window: the panel's checks are run in a headless browser, so this needs no
    # window server and takes the same path on a build machine. Printed first, in the
    # shape the test binaries use, so the build can assert it rather than trust it.
    print("selftest   headless browser, no window server needed: the panel's checks "
          "run in a page, not in a window")
    started = time.time()
    try:
        result = run(chrome, root, args.timeout)
    except TimeoutError as late:
        print("selftest   %s" % late, file=sys.stderr)
        return 2
    took = time.time() - started

    if "error" in result:
        print("selftest   the checks did not run: %s" % result["error"].splitlines()[0],
              file=sys.stderr)
        return 2
    total, failures = int(result["total"]), int(result["failures"])
    if failures:
        for name in result.get("failed", []):
            print("selftest   FAIL %s" % name, file=sys.stderr)
        print("selftest   %d checks, %d failures" % (total, failures))
        print("selftest   %d of %d checks failed in %.1f s" % (failures, total, took),
              file=sys.stderr)
        return 1
    print("%d checks, %d failures" % (total, failures))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
