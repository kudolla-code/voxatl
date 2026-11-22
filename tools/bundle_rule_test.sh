#!/usr/bin/env bash
# Proves the two rules the packaging gates carry in two copies — strays_in, which
# says what should not be in a payload, and missing_in, which says what should be
# and is not — on synthetic trees rather than through a disk image: what it calls a
# stray beside the AU, under a name it already allows, at the two ends of its
# extension list, and which bundles a whole, half-staged and empty payload is
# missing.
#
# Each rule exists twice — in tools/build-dmg.sh and in tools/verify-image.sh —
# because the verifier has to answer on a Mac with no checkout, and the stray rule
# is the one check it may not skip there. That is only safe while the two copies are
# the same function, so the first checks are that each file defines the rule once
# and that the two definitions are identical text. Every tree below is then put to
# one copy: identical text is the stronger claim, because one copy cannot answer
# differently in a branch no tree reaches, while running both would only repeat it.
#
# What it proves is the rules' decisions, not the gates' plumbing: an image, a
# signed bundle and a mounted volume are tools/packaging_gates_test.sh's job.
#
# Usage: bash tools/bundle_rule_test.sh        (exit 0 = every check passed)
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-bundle-rule.XXXXXX")"
checks=0
failures=0

cleanup() { rm -rf "$work"; }
trap cleanup EXIT

ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
expect() { # expect <what> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"
    else fail "$1 (expected '$(printf '%s' "$2" | tr '\n' ',')', got '$(printf '%s' "$3" | tr '\n' ',')')"; fi
}

# ---- the two copies are one rule -------------------------------------------
# Only the functions are compared: each file's comment above them explains why that
# copy exists, and differs on purpose.
extract() { # extract <file> <function>: a definition whose body is indented
    awk -v start="$2() {" '
        index($0, start) == 1 { inside = 1 }
        inside { print }
        inside && /^\}$/ { exit }' "$1"
}

for rule in strays_in missing_in; do
    for copy in build verify; do
        file="$root/tools/verify-image.sh"
        [ "$copy" = build ] && file="$root/tools/build-dmg.sh"
        extract "$file" "$rule" > "$work/$copy-$rule.fn"
        if [ -s "$work/$copy-$rule.fn" ]; then ok "the $copy copy of $rule was found"
        else fail "the $copy copy of $rule was found (no \"$rule() {\" function)"; fi
        # A second definition would make the one compared here a decoy: the file
        # would run its last copy, while the extraction read the first.
        defs="$(grep -cE "^$rule[[:space:]]*\(\)[[:space:]]*\{" "$file" || true)"
        expect "the $copy copy of $rule is defined once" 1 "$defs"
    done
    if diff -u "$work/build-$rule.fn" "$work/verify-$rule.fn" > "$work/$rule.diff" 2>&1; then
        ok "the two copies of $rule are identical"
    else
        fail "the two copies of $rule are identical"; sed -n '1,12p' "$work/$rule.diff"
    fi
done

# One copy of each, from the file that has to answer without the other: the
# verifier's strays_in, and the packaging run's gate around the rules.
. "$work/verify-strays_in.fn"

allowed=("Plug-Ins/VoxAtl.component" "Plug-Ins/VoxAtl.vst3")

tree() { # tree <name>: an empty tree with the two bundles a stage is allowed
    local dir="$work/$1"
    mkdir -p "$dir/Plug-Ins/VoxAtl.component/Contents" \
             "$dir/Plug-Ins/VoxAtl.vst3/Contents" \
             "$dir/VoxAtl.app/Contents/MacOS"
    printf '%s\n' "$dir"
}

# rule <name> <tree> <expected>: the rule must return exactly <expected>
rule() {
    local name="$1" dir="$2" want="$3" got
    got="$(strays_in "$dir" "${allowed[@]}")"
    expect "$name" "$want" "$got"
}

# ---- the trees -------------------------------------------------------------
d="$(tree clean)"
rule "a stage holding only the AU and the VST3" "$d" ""

d="$(tree beside-the-au)"
mkdir -p "$d/Plug-Ins/VoxAtl.aaxplugin/Contents"
rule "an AAX beside the AU" "$d" "Plug-Ins/VoxAtl.aaxplugin"

d="$(tree same-name-folder)"
mkdir -p "$d/VoxAtl.app/Contents/PlugIns/VoxAtl.component/Contents"
rule "the allowed bundle's name in a folder that is not the one allowed" "$d" \
    "VoxAtl.app/Contents/PlugIns/VoxAtl.component"

d="$(tree every-extension)"
mkdir -p "$d/A.vst/Contents" "$d/B.clap/Contents" "$d/C.aaxplugin/Contents"
rule "one bundle per extension a host loads" "$d" "A.vst
B.clap
C.aaxplugin"

# A root bundle and one nested two folders down, in one tree: depth and the sorted
# order of a multi-line answer, without a tree that only repeats one of them.
d="$(tree several-deep)"
mkdir -p "$d/Zed.component/Contents" "$d/Plug-Ins/Deep/VoxAtl.vst3/Contents"
rule "a nest and a root bundle together, in path order" "$d" "Plug-Ins/Deep/VoxAtl.vst3
Zed.component"

# The trimmed names are the rule's edge, and the list is a host list rather than
# a bundle list: `.aax` is not a bundle at all; `.dpm` is the TDM/PowerPC-era
# format, 32-bit and bound to hardware no Mac this image supports runs; and
# `.component.bak` is not a suffix a host matches. The rule matches names, not
# types, so a file and a folder of the same name are one probe — `Off.dpm` and
# `Hardware.dpm` below stand for both shapes, so the decision holds for a stray
# bundle and not just for a stray name. A format a supported host does load
# belongs in strays_in in both copies, with its own line here; nothing else does.
d="$(tree trimmed-names)"
printf 'not a bundle\n' > "$d/VoxAtl.aax"
printf 'not a bundle\n' > "$d/Off.dpm"
mkdir -p "$d/Hardware.dpm/Contents" "$d/VoxAtl.component.bak/Contents"
rule "names the rule does not match by design (.aax, .dpm, a trimmed .component)" "$d" ""

# Matching is by suffix, not by prefix: a folder whose name merely begins with
# an allowed bundle's is not a bundle a host loads, so it is not a stray either.
d="$(tree same-name-bundle)"
mkdir -p "$d/Plug-Ins/VoxAtl.component.copy/Contents"
rule "a folder whose name begins with an allowed bundle's" "$d" ""

# ---- the gate the rule sits inside ------------------------------------------
# strays_in says what is there that should not be. bundles_only is what the
# packaging run calls, and it also asks what must be there: a tree that is empty or
# half-staged has no strays to find, so without that half the gate would pass as a
# payload that carries nothing else. Its cases below are the presence half's only
# test, which is why they assert the joined message, not the exit status alone.
# The functions and die are taken from the script itself, so this is the gate's own
# wording that is required.
# By braces, not by the first line that is a closing brace: die is written on one
# line, and a rule that waited for a line holding only "}" would swallow the
# script's argument parsing and run it here.
extract_fn() { # extract_fn <file> <name>
    python3 - "$1" "$2" <<'PY'
import sys
lines = open(sys.argv[1]).read().splitlines()
want = sys.argv[2] + "()"
for start, line in enumerate(lines):
    if line.startswith(want):
        out, depth = [line], line.count("{") - line.count("}")
        if not ("{" in line and depth == 0):
            for nxt in lines[start + 1:]:
                out.append(nxt)
                depth += nxt.count("{") - nxt.count("}")
                if depth <= 0:
                    break
        print("\n".join(out))
        sys.exit(0)
PY
}
{
    extract_fn "$root/tools/build-dmg.sh" die
    extract_fn "$root/tools/build-dmg.sh" missing_in
    extract_fn "$root/tools/build-dmg.sh" bundles_only
} > "$work/gate.fn"
for fn in die missing_in bundles_only; do
    if grep -q "^$fn()" "$work/gate.fn"; then ok "the gate's $fn was found"
    else fail "the gate's $fn was found"; fi
done

gate() { # gate <name> <expected exit> <expected text> <tree> [allowed…]
    local name="$1" want_rc="$2" want_text="$3" dir="$4"
    shift 4
    out="$( (. "$work/gate.fn"; bundles_only "$dir" "the image payload" "$@") 2>&1 )"
    local rc=$?
    expect "$name exits $want_rc" "$want_rc" "$rc"
    expect "$name says why" "$want_text" "$out"
}

d="$(tree gate-whole)"
gate "a payload holding both bundles" 0 "" "$d" \
    "Plug-Ins/VoxAtl.component" "Plug-Ins/VoxAtl.vst3"

d="$(tree gate-half)"
rm -rf "$d/Plug-Ins/VoxAtl.vst3"
gate "a half-staged payload" 1 \
    "error: the image payload is missing Plug-Ins/VoxAtl.vst3: nothing was there to check, so nothing was checked" \
    "$d" "Plug-Ins/VoxAtl.component" "Plug-Ins/VoxAtl.vst3"

d="$(tree gate-empty)"
rm -rf "$d/Plug-Ins/VoxAtl.component" "$d/Plug-Ins/VoxAtl.vst3"
gate "an empty payload" 1 \
    "error: the image payload is missing Plug-Ins/VoxAtl.component, Plug-Ins/VoxAtl.vst3: nothing was there to check, so nothing was checked" \
    "$d" "Plug-Ins/VoxAtl.component" "Plug-Ins/VoxAtl.vst3"

d="$(tree gate-stray)"
mkdir -p "$d/Plug-Ins/VoxAtl.aaxplugin/Contents"
gate "a payload that also carries a stray" 1 \
    "error: the image payload carries a bundle that is not the AU or the VST3: Plug-Ins/VoxAtl.aaxplugin" \
    "$d" "Plug-Ins/VoxAtl.component" "Plug-Ins/VoxAtl.vst3"

printf '\nbundle rule  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
