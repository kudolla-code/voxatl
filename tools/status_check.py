#!/usr/bin/env python3
"""The panel's plug-in notice has to follow the folder, not the launch.

`serve.py` answers /__plugin-status.json by comparing the editor hash in each
installed bundle with Contents/Resources/Editor-SHA.txt. It used to compute that
once, at startup: a user who installed the plug-ins from the disk image while the
panel was open kept reading "these plug-ins are not this build" until they quit
and reopened the app, and the notice outlived the thing it described.

This checks the packaged server, not a copy, against a throwaway HOME:

    python3 tools/status_check.py dist/stage/VoxAtl.app

It writes two fake bundles that carry the app's own hash, starts the server, and
asks for the status; then rewrites one of them as another build's bundle and asks
again, without restarting anything. The second answer has to be `other-sources`
for that bundle, and `ok` has to have gone from true to false — a status that
never changes is the bug this exists to catch. The real ~/Library is never
touched.
"""
import http.client
import json
import pathlib
import shutil
import socket
import subprocess
import sys
import tempfile
import time


def ask(port, path):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
    conn.request("GET", path)
    answer = conn.getresponse()
    body = answer.read()
    return answer.status, body


def wait_for(port, path):
    for _ in range(200):
        try:
            return ask(port, path)
        except OSError:
            time.sleep(0.05)
    raise SystemExit("the server never answered on port %d" % port)


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def main(argv):
    if len(argv) != 2:
        raise SystemExit("usage: status_check.py APP")
    app = pathlib.Path(argv[1]).resolve()
    resources = app / "Contents" / "Resources"
    panel = resources / "app"
    serve = resources / "serve.py"
    for path in (serve, panel):
        if not path.exists():
            raise SystemExit("%s is missing" % path)
    try:
        expected = (resources / "Editor-SHA.txt").read_text().strip()
    except OSError:
        raise SystemExit("the app carries no Editor-SHA.txt, so there is nothing to compare")
    if not expected:
        raise SystemExit("Editor-SHA.txt is empty")

    home = pathlib.Path(tempfile.mkdtemp(prefix="voxatl-status-"))
    try:
        bundles = {
            "VoxAtl.component": home / "Library/Audio/Plug-Ins/Components/VoxAtl.component",
            "VoxAtl.vst3": home / "Library/Audio/Plug-Ins/VST3/VoxAtl.vst3",
        }
        for path in bundles.values():
            binary = path / "Contents" / "MacOS" / "VoxAtl"
            binary.parent.mkdir(parents=True)
            # a stand-in for the bundle's code: `carries` only looks for the hash
            binary.write_bytes(b"\0stand-in\0" + expected.encode() + b"\0")

        port = free_port()
        server = subprocess.Popen(
            [sys.executable, str(serve), str(port), str(panel)],
            env={"HOME": str(home), "PATH": "/usr/bin:/bin"},
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        try:
            status, body = wait_for(port, "/__plugin-status.json")
            if status != 200:
                raise SystemExit("GET /__plugin-status.json answered %s" % status)
            before = json.loads(body)
            if before.get("ok") is not True:
                raise SystemExit("with both bundles carrying this build, the status said %r"
                                 % (before.get("ok"),))

            # the same folder, now holding another build's AU — the state a user
            # reaches by copying an older plug-in over this one
            binary = bundles["VoxAtl.component"] / "Contents" / "MacOS" / "VoxAtl"
            binary.write_bytes(b"\0stand-in\0" + b"0" * len(expected) + b"\0")
            time.sleep(0.01)  # mtime granularity: the rewrite must be visible

            status, body = wait_for(port, "/__plugin-status.json")
            after = json.loads(body)
            states = {row["name"]: row["state"] for row in after.get("plugins", [])}
            if states.get("VoxAtl.component") != "other-sources":
                raise SystemExit("after replacing the AU, its state was %r, not other-sources"
                                 % (states.get("VoxAtl.component"),))
            if states.get("VoxAtl.vst3") != "current":
                raise SystemExit("the untouched VST3 was reported as %r"
                                 % (states.get("VoxAtl.vst3"),))
            if after.get("ok") is not False:
                raise SystemExit("after replacing the AU, ok was %r, not false"
                                 % (after.get("ok"),))
        finally:
            server.terminate()
            server.wait()
    finally:
        shutil.rmtree(home, ignore_errors=True)

    print("plugin status   current, then other-sources when the AU is replaced — "
          "without restarting the app")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
