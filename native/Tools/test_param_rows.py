#!/usr/bin/env python3
"""Holds param_ids' idea of a row to param_manifest.py's.

`Tests/param_ids.txt` is read at build time by two programs: `param_ids`, the
compiled guard that fails when an id, a range or an option list moves, and
`Tools/param_manifest.py`, the fold the README figures and the image's own READ ME
count are derived from. The rule is short and it is written in both languages,
because a compiled guard cannot import a Python module and a Python gate cannot
load a binary's parser. This test is what keeps the two one rule: both are handed
the same manifest of awkward lines and the same rows have to come out, and the
guard has to refuse a file whose remaining lines the fold would silently drop.

The fixture's rows carry ids the table does not have, so the guard names the rows
it read in its report of ids that shipped and are gone — that report is where its
reading of the file is observable. A row it failed to read is an id it does not
report, and a line it read that the fold did not shows up as an extra id there.

    python3 Tools/test_param_rows.py <param_ids binary> <param_ids.txt>
"""
import pathlib
import re
import subprocess
import sys
import tempfile

import param_manifest

# the guard's two reports: "  <id>  was '<name>'" and "  <id>  '<name>'"
GONE = re.compile(r"^  (\S+) +was '")
NEW_ID = re.compile(r"^  (\S+) +'")
SHIPPED = re.compile(r"parameters: (\d+) shipped")


def guarded_ids(binary, path):
    """(ids it calls gone, ids it calls new, exit status, its output)."""
    run = subprocess.run([str(binary), str(path)], capture_output=True, text=True)
    gone, new = set(), set()
    section = None
    for line in run.stdout.splitlines():
        if line.startswith("parameter IDs that shipped"):
            section = "gone"
            continue
        if line.startswith("new parameter IDs"):
            section = "new"
            continue
        pattern = GONE if section == "gone" else NEW_ID if section == "new" else None
        if pattern is None:
            continue
        found = pattern.match(line)
        if found:
            (gone if section == "gone" else new).add(found.group(1))
        elif line.strip():
            section = None
    return gone, new, run.returncode, run.stdout + run.stderr


def main(argv):
    if len(argv) != 3:
        sys.stderr.write("usage: test_param_rows.py <param_ids binary> <param_ids.txt>\n")
        return 2
    binary, manifest = argv[1], argv[2]
    checks = 0
    failures = 0

    def ok(what):
        nonlocal checks
        checks += 1
        print("ok    %s" % what)

    def fail(what):
        nonlocal checks, failures
        checks += 1
        failures += 1
        print("FAIL  %s" % what)

    def expect(what, want, got):
        if want == got:
            ok(what)
        else:
            fail("%s (expected %r, got %r)" % (what, want, got))

    with tempfile.TemporaryDirectory(prefix="voxatl-param-rows.") as box:
        box = pathlib.Path(box)

        # Everything a manifest may hold without being a row, including a comment
        # that would be a row if only its first character were tested, and one row
        # whose cells carry spaces — the guard has to strip them or its ids differ.
        rows_only = box / "rows.txt"
        rows_only.write_text("# a comment at column 0\n"
                             "   # a comment after three spaces\n"
                             "  #\ta\tb\tc\td\te\n"
                             "\n"
                             "   \n"
                             "zzz.alpha\tAlpha\t0\t1\t\tOff|On\n"
                             "  zzz.beta \t Beta \t-1\t1\tms\t\n")
        fold = {cells[0] for cells in param_manifest.rows(rows_only)}
        expect("the fold takes the two rows and none of the three comments",
               {"zzz.alpha", "zzz.beta"}, fold)
        gone, _, status, output = guarded_ids(binary, rows_only)
        expect("the guard reads exactly the rows the fold reads", fold, gone)
        expect("the guard names the unknown ids as gone", 1, status)
        expect("it failed for the ids and not for a line it could not read",
               False, "NOT A ROW" in output)
        expect("it says the ids disappeared", True, "parameter ID(s) disappeared" in output)

        # Lines the fold cannot count. The guard reads the file as a validator, so
        # it names them and fails rather than certify a contract it cannot account
        # for; the fold goes on ignoring them, which is what the counted figures do.
        strays = box / "strays.txt"
        strays.write_text("zzz.alpha\tAlpha\t0\t1\t\tOff|On\n"
                          "zzz.short\tShort\t0\t1\n"
                          "zzz.long\tLong\t0\t1\tms\tA|B\textra\n")
        expect("the fold counts the one row and leaves the strays out", 1,
               len(param_manifest.rows(strays)))
        _, _, status, output = guarded_ids(binary, strays)
        expect("the guard refuses a file with lines that are not rows", 1, status)
        expect("the guard names the four-cell line", True,
               "line 2 has 4 cells, not six" in output)
        expect("the guard names the seven-cell line", True,
               "line 3 has 7 cells, not six" in output)

    # And the file both of them actually guard: the number the guard certifies is
    # the number the fold counts.
    gone, _, status, output = guarded_ids(binary, manifest)
    expect("the guard accepts the tracked manifest", 0, status)
    shipped = SHIPPED.search(output)
    expect("the guard reports its shipped count", True, shipped is not None)
    if shipped:
        expect("the guard's count is the fold's count",
               param_manifest.count(manifest), int(shipped.group(1)))

    print("\nparam-rows  %d checks, %d failures" % (checks, failures))
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
