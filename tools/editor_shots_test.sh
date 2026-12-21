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
# The two sets are held together too: a refresh writes one architecture's folder,
# so a reviewed change refreshed on one machine leaves the other set as the old
# picture, and that machine then reports sixteen problems with no hint. A copied
# pair with a missing name, a resized shot and the screen-sized audio shot at the
# other machine's size drives what that check says. Another copied pair damages
# the set this machine does not read: a rotated shot has pixels past the tolerant
# 8-step limit, and a broad 3-step shift stays under that limit but moves too large
# a share of the pixels, so both halves of the cross-set pixel rule are asked.
# Each set's provenance is written by a refresh; verify checks its macOS
# version/build and runner image before the pixel comparison, so a mismatch is
# one clear message instead of sixteen unexplained pixel failures. On a local
# machine it still requires the file and all four fields, but does not compare
# the recorded runner's values. VOXATL_RUNNER_IMAGE_DATA points currentProvenance
# at a fixture in the runner's own imagedata.json shape, so both the parser and
# the mismatch branches are tested on any machine.
#
# It needs a built `editor_snapshot`: the packaging run builds one, and a tree
# with native/build configured gets one made here. A bare checkout has neither,
# and the failure says which command to run rather than pretending to have
# checked anything.
set -u

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$root/tools/keep-logs.sh"

# The audio shot is the rack at the width it fits to its screen, so it follows
# the display unless the screen is pinned. Stand in the same 1440x900 screen the
# live capture uses: every runner then renders the checked-in 1240x831 audio
# shot instead of a size that changes with the machine.
export VOXATL_STANDIN_SCREEN="${VOXATL_STANDIN_SCREEN:-1440x900}"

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

# A caller's VOXATL_SHOT_FRESH belongs to the first verify only: the later runs here
# must not overwrite the folder a failing CI job uploads with their own scratch renders.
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
before="$( cd "$root" && shasum editor-*.png editor-provenance.txt editor-arm64/*.png editor-arm64/provenance.txt 2>/dev/null | shasum | cut -d' ' -f1 )"
"$bin" --verify "$root" > "$work/verified.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && grep -Fq 'shots: 16 of 16 checked-in image(s) match the editor' "$work/verified.log"; then
    ok "every checked-in editor screenshot matches a fresh render"
else
    fail "the checked-in screenshots do not match the editor (exit $rc): $(grep -E 'PROBLEM|shots:' "$work/verified.log" | head -4 | tr '\n' '|')"
fi
after="$( cd "$root" && shasum editor-*.png editor-provenance.txt editor-arm64/*.png editor-arm64/provenance.txt 2>/dev/null | shasum | cut -d' ' -f1 )"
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
cp "$root/editor-provenance.txt" "$work/kept/"
# The set this machine reads is the root's on x86_64 and editor-arm64/ on arm64.
# These cases are about the mechanics — a stale copy, a missing one, a refresh —
# so they copy and damage the set the binary will actually look at; the other
# set's pictures are copied along so a rebase off one architecture's folder to
# the other cannot make them pass by comparing nothing.
kept_set="$work/kept"
case "$(uname -m)" in
    arm64) kept_set="$work/kept/editor-arm64"
           mkdir -p "$kept_set"
           cp "$root"/editor-arm64/*.png "$kept_set/"
           cp "$root/editor-arm64/provenance.txt" "$kept_set/";;
esac
if command -v sips >/dev/null 2>&1; then
    sips -r 180 "$kept_set/editor-eq.png" --out "$work/turned.png" >/dev/null 2>&1 \
        && mv "$work/turned.png" "$kept_set/editor-eq.png"
fi
# The renders a failing verify drew are what a CI run uploads, since a runner
# ends with the machine and the pixel counts are not a picture. Here the folder is
# named for it the way the editor job names it, so the hook is what is checked:
# the run has to draw there and say so, not into a random /tmp folder.
fresh_named="$work/fresh-named"
rm -f "$kept_set/editor-roll.png"
VOXATL_SHOT_FRESH="$fresh_named" "$bin" --verify "$work/kept" > "$work/stale.log" 2>&1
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
else
    fail "a failed verify does not name a fresh render to look at"
fi
# TMPDIR ends in a slash here, so the name this suite builds has `//` in it and
# the tool prints the path without the extra slash: the two are the same folder.
if [ "$fresh" = "$(printf '%s' "$fresh_named" | tr -s '/')" ]; then
    ok "and the folder it drew into is the one it was told"
else
    fail "the fresh renders did not go to the named folder (printed '$fresh')"
fi
if [ "$(ls "$fresh_named"/editor-*.png 2>/dev/null | wc -l | tr -d ' ')" = 16 ]; then
    ok "and all sixteen renders of what it drew are there to upload"
else
    fail "the named folder holds $(ls "$fresh_named"/editor-*.png 2>/dev/null | wc -l | tr -d ' ') renders, not 16"
fi
rm -rf "$fresh_named"

# 3. The refresh is the escape hatch, and it has to be able to work: the folder
#    the verify just refused passes once the shot has been rewritten from this
#    run. Asked from inside the folder, with no argument, which also holds the
#    default directory to the working one.
"$bin" --refresh "$work/kept" > "$work/refresh.log" 2>&1
rc=$?
expect "a refresh writes the checked-in copies" 0 "$rc"
expect "all 16 shots are written back" 16 "$(ls "$kept_set"/editor-*.png | wc -l | tr -d ' ')"
# A refresh writes only the running architecture's set. On arm64 the root copy
# in this fixture is the other set; bring it up to the refreshed arm64 pictures
# so the recheck tests the refresh instead of the fixture's old damaged pair.
if [ "$(uname -m)" = arm64 ]; then
    cp "$kept_set"/editor-*.png "$work/kept/"
fi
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
( cd "$work/kept" && VOXATL_SHOT_FRESH= "$bin" --verify ) > "$work/recheck.log" 2>&1
rc=$?
expect "the refreshed copies pass the verify that just refused them" 0 "$rc"
if grep -Fq 'shots: 16 of 16 checked-in image(s) match the editor' "$work/recheck.log"; then
    ok "and the default directory is the working one"
else
    fail "a verify with no directory does not read the working directory: $(tail -2 "$work/recheck.log" | tr '\n' '|')"
fi
if [ "$(uname -m)" = x86_64 ]; then
    prov_x86="$work/kept/editor-provenance.txt"
    if [ -f "$prov_x86" ] \
       && grep -Fq "macOS version: $(sw_vers -productVersion)" "$prov_x86" \
       && grep -Eq '^macOS build: .+' "$prov_x86" \
       && grep -Eq '^runner image: .+' "$prov_x86" \
       && grep -Eq '^runner image version: .+' "$prov_x86"; then
        ok "an x86_64 refresh writes editor-provenance.txt beside the root renders"
    else
        fail "an x86_64 refresh did not write complete editor-provenance.txt: $(tr '\n' '|' < "$prov_x86" 2>/dev/null)"
    fi
fi

# 4. The per-architecture set. arm64 rounds glyph edges differently, so its
#    renders live in editor-arm64/ beside the root's. A machine with no folder of
#    its own fails once, naming the folder and the command; a refresh writes that
#    folder alone and leaves the other architecture's pictures untouched.
mkdir -p "$work/arm"
cp "$root"/editor-*.png "$work/arm/"
cp "$root/editor-provenance.txt" "$work/arm/"
runner_fixture="$work/runner-imagedata.json"
cat > "$runner_fixture" <<'JSON'
[
  {
    "group": "Operating System",
    "detail": "macOS\n15.8.3\n24H241"
  },
  {
    "group": "Runner Image",
    "detail": "Image: macos-15-arm64\nVersion: 20261215.0602.1\nIncluded Software: https://example.test\nImage Release: https://example.test"
  }
]
JSON
base_before="$( cd "$work/arm" && shasum editor-*.png | shasum | cut -d' ' -f1 )"
VOXATL_SHOT_ARCH=arm64 VOXATL_SHOT_FRESH= "$bin" --verify "$work/arm" > "$work/arm-missing.log" 2>&1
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
VOXATL_SHOT_ARCH=arm64 VOXATL_RUNNER_IMAGE_DATA="$runner_fixture" \
    "$bin" --refresh "$work/arm" > "$work/arm-refresh.log" 2>&1
rc=$?
expect "a refresh writes the set for the architecture it runs on" 0 "$rc"
expect "all 16 renders land in editor-arm64/" 16 \
    "$(ls "$work/arm/editor-arm64"/editor-*.png 2>/dev/null | wc -l | tr -d ' ')"
base_after="$( cd "$work/arm" && shasum editor-*.png | shasum | cut -d' ' -f1 )"
expect "and the other architecture's pictures are untouched" "$base_before" "$base_after"
VOXATL_SHOT_ARCH=arm64 VOXATL_RUNNER_IMAGE_DATA="$runner_fixture" \
    VOXATL_SHOT_FRESH= "$bin" --verify "$work/arm" > "$work/arm-recheck.log" 2>&1
rc=$?
expect "the set just recorded passes the verify that refused it" 0 "$rc"
if grep -Fq 'shots: 16 of 16 checked-in image(s) match the editor' "$work/arm-recheck.log"; then
    ok "and that architecture counts 16 of 16"
else
    fail "the recorded set does not count 16 of 16: $(grep 'shots:' "$work/arm-recheck.log" | tail -1)"
fi

# 4b. Each set records the macOS version/build and runner image that drew it.
#     A refresh writes provenance beside the PNGs, and a verify whose recorded
#     macOS or runner image differs from this machine reports that once instead
#     of sixteen pixel failures. The hosted runner is simulated with a fixture in
#     the runner's own imagedata.json shape.
prov="$work/arm/editor-arm64/provenance.txt"
if [ -f "$prov" ]; then
    ok "an arm64 refresh writes provenance.txt beside the renders"
else
    fail "an arm64 refresh wrote no provenance.txt"
fi
expect "provenance records the macOS version that made the set" \
    "macOS version: $(sw_vers -productVersion)" "$(grep -m1 '^macOS version: ' "$prov" 2>/dev/null)"
expect "and reads the runner image from the runner's imagedata.json" \
    "runner image: macos-15-arm64" "$(grep -m1 '^runner image: ' "$prov" 2>/dev/null)"
expect "and its runner image version" \
    "runner image version: 20261215.0602.1" "$(grep -m1 '^runner image version: ' "$prov" 2>/dev/null)"
if grep -Eq '^macOS build: .+' "$prov" 2>/dev/null \
   && grep -Eq '^runner image: .+' "$prov" 2>/dev/null \
   && grep -Eq '^runner image version: .+' "$prov" 2>/dev/null; then
    ok "and names the macOS build and runner image with its version"
else
    fail "provenance does not name the macOS build and runner image: $(tr '\n' '|' < "$prov" 2>/dev/null)"
fi
if grep -Fq "provenance: editor-arm64/provenance.txt matches this run" "$work/arm-recheck.log"; then
    ok "a matching verify says the recorded provenance matches this run"
else
    fail "a matching verify does not report matching provenance: $(grep 'provenance:' "$work/arm-recheck.log" | tr '\n' '|')"
fi
# Without a GitHub runner image, a verify still requires the file and its fields
# but cannot hold a checkout against another machine's runner values.
if VOXATL_SHOT_ARCH=arm64 VOXATL_SHOT_FRESH= "$bin" --verify "$work/arm" > "$work/arm-local.log" 2>&1 \
   && grep -Fq "provenance: editor-arm64/provenance.txt is present and complete (a local machine has no runner image to compare)" "$work/arm-local.log"; then
    ok "a local verify checks the provenance file is present and complete without comparing runner values"
else
    fail "a local verify does not handle provenance as documented: $(grep 'provenance:' "$work/arm-local.log" | tr '\n' '|')"
fi
# A refresh stage holds only the running architecture's set. Verify that set on
# its own; the cross-set check is for a tree where both sets are present.
arm_only="$work/arm-only"
mkdir -p "$arm_only/editor-arm64"
cp "$work/arm/editor-arm64"/editor-*.png "$arm_only/editor-arm64/"
cp "$work/arm/editor-arm64/provenance.txt" "$arm_only/editor-arm64/"
VOXATL_SHOT_ARCH=arm64 VOXATL_RUNNER_IMAGE_DATA="$runner_fixture" VOXATL_SHOT_FRESH= \
    "$bin" --verify "$arm_only" > "$work/arm-only.log" 2>&1
rc=$?
expect "a refresh stage with only the arm64 set passes without a root pair" 0 "$rc"
if grep -Fq 'shots: 16 of 16 checked-in image(s) match the editor' "$work/arm-only.log"; then
    ok "and its sixteen checked-in shots are verified on their own"
else
    fail "a stage with only the arm64 set did not verify 16 of 16: $(grep -E 'PROBLEM|shots:' "$work/arm-only.log" | head -3 | tr '\n' '|')"
fi
rm -rf "$arm_only"

os_now="$(sw_vers -productVersion)"
build_now="$(sw_vers -buildVersion)"
provenance_old="$work/provenance-old"
mkdir -p "$provenance_old"
cp "$root"/editor-*.png "$provenance_old/"
cp "$root/editor-provenance.txt" "$provenance_old/"
cp -R "$work/arm/editor-arm64" "$provenance_old/editor-arm64"
sed 's/^macOS version: .*/macOS version: 14.0/; s/^macOS build: .*/macOS build: 23A000/' \
    "$provenance_old/editor-arm64/provenance.txt" > "$work/provenance-edited.txt" \
    && mv "$work/provenance-edited.txt" "$provenance_old/editor-arm64/provenance.txt"
VOXATL_SHOT_ARCH=arm64 VOXATL_RUNNER_IMAGE_DATA="$runner_fixture" \
    VOXATL_SHOT_FRESH="$work/provenance-fresh" \
    "$bin" --verify "$provenance_old" > "$work/provenance-old.log" 2>&1
rc=$?
expect "a recorded macOS version that differs fails the verify" 1 "$rc"
expect "and it is one clear problem, not sixteen pixel failures" 1 \
    "$(grep -c '^  PROBLEM' "$work/provenance-old.log" || true)"
if grep -Fq 'provenance.txt records macOS 14.0 (23A000)' "$work/provenance-old.log" \
   && grep -Fq "but this run is macOS $os_now ($build_now)" "$work/provenance-old.log" \
   && grep -Fq 'refresh them with `editor_snapshot --refresh`' "$work/provenance-old.log"; then
    ok "the message names the recorded and current macOS versions and how to refresh"
else
    fail "an OS provenance mismatch does not name both macOS versions and the refresh command: $(grep 'PROBLEM' "$work/provenance-old.log" | head -2 | tr '\n' '|')"
fi
if grep -Fq 'shots: not compared pixel for pixel because provenance does not match this run' "$work/provenance-old.log" \
   && ! grep -Eq '^  PROBLEM  editor-[a-z0-9]+\.png ' "$work/provenance-old.log"; then
    ok "and the sixteen pixel comparisons are skipped rather than reported as editor failures"
else
    fail "an OS provenance mismatch still reports per-shot pixel failures: $(grep 'PROBLEM' "$work/provenance-old.log" | head -4 | tr '\n' '|')"
fi
rm -rf "$provenance_old" "$work/provenance-fresh"

provenance_missing="$work/provenance-missing"
mkdir -p "$provenance_missing"
cp "$root"/editor-*.png "$provenance_missing/"
cp "$root/editor-provenance.txt" "$provenance_missing/"
cp -R "$work/arm/editor-arm64" "$provenance_missing/editor-arm64"
rm -f "$provenance_missing/editor-arm64/provenance.txt"
VOXATL_SHOT_ARCH=arm64 VOXATL_RUNNER_IMAGE_DATA="$runner_fixture" \
    VOXATL_SHOT_FRESH="$work/provenance-missing-fresh" \
    "$bin" --verify "$provenance_missing" > "$work/provenance-missing.log" 2>&1
rc=$?
expect "an arm64 set with no provenance.txt fails the verify" 1 "$rc"
expect "and it is one problem naming the missing record" 1 \
    "$(grep -c '^  PROBLEM' "$work/provenance-missing.log" || true)"
if grep -Fq 'editor-arm64/provenance.txt is missing' "$work/provenance-missing.log" \
   && grep -Fq 'record it on this machine with `editor_snapshot --refresh`' "$work/provenance-missing.log"; then
    ok "and says which provenance file is missing and how to write it"
else
    fail "missing provenance is not named with the refresh command: $(grep 'PROBLEM' "$work/provenance-missing.log" | head -2 | tr '\n' '|')"
fi
rm -rf "$provenance_missing" "$work/provenance-missing-fresh"

current_runner="$(sed -n 's/^runner image: //p' "$prov")"
current_runner_version="$(sed -n 's/^runner image version: //p' "$prov")"
provenance_image="$work/provenance-image"
mkdir -p "$provenance_image"
cp "$root"/editor-*.png "$provenance_image/"
cp "$root/editor-provenance.txt" "$provenance_image/"
cp -R "$work/arm/editor-arm64" "$provenance_image/editor-arm64"
sed -e 's/^runner image: .*/runner image: macos-old/' \
    -e 's/^runner image version: .*/runner image version: 19990101.0000.1/' \
    "$provenance_image/editor-arm64/provenance.txt" > "$work/provenance-image.txt" \
    && mv "$work/provenance-image.txt" "$provenance_image/editor-arm64/provenance.txt"
VOXATL_SHOT_ARCH=arm64 VOXATL_RUNNER_IMAGE_DATA="$runner_fixture" \
    VOXATL_SHOT_FRESH="$work/provenance-image-fresh" \
    "$bin" --verify "$provenance_image" > "$work/provenance-image.log" 2>&1
rc=$?
expect "a recorded runner image that differs fails the verify" 1 "$rc"
expect "and it is one clear problem, not sixteen pixel failures" 1 \
    "$(grep -c '^  PROBLEM' "$work/provenance-image.log" || true)"
if grep -Fq "provenance.txt records macOS $os_now ($build_now) on runner image macos-old 19990101.0000.1" "$work/provenance-image.log" \
   && grep -Fq "but this run is macOS $os_now ($build_now) on runner image $current_runner $current_runner_version;" "$work/provenance-image.log" \
   && grep -Fq 'refresh them with `editor_snapshot --refresh`' "$work/provenance-image.log"; then
    ok "the message names the recorded and current runner images and how to refresh"
else
    fail "a runner image mismatch does not name both runner images and the refresh command: $(grep 'PROBLEM' "$work/provenance-image.log" | head -2 | tr '\n' '|')"
fi
if grep -Fq 'shots: not compared pixel for pixel because provenance does not match this run' "$work/provenance-image.log" \
   && ! grep -Eq '^  PROBLEM  editor-[a-z0-9]+\.png ' "$work/provenance-image.log"; then
    ok "and the sixteen pixel comparisons are skipped rather than reported as editor failures"
else
    fail "a runner image mismatch still reports per-shot pixel failures: $(grep 'PROBLEM' "$work/provenance-image.log" | head -4 | tr '\n' '|')"
fi
rm -rf "$provenance_image" "$work/provenance-image-fresh"

# 4c. The x86_64 root set is checked by the same rule: a root copy whose
#     editor-provenance.txt records another macOS version fails once, naming
#     that file, not sixteen pixel mismatches.
x86_prov="$work/x86-provenance"
mkdir -p "$x86_prov"
cp "$root"/editor-*.png "$x86_prov/"
cp "$root/editor-provenance.txt" "$x86_prov/"
cp -R "$work/arm/editor-arm64" "$x86_prov/editor-arm64"
sed 's/^macOS version: .*/macOS version: 14.0/; s/^macOS build: .*/macOS build: 23A000/' \
    "$x86_prov/editor-provenance.txt" > "$work/x86-provenance.txt" \
    && mv "$work/x86-provenance.txt" "$x86_prov/editor-provenance.txt"
cat > "$work/x86-runner-imagedata.json" <<'JSON'
[
  {
    "group": "Runner Image",
    "detail": "Image: macos-15\nVersion: 20261215.0925.1\n"
  }
]
JSON
VOXATL_SHOT_ARCH=x86_64 VOXATL_RUNNER_IMAGE_DATA="$work/x86-runner-imagedata.json" \
    VOXATL_SHOT_FRESH="$work/x86-provenance-fresh" \
    "$bin" --verify "$x86_prov" > "$work/x86-provenance.log" 2>&1
rc=$?
expect "an x86_64 root provenance with another macOS version fails the verify" 1 "$rc"
expect "and it is one clear problem, not sixteen pixel failures" 1 \
    "$(grep -c '^  PROBLEM' "$work/x86-provenance.log" || true)"
if grep -Fq 'PROBLEM  editor-provenance.txt records macOS 14.0 (23A000)' "$work/x86-provenance.log" \
   && grep -Fq "but this run is macOS $os_now ($build_now)" "$work/x86-provenance.log" \
   && grep -Fq 'refresh them with `editor_snapshot --refresh`' "$work/x86-provenance.log"; then
    ok "the root message names editor-provenance.txt, both macOS versions and how to refresh"
else
    fail "the x86_64 root provenance mismatch is not one named message: $(grep 'PROBLEM' "$work/x86-provenance.log" | head -2 | tr '\n' '|')"
fi
if grep -Fq 'shots: not compared pixel for pixel because provenance does not match this run' "$work/x86-provenance.log" \
   && ! grep -Eq '^  PROBLEM  editor-[a-z0-9]+\.png ' "$work/x86-provenance.log"; then
    ok "and the sixteen pixel comparisons are skipped for the root set too"
else
    fail "an x86_64 root provenance mismatch still reports per-shot pixel failures: $(grep 'PROBLEM' "$work/x86-provenance.log" | head -4 | tr '\n' '|')"
fi
rm -rf "$x86_prov" "$work/x86-provenance-fresh" "$work/x86-runner-imagedata.json"

# 5. The two sets have to be two pictures of one editor: the same sixteen names,
#    each at the same size. A refresh records only the architecture it runs on, so
#    a reviewed change refreshed on one machine leaves the other set as the old
#    picture — and the machine that reads that set reports sixteen problems with
#    nothing saying they are one change missing on the other side. The audio shot
#    is the exception: it is the rack at the size the window fits to, so a screen
#    decides its size, and that difference is reported rather than counted.
if command -v sips >/dev/null 2>&1; then
    pair="$work/pair"
    mkdir -p "$pair"
    cp "$root"/editor-*.png "$pair/"
    cp "$root/editor-provenance.txt" "$pair/"
    cp -R "$root/editor-arm64" "$pair/editor-arm64"
    # Damage the set this machine does not read, so the verify's own-architecture
    # comparison stays green and only the cross-set check answers.
    own_audio="1240x831"
    case "$(uname -m)" in
        arm64)
            own_label="editor-arm64/"
            other_label="the root's set"
            other_dir="$pair"
            ;;
        *)
            own_label="the root's set"
            other_label="editor-arm64/"
            other_dir="$pair/editor-arm64"
            ;;
    esac
    # a name one set has and the other does not
    rm -f "$other_dir/editor-mark.png"
    # a picture at another size, which is what a changed window size does
    sips --resampleHeightWidth 96 96 "$other_dir/editor-eq.png" >/dev/null 2>&1
    # the screen-sized shot, at the other machine's opening size
    sips --resampleHeightWidth 700 1000 "$other_dir/editor-audio.png" >/dev/null 2>&1
    VOXATL_SHOT_FRESH= "$bin" --verify "$pair" > "$work/pair.log" 2>&1
    rc=$?
    expect "a set that disagrees with the other's names and sizes fails the verify" 1 "$rc"
    expect "and it is one problem per disagreement, not sixteen" 2 \
        "$(grep -c '^  PROBLEM' "$work/pair.log" || true)"
    if grep -Fq "PROBLEM  editor-mark.png is in $own_label and not in $other_label" "$work/pair.log"; then
        ok "a name only one set has is named, with the side it is missing from"
    else
        fail "a name missing from one set is not named by both sides: $(grep 'PROBLEM' "$work/pair.log" | head -2 | tr '\n' '|')"
    fi
    if grep -Fq "PROBLEM  editor-eq.png is 2424x504 in $own_label and 96x96 in $other_label" "$work/pair.log"; then
        ok "a size that moved names both sizes, so the copy that is out of date is clear"
    else
        fail "a size that moved does not name both sizes: $(grep 'PROBLEM  editor-eq' "$work/pair.log" | tr '\n' '|')"
    fi
    if grep -Fq "sets: editor-audio.png is $own_audio in $own_label and 1000x700 in $other_label" "$work/pair.log"; then
        ok "the screen-sized shot's difference is reported, not counted as a problem"
    else
        fail "the audio shot's size difference is not reported: $(grep 'editor-audio' "$work/pair.log" | tr '\n' '|')"
    fi
    if grep -Fq "sets: 16 name(s) in $own_label and $other_label, 2 problem(s) between them" "$work/pair.log"; then
        ok "and the count says what the two sets hold and what is wrong between them"
    else
        fail "the set summary is not 16 names and 2 problems: $(grep '^sets:' "$work/pair.log" | tr '\n' '|')"
    fi
    rm -rf "$pair" "$(sed -n 's/^the fresh render is in //p' "$work/pair.log")"

    # 5b. A same-size pixel change in the other set: the running machine's own
    #     verify stays green, but the tolerant cross-set pixel check refuses it.
    pixel_pair="$work/pixel-pair"
    mkdir -p "$pixel_pair"
    cp "$root"/editor-*.png "$pixel_pair/"
    cp "$root/editor-provenance.txt" "$pixel_pair/"
    cp -R "$root/editor-arm64" "$pixel_pair/editor-arm64"
    case "$(uname -m)" in
        arm64) pixel_target="$pixel_pair/editor-eq.png" ;;
        *) pixel_target="$pixel_pair/editor-arm64/editor-eq.png" ;;
    esac
    sips -r 180 "$pixel_target" --out "$work/pixel-turned.png" >/dev/null 2>&1 \
        && mv "$work/pixel-turned.png" "$pixel_target"
    VOXATL_SHOT_FRESH= "$bin" --verify "$pixel_pair" > "$work/pixel-pair.log" 2>&1
    rc=$?
    expect "a same-size pixel change in one set fails the cross-set check" 1 "$rc"
    expect "and it is one problem, not an own-architecture mismatch" 1 \
        "$(grep -c '^  PROBLEM' "$work/pixel-pair.log" || true)"
    if grep -Eq "PROBLEM  editor-eq\\.png differs between the root's set and editor-arm64/ beyond glyph rounding: worst [0-9]+ of 255 \\(limit 8\\), [0-9]+ of [0-9]+ px past 2 \\([0-9.]+%, limit 2\\.00%\\)" "$work/pixel-pair.log"; then
        ok "the changed file and both tolerance limits are named"
    else
        fail "the rotated shot is not named with both tolerance limits: $(grep 'PROBLEM  editor-eq' "$work/pixel-pair.log" | tr '\n' '|')"
    fi
    if grep -Fq '1 problem(s) between them' "$work/pixel-pair.log"; then
        ok "and the set summary counts it as one problem"
    else
        fail "the pixel problem is not in the set summary: $(grep '^sets:' "$work/pixel-pair.log" | tr '\n' '|')"
    fi
    rm -rf "$pixel_pair" "$(sed -n 's/^the fresh render is in //p' "$work/pixel-pair.log")"

    # 5c. The tolerant rule has two halves: a broad small shift stays under the
    #     8-step pixel limit but moves too large a share past the exact 2-step
    #     tolerance, so it still fails.
    cat > "$work/shift_png.py" <<'PY'
import struct, sys, zlib
path = sys.argv[1]
data = open(path, 'rb').read()
assert data[:8] == b'\x89PNG\r\n\x1a\n'
pos, idat = 8, b''
while pos < len(data):
    n = struct.unpack('>I', data[pos:pos + 4])[0]
    kind = data[pos + 4:pos + 8]
    chunk = data[pos + 8:pos + 8 + n]
    pos += 12 + n
    if kind == b'IHDR':
        w, h, depth, ctype, _, _, inter = struct.unpack('>IIBBBBB', chunk)
    elif kind == b'IDAT':
        idat += chunk
assert depth == 8 and ctype in (2, 6) and inter == 0
bpp = 3 if ctype == 2 else 4
raw = zlib.decompress(idat)
stride = w * bpp
rows, prev, p = [], bytearray(stride), 0
for _ in range(h):
    ft = raw[p]; p += 1
    row = bytearray(raw[p:p + stride]); p += stride
    for i in range(stride):
        a = row[i - bpp] if i >= bpp else 0
        b = prev[i]; c = prev[i - bpp] if i >= bpp else 0
        if ft == 1:
            row[i] = (row[i] + a) & 255
        elif ft == 2:
            row[i] = (row[i] + b) & 255
        elif ft == 3:
            row[i] = (row[i] + ((a + b) >> 1)) & 255
        elif ft == 4:
            pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
            row[i] = (row[i] + (a if pa <= pb and pa <= pc else (b if pb <= pc else c))) & 255
        elif ft != 0:
            raise ValueError(ft)
    rows.append(row); prev = row
out = bytearray()
for row in rows:
    out.append(0)
    for i in range(0, len(row), bpp):
        out.extend(min(255, row[i + k] + 3) for k in range(3))
        if bpp == 4:
            out.append(row[i + 3])
def chunk(kind, body):
    return struct.pack('>I', len(body)) + kind + body + struct.pack('>I', zlib.crc32(kind + body) & 0xffffffff)
ihdr = struct.pack('>IIBBBBB', w, h, 8, ctype, 0, 0, 0)
open(path, 'wb').write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', ihdr)
                     + chunk(b'IDAT', zlib.compress(bytes(out), 9)) + chunk(b'IEND', b''))
PY
    subtle_pair="$work/subtle-pair"
    mkdir -p "$subtle_pair"
    cp "$root"/editor-*.png "$subtle_pair/"
    cp "$root/editor-provenance.txt" "$subtle_pair/"
    cp -R "$root/editor-arm64" "$subtle_pair/editor-arm64"
    case "$(uname -m)" in
        arm64) subtle_target="$subtle_pair/editor-mark.png" ;;
        *) subtle_target="$subtle_pair/editor-arm64/editor-mark.png" ;;
    esac
    if command -v python3 >/dev/null 2>&1 \
        && python3 "$work/shift_png.py" "$subtle_target" > "$work/shift.log" 2>&1; then
        ok "the suite made a broad 3-step change in one same-size shot"
    else
        fail "the subtle change could not be made: $(tail -1 "$work/shift.log" 2>/dev/null)"
    fi
    VOXATL_SHOT_FRESH= "$bin" --verify "$subtle_pair" > "$work/subtle-pair.log" 2>&1
    rc=$?
    expect "a broad small change under the pixel limit still fails by its share" 1 "$rc"
    expect "and it is one problem, not an own-architecture mismatch" 1 \
        "$(grep -c '^  PROBLEM' "$work/subtle-pair.log" || true)"
    if grep -Eq "PROBLEM  editor-mark\\.png differs between the root's set and editor-arm64/ beyond glyph rounding: worst [0-8] of 255 \\(limit 8\\), [0-9]+ of [0-9]+ px past 2 \\([0-9.]+%, limit 2\\.00%\\)" "$work/subtle-pair.log"; then
        ok "the small shift is named under the 8-step limit, with the share over 2%"
    else
        fail "the small shift is not named as a share problem: $(grep 'PROBLEM  editor-mark' "$work/subtle-pair.log" | tr '\n' '|')"
    fi
    rm -rf "$subtle_pair" "$(sed -n 's/^the fresh render is in //p' "$work/subtle-pair.log")"
fi

# 6. The stand-in screen is the editor's own hook, and a screen that fits the
#    whole rack opens the editor on the checked-in shots' 1240x831 grid. This is
#    the screen the live capture pins too, so both tools compare the same geometry.
mkdir -p "$work/standin"
VOXATL_STANDIN_SCREEN=1440x900 "$bin" "$work/standin" > "$work/standin.log" 2>&1
rc=$?
expect "a 1440x900 stand-in screen renders the editor" 0 "$rc"
if grep -Fq 'screen: standing in 1440x900 usable (asked for by VOXATL_STANDIN_SCREEN)' "$work/standin.log" \
   && grep -Fq 'opened 1240x831 (grid 1240x831)' "$work/standin.log"; then
    ok "and pins the opening to the 1240x831 grid the checked-in shots use"
else
    fail "a 1440x900 stand-in screen did not open the editor on its 1240x831 grid: $(grep -E 'screen:|opened ' "$work/standin.log" | tr '\n' '|')"
fi
if grep -Fq '== band 1 (1240x831)' "$work/standin.log" \
   && grep -Fq '== scaled min (620x415)' "$work/standin.log" \
   && grep -Fq '== square (1500x1500)' "$work/standin.log" \
   && grep -Fq '== zoom out (992x665)' "$work/standin.log" \
   && grep -Fq '== zoom in (1262x846)' "$work/standin.log" \
   && grep -Fq '0 layout problem(s)' "$work/standin.log"; then
    ok "and audits the layout on the grid, the scaled minimum, both zoom ends and the square size"
else
    fail "a layout audit did not run at every size: $(grep -E '^==|layout problem' "$work/standin.log" | tr '\n' '|')"
fi

# 7. A flag it does not know is an error rather than a folder, so a typo cannot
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
