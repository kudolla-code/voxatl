#!/usr/bin/env python3
"""Check that the development server and the app answer the plug-in endpoints alike.

`tools/serve-panel.py` runs the app's own `Contents/Resources/serve.py` instead of
keeping a second copy of the status endpoint and the event stream, so the two
should agree by construction — and "should" is exactly what rots. This starts both
servers on the same panel and compares what comes back: the status JSON, the event
stream's frames, and the headers that tell a browser how to treat them. Then it
does it again with bundles that are not this build's, replacing one while both
streams are open, so the pushed update is compared and not only the first frame.

    python3 tools/parity_check.py dist/stage/VoxAtl.app

The built copy is compared twice: by running its `serve.py` directly, and by running
the launcher in `Contents/MacOS/VoxAtl` — the script a double-click goes through,
which picks its own port, starts that server and waits on it. The copy in
`/Applications` is compared the same two ways when there is one, against this tree's
server serving its panel, so an installed app that fell behind fails here instead of
in someone's Dock. `--installed PATH` points the check at another copy, and
`--no-installed` leaves it out.

Each pair of servers writes its output to a voxatl-parity-*.log in the temp
directory, and a check that agrees removes them again: their only reader is a
disagreement, whose message names them, so a build that says yes leaves nothing
behind in a directory nothing sweeps. A run that disagrees keeps them — the
packaging run's trap copies the new logs out of there when it fails.

Exit 0 when they agree, 1 when they do not (naming the difference), 2 when the
check could not run at all — the same shape as the other checks, so packaging can
tell "disagrees" from "could not be asked".
"""
import http.client
import json
import argparse
import datetime
import os
import pathlib
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request

STATUS_PATH = "/__plugin-status.json"
EVENTS_PATH = "/__plugin-events"
HEADERS = ("content-type", "cache-control")
ROOT = pathlib.Path(__file__).resolve().parents[1]
# Every log a pair of servers was started with, so a run that agreed can remove
# them at the end; a disagreement keeps them, because it names them.
SERVER_LOGS = []


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def start(command, env, log, group=False):
    handle = open(log, "wb")
    process = subprocess.Popen(command, env=env, stdout=handle, stderr=subprocess.STDOUT,
                               start_new_session=group)
    process._log = handle      # closed in stop()
    process._group = group     # the launcher starts a server of its own
    return process


def stop(process):
    if process is None:
        return
    if process.poll() is None:
        if getattr(process, "_group", False):
            # the launcher's trap kills its server, but only if the shell is asked
            # to stop: terminating just the shell can leave python holding the port
            os.killpg(process.pid, signal.SIGTERM)
        else:
            process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=5)
    process._log.close()


def wait_ready(port, process, timeout=15.0):
    """The status answer, once the server gives one; None if it never does."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        if process.poll() is not None:
            return None
        try:
            with urllib.request.urlopen("http://127.0.0.1:%d%s" % (port, STATUS_PATH), timeout=1) as reply:
                return json.loads(reply.read().decode("utf-8"))
        except (urllib.error.URLError, ConnectionError, socket.timeout, json.JSONDecodeError):
            time.sleep(0.1)
    return None


def header_lists(pairs):
    """Headers as every value in order: a second Cache-Control is not invisible."""
    lists = {}
    for key, value in pairs:
        lists.setdefault(key.lower(), []).append(value)
    return lists


def fetch_status(port):
    with urllib.request.urlopen("http://127.0.0.1:%d%s" % (port, STATUS_PATH), timeout=5) as reply:
        return (header_lists(reply.getheaders()), json.loads(reply.read().decode()))


def parse_frame(raw):
    frame = {"id": None, "event": None, "data": None}
    for line in raw.decode("utf-8", "replace").splitlines():
        if line.startswith(":"):
            continue
        field, _, value = line.partition(":")
        value = value.strip()
        if field == "id":
            frame["id"] = value
        elif field == "event":
            frame["event"] = value
        elif field == "data":
            frame["data"] = json.loads(value)
    return frame


def same_headers(problems, where, mine, theirs):
    for name in HEADERS:
        if mine.get(name, []) != theirs.get(name, []):
            problems.append("%s: %s is %r in the development server and %r in the app"
                            % (where, name, mine.get(name, []), theirs.get(name, [])))


def same_payload(problems, where, mine, theirs):
    if mine != theirs:
        problems.append("%s: the development server says %s, the app says %s"
                        % (where, json.dumps(mine, sort_keys=True), json.dumps(theirs, sort_keys=True)))


def fake_home(record_hash):
    """A HOME whose installed bundles carry this build's hash: current, not stale."""
    home = pathlib.Path(tempfile.mkdtemp(prefix="voxatl-parity-home-"))
    for relative in ("Library/Audio/Plug-Ins/Components/VoxAtl.component",
                     "Library/Audio/Plug-Ins/VST3/VoxAtl.vst3"):
        binary = home / relative / "Contents/MacOS/VoxAtl"
        binary.parent.mkdir(parents=True, exist_ok=True)
        binary.write_bytes(b"fake\x00" + record_hash.encode() + b"\x00")
    return home


def start_pair(app, directory, home, launcher=False):
    """The app's server and the development server, both on `directory`.

    With `launcher`, the app's side is the bundle's own `Contents/MacOS/VoxAtl`,
    started on a port of our choosing (`VOXATL_PORT`) with the browser opening and
    the run record kept in a directory of their own, so the check neither opens a
    tab nor collides with an app the user has open. The launcher serves its own
    panel, so `directory` must be that bundle's copy — every caller passes it.
    """
    serve = app / "Contents/Resources/serve.py"
    port_dev, port_app = free_port(), free_port()
    env = dict(os.environ)
    if home is not None:
        env["HOME"] = str(home)
    run_directory = None
    if launcher:
        run_directory = pathlib.Path(tempfile.mkdtemp(prefix="voxatl-parity-run-"))
        env.update({"VOXATL_PORT": str(port_app), "VOXATL_OPEN": "0",
                    "TMPDIR": str(run_directory)})
        app_command = [str(app / "Contents/MacOS/VoxAtl")]
    else:
        app_command = [sys.executable, str(serve), str(port_app), str(directory)]
    processes, logs = [], []
    commands = (([sys.executable, str(ROOT / "tools/serve-panel.py"), str(port_dev), str(directory)], "dev", False),
                (app_command, "launcher" if launcher else "app", launcher))
    for command, name, group in commands:
        log = str(pathlib.Path(tempfile.gettempdir()) / ("voxatl-parity-%s-%d.log" % (name, os.getpid())))
        logs.append(log)
        SERVER_LOGS.append(log)
        processes.append(start(command, env, log, group=group))
    return (port_dev, port_app), processes, logs, run_directory


def compare_on(app, problems, where, directory, home=None, push=False, launcher=False):
    (port_dev, port_app), (dev, app_proc), logs, run_directory = start_pair(app, directory, home,
                                                                           launcher=launcher)
    try:
        if wait_ready(port_dev, dev) is None or wait_ready(port_app, app_proc) is None:
            problems.append("%s: a server did not answer %s (logs: %s)" % (where, STATUS_PATH, ", ".join(logs)))
            return
        dev_headers, dev_status = fetch_status(port_dev)
        app_headers, app_status = fetch_status(port_app)
        same_headers(problems, where + " status", dev_headers, app_headers)
        same_payload(problems, where + " status", dev_status, app_status)

        # both streams open before anything changes, so a push reaches both
        streams = []
        for port in (port_dev, port_app):
            connection = http.client.HTTPConnection("127.0.0.1", port, timeout=8)
            connection.request("GET", EVENTS_PATH)
            streams.append((connection, connection.getresponse()))
        headers = [header_lists(response.getheaders()) for _, response in streams]
        same_headers(problems, where + " stream", headers[0], headers[1])

        first = []
        for _, response in streams:
            buffer, frame = b"", None
            deadline = time.time() + 8
            while frame is None and time.time() < deadline:
                chunk = response.read1(4096)
                if not chunk:
                    break
                buffer += chunk
                if b"\n\n" in buffer:
                    frame = parse_frame(buffer.split(b"\n\n", 1)[0])
            first.append(frame)
        if first[0] is None or first[1] is None:
            problems.append("%s stream: %s" % (where, "the development server sent no first frame"
                                               if first[0] is None else "the app sent no first frame"))
            for connection, _ in streams:
                connection.close()
            return
        same_payload(problems, where + " stream frame 1", first[0]["data"], first[1]["data"])
        if first[0]["event"] != first[1]["event"]:
            problems.append("%s stream frame 1: event %r vs %r"
                            % (where, first[0]["event"], first[1]["event"]))

        if push and home is not None:
            # a bundle that is not this build's, installed while the panel is open
            target = home / "Library/Audio/Plug-Ins/Components/VoxAtl.component/Contents/MacOS/VoxAtl"
            target.write_bytes(b"stale\x00")
            seconds = []
            for connection, response in streams:
                buffer, frame = b"", None
                deadline = time.time() + 8
                while frame is None and time.time() < deadline:
                    chunk = response.read1(4096)
                    if not chunk:
                        break
                    buffer += chunk
                    while b"\n\n" in buffer and frame is None:
                        raw, buffer = buffer.split(b"\n\n", 1)
                        if raw.strip() and not raw.startswith(b":"):
                            frame = parse_frame(raw)
                seconds.append(frame)
            if seconds[0] is None or seconds[1] is None:
                problems.append("%s stream push: %s did not send the update"
                                % (where, "the development server" if seconds[0] is None else "the app"))
            else:
                same_payload(problems, where + " stream pushed frame", seconds[0]["data"], seconds[1]["data"])
                if seconds[1]["data"] is not None and seconds[1]["data"].get("ok") is not False:
                    problems.append("%s stream push: the app still calls a replaced bundle %r"
                                    % (where, seconds[1]["data"].get("ok")))
        for connection, _ in streams:
            connection.close()
    finally:
        stop(dev)
        stop(app_proc)
        if run_directory is not None:
            shutil.rmtree(run_directory, ignore_errors=True)


def build_stamp(bundle):
    """When this copy was built, from the record packaging writes into it."""
    for candidate in (bundle / "Contents/Resources/app/BUILD-RECORD.txt",
                      bundle / "Contents/Resources/BUILD-RECORD.txt"):
        if not candidate.is_file():
            continue
        for line in candidate.read_text(errors="replace").splitlines():
            if not line.startswith("built"):
                continue
            text = line[len("built"):].strip()
            try:
                return datetime.datetime.strptime(text, "%Y-%m-%d %H:%M:%S UTC"), text
            except ValueError:
                return None, text or None
    return None, None


def age_verdict(built, installed):
    """Whether the copy someone double-clicks is behind this build, and what to do."""
    mine, mine_text = build_stamp(built)
    theirs, theirs_text = build_stamp(installed)
    where = installed
    if mine is None or theirs is None:
        if mine_text or theirs_text:
            return ("parity  %s records %r and this build %r: their ages cannot be ordered"
                    % (where, theirs_text or "no build record", mine_text or "no build record"))
        return ("parity  neither %s nor this build records when it was built, so the installed "
                "copy's age cannot be told; reinstall it from this image if in doubt" % where)
    if theirs < mine:
        return ("parity  %s was built %s, this image %s: the installed copy is older — "
                "reinstall it from this image" % (where, theirs_text, mine_text))
    if theirs > mine:
        return ("parity  %s was built %s, this image %s: the installed copy is newer than what "
                "this tree builds — rebuild before packaging again, or expect them to keep "
                "disagreeing" % (where, theirs_text, mine_text))
    return ("parity  %s and this build both record %s: they were built together, so the "
            "difference is not age — the installed copy has been changed since it was built"
            % (where, theirs_text))


def installed_copy(explicit=None):
    """A copy of the app in /Applications, if this Mac has one to compare."""
    path = pathlib.Path(explicit or "/Applications/VoxAtl.app")
    if (path / "Contents/Resources/serve.py").is_file() and \
            (path / "Contents/Resources/app/index.html").is_file():
        return path
    return None


def main(argv):
    parser = argparse.ArgumentParser(description="Compare the development server and the app's "
                                                 "answers on the plug-in endpoints.")
    parser.add_argument("app", nargs="?", help="the built app bundle, e.g. dist/stage/VoxAtl.app")
    parser.add_argument("--installed", default="/Applications/VoxAtl.app",
                        help="the installed copy to compare as well (default: /Applications/VoxAtl.app)")
    parser.add_argument("--no-installed", action="store_true", help="compare only the built copy")
    args = parser.parse_args(argv[1:])
    if not args.app:
        parser.error("give the built app bundle to compare")
    app = pathlib.Path(args.app)
    panel = app / "Contents/Resources/app"
    record = app / "Contents/Resources/Editor-SHA.txt"
    if not (panel / "index.html").is_file() or not record.is_file():
        sys.stderr.write("parity  %s has no panel copy and editor record to compare\n" % app)
        return 2
    if not (app / "Contents/MacOS/VoxAtl").is_file():
        sys.stderr.write("parity  %s has no Contents/MacOS/VoxAtl launcher to run\n" % app)
        return 2

    problems, comparisons = [], 0

    # the built copy: its server, then the launcher a double-click runs
    compare_on(app, problems, "with this build's record", panel)
    comparisons += 1
    compare_on(app, problems, "through the built app's launcher", panel, launcher=True)
    comparisons += 1

    # bundles that are not this build's, replaced while both streams are open
    home = fake_home(record.read_text().strip())
    try:
        compare_on(app, problems, "with bundles of another build", panel, home=home, push=True)
        comparisons += 1
    finally:
        shutil.rmtree(home, ignore_errors=True)

    bare = pathlib.Path(tempfile.mkdtemp(prefix="voxatl-parity-bare-")) / "panel"
    try:
        shutil.copytree(panel, bare)
        compare_on(app, problems, "with no record beside the panel", bare)
        comparisons += 1
    finally:
        shutil.rmtree(bare.parent, ignore_errors=True)

    # and the app someone would actually double-click, if it is there
    installed = None if args.no_installed else installed_copy(args.installed)
    installed_problems = len(problems)
    if installed is not None:
        installed_panel = installed / "Contents/Resources/app"
        installed_home = fake_home((installed / "Contents/Resources/Editor-SHA.txt").read_text().strip())
        try:
            compare_on(installed, problems, "for the app in %s" % installed.parent, installed_panel,
                       home=installed_home, push=True)
            comparisons += 1
            compare_on(installed, problems, "through the installed app's launcher", installed_panel,
                       home=installed_home, launcher=True)
            comparisons += 1
        finally:
            shutil.rmtree(installed_home, ignore_errors=True)
    elif not args.no_installed:
        print("parity  no app at %s: only the built copy was compared" % args.installed)

    # What the servers wrote is diagnosis for a disagreement, and this check found
    # none: three files per build used to stay in TMPDIR for ever, named by
    # nothing. A run that did disagree keeps them for the message below, which
    # names them, and for the packaging run's trap, which copies them out.
    if not problems:
        for log in SERVER_LOGS:
            try:
                os.unlink(log)
            except OSError:
                pass

    for problem in problems:
        print("error: " + problem)
    if problems:
        print("parity  %d difference(s) in %d comparison(s) between the development server and the app"
              % (len(problems), comparisons))
        # a difference the installed copy did not cause needs no advice about it
        if installed is not None and len(problems) > installed_problems:
            print(age_verdict(app, installed))
        return 1
    if installed is None:
        print("parity  the development server agrees with the built app, its launcher and the stream's "
              "pushed update in %d comparisons" % comparisons)
    else:
        print("parity  the development server agrees with the built app, its launcher, the copy in %s "
              "and its launcher in %d comparisons" % (installed.parent, comparisons))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
