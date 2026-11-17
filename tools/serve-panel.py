#!/usr/bin/env python3
"""Serve the VoxAtl panel with caching switched off.

The panel is plain ES modules and a stylesheet, so the way to see an edit is to
reload the tab. `python3 -m http.server` will not give you that: it sends only
Last-Modified, and Chromium answers a plain reload from its heuristic cache
without asking the server. A stylesheet edit can then stay invisible in the tab
that is already open, which reads as "the change did nothing" — and a hard
reload is the kind of thing you forget on the third round of tuning a colour.

Every response here carries `Cache-Control: no-store`, so a reload always fetches
what is on disk. That matters twice over when the panel lives inside the app
bundle (`dist/stage/VoxAtl.app/Contents/Resources/app`): copying a new stylesheet
in and reloading shows it straight away.

    python3 tools/serve-panel.py                  # project root on :5173
    python3 tools/serve-panel.py 5175             # another port
    python3 tools/serve-panel.py 5175 dist/stage/VoxAtl.app/Contents/Resources/app

The directory defaults to the project this script lives in, not the working
directory, so it can be run from anywhere.

It answers the same two plug-in endpoints the app's server does — the status
report at `/__plugin-status.json` and the server-sent event stream at
`/__plugin-events` — by running `dist/stage/VoxAtl.app/Contents/Resources/serve.py`
itself, not a second copy of it. Pointed at the app's panel copy it compares the
installed plug-ins exactly as the app does; pointed at the project root there is
no record to compare, so the status says `ok: null` and the notice stays quiet,
which is what development should look like.
"""
import functools
import importlib.util
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
APP_SERVER = ROOT / "dist/stage/VoxAtl.app/Contents/Resources/serve.py"


def load_app_server():
    """The app's own server, as the module the packaged app runs.

    The status endpoint and the event stream are not re-implemented here: this
    loads `dist/stage/VoxAtl.app/Contents/Resources/serve.py` — the copy the
    packaging step signs and ships — and runs it against the folder being served.
    A development server that disagreed with the app about `/__plugin-status.json`
    would be worse than one that did not answer it at all.
    """
    if not APP_SERVER.exists():
        raise SystemExit("%s is missing: the panel's status endpoints live there" % APP_SERVER)
    spec = importlib.util.spec_from_file_location("voxatl_app_server", APP_SERVER)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def resources_for(server, directory):
    """Where the packaged record lives, if this folder has one beside it.

    Serving the app's own panel copy (`.../Resources/app`) picks up the app's
    `Editor-SHA.txt`, so the status compares the installed plug-ins exactly as the
    app does. Serving the project root has no such record, and the status says
    `ok: null` — nothing to compare, which is the truth in development.
    """
    for candidate in (directory.parent, directory):
        if (candidate / server.HASH_FILE).exists():
            return candidate
    return directory


def main(argv):
    port = int(argv[1]) if len(argv) > 1 else 5173
    directory = pathlib.Path(argv[2]) if len(argv) > 2 else ROOT
    if not (directory / "index.html").is_file():
        sys.stderr.write("%s has no index.html — point the script at the panel folder\n" % directory)
        return 1
    app = load_app_server()
    resources = resources_for(app, directory)
    app.NoStore.resources = resources
    app.NoStore.watch = app.Watch(resources).start()
    status = app.NoStore.watch.snapshot()[1]
    handler = functools.partial(app.NoStore, directory=str(directory))
    with app.http.server.ThreadingHTTPServer(("127.0.0.1", port), handler) as server:
        sys.stderr.write("serving %s on http://127.0.0.1:%d (no-store)\n" % (directory, port))
        sys.stderr.write("plug-in status %s, stream at %s\n" % (
            "compared with %s" % (resources / app.HASH_FILE).name
            if status["ok"] is not None else "nothing to compare (no Editor-SHA.txt)",
            app.EVENTS_PATH))
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
    app.NoStore.watch.stop()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
