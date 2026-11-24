#!/usr/bin/env python3
"""Holds the README's test counts to the logs the packaging run produces, and the
bench's matrix size to the baseline that lists it.

`native/README.md` states what each test reported — "**26 checks, 0 failures**",
"**0 failures**", "**50 checks, 0 failures**" — and those numbers are the only
place a reader can see the size of the suite without building it. Nothing held
them: `host_test` sat at "49 checks" in the README for a while after it had
become 50, and it was found by reading a run rather than by any check. The
root `README.md` quotes the same `host_test` figure in its own words ("lists all
80 parameters: 50 checks, 0 failures"), so it is held to the same log: a number
stated twice rots in whichever place is not being watched.

This compares each sentence with the tail of the log that test writes:

    python3 native/Tools/readme_counts.py chain.log preset.log host.log
    python3 native/Tools/readme_counts.py --root . /tmp/a.log /tmp/b.log /tmp/c.log /tmp/d.log /tmp/e.log

The logs are positional: chain, preset and host always, then the state round trip
and the panel's self-test in that order. A log named `-` is a suite that did not run
for the figure the READMEs state — the host test over the VST3 alone on a machine
that cannot open the Audio Unit, say. It is reported as not run and its sentences
are left alone, and the packaging run's record says why that figure is the desk
run's.

A sentence that has disappeared is a failure too, for the same reason the option
table's is: a number nothing repeats is a number that can drift back. A log that
reports failures fails the check as well — the README says every suite is clean,
so the tool refuses to certify a run that was not.

One figure is not a log's: `cpu_bench` is a desk run, so the packaging gate never
produces its pass counts, but the matrix it walks is not a measurement either — it
is the list in `Tests/cpu_baseline.txt`. A suite may name a `source` file instead of
a log; its sentence is held to the number of configuration rows that file has, so
the README's matrix size and the baseline cannot drift apart without a bench run,
while the pass counts stay unquoted because only a quiet machine can produce them.

The image carries its own READ ME, and its parameter count is one more figure no
log can answer: `packaging/stage/READ ME FIRST.txt` said "the same 74 parameters
as the panel" while the plug-in shipped 80. It is held to `Tests/param_ids.txt`
like `cpu_bench` is held to its baseline — and `native/bootstrap.sh` writes the
contract's count into the text it stages, so the copy inside the image cannot be
the stale one even on a run whose checks were skipped. This is what fails when
the tracked text is the stale copy. Both sides count with `param_manifest.py`'s
rule, so the staged figure and the one checked here cannot come from two
readings of the file.

The suites are a list of what is watched, and a list can be out of date. So every
text a suite quotes from is swept afterwards for any other count of checks,
failures, tests or assertions that no suite sentence accounts for, and each one is a failure: a
number nobody holds is exactly the kind that rots. Counts inside fenced blocks are
left alone — those are transcripts of what a tool printed, not claims about this
build. The panel's self-test is covered like the rest: `tools/selftest_check.py`
runs `runDSPChecks` in headless Chrome and writes the `N checks, M failures` line
this tool reads, so the figure in the README is one that a run produced.

"""
import param_manifest
import pathlib
import re
import sys


def count_baseline(path):
    """How many configurations the bench's checked-in baseline lists."""
    return len(re.findall(r"^\d+\t\d+\t\d+\t[\d.]+$",
                          pathlib.Path(path).read_text(), re.MULTILINE))


# Each entry: which README states it, the wording, and the test log the truth
# comes from (the panel's self-test reports its checks in the browser, and
# tools/selftest_check.py writes that line to a log). A suite with a `source`
# reads no log: its `counts` is a function that counts that file's rows.
# `unit` is what a single-number sentence is counting: `preset_test` prints
# failures only, so its sentence carries one number and means failures.
SUITES = (
    {
        "name": "chain_test",
        "readme": "native/README.md",
        "sentence": re.compile(r"`build/chain_test`: \*\*(\d+) checks, (\d+) failures\*\*"),
        "log": "chain",
        "counts": re.compile(r"(\d+) checks, (\d+) failures"),
        "unit": "failures",
    },
    {
        "name": "preset_test",
        "readme": "native/README.md",
        "sentence": re.compile(r"`build/preset_test_artefacts/Release/preset_test`: "
                               r"\*\*(\d+) failures\*\*"),
        "log": "preset",
        "counts": re.compile(r"^(\d+) failures", re.MULTILINE),
        "unit": "failures",
    },
    {
        "name": "host_test",
        "readme": "native/README.md",
        "sentence": re.compile(r"`host_test`: \*\*(\d+) checks, (\d+) failures\*\*"),
        "log": "host",
        "counts": re.compile(r"(\d+) checks, (\d+) failures"),
        "unit": "failures",
    },
    {
        # the root README says the same thing in its own words, on one line that
        # wraps after the figure: the whole sentence, not the number, is the anchor
        "name": "host_test",
        "readme": "README.md",
        # the parameter count is not the anchor: it moves whenever a band or a
        # crossover is added, and anchoring on it made a correct README look like
        # a sentence that had gone missing. The checks figure is what is held.
        "sentence": re.compile(r"lists all \d+ parameters: (\d+)\s+checks, (\d+) failures"),
        "log": "host",
        "counts": re.compile(r"(\d+) checks, (\d+) failures"),
        "unit": "failures",
    },
    {
        # host_test --state is a separate run with its own log, and its figure sat
        # in the README as a number nothing held until the state log was passed in.
        "name": "host_test --state",
        "readme": "native/README.md",
        "sentence": re.compile(r"`host_test --state`: \*\*(\d+) checks, (\d+) failures\*\*"),
        "log": "state",
        "counts": re.compile(r"(\d+) checks, (\d+) failures"),
        "unit": "failures",
    },
    {
        # the same host_test figure, quoted once more where the latency claim is
        # made: a second copy of a count is a second place it can rot, so it is
        # held to the host log as well rather than left as prose.
        "name": "host_test",
        "readme": "native/README.md",
        "sentence": re.compile(r"\((\d+) checks, (\d+) failures, AU and VST3\)"),
        "log": "host",
        "counts": re.compile(r"(\d+) checks, (\d+) failures"),
        "unit": "failures",
    },
    {
        # the panel's self-test, run in a headless browser by
        # tools/selftest_check.py: it reports how many checks it made and how many
        # failed, and the README states the first of those
        "name": "panel self-test",
        "readme": "README.md",
        "sentence": re.compile(r"measures (\d+) checks"),
        "log": "selftest",
        "counts": re.compile(r"(\d+) checks, (\d+) failures"),
        "unit": "checks",
    },
    {
        # cpu_bench's size is the one figure the packaging run can hold without
        # timing anything: every configuration a run walks is a row of the
        # checked-in baseline, so the README's "54 configurations" is compared
        # with that file rather than with a log this gate never writes.
        "name": "cpu_bench",
        "readme": "native/README.md",
        "sentence": re.compile(r"`build/cpu_bench`: \*\*(\d+) configurations\*\*"),
        "source": "native/Tests/cpu_baseline.txt",
        "counts": count_baseline,
        "unit": "configurations",
    },
    {
        # the READ ME a downloader reads first, staged into dist/stage and
        # shipped inside the DMG: it said 74 parameters while the plug-in had 80,
        # and nothing inside the image compared the two. The manifest the build
        # already guards is what counts, here and in native/bootstrap.sh.
        "name": "parameters",
        "readme": "packaging/stage/READ ME FIRST.txt",
        # the sentence itself is param_manifest's, so the words bootstrap.sh
        # writes the count into and the words held here are one pattern
        "sentence": param_manifest.PARAMETER_SENTENCE,
        "source": "native/Tests/param_ids.txt",
        # the row rule, and so the number, is param_manifest's — the same one
        # bootstrap.sh stages the READ ME with, rather than a second reading here
        "counts": param_manifest.count,
        "unit": "parameters",
    },
)

# Any other sentence reporting how much a test found is a number nothing holds,
# which is how the "49" survived. These are the shapes a count takes in prose;
# fenced blocks are exempt, because they are transcripts of output (the editor
# reader's own `# 10 of 10 checks passed` is one), not claims about this build.
COUNT = re.compile(r"\b(\d+)\s+(checks?|failures?|tests?|assertions?)\b")
FENCE = re.compile(r"^```[^\n]*\n.*?^```", re.MULTILINE | re.DOTALL)

def describe(counts, unit="failures"):
    """A count pair the way the README words it."""
    if len(counts) == 2:
        return "%d checks, %d failures" % counts
    return "%d %s" % (counts[0], unit)


def read_tail(path, pattern):
    """The counts a log reports: its last matching line, not its first.

    `host_test` prints one summary per bundle plus a combined one, so the line
    that counts is the last one it wrote.
    """
    try:
        text = pathlib.Path(path).read_text(errors="replace")
    except OSError:
        return None
    found = list(pattern.finditer(text))
    if not found:
        return None
    return tuple(int(group) for group in found[-1].groups())


def uncovered(text, covered):
    """The test counts this file states that no suite sentence accounts for.

    A count inside a fenced block is a transcript of what a tool printed, not a
    claim about this build, so it is left alone. Everything else is a number
    somebody has to keep true, and a number nobody checks is the one that rots.
    """
    fenced = [match.span() for match in FENCE.finditer(text)]
    found = []
    seen = set()
    for match in COUNT.finditer(text):
        start, stop = match.span()
        if any(low <= start and stop <= high for low, high in covered):
            continue
        if any(low <= start and stop <= high for low, high in fenced):
            continue
        line_start = text.rfind("\n", 0, start) + 1
        line_end = text.find("\n", stop)
        line = " ".join(text[line_start:line_end if line_end >= 0 else len(text)].split())
        if len(line) > 96:
            line = line[:93].rstrip() + "…"
        if line in seen:
            continue
        seen.add(line)
        found.append('"%s"' % line)
    return found


def print_counts(root):
    """The figures the READMEs state, for a note that quotes them.

    No log is read: this prints what the READMEs claim, and the check below is
    what holds a claim to the run that produced it. `tools/state_at_head.sh`
    prints these through this function, so a note it helps write cannot read the
    figures out of the READMEs a second way and drift from the ones checked here.
    """
    texts = {}
    problems = []
    for suite in SUITES:
        name = suite["readme"]
        if name not in texts:
            try:
                texts[name] = (root / name).read_text()
            except OSError:
                texts[name] = None
        text = texts[name]
        if text is None:
            problems.append("%s cannot be read" % name)
            continue
        match = suite["sentence"].search(text)
        if match is None:
            problems.append("%s no longer states %s" % (name, suite["name"]))
            continue
        said = tuple(int(group) for group in match.groups())
        print("counts  %s  %s  (%s)"
              % (suite["name"], describe(said, suite["unit"]), name))
    for line in problems:
        sys.stderr.write("readme   %s\n" % line)
    return 1 if problems else 0


def main(argv):
    rest = list(argv[1:])
    # the READMEs are the ones this repository ships, so they are addressed from
    # the repository root rather than guessed from the log paths
    root = pathlib.Path(__file__).resolve().parents[2]
    usage = ("usage: readme_counts.py [--root DIR] chain.log preset.log host.log "
             "state.log selftest.log\n")
    if "--root" in rest:
        at = rest.index("--root")
        if at + 1 >= len(rest):
            sys.stderr.write(usage)
            return 2
        root = pathlib.Path(rest[at + 1])
        del rest[at:at + 2]
    if rest == ["--counts"]:
        return print_counts(root)
    # Five logs, in this order: the state and self-test slots are passed together,
    # with `-` for one that did not run; a log is never guessed at from position.
    names = ("chain", "preset", "host", "state", "selftest")
    if len(rest) != len(names):
        sys.stderr.write(usage)
        return 2
    logs = dict(zip(names, rest))

    texts = {}
    for suite in SUITES:
        path = root / suite["readme"]
        if suite["readme"] in texts:
            continue
        try:
            texts[suite["readme"]] = path.read_text()
        except OSError:
            sys.stderr.write("readme   %s cannot be read\n" % path)
            return 2

    problems = []
    skipped = []
    per_file = {}
    covered = {}
    for suite in SUITES:
        text = texts[suite["readme"]]
        stated = list(suite["sentence"].finditer(text))
        covered.setdefault(suite["readme"], []).extend(match.span() for match in stated)
        where = "%s: %s" % (suite["readme"], suite["name"])
        if not stated:
            problems.append("%s: it no longer states its result, so nothing holds the "
                            "number" % where)
            continue
        if "source" in suite:
            # a source suite counts the file itself; a log suite matches its tail
            try:
                actual = (suite["counts"](root / suite["source"]),)
            except OSError:
                problems.append("%s: %s cannot be read" % (where, suite["source"]))
                continue
        else:
            log_path = logs.get(suite["log"])
            if log_path is None or log_path == "-":
                # not run this time (no browser to run it in, or the host test was
                # handed the VST3 alone): the packaging run says so in its own
                # record, and said so before reaching this tool. One name can
                # anchor more than one sentence, so report it once.
                if suite["name"] not in skipped:
                    skipped.append(suite["name"])
                continue
            actual = read_tail(log_path, suite["counts"])
            if actual is None:
                problems.append("%s: %s carries no count" % (where, log_path))
                continue
            if actual[-1] != 0:
                problems.append("%s: the log reports %d failure(s); the README says none"
                                % (where, actual[-1]))
        for match in stated:
            said = tuple(int(group) for group in match.groups())
            if len(said) == len(actual):
                want = actual
            elif suite["unit"] == "checks":
                want = actual[:len(said)]      # "measures 28 checks"
            else:
                want = actual[-len(said):]     # "0 failures"
            if said != want:
                problems.append("%s: the README says %s; the truth is %s"
                                % (where, describe(said, suite["unit"]),
                                   describe(want, suite["unit"])))
            else:
                per_file.setdefault(suite["readme"], []).append(
                    "%s %s" % (suite["name"], describe(want, suite["unit"])))

    # every count the suites do not account for
    for name, text in texts.items():
        for line in uncovered(text, covered.get(name, [])):
            problems.append("%s: a test count nothing checks: %s" % (name, line))

    if problems:
        for line in problems:
            sys.stderr.write("readme   %s\n" % line)
        sys.stderr.write("readme   %d problem(s): the READMEs' test counts and the logs "
                         "disagree\n" % len(problems))
        return 1
    summary = "; ".join("%s: %s" % (name, ", ".join(items)) for name, items in per_file.items())
    if skipped:
        summary += "; not run: %s" % ", ".join(skipped)
    print("readme   %s — every test count the READMEs quote matches what holds it" % summary)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
