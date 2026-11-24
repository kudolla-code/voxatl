#!/usr/bin/env python3
"""The pinned actions' commit-to-release map, and the check that holds every
`uses:` line to it.

    python3 tools/action_pins.py               verify, offline (the default)
    python3 tools/action_pins.py --refresh     ask upstream, then rewrite the map
    python3 tools/action_pins.py --root <dir>  read another tree, for the tests

A pin is a commit and the comment beside it says which release that commit is.
Dependabot moves both together, but nothing else does: a hand edit that pastes
somebody else's SHA, or bumps the commit and not the comment, leaves a comment
that lies and every other check still green — the format is right, the commit is
right, and only the claim about what it contains is wrong.

The map in .github/action-pins.txt is the answer to that, and it is tracked so
reviewing a pin bump means reviewing the release it moved to. The check is
offline on purpose: it compares the workflows with the map, and the map is
refreshed by hand, with network, in the commit that moves the pin.
"""

import argparse
import pathlib
import re
import subprocess
import sys

MAP = ".github/action-pins.txt"
WORKFLOWS = ".github/workflows"

# `uses: owner/repo@<40 hex>` and the comment after it, if any. Anything else on
# the line is the comment: `# v4`, `# v4.4.0 — the security fix`.
USES = re.compile(
    r"^\s*(?:-\s*)?uses:\s*(?P<ref>[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+"
    r"@[0-9a-f]{40})\s*(?:#\s*(?P<note>.*))?$"
)
VERSION = re.compile(r"^v\d+(?:\.\d+)*$")


def version_key(version):
    return tuple(int(part) for part in version.lstrip("v").split("."))


def read_map(path, problems):
    """The map as {ref: version}; every malformed line is a problem."""
    pins = {}
    for number, line in enumerate(path.read_text().splitlines(), 1):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) != 2 or "@" not in parts[0] or not VERSION.match(parts[1]):
            problems.append(
                f"{MAP}:{number}: not `<owner>/<repo>@<commit> <vN[.N[.N]]>`: {line}")
            continue
        pins[parts[0]] = parts[1]
    return pins


def uses_in(tree):
    """Every pinned `uses:` as (file, line number, ref, note)."""
    found = []
    for workflow in sorted((tree / WORKFLOWS).glob("*.yml")):
        for number, line in enumerate(workflow.read_text().splitlines(), 1):
            match = USES.match(line)
            if match:
                found.append((workflow.name, number, match.group("ref"),
                              (match.group("note") or "").strip()))
    return found


def check(tree):
    problems = []
    map_path = tree / MAP
    if not map_path.exists():
        print(f"action_pins: no {MAP}: a pin with no map cannot be checked",
              file=sys.stderr)
        return 1
    pins = read_map(map_path, problems)
    used = set()
    for name, number, ref, note in uses_in(tree):
        used.add(ref)
        where = f"{WORKFLOWS}/{name}:{number}"
        if ref not in pins:
            problems.append(
                f"{where}: {ref} is pinned and not in {MAP}"
                " (run --refresh, or add the release by hand)")
            continue
        release = pins[ref]
        if not note:
            problems.append(f"{where}: {ref} has no version comment")
        elif not VERSION.match(note):
            problems.append(f"{where}: \"{note}\" is not a version")
        elif note != release and not release.startswith(note + "."):
            problems.append(
                f"{where}: the comment says {note} and the commit is {release}")
    for ref in sorted(set(pins) - used):
        problems.append(
            f"{MAP}: {ref} is {pins[ref]} and no workflow uses it"
            " (remove it, or pin it where it moved)")
    for problem in problems:
        print(problem, file=sys.stderr)
    print(f"action_pins: {len(used)} pin(s), {len(problems)} problem(s)")
    return 1 if problems else 0


def upstream_tags(repo):
    """{commit: [version, ...]} from the repository's tags, by one ls-remote."""
    try:
        out = subprocess.run(
            ["git", "ls-remote", "--tags", f"https://github.com/{repo}"],
            capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"action_pins: could not read {repo}'s tags: {error}")
    tags = {}
    for line in out.splitlines():
        sha, _, ref = line.partition("\t")
        if not ref.startswith("refs/tags/"):
            continue
        tag = ref[len("refs/tags/"):]
        if tag.endswith("^{}"):
            tag = tag[:-3]
        if VERSION.match(tag):
            tags.setdefault(sha, []).append(tag)
    return tags


def refresh(tree):
    """Rewrite the map from upstream: the release each pinned commit is."""
    wanted = {}
    for _, _, ref, _ in uses_in(tree):
        action, _, sha = ref.partition("@")
        wanted.setdefault(action, set()).add(sha)
    if not wanted:
        print("action_pins: no pinned uses: lines to resolve", file=sys.stderr)
        return 1
    lines, failed = [], 0
    for action in sorted(wanted):
        tags = upstream_tags(action)
        for sha in sorted(wanted[action]):
            versions = tags.get(sha, [])
            # The full release over the moving major tag that shares the
            # commit: `v4.6.2` says more than `v4` and both are true.
            best = max(versions, key=version_key) if versions else None
            if best is None:
                print(f"action_pins: no tag on {action} points at {sha}",
                      file=sys.stderr)
                failed += 1
                continue
            lines.append(f"{action}@{sha} {best}")
    map_path = tree / MAP
    header = map_path.read_text().split("\n")
    head = [line for line in header if line.startswith("#")]
    if not head:
        head = ["# The commit each pinned action is, and the release it is."]
    map_path.write_text("\n".join(head + [""] + lines) + "\n")
    tail = "" if not failed else ", %d unresolved" % failed
    print("action_pins: wrote %d pin(s) to %s%s" % (len(lines), MAP, tail))
    return 1 if failed else 0


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--refresh", action="store_true",
                        help="ask upstream for the release behind each pin")
    parser.add_argument("--root", default=None, help="the tree to read")
    args = parser.parse_args(argv)
    tree = pathlib.Path(args.root or pathlib.Path(__file__).resolve().parents[1])
    return refresh(tree) if args.refresh else check(tree)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
