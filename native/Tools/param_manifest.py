#!/usr/bin/env python3
"""The parameter contract's rows, what its cells mean, and the count the image's
READ ME quotes.

`Tests/param_ids.txt` is the manifest `param_id_guard` holds the built bundles
against: one row per parameter, six tab-separated cells — id, name, minimum,
maximum, unit, options. A blank line is not a row, a line whose first non-blank
character is `#` is not one, and a line that does not split into six cells is not
one either.

The sixth cell has a meaning as well: a non-empty list of `|`-joined words is what
makes a parameter one the host chooses from rather than one it dials. That cell was
being split in three places — the option parameter count, the option table's words,
and a built bundle's labels compared by `param_ranges.py` — so `option_words` reads
it once.

`bootstrap.sh` writes the count into the READ ME the image carries, and
`readme_counts.py`, `readme_options.py` and `param_ranges.py` read the same rows.
The rule used to be written out in each of them, and they could disagree — an
indented `#` comment counted for one and not for another. It is written here, once.

`Tests/param_ids.cpp` is the compiled guard, and it reads the same file with the
same rule written in C++: a compiled binary cannot import this module, and these
gates cannot call into it, so `Tools/test_param_rows.py` is what makes the two one
rule — it hands both the same awkward manifest on every build. They differ in one
place, deliberately: a line that is neither a row nor blank or a comment fails the
guard, because a validator must not certify a file the counters are skipping, while
this fold ignores it. Both halves are pinned by that test rather than by a comment.

    python3 Tools/param_manifest.py Tests/param_ids.txt "READ ME FIRST.txt"
"""
import pathlib
import re
import sys

# The one sentence the staged READ ME states its parameter count in. It is here so
# that writing the count (`main`) and holding it (`readme_counts.py`) match the
# same words; a reworded sentence is a failure in both rather than in one.
PARAMETER_SENTENCE = re.compile(r"the same (\d+) parameters as the panel")


def rows(path):
    """The contract's rows at `path`, each as its stripped cells, in file order."""
    found = []
    for line in pathlib.Path(path).read_text().splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        cells = [cell.strip() for cell in line.split("\t")]
        if len(cells) == 6:
            found.append(cells)
    return found


def option_words(cells):
    """The sixth cell of a row, split into the words a host shows (empty for a
    parameter the host dials)."""
    return cells[5].split("|") if cells[5] else []


def count(path):
    """How many parameter rows the contract at `path` has."""
    return len(rows(path))


def main(argv):
    """Write the contract's count into the READ ME the image carries."""
    if len(argv) != 3:
        sys.stderr.write('usage: param_manifest.py <param_ids.txt> '
                         '"<READ ME FIRST.txt>"\n')
        return 2
    manifest, readme = argv[1], pathlib.Path(argv[2])
    total = count(manifest)
    # the count has one sentence: a reworded one stops the staging rather than
    # ship a number nothing derives
    text, found = PARAMETER_SENTENCE.subn(
        lambda match: match.group(0).replace(match.group(1), str(total)),
        readme.read_text())
    if found != 1:
        sys.stderr.write("error: %s no longer states its parameter count the way "
                         "this stages it\n" % readme)
        return 1
    readme.write_text(text)
    print("staged the parameter count: %d (%s)" % (total, manifest))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
