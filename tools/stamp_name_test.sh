#!/usr/bin/env bash
# The stamp a --no-checks run leaves, and the one the verifier refuses.
#
#     bash tools/stamp_name_test.sh        (exit 0 = every check passed)
#
# A run with --no-checks cannot write CHECKS.txt, so it writes a different file
# instead and the verifier names it when it refuses the image. The name is a
# literal in two scripts that never talk to each other: build-dmg.sh writes it and
# verify-image.sh looks for it. Renaming it on either side leaves every other test
# green — the verifier would then refuse every unchecked image with the wrong
# sentence, saying the image carries no record at all.
#
# So the name is read from the producer, a small image is made holding a file of
# exactly that name, and the real verifier is asked about it. The producer's own
# spelling is what the image carries: if it renames, this test refuses to pass
# until the verifier does too, and if the verifier renames, its answer no longer
# names the file the run writes.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }

# The last one it sets: the ordinary run names CHECKS.txt first, and the
# --no-checks branch overwrites that with the stamp this test is about.
name="$(sed -n 's/^ *stamp_name=//p' "$root/tools/build-dmg.sh" | tail -1)"
if [ -n "$name" ]; then
    ok "build-dmg.sh names the stamp it writes: $name"
else
    fail "build-dmg.sh names no stamp file, so a --no-checks run has nothing to leave"
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-stamp.XXXXXX")"
cleanup() {
    hdiutil detach "$work/mnt" -force >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT

if [ -n "$name" ]; then
    mkdir -p "$work/src" "$work/mnt"
    # What a --no-checks run leaves: that file, and no CHECKS.txt beside it.
    printf 'checks          NOT RUN: built with --no-checks --allow-unchecked\n' > "$work/src/$name"
    if hdiutil create -quiet -fs HFS+ -size 8m -volname VoxAtl -srcfolder "$work/src" \
            "$work/unchecked.dmg" >/dev/null 2>&1; then
        ok "an image holding only $name was made"
        out="$(bash "$root/tools/verify-image.sh" "$work/unchecked.dmg" 2>&1)"
        rc=$?
        if [ "$rc" -eq 1 ]; then
            ok "the verifier refuses it (exit 1)"
        else
            fail "the verifier answered $rc, not 1"
        fi
        if printf '%s\n' "$out" | grep -Fq "error: the image carries $name, not CHECKS.txt"; then
            ok "and names the file the run writes"
        else
            fail "and does not say \"the image carries $name, not CHECKS.txt\" (said: $(printf '%s' "$out" | tail -1))"
        fi
        if printf '%s\n' "$out" | grep -Fq "it was built with --no-checks"; then
            ok "and says it was built with --no-checks"
        else
            fail "and does not say the image was built with --no-checks"
        fi
    else
        fail "could not make the image this test needs"
    fi
fi

printf '\nstamp name  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
