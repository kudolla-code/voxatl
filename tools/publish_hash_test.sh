#!/usr/bin/env bash
# Proves the checksum the packaging run publishes beside its image — the pair the
# image's own READ ME FIRST tells a downloader to compare.
#
#   bash tools/publish_hash_test.sh
#
# publish_hash in tools/build-dmg.sh hashes the image from the folder it sits in,
# which is why the sidecar holds a bare filename and not a path: it has to check
# out in whatever folder the two files land in. That is a claim about a file, so it
# is tested on files: the step is taken from the script, the way
# tools/bundle_rule_test.sh takes bundles_only from it, rather than restated here,
# so a change to what it writes fails this. discard_image is taken out with it,
# because the image and the checksum that describes it are one pair.
#
# What it does not prove is a packaging run: no image is built, nothing is signed,
# and the gates' refusals are tools/packaging_gates_test.sh's job.
#
# Usage: bash tools/publish_hash_test.sh        (exit 0 = every check passed)
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-publish-hash.XXXXXX")"
checks=0
failures=0

# The refusal below makes a folder read-only for its length; the trap puts it back
# however this stops, so a run that fails does not leave a directory rm cannot empty.
cleanup() { chmod -R u+w "$work" 2>/dev/null || true; rm -rf "$work"; }
trap cleanup EXIT

ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
expect() { # expect <what> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"
    else fail "$1 (expected '$2', got '$3')"; fi
}
has() { # has <what> <text> <what it must contain>
    if printf '%s' "$2" | grep -Fq -- "$3"; then ok "$1"
    else fail "$1 (no '$3' in: $(printf '%s' "$2" | tr '\n' '|'))"; fi
}

# ---- the steps, taken out of the script that runs them ----------------------
# By braces rather than by the first line that is a closing brace: die and say are
# written on one line, and a rule that waited for a line holding only "}" would
# run past them into the script's argument parsing.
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
    for fn in die say publish_hash discard_image; do
        extract_fn "$root/tools/build-dmg.sh" "$fn"
    done
} > "$work/steps.fn"
for fn in die say publish_hash discard_image; do
    if grep -q "^$fn()" "$work/steps.fn"; then ok "the script's $fn was found"
    else fail "the script's $fn was found"; fi
done

# ---- what it writes beside the image ---------------------------------------
dist="$work/dist"
mkdir -p "$dist"
printf 'an image, standing in for the one hdiutil writes\n' > "$dist/VoxAtl.dmg"
out="$(
    . "$work/steps.fn"
    dmg="$dist/VoxAtl.dmg"
    stamp_note="every check ran; CHECKS.txt says which"
    publish_hash
)"
expect "publish_hash exits 0" 0 "$?"

sidecar="$dist/VoxAtl.dmg.sha256"
if [ -f "$sidecar" ]; then ok "the checksum is beside the image, named for it (VoxAtl.dmg.sha256)"
else fail "the checksum is beside the image, named for it (VoxAtl.dmg.sha256)"; fi
# The whole line, not a parse of it: shasum's own two-space form, the image's hash,
# and the bare name — which is what `shasum -c` reads back and what a path would
# break.
expect "the checksum holds the image's hash and its bare filename" \
    "$( cd "$dist" && shasum -a 256 VoxAtl.dmg )" "$(cat "$sidecar")"

# The point of the bare name: a downloader has the two files and nothing else, in
# a folder that is not the one they were written in.
downloaded="$work/downloaded"
mkdir -p "$downloaded"
cp "$dist/VoxAtl.dmg" "$sidecar" "$downloaded/"
expect "it verifies with shasum -c in another folder, where a download lands" \
    "VoxAtl.dmg: OK" "$( cd "$downloaded" && shasum -a 256 -c VoxAtl.dmg.sha256 2>&1 )"

has "the run says where the checksum is" "$out" \
    "VoxAtl.dmg.sha256 checks it with: shasum -a 256 -c VoxAtl.dmg.sha256"
has "the run prints the hash it wrote" "$out" "sha256 $(cut -d' ' -f1 "$sidecar")"

# ---- and what goes with the image when it is removed -----------------------
(
    . "$work/steps.fn"
    dmg="$downloaded/VoxAtl.dmg"
    discard_image
)
expect "discard_image removes the image" "no" \
    "$([ -e "$downloaded/VoxAtl.dmg" ] && printf yes || printf no)"
expect "the checksum is not left behind when the image is removed" "no" \
    "$([ -e "$downloaded/VoxAtl.dmg.sha256" ] && printf yes || printf no)"

# ---- a folder it cannot write beside ---------------------------------------
# A sidecar that cannot be written has to stop the run rather than let it print a
# hash nothing holds: the image beside it would then be one nobody could check.
locked="$work/locked"
mkdir -p "$locked"
printf 'an image\n' > "$locked/VoxAtl.dmg"
chmod 555 "$locked"
refused="$(
    . "$work/steps.fn"
    dmg="$locked/VoxAtl.dmg"
    stamp_note=""
    publish_hash 2>&1
)"
expect "a folder it cannot write to stops the run" 1 "$?"
chmod 755 "$locked"
has "and says which file could not be written" "$refused" \
    "error: $locked/VoxAtl.dmg.sha256 could not be written beside the image"
expect "and leaves no checksum behind" "no" \
    "$([ -e "$locked/VoxAtl.dmg.sha256" ] && printf yes || printf no)"

printf '\npublish hash  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
