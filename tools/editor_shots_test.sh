#!/usr/bin/env bash
# The checked-in screenshots, held to the editor that draws them.
#
#     bash tools/editor_shots_test.sh        (exit 0 = every check passed)
#
# native/Tests/editor_snapshot.cpp renders the editor offscreen and has always
# written these PNGs; nothing compared them with the checked-in copies, and
# four had drifted — the header, the pitch panel, the square-window render, and
# the audio one, which still showed a 1145x767 window the editor no longer opens.
# `editor_snapshot --verify` renders afresh into a scratch folder and compares
# every shot with its checked-in copy; `--refresh` is the one way a reviewed
# editor change replaces them, and it says how far the copy it replaced had
# moved — a render that is consistently wrong draws the same picture every run,
# so the write is the only place it can still be noticed. This suite runs both,
# and proves the failure the
# packaging check would see: a stale copy is named with how many pixels moved, a
# missing one says how to write it, a refresh makes the folder the verify just
# refused pass, and a verify never writes into the folder it is asking about.
#
# It needs a built `editor_snapshot`: the packaging run builds one, and a tree
# with native/build configured gets one made here. A bare checkout has neither,
# and the failure says which command to run rather than pretending to have
# checked anything.
set -u

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$root/tools/keep-logs.sh"

checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
expect() { # expect <what> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"
    else fail "$1 (expected '$2', got '$3')"; fi
}

work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-editor-shots.XXXXXX")"
trap 'keep_logs_if_failed "$failures" "$work"; rm -rf "$work"' EXIT

# The binary the packaging run builds, or one a configured tree can make; a bare
# checkout is told which command to run instead of passing on nothing.
bin="${VOXATL_EDITOR_SNAPSHOT:-}"
if [ -z "$bin" ]; then
    for cand in "$root/native/build/editor_snapshot_artefacts/Release/editor_snapshot" \
                "$root/native/build/editor_snapshot_artefacts/Debug/editor_snapshot" \
                "$root/native/build/editor_snapshot"; do
        [ -x "$cand" ] && { bin="$cand"; break; }
    done
fi
if [ -z "$bin" ] && [ -f "$root/native/build/CMakeCache.txt" ] && command -v python3 >/dev/null 2>&1; then
    ( cd "$root" && python3 -m cmake --build native/build --target editor_snapshot ) \
        > "$work/build.log" 2>&1 || true
    [ -x "$root/native/build/editor_snapshot_artefacts/Release/editor_snapshot" ] \
        && bin="$root/native/build/editor_snapshot_artefacts/Release/editor_snapshot"
fi
if [ -z "$bin" ]; then
    fail "there is no editor_snapshot binary: build one with \`python3 -m cmake --build native/build --target editor_snapshot\`, or point VOXATL_EDITOR_SNAPSHOT at one"
    printf '\neditor shots  %d checks, %d failures\n' "$checks" "$failures"
    exit 1
fi

# 1. The checked-in copies, checked where they are. The hash before and
#    after is the other half: a verify renders into a scratch folder, so a run
#    that wrote into the folder it was asking about would pass while making the
#    answer true.
before="$( cd "$root" && shasum editor-*.png editor-arm64/*.png 2>/dev/null | shasum | cut -d' ' -f1 )"
"$bin" --verify "$root" > "$work/verified.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && grep -Fq 'shots: 16 of 16 checked-in image(s) match the editor' "$work/verified.log"; then
    ok "every checked-in editor screenshot matches a fresh render"
else
    fail "the checked-in screenshots do not match the editor (exit $rc): $(grep -E 'PROBLEM|shots:' "$work/verified.log" | head -4 | tr '\n' '|')"
fi
after="$( cd "$root" && shasum editor-*.png editor-arm64/*.png 2>/dev/null | shasum | cut -d' ' -f1 )"
if [ "$before" = "$after" ]; then
    ok "a verify leaves the folder it is checking untouched"
else
    fail "a verify wrote into the folder it was checking: the screenshots changed under it"
fi

# 2. A folder with a stale copy and a missing one. The rotation is the same
#    picture turned over, so the size is unchanged and only the pixels can tell —
#    which is the case a size check would miss. sips is macOS's own, and this tool
#    renders the editor with AppKit's rasteriser, so it is here on any machine the
#    editor can be built on.
mkdir -p "$work/kept"
cp "$root"/editor-*.png "$work/kept/"
# The set this machine reads is the root's on x86_64 and editor-arm64/ on arm64.
# These cases are about the mechanics — a stale copy, a missing one, a refresh —
# so they copy and damage the set the binary will actually look at; the other
# set's pictures are copied along so a rebase off one architecture's folder to
# the other cannot make them pass by comparing nothing.
kept_set="$work/kept"
case "$(uname -m)" in
    arm64) kept_set="$work/kept/editor-arm64"
           mkdir -p "$kept_set"
           cp "$root"/editor-arm64/*.png "$kept_set/";;
esac
if command -v sips >/dev/null 2>&1; then
    sips -r 180 "$kept_set/editor-eq.png" --out "$work/turned.png" >/dev/null 2>&1 \
        && mv "$work/turned.png" "$kept_set/editor-eq.png"
fi
rm -f "$kept_set/editor-roll.png"
"$bin" --verify "$work/kept" > "$work/stale.log" 2>&1
rc=$?
expect "a stale copy and a missing one fail the verify" 1 "$rc"
if grep -Eq 'PROBLEM  editor-eq\.png [0-9]+ of [0-9]+ px differ' "$work/stale.log"; then
    ok "the stale copy is named, with how many pixels moved"
else
    fail "the stale copy is not named with a pixel count: $(grep 'PROBLEM' "$work/stale.log" | head -3 | tr '\n' '|')"
fi
if grep -Fq 'editor-eq.png' "$work/stale.log" && grep -Fq 'refresh it with `editor_snapshot --refresh`' "$work/stale.log"; then
    ok "and the sentence says which flag replaces it"
else
    fail "a drift does not say how to refresh it"
fi
if grep -Fq 'PROBLEM  editor-roll.png has no checked-in copy' "$work/stale.log"; then
    ok "a screenshot with no checked-in copy is named, not passed over"
else
    fail "a missing checked-in copy is not named: $(grep 'PROBLEM' "$work/stale.log" | head -3 | tr '\n' '|')"
fi
if grep -Fq 'shots: 14 of 16 checked-in image(s) match the editor' "$work/stale.log"; then
    ok "the count says what is left: 14 of 16"
else
    fail "the verify's count is not 14 of 16: $(grep 'shots:' "$work/stale.log" | tail -1)"
fi
fresh="$(sed -n 's/^the fresh render is in //p' "$work/stale.log")"
if [ -n "$fresh" ] && [ -d "$fresh" ]; then
    ok "the failed run leaves its fresh render behind, at the path it names"
    rm -rf "$fresh"
else
    fail "a failed verify does not name a fresh render to look at"
fi

# 3. The refresh is the escape hatch, and it has to be able to work: the folder
#    the verify just refused passes once the shot has been rewritten from this
#    run. Asked from inside the folder, with no argument, which also holds the
#    default directory to the working one.
"$bin" --refresh "$work/kept" > "$work/refresh.log" 2>&1
rc=$?
expect "a refresh writes the checked-in copies" 0 "$rc"
expect "all 16 shots are written back" 16 "$(ls "$kept_set"/editor-*.png | wc -l | tr -d ' ')"
# The write says what it replaced: the share of the picture, not just a count,
# because that is the number a reviewer reads to decide whether this was the
# change they meant. The turned-over copy is the case that matters — its size is
# unchanged, so only the pixels can say it moved.
if command -v sips >/dev/null 2>&1; then
    if grep -Eq 'editor-eq\.png: written \([0-9]+x[0-9]+\), [0-9]+ of [0-9]+ px differ \([0-9]+\.[0-9]%, by up to [0-9]+ of 255\)' "$work/refresh.log"; then
        ok "a refresh says how far the copy it replaced had moved, as a share of the picture"
    else
        fail "a refresh does not say what it wrote over: $(grep 'editor-eq.png' "$work/refresh.log" | head -2 | tr '\n' '|')"
    fi
fi
if grep -Eq 'editor-roll\.png: written \([0-9]+x[0-9]+\), no copy was there to compare' "$work/refresh.log"; then
    ok "and a shot with nothing checked in yet is called new rather than a change"
else
    fail "a refresh of a missing copy does not say so: $(grep 'editor-roll.png' "$work/refresh.log" | head -2 | tr '\n' '|')"
fi
( cd "$work/kept" && "$bin" --verify ) > "$work/recheck.log" 2>&1
rc=$?
expect "the refreshed copies pass the verify that just refused them" 0 "$rc"
if grep -Fq 'shots: 16 of 16 checked-in image(s) match the editor' "$work/recheck.log"; then
    ok "and the default directory is the working one"
else
    fail "a verify with no directory does not read the working directory: $(tail -2 "$work/recheck.log" | tr '\n' '|')"
fi

# 4. The per-architecture set. arm64 rounds glyph edges differently, so its
#    renders live in editor-arm64/ beside the root's. A machine with no folder of
#    its own fails once, naming the folder and the command; a refresh writes that
#    folder alone and leaves the other architecture's pictures untouched.
mkdir -p "$work/arm"
cp "$root"/editor-*.png "$work/arm/"
base_before="$( cd "$work/arm" && shasum editor-*.png | shasum | cut -d' ' -f1 )"
VOXATL_SHOT_ARCH=arm64 "$bin" --verify "$work/arm" > "$work/arm-missing.log" 2>&1
rc=$?
expect "a machine with no renders of its own fails the verify" 1 "$rc"
expect "and it is one failure, not one per shot" 1 \
    "$(grep -c '^  PROBLEM' "$work/arm-missing.log" || true)"
if grep -Fq 'there is no editor-arm64 folder in' "$work/arm-missing.log" \
   && grep -Fq 'record it on an arm64 Mac with `editor_snapshot --refresh`' "$work/arm-missing.log"; then
    ok "and names the folder and the command that records it"
else
    fail "a missing set does not say which folder or how to record it: $(grep 'PROBLEM' "$work/arm-missing.log" | head -2 | tr '\n' '|')"
fi
VOXATL_SHOT_ARCH=arm64 "$bin" --refresh "$work/arm" > "$work/arm-refresh.log" 2>&1
rc=$?
expect "a refresh writes the set for the architecture it runs on" 0 "$rc"
expect "all 16 renders land in editor-arm64/" 16 \
    "$(ls "$work/arm/editor-arm64"/editor-*.png 2>/dev/null | wc -l | tr -d ' ')"
base_after="$( cd "$work/arm" && shasum editor-*.png | shasum | cut -d' ' -f1 )"
expect "and the other architecture's pictures are untouched" "$base_before" "$base_after"
VOXATL_SHOT_ARCH=arm64 "$bin" --verify "$work/arm" > "$work/arm-recheck.log" 2>&1
rc=$?
expect "the set just recorded passes the verify that refused it" 0 "$rc"
if grep -Fq 'shots: 16 of 16 checked-in image(s) match the editor' "$work/arm-recheck.log"; then
    ok "and that architecture counts 16 of 16"
else
    fail "the recorded set does not count 16 of 16: $(grep 'shots:' "$work/arm-recheck.log" | tail -1)"
fi

# 5. A flag it does not know is an error rather than a folder, so a typo cannot
#    quietly render into a directory named after it; and the three ways in are
#    the only ones, so two modes at once cannot pick the writer for a reader and
#    a second folder cannot be dropped without a word.
bad=""
for args in "--bogus" "--verify --refresh" "one two"; do
    # unquoted on purpose: the words are one invocation's separate arguments
    "$bin" $args > "$work/usage.log" 2>&1
    rc=$?
    { [ "$rc" -eq 2 ] && grep -Fq 'usage: editor_snapshot' "$work/usage.log"; } \
        || bad="$bad '$args' (exit $rc)"
done
expect "an unknown flag, two modes at once and a second folder are all refused" "" "$bad"

printf '\neditor shots  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
