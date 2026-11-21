#!/usr/bin/env python3
"""The parameter contract's rows, and the count the image's READ ME quotes.

`Tests/param_ids.txt` is the manifest `param_id_guard` holds the built bundles
against: one row per parameter, six tab-separated cells — id, name, minimum,
maximum, unit, options. A blank line is not a row, a line whose first non-blank
character is `#` is not one, and neither is a line that stops short of six cells.

`bootstrap.sh` writes the count into the READ ME the image carries, and
`readme_counts.py`, `readme_options.py` and `param_ranges.py` read the same rows.
The rule used to be written out in each of them, and they could disagree — an
indented `#` comment counted for one and not for another. It is written here, once.

    python3 Tools/param_manifest.py Tests/param_ids.txt "READ ME FIRST.txt"
"""
import pathlib
import re
import sys


def rows(path):
    """The contract's rows at `path`, each as its stripped cells, in file order."""
    found = []
    for line in pathlib.Path(path).read_text().splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        cells = [cell.strip() for cell in line.split("\t")]
        if len(cells) >= 6:
            found.append(cells)
    return found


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
    text, found = re.subn(r"the same \d+ parameters as the panel",
                          "the same %d parameters as the panel" % total,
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
