#!/usr/bin/env python3
"""Checks the ranges and option lists a built plug-in reports against the contract.

`param_ids` guards the parameter table in the build tree; it is compiled from
`ChainParams.h` and says nothing about what a *bundle* contains. `host_test
--ranges` loads the bundle the way a DAW does and prints, for every parameter:

  range <format> <id> <name> <text at the bottom> <text at the top>
  opts  <format> <id> <name> <label|label|...>

The first carries the bounds and unit of a continuous parameter ("-60.00 dB"),
the second the whole list of a discrete one ("Off|On", "C|C#|D|...",
"1x|2x|4x"). This compares both against `Tests/param_ids.txt`:

  param_ranges.py <manifest> <dump> [bundle ...]

Exit 1 if a parameter's bounds, unit or option list differ from the manifest, or
if a parameter the manifest records is missing from a format.

The bundles are held to the same rule the literal guard and the decoder
crosscheck use (`editor_stamp.bundle_carries_source_hash`): a bundle that does
not carry this tree's `VOXATL_EDITOR_SHA` was compiled from other editor sources,
so the ranges read out of it say nothing about the source in front of you and it
is reported `STALE` and fails the run rather than being certified. Without that,
a leftover dist/plugins from an earlier build could pass this check while the
tree had already moved — the one thing the check exists to rule out. `host_test
--ranges` applies the same rule to the same hash before it prints its first row,
so a dump made by hand is already held to it; this check keeps the bundles named
on its own command line honest as well.

A discrete parameter's endpoints are names, so its numeric bounds say nothing
about it — the options do: a saved session, an automation lane and a preset all
store the index, so the same index showing a different word is a silent change
of meaning.

One convention is handled rather than reported: a percent parameter stores 0..1
(the panel's unit) while the host prints 0..100 %, so an endpoint matches at
either scale.
"""
import pathlib
import re
import sys

# the same rule the literal guard and the decoder crosscheck apply to a bundle:
# it has to be built from these editor sources before anything read out of it
# counts. One implementation, in editor_stamp, so the three cannot drift.
from editor_stamp import bundle_carries_source_hash

TOLERANCE = 1e-3
NUMBER = re.compile(r"^\s*(-?\d+(?:\.\d+)?)\s*(.*)$")


def read_manifest(path):
    rows = []
    for line in pathlib.Path(path).read_text().splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        fields = line.split("\t")
        if len(fields) < 5:
            continue
        rows.append({
            "id": fields[0], "name": fields[1], "min": fields[2], "max": fields[3],
            "unit": fields[4],
            "choices": fields[5].split("|") if len(fields) > 5 and fields[5] else [],
        })
    return rows


def read_dump(path):
    """(format -> name -> (low text, high text), format -> name -> [labels])"""
    ranges, options = {}, {}
    for line in pathlib.Path(path).read_text().splitlines():
        fields = line.split("\t")
        if fields[0] == "range" and len(fields) == 6:
            _, fmt, _id, name, low, high = fields
            ranges.setdefault(fmt, {})[name.strip()] = (low, high)
        elif fields[0] == "opts" and len(fields) == 5:
            _, fmt, _id, name, labels = fields
            options.setdefault(fmt, {})[name.strip()] = labels.split("|") if labels else []
    return ranges, options


def parse_number(text):
    match = NUMBER.match(text)
    if match is None:
        return None
    return float(match.group(1)), match.group(2).strip()


def main():
    if len(sys.argv) < 3:
        print(__doc__.strip().splitlines()[-1], file=sys.stderr)
        return 2
    manifest = read_manifest(sys.argv[1])
    ranges, options = read_dump(sys.argv[2])

    failures = 0
    for name in sys.argv[3:]:
        bundle = pathlib.Path(name)
        if not bundle.exists():
            print(f"MISSING  {name}")
            failures += 1
        elif not bundle_carries_source_hash(bundle):
            print(f"STALE    {name}  (built from different editor sources than this tree; "
                  f"the ranges in it say nothing about the current source)")
            failures += 1
    if failures:
        # the dump came out of these bundles, so there is nothing to compare that
        # would mean anything: say why and stop rather than printing counts that
        # read like a result
        print(f"\n{failures} bundle(s) missing or built from other sources: rebuild them "
              f"before their ranges are worth comparing.")
        return 1

    for fmt in sorted(ranges):
        seen = ranges[fmt]
        labelled = options.get(fmt, {})
        compared = 0
        listed = 0

        for row in manifest:
            if row["name"] not in seen:
                print(f"MISSING  {fmt}: {row['name']} ({row['id']}) is not in the bundle")
                failures += 1
                continue

            if row["name"] in labelled:
                listed += 1
                got = labelled[row["name"]]
                if got != row["choices"]:
                    failures += 1
                    print(f"OPTIONS  {fmt}: {row['name']:<18} "
                          f"{'|'.join(row['choices']) or '(none recorded)'}"
                          f"  ->  {'|'.join(got)}")
                continue

            if row["choices"]:
                failures += 1
                print(f"OPTIONS  {fmt}: {row['name']:<18} the bundle reports no option list, "
                      f"the manifest records {'|'.join(row['choices'])}")
                continue

            low, high = (parse_number(t) for t in seen[row["name"]])
            if low is None or high is None:
                failures += 1
                print(f"OPTIONS  {fmt}: {row['name']:<18} the bundle shows named endpoints "
                      f"({seen[row['name']][0]!r}, {seen[row['name']][1]!r}) but the manifest "
                      f"records no options for it")
                continue

            compared += 1
            want = (float(row["min"]), float(row["max"]), row["unit"].strip())
            got = (low[0], high[0])

            def same_scale(host_value, stored):
                if abs(host_value - stored) <= TOLERANCE:
                    return True
                # a percent parameter stores 0..1 and prints 0..100 %
                return want[2] == "%" and abs(host_value / 100.0 - stored) <= TOLERANCE

            # both ends: a unit change can land on either endpoint text
            same_unit = (low[1].lower() == want[2].lower()
                         and high[1].lower() == want[2].lower())
            if same_scale(got[0], want[0]) and same_scale(got[1], want[1]) and same_unit:
                continue
            failures += 1
            print(f"CHANGED  {fmt}: {row['name']:<18} {want[0]:g}..{want[1]:g} {want[2]}"
                  f"  ->  {got[0]:g} {low[1]} .. {got[1]:g} {high[1]}")

        print(f"ranges {fmt}: {compared} continuous and {listed} option parameters compared")

    if failures:
        print(f"\n{failures} discrepancy(ies) between the built bundles and {sys.argv[1]}.")
        print("Hosts store plain values and option indices, so a bound, unit or label that")
        print("moved changes what every saved session and preset means. If the change is")
        print("intended, record it with:")
        print(f"    native/build/param_ids {sys.argv[1]} --update")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
