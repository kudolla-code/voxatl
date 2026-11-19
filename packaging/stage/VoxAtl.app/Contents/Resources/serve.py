"""Serve the bundled panel to the browser the launcher opens.

    /usr/bin/python3 serve.py <port> <panel folder>

This exists because of one property: every response carries
`Cache-Control: no-store`. The panel is served from a folder inside the app
bundle, and a browser that keeps `styles/app.css` from the last launch will show
the stylesheet the image used to have — a shipped change then reads as "the
change did nothing", which is the hardest kind of bug to see, because the app is
correct and the browser is not.

`python3 -m http.server` answers with no `Cache-Control` at all, and browsers are
free to reuse what they cached; a reload is not guaranteed to reach this folder.
`tools/serve-panel.py` sends the same three headers for the same reason in
development, and the packaging step checks that the copy inside the app does too
before the app is signed.

It also answers `/__plugin-status.json`, which says whether the plug-ins
installed on this Mac were built from the same editor sources as this app:
`Contents/Resources/EDITOR-SHA.txt` is written by tools/build-dmg.sh from the
plug-ins it just made, and the status compares it with the hash baked into each
installed bundle. A host that loads last week's plug-in beside this week's panel
is a difference nothing else can show — `host_test` only ever looks at the
bundles in `dist/`.

`/__plugin-events` carries the same answer as server-sent events: the status on
connection, then an event each time a bundle is replaced. A panel left open takes
an install as it happens instead of asking on a timer, and this server is the only
thing that can know — the panel's page cannot watch the plug-in folder itself.
"""

import functools
import http.server
import json
import pathlib
import sys
import threading
import time

# where the packaging step leaves the hash, and what "installed" means: the same
# two folders the build copies into and a host scans
HASH_FILE = "Editor-SHA.txt"
INSTALLED = (
    ("VoxAtl.component", "Library/Audio/Plug-Ins/Components/VoxAtl.component"),
    ("VoxAtl.vst3", "Library/Audio/Plug-Ins/VST3/VoxAtl.vst3"),
)
STATUS_PATH = "/__plugin-status.json"
EVENTS_PATH = "/__plugin-events"


def binaries(bundle):
    """The files a bundle keeps its code in, in the order the tooling looks."""
    found = []
    for inner in ("Contents/MacOS", "Contents"):
        folder = bundle / inner
        if folder.is_dir():
            found += [entry for entry in folder.iterdir() if entry.is_file()]
            if found:
                return found
    return [bundle]


def carries(bundle, sha):
    """True when the bundle's code carries this build's editor hash."""
    wanted = sha.encode()
    for path in binaries(bundle):
        try:
            if wanted in path.read_bytes():
                return True
        except OSError:
            continue
    return False


def plugin_status(resources):
    """(expected hash, per plug-in state) for the panel to read.

    `ok` is None when this copy has no record of what it was built from — an
    unpackaged app — because then there is nothing to compare and the panel must
    not claim either way.
    """
    expected = None
    record = resources / HASH_FILE
    try:
        expected = record.read_text().strip() or None
    except OSError:
        expected = None
    rows = []
    for name, relative in INSTALLED:
        path = pathlib.Path.home() / relative
        if expected is None:
            state = "unknown"
        elif not path.exists():
            state = "missing"
        elif carries(path, expected):
            state = "current"
        else:
            state = "other-sources"
        rows.append({"name": name, "path": str(path), "state": state})
    ok = None if expected is None else all(row["state"] == "current" for row in rows)
    return {"expected": expected, "ok": ok, "plugins": rows}


def stamp(path):
    """Enough of a file's identity to notice it being rewritten."""
    try:
        info = path.stat()
    except OSError:
        return None
    return (info.st_mtime_ns, info.st_size)


def bundle_stamp(bundle):
    """stamp of a bundle *and its code*, which is what the answer depends on.

    A bundle's own folder keeps its timestamp when a file inside it is replaced,
    and a plug-in copied over another has the same name and the same size, so the
    files the hash is read from are part of the stamp.
    """
    return (stamp(bundle),) + tuple(stamp(path) for path in binaries(bundle))


class Watch:
    """The status, and everyone waiting for it to change.

    One thread stats the two bundles and the record; `/__plugin-status.json`
    answers from the cache, and `/__plugin-events` streams it to whatever panel is
    open. Six `stat` calls a second is not a cost worth avoiding, and it is the
    only way this server can know a bundle was replaced while nothing was asking:
    an install from the disk image reaches an open panel as it happens, rather
    than on the panel's next poll.
    """

    def __init__(self, resources, interval=0.4):
        self.resources = resources
        self.interval = interval
        self.condition = threading.Condition()
        self.marks = self.marks_now()
        self.value = plugin_status(resources)
        self.version = 0
        self.running = True

    def marks_now(self):
        return (stamp(self.resources / HASH_FILE),) + tuple(
            bundle_stamp(pathlib.Path.home() / relative) for _, relative in INSTALLED)

    def start(self):
        threading.Thread(target=self.follow, name="plugin-watch", daemon=True).start()
        return self

    def follow(self):
        while self.running:
            time.sleep(self.interval)
            marks = self.marks_now()
            if marks == self.marks:
                continue
            value = plugin_status(self.resources)   # read outside the lock
            with self.condition:
                self.marks = marks
                self.value = value
                self.version += 1
                self.condition.notify_all()

    def snapshot(self):
        with self.condition:
            return self.version, self.value

    def current(self):
        """The status now, not as of the watcher's last tick.

        The stream cannot be more than one tick behind, but anything that asks
        over HTTP must not be told a stale answer: a caller that replaced a
        bundle and asks straight after is the one this matters for.
        """
        marks = self.marks_now()
        if marks != self.marks:
            value = plugin_status(self.resources)   # read outside the lock
            with self.condition:
                if marks != self.marks:
                    self.marks = marks
                    self.value = value
                    self.version += 1
                    self.condition.notify_all()
        return self.snapshot()[1]

    def wait(self, seen, timeout=15):
        """(changed, version, value) after `seen`, or when the timeout passes."""
        with self.condition:
            if self.version == seen:
                self.condition.wait(timeout)
            return self.version != seen, self.version, self.value

    def stop(self):
        self.running = False


class NoStore(http.server.SimpleHTTPRequestHandler):
    resources = None
    watch = None

    def end_headers(self):
        self.send_header("Cache-Control", "no-store, must-revalidate")
        self.send_header("Pragma", "no-cache")
        self.send_header("Expires", "0")
        super().end_headers()

    def do_GET(self):
        path = self.path.split("?")[0]
        if path == STATUS_PATH:
            body = json.dumps(NoStore.watch.current()).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path == EVENTS_PATH:
            self.stream_events()
            return
        super().do_GET()

    def stream_events(self):
        """Server-sent events: the status now, and again whenever it changes.

        The panel keeps this open and repaints on each event, so a plug-in
        installed while the panel is up shows in the notice at once. A comment
        line every 15 s keeps the socket honest: a dead connection then raises on
        the next write instead of leaving a thread waiting on a condition nobody
        will signal.
        """
        self.close_connection = True
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.end_headers()
        version, value = NoStore.watch.snapshot()
        try:
            self.send_event(version, value)
            while True:
                changed, version, value = NoStore.watch.wait(version)
                if changed:
                    self.send_event(version, value)
                else:
                    self.wfile.write(b": keep-alive\n\n")
                    self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            return

    def send_event(self, version, value):
        body = json.dumps(value).encode()
        self.wfile.write(b"id: %d\nevent: status\ndata: %s\n\n" % (version, body))
        self.wfile.flush()

    def log_message(self, fmt, *args):  # one line per request is enough
        sys.stderr.write("%s\n" % (fmt % args))


def main(argv):
    if len(argv) != 3:
        sys.stderr.write("usage: serve.py PORT DIRECTORY\n")
        return 1
    port, directory = int(argv[1]), argv[2]
    resources = pathlib.Path(directory).parent  # Contents/Resources, beside app/
    NoStore.resources = resources
    NoStore.watch = Watch(resources).start()
    status = NoStore.watch.snapshot()[1]
    stale = [row["name"] for row in status["plugins"] if row["state"] != "current"]
    handler = functools.partial(NoStore, directory=directory)
    with http.server.ThreadingHTTPServer(("127.0.0.1", port), handler) as server:
        sys.stderr.write("serving %s on http://127.0.0.1:%d (no-store)\n" % (directory, port))
        if status["ok"] is False:
            sys.stderr.write("plug-ins installed on this Mac are not this build: %s\n"
                             % ", ".join(stale))
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
    NoStore.watch.stop()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
