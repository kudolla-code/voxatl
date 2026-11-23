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
# The extraction rule is tools/extract_fn.sh's, shared with
# tools/bundle_rule_test.sh so the two cannot read different text out of one
# script; its exit status is what says a function was found.
. "$root/tools/extract_fn.sh"
: > "$work/steps.fn"
for fn in die say publish_hash discard_image; do
    if extract_fn "$root/tools/build-dmg.sh" "$fn" >> "$work/steps.fn"; then
        ok "the script's $fn was found"
    else
        fail "the script's $fn was found"
    fi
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

# ---- a checksum that does not describe the image ---------------------------
# The write and the read-back are the same tool, so the failure is staged with a
# shasum of our own: it answers the hash with one the image cannot have, and -c
# the way shasum answers when the bytes moved. That is the shape of a hash taken
# before the image's last byte, and the run has to stop rather than publish the
# pair — nothing else would ever compare the two again.
mkdir -p "$work/early" "$work/unchecked"
cat > "$work/early/shasum" <<'STUB'
#!/bin/bash
last=""
for arg in "$@"; do last="$arg"; done
case "$*" in
    *" -c "*) printf '%s: FAILED\n' "$(basename "$last")"; exit 1 ;;
esac
printf '%s  %s\n' "0000000000000000000000000000000000000000000000000000000000000000" \
    "$(basename "$last")"
STUB
chmod +x "$work/early/shasum"
printf 'an image\n' > "$work/unchecked/VoxAtl.dmg"
unchecked="$(
    PATH="$work/early:$PATH"
    . "$work/steps.fn"
    dmg="$work/unchecked/VoxAtl.dmg"
    stamp_note=""
    publish_hash 2>&1
)"
expect "a checksum that does not describe the image stops the run" 1 "$?"
has "and says the two files describe different bytes" "$unchecked" \
    "does not check out against $work/unchecked/VoxAtl.dmg"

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
