#!/usr/bin/env bash
# Prepare the inputs a fresh checkout does not carry: JUCE 8.0.4 in
# third_party/JUCE, and the app skeleton and icon in dist/. The rest of dist/
# is build output.
#
#   bash bootstrap.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"
juce="$here/third_party/JUCE"
juce_tag="8.0.4"
juce_commit="51d11a2be6d5c97ccf12b4e5e827006e19f0555a"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "$1 is needed but is not on PATH"; }

# Each input is built beside its destination and moved in whole, so a run that
# fails or is interrupted leaves no half-downloaded JUCE and no half-copied dist.
juce_tmp=""
tmp=""
cleanup() {
    if [ -n "$juce_tmp" ]; then rm -rf "$juce_tmp"; fi
    if [ -n "$tmp" ]; then rm -rf "$tmp"; fi
    return 0
}
trap cleanup EXIT

[ "$(uname -s)" = "Darwin" ] || die "this builds macOS plug-ins"

# Fail before the download when the tree is missing what the stage is made from.
[ -d "$root/packaging/stage" ] ||
    die "expected $root/packaging/stage — run this from the repository"

# The tag and the commit have to agree: a moved tag is refused, not built.
juce_pinned() {
    [ -f "$1/CMakeLists.txt" ] &&
    grep -Fq "project(JUCE VERSION $juce_tag" "$1/CMakeLists.txt" &&
    { [ ! -d "$1/.git" ] ||
      [ "$(git -C "$1" rev-parse HEAD 2>/dev/null)" = "$juce_commit" ]; }
}

if [ -f "$juce/CMakeLists.txt" ]; then
    juce_pinned "$juce" ||
        die "$juce is not JUCE $juce_tag at $juce_commit: remove it"
else
    need git
    printf 'fetching JUCE %s (%s)\n' "$juce_tag" "$juce_commit"
    mkdir -p "$here/third_party"
    juce_tmp="$(mktemp -d "$here/third_party/.juce.XXXXXX")"
    git clone --depth 1 --branch "$juce_tag" \
        https://github.com/juce-framework/JUCE "$juce_tmp" \
        || die "could not clone JUCE $juce_tag"
    juce_pinned "$juce_tmp" || die "JUCE $juce_tag did not resolve to $juce_commit"
    rm -rf "$juce"
    mv "$juce_tmp" "$juce"
    juce_tmp=""
fi

mkdir -p "$root/dist"

swap_in() { rm -rf "$2"; mv "$1" "$2"; }

# The app skeleton is tracked under packaging/ and copied whole into dist/, which
# is disposable. build-dmg.sh runs this script, so an edit to packaging/stage
# reaches the image instead of being copied over by hand.
printf 'copying the app skeleton from %s\n' "$root/packaging/stage"
tmp="$(mktemp -d "$root/dist/.stage.XXXXXX")"
cp -R "$root/packaging/stage/." "$tmp/"

# The READ ME the image carries says how many parameters the plug-ins run, and
# that figure is a fact about the build rather than a line of prose: it said 74
# while the plug-in shipped 80, and nothing inside the image could tell. Count
# them here, from the manifest param_id_guard checks the bundles against, and
# write the count into the copy being staged. The sentence has one shape on
# purpose — a reworded one stops this rather than shipping a number nothing
# derives.
need python3
python3 - "$here/Tests/param_ids.txt" "$tmp/READ ME FIRST.txt" <<'PARAMS'
import pathlib, re, sys
manifest, readme = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
# a row of the contract: id, name, min, max, unit, options — comments are not rows
params = sum(1 for line in manifest.read_text().splitlines()
             if line.strip() and not line.lstrip().startswith("#")
             and len(line.split("\t")) >= 6)
text, found = re.subn(r"the same \d+ parameters as the panel",
                      "the same %d parameters as the panel" % params,
                      readme.read_text())
if found != 1:
    sys.exit("error: %s no longer states its parameter count the way "
             "this stages it" % readme)
readme.write_text(text)
print("staged the parameter count: %d (%s)" % (params, manifest))
PARAMS

swap_in "$tmp" "$root/dist/stage"
tmp=""

# The icon is drawn, not tracked: tools/icon.py is deterministic, so every
# checkout builds the same bytes and there is one source for them rather than a
# copy that could drift from the drawing.
printf 'drawing the app icon with %s\n' "$root/tools/icon.py"
need python3
need iconutil
tmp="$(mktemp -d "$root/dist/.icon.XXXXXX")"
iconset="$tmp/VoxAtl.iconset"
mkdir -p "$iconset"
for spec in 16:icon_16x16 32:icon_16x16@2x 32:icon_32x32 64:icon_32x32@2x \
            128:icon_128x128 256:icon_128x128@2x 256:icon_256x256 \
            512:icon_256x256@2x 512:icon_512x512 1024:icon_512x512@2x; do
    python3 "$root/tools/icon.py" "$iconset/${spec#*:}.png" "${spec%%:*}"
done
iconutil -c icns "$iconset" -o "$tmp/VoxAtl.icns"
swap_in "$tmp" "$root/dist/icon"
tmp=""
printf 'bootstrap: JUCE %s, the app skeleton and %s are ready\n' \
    "$juce_tag" "$root/dist/icon/VoxAtl.icns"
