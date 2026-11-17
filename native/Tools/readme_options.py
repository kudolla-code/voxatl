#!/usr/bin/env python3
"""Hold the README's option table to the parameter contract the plug-in ships.

`Tests/param_ids.txt` is the contract `param_id_guard` enforces against the built
bundles: one row per parameter, with its options in index order. The README then
repeats those lists for people, and nothing made the two agree — a rename in the
plug-in moved the manifest and left the documentation quoting a word the plug-in
no longer answers to, which is worse than no table at all: it tells you to type
something that silently falls to the first entry.

This reads both and fails when they disagree:

    python3 Tools/readme_options.py README.md Tests/param_ids.txt

It checks every option parameter in the contract appears in the table, that no
row names a parameter or a word the contract does not have, and that the indices
are the contract's own (0, 1, 2 … — `solo` starts at -1 — so a row that dropped
an entry or reordered the list is caught by the number beside it, not only by
the words).

The same words are quoted a second time, up in "What a host can type into a
parameter", as what you would actually type: `minor`, `4x`, `B2`, `-34 dB`. That
table is the one a reader works from, and it was held to nothing — a renamed
option left it instructing you to type a word the plug-in no longer answers to,
which is exactly the failure the option table is guarded against. So it is read
too: every quoted option name has to be an entry of the parameters its row
names, every quoted unit one of the contract's units, and every switch word one
the switch parameter reads (`yes`/`no`/`true`/`false` come from JUCE's own
AudioParameterBool and are pinned against the built plug-in by `preset_test`,
which is why they are listed here rather than in the contract).

The README also quotes the counts in prose — "74 rows", "56 continuous and 18
option parameters compared", "parameters: 74 shipped" — and those rotted the
same way: the host test's own check count sat at 49 for a while after it had
become 50, and nothing noticed. Every figure the contract can answer is held
here: each sentence is a rule, and a rule whose sentence has disappeared is a
failure too, because nothing would be holding the number any more.
"""
import pathlib
import re
import sys

INDEX = re.compile(r"^\s*(-?\d+)\s+`([^`]+)`\s*$")
ELLIPSIS = "\u2026"
TYPED = "### What a host can type into a parameter"
# JUCE's AudioParameterBool reads these words from text as well as off/on, and
# `preset_test` pins every one of them against the built parameter, so the
# switch row below may promise them even though no option list in the contract
# contains them.
SWITCH_WORDS = {"on", "off", "yes", "no", "true", "false", "1", "0"}
# the continuous row quotes this one deliberately, as the text that is *not* a
# number: it is an example of what falls through, not of what is accepted
NOT_A_NUMBER = {"twelve"}


def read_contract(path):
    """(id -> [option, ...] for rows that name options, {unit, ...})."""
    options, units = {}, set()
    for line in path.read_text().splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        cells = line.split("\t")
        if len(cells) < 6:
            continue
        ident, unit, words = cells[0].strip(), cells[4].strip(), cells[5].strip()
        if unit:
            units.add(unit)
        if words:
            options[ident] = words.split("|")
    return options, units


def read_counts(path):
    """(rows, continuous, options) as the contract spells them out."""
    rows = options = 0
    for line in path.read_text().splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        cells = line.split("\t")
        if len(cells) < 6:
            continue
        rows += 1
        if cells[5].strip():
            options += 1
    return rows, rows - options, options


def check_figures(text, rows, continuous, options):
    """(problems, checked): the counts the README quotes in prose.

    Each entry is a sentence the README states and the numbers that sentence has
    to carry. A sentence that is gone is reported rather than skipped: a figure
    nothing repeats is a figure that can drift back without anyone seeing it.
    """
    rules = [
        ("the two formats' option split",
         re.compile(r"(\d+) continuous and (\d+) option parameters compared"),
         (continuous, options)),
        ("the manifest's row count",
         re.compile(r"row per parameter \((\d+) rows\)"),
         (rows,)),
        ("the shipped count",
         re.compile(r"parameters: (\d+) shipped"),
         (rows,)),
        ("the two formats' row counts",
         # the sentence wraps across a line, so the two figures are not on one line
         re.compile(r"(\d+) rows against\s+(\d+)"),
         (rows, rows + 1)),  # the VST3 wrapper adds one Bypass of its own
        ("the parameter count",
         re.compile(r"all (\d+) parameters"),
         (rows,)),
        ("the two formats' shared count",
         re.compile(r"expose the same (\d+)"),
         (rows,)),
    ]
    problems, checked = [], 0
    for label, pattern, want in rules:
        found = list(pattern.finditer(text))
        if not found:
            problems.append("%s: the README no longer states it, so nothing holds those figures"
                            % label)
            continue
        for match in found:
            got = tuple(int(group) for group in match.groups())
            if got != want:
                problems.append("%s: the README says %s, the contract gives %s"
                                % (label, " and ".join(map(str, got)),
                                   " and ".join(map(str, want))))
            else:
                checked += 1
    return problems, checked


def expand(ident):
    """`bands.0…3.on` names four parameters; the README writes the range short."""
    if ELLIPSIS not in ident:
        return [ident]
    head, tail = ident.split(ELLIPSIS, 1)
    first = re.search(r"(\d+)$", head)
    last = re.match(r"(\d+)", tail)
    if first is None or last is None:
        return [ident]
    lo, hi = int(first.group(1)), int(last.group(1))
    prefix, suffix = head[: first.start()], tail[last.end() :]
    return ["%s%d%s" % (prefix, i, suffix) for i in range(lo, hi + 1)]


def read_table(path):
    """[(ids, [option, ...], indices)] from the README's option section."""
    text = path.read_text()
    marker = "### Every option, in order"
    start = text.find(marker)
    if start < 0:
        raise SystemExit("README has no '%s' section" % marker)
    rows = []
    for line in text[start:].splitlines()[1:]:
        stripped = line.strip()
        if stripped.startswith("### ") or stripped.startswith("## "):
            break
        if not stripped.startswith("|"):
            continue
        cells = [c.strip() for c in stripped.strip("|").split("|")]
        if len(cells) < 2 or cells[0] == "Parameter" or set(cells[0]) <= set("-: "):
            continue
        ids = []
        for token in cells[0].split(","):
            token = token.strip().strip("`").strip()
            if token:
                ids += expand(token)
        # the words, each behind the value it stands for; trailing prose after
        # the em dash explains the row rather than naming an option
        body = cells[1].split(" \u2014 ")[0]
        parts = [p.strip() for p in body.split("\u00b7") if p.strip()]
        words, indices = [], []
        for part in parts:
            # the README writes a negative index with a typographic minus (−1 for
            # solo), which is a different character from the ASCII one
            found = INDEX.match(part.replace("\u2212", "-").replace("\u2013", "-"))
            if found is None:
                continue
            indices.append(int(found.group(1)))
            words.append(found.group(2))
        rows.append((ids, words, indices))
    if not rows:
        raise SystemExit("the option table has no rows")
    return rows


def read_typed_table(path):
    """[(where, ids, kind, [word, ...])] from "What a host can type into a
    parameter".

    `kind` is "options" for a row that names parameters (their ids are read from
    its first cell), and "switch" / "continuous" for the two rows that describe a
    whole family instead of naming members.
    """
    text = path.read_text()
    start = text.find(TYPED)
    if start < 0:
        raise SystemExit("README has no '%s' section" % TYPED)
    rows = []
    for line in text[start:].splitlines()[1:]:
        stripped = line.strip()
        if stripped.startswith("### ") or stripped.startswith("## "):
            break
        if not stripped.startswith("|"):
            continue
        cells = [c.strip() for c in stripped.strip("|").split("|")]
        if len(cells) < 2 or cells[0] == "Parameter" or set(cells[0]) <= set("-: "):
            continue
        ids = []
        for token in re.findall(r"`([^`]+)`", cells[0]):
            ids += expand(token)
        lowered = cells[0].lower()
        if ids:
            kind = "options"
        elif "on/off" in lowered:
            kind = "switch"
        elif "continuous" in lowered:
            kind = "continuous"
        else:
            raise SystemExit("the typed-text row '%s' names neither a parameter nor a family"
                             % cells[0])
        rows.append((cells[0], ids, kind, re.findall(r"`([^`]+)`", cells[1])))
    if not rows:
        raise SystemExit("the typed-text table has no rows")
    return rows


def check_typed_table(rows, contract, units):
    """(problems, examples): every quoted example word, against the contract."""
    problems, examples = [], 0
    for label, ids, kind, words in rows:
        where = (ids[0] if len(ids) == 1 else
                 "%s (+%d more)" % (ids[0], len(ids) - 1) if ids else "the %s row" % kind)
        for ident in ids:
            if ident not in contract:
                problems.append("%s: the typed-text table names it, the contract does not" % ident)
        switchy = bool(ids) and all(
            [w.lower() for w in contract.get(ident, [])] == ["off", "on"] for ident in ids)
        for word in words:
            if word in contract:
                continue  # prose naming a parameter (`latencyMode`'s `high`), not an example
            if kind == "continuous" and word.strip() in NOT_A_NUMBER:
                continue  # quoted as the text that is *not* a number
            examples += 1
            if kind == "continuous":
                number = re.match(r"^[+-]?(?:\d+(?:\.\d*)?|\.\d+)\s*(.*)$", word.strip())
                if number is None:
                    problems.append("%s: `%s` is quoted as text the field accepts, but it does "
                                    "not start with a number" % (where, word))
                elif number.group(1) and number.group(1) not in units:
                    problems.append("%s: `%s` is read as a number with the unit `%s`, which is not "
                                    "one of the contract's units (%s)"
                                    % (where, word, number.group(1), ", ".join(sorted(units))))
                continue
            if re.fullmatch(r"[+-]?\d+", word):
                continue  # a plain index, which both families promise
            lowered = word.lower()
            if kind == "switch":
                if lowered not in SWITCH_WORDS:
                    problems.append("%s: `%s` is not a word a switch reads (%s)"
                                    % (where, word, ", ".join(sorted(SWITCH_WORDS))))
                continue
            if any(lowered == option.lower()
                   for ident in ids for option in contract.get(ident, [])):
                continue
            if switchy and lowered in SWITCH_WORDS:
                continue
            problems.append("%s: `%s` is quoted as an option name, and no parameter in that row "
                            "has it" % (where, word))
    return problems, examples


def main(argv):
    if len(argv) != 3:
        sys.stderr.write("usage: readme_options.py <README.md> <param_ids.txt>\n")
        return 2
    readme = pathlib.Path(argv[1])
    contract, units = read_contract(pathlib.Path(argv[2]))
    rows = read_table(readme)

    problems = []
    documented = set()
    for ids, words, indices in rows:
        for ident in ids:
            documented.add(ident)
    for ident in sorted(documented - set(contract)):
        problems.append("%s: the README names it, the contract does not" % ident)

    for ids, words, indices in rows:
        where = ids[0] if len(ids) == 1 else "%s (+%d more)" % (ids[0], len(ids) - 1)
        expected_indices = list(range(indices[0], indices[0] + len(words))) if indices else []
        if indices != expected_indices:
            problems.append("%s: the indices read %s, so one is missing or out of order"
                            % (where, ", ".join(str(i) for i in indices)))
        for ident in ids:
            if ident not in contract:
                continue
            want = contract[ident]
            if words != want:
                common = min(len(words), len(want))
                first = next((i for i in range(common) if words[i] != want[i]), common)
                if first < common:
                    detail = "entry %d is `%s` in the README and `%s` in the contract" % (
                        first, words[first], want[first])
                else:
                    detail = "the README lists %d entries, the contract %d" % (len(words), len(want))
                problems.append("%s: %s" % (ident, detail))
                break  # one report per row is enough to find the row

    for ident in sorted(set(contract) - documented):
        problems.append("%s: the contract has it, the README does not" % ident)

    typed_problems, examples = check_typed_table(read_typed_table(readme), contract, units)
    problems += typed_problems

    counts = read_counts(pathlib.Path(argv[2]))
    figure_problems, figures = check_figures(readme.read_text(), *counts)
    problems += figure_problems

    if problems:
        for line in problems:
            sys.stderr.write("readme   %s\n" % line)
        sys.stderr.write("readme   %d problem(s): the README's tables and param_ids.txt disagree\n"
                         % len(problems))
        return 1
    print("readme   %d option parameters, %d typed-text examples and %d figures in "
          "README.md match param_ids.txt" % (len(contract), examples, figures))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
