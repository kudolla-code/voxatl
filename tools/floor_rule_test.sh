#!/usr/bin/env bash
# Holds the floor rule's two copies to one answer, on the same binaries.
#
# The rule that reads a Mach-O's minimum macOS lives twice:
# tools/verify-image.sh has to answer on a Mac with no checkout, and
# tools/aax_validate.py reads the same headers for the bundle Pro Tools loads.
# They are different code — an awk one-liner over vtool's text, and a block
# parser over the same text — so they cannot be held to each other by comparing
# text, which is what tools/bundle_rule_test.sh does for the payload rules. What
# can be held is the answer: the fixtures below are compiled here and put to
# both, one after the other, and the two answers have to be the same line. Each
# fixture also has a known answer, because two copies that agree on a wrong one
# is not a pass either.
#
# The 10.11 fixture is the case the rule exists for. ld writes
# LC_VERSION_MIN_MACOSX for an x86_64 slice below 10.12 and LC_BUILD_VERSION for
# arm64, which has no deployment target that old, so one file carries both load
# commands and each slice keeps its own claim. That is where a second copy
# drifts: the AAX parser read that command's `version` line by its first word,
# which vtool writes as `cmd`, so the x86_64 floor came back missing and every
# fixture above 11.0 hid it. A single x86_64 slice on the older command, and
# single slices of each architecture, stand for the other two shapes of vtool's
# output — architecture headers for a universal file, none at all for a file of
# one slice.
#
# What it proves is that the two readers answer alike, not that they are right
# about macOS: a change in what vtool prints shows up as the known answers
# moving, and the two would then have to be brought along together rather than
# one at a time.
#
# Usage: bash tools/floor_rule_test.sh        (exit 0 = every check passed)
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-floor-rule.XXXXXX")"
checks=0
failures=0
skips=0

cleanup() { rm -rf "$work"; }
trap cleanup EXIT

ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
skip() { skips=$((skips + 1)); printf 'skip  %s (%s)\n' "$1" "$2"; }
expect() { # expect <what> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"
    else fail "$1 (expected '$2', got '$3')"; fi
}

# ---- the two readers --------------------------------------------------------
# The verifier's copy first: it is extracted from the file rather than restated,
# so this test reads whatever the verifier would run. A second definition would
# make the one extracted here a decoy — the script would run its last copy while
# this read the first — so the count is checked too.
. "$root/tools/extract_fn.sh"
if extract_fn "$root/tools/verify-image.sh" floors_in > "$work/floors_in.fn"; then
    ok "the verifier's floors_in was found"
else
    fail "the verifier's floors_in was found (no \"floors_in() {\" function)"
fi
defs="$(grep -cE '^floors_in[[:space:]]*\(\)[[:space:]]*\{' "$root/tools/verify-image.sh" || true)"
expect "the verifier defines floors_in once" 1 "$defs"
. "$work/floors_in.fn"

# The validator's, asked as the module it is: floors_of splits vtool's output on
# its architecture headers and answers one floor per slice, so its answer is
# turned into the same line floors_in gives — trimmed the way the record writes
# it, sorted, deduplicated — before the two are compared. With "slices" it keeps
# the architecture names, which is how the mixed fixture is shown to be two
# claims rather than one.
cat > "$work/aax_floors.py" <<'PY'
"""tools/aax_validate.py's floor answer, in the form tools/verify-image.sh gives."""
import importlib.util
import pathlib
import re
import sys

spec = importlib.util.spec_from_file_location("aax_validate", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
floors = module.floors_of(pathlib.Path(sys.argv[2]), sys.argv[3].split()) or {}
if len(sys.argv) > 4 and sys.argv[4] == "slices":
    print(" ".join("%s=%s" % (arch, floors[arch]) for arch in sorted(floors)))
else:
    print(" ".join(sorted({re.sub(r"(\.0)+$", "", floor) for floor in floors.values()})))
PY

# ---- the fixtures -----------------------------------------------------------
for tool in cc lipo vtool; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        skip "the floor rule's two copies" "$tool is not on PATH, so no fixture binary can be built or read"
        printf '\nfloor_rule  %d checks, %d failures, %d skipped\n' "$checks" "$failures" "$skips"
        exit 0
    fi
done
if ! command -v python3 >/dev/null 2>&1; then
    skip "the floor rule's two copies" "python3 is not on PATH, so tools/aax_validate.py cannot be asked"
    printf '\nfloor_rule  %d checks, %d failures, %d skipped\n' "$checks" "$failures" "$skips"
    exit 0
fi

# One empty translation unit: the floor is in the load commands, so what the
# binary does is nothing.
cat > "$work/floor.c" <<'C'
void voxatl_floor_fixture(void) {}
C

compile() { # compile <binary> <deployment target> <arch flags…>
    local out="$1" target="$2"
    shift 2
    cc "$@" -mmacosx-version-min="$target" -dynamiclib -o "$out" "$work/floor.c" \
        2> "$work/cc.log" \
        || { fail "the fixture $out compiles: $(tail -2 "$work/cc.log")"; return 1; }
}
compile "$work/universal-12.dylib" 12.0 -arch x86_64 -arch arm64 || exit 1
# ld will not put arm64 below its first macOS, so this one link yields an x86_64
# slice at 10.11 on the older load command and an arm64 slice at 11.0 on the
# newer one — the mixed file that hid the bug.
compile "$work/mixed-10.11.dylib" 10.11 -arch x86_64 -arch arm64 || exit 1
compile "$work/x86-10.11.dylib" 10.11 -arch x86_64 || exit 1
compile "$work/arm64-12.dylib" 12.0 -arch arm64 || exit 1

# ---- the same question to both ----------------------------------------------
# ask <name> <binary> <the floors both must read>
ask() {
    local name="$1" binary="$2" want="$3" mine theirs
    mine="$(floors_in "$binary" 2>/dev/null || true)"
    expect "the verifier's rule reads $name" "$want" "$mine"
    theirs="$(python3 "$work/aax_floors.py" "$root/tools/aax_validate.py" \
        "$binary" "$(lipo -archs "$binary" 2>/dev/null || true)" 2>&1 || true)"
    expect "aax_validate.py reads $name the same" "$mine" "$theirs"
}

ask "a universal binary linked at 12.0" "$work/universal-12.dylib" "12"
ask "one link at 10.11, a floor per load command" "$work/mixed-10.11.dylib" "10.11 11"
ask "a single x86_64 slice on the older load command" "$work/x86-10.11.dylib" "10.11"
ask "a single arm64 slice" "$work/arm64-12.dylib" "12"

# The mixed answer is a set of two, and a set would read the same if both slices
# claimed the same floor: the per-slice answer is what says the fixture is the
# case that hid the bug rather than an accidental repeat.
expect "the mixed bundle is two claims, one per slice" "arm64=11.0 x86_64=10.11" \
    "$(python3 "$work/aax_floors.py" "$root/tools/aax_validate.py" \
        "$work/mixed-10.11.dylib" "x86_64 arm64" slices 2>&1 || true)"

# A file with no Mach-O headers: neither reader may invent a floor for it, and a
# skip from one side read as an empty answer would pass as agreement with the
# other.
printf 'not a Mach-O file\n' > "$work/plain.bin"
expect "the verifier's rule answers nothing for a file with no headers" "" \
    "$(floors_in "$work/plain.bin" 2>/dev/null || true)"
expect "and aax_validate.py answers nothing for it too" "" \
    "$(python3 "$work/aax_floors.py" "$root/tools/aax_validate.py" \
        "$work/plain.bin" "x86_64 arm64" 2>/dev/null || true)"

printf '\nfloor_rule  %d checks, %d failures' "$checks" "$failures"
[ "$skips" -eq 0 ] || printf ', %d skipped' "$skips"
printf '\n'
[ "$failures" -eq 0 ]
