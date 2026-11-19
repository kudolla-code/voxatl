#!/usr/bin/env bash
# Prepare the native build inputs a fresh checkout does not generate:
#
#   bash bootstrap.sh
#
# * JUCE 8.0.4 (tag and exact commit) into third_party/JUCE, ignored by git.
#   The tag is fetched, then checked against the commit it must resolve to, so
#   a moved tag fails instead of silently building another JUCE.
# * dist/icon/VoxAtl.icns and its .iconset, copied from the tracked
#   packaging/icon/. dist/ itself stays disposable.
#
# dist/stage is seeded from packaging/stage by tools/build-dmg.sh, not here:
# that skeleton belongs to packaging, and the native build only needs the icon.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
need() {
    command -v "$1" >/dev/null 2>&1 || die "$1 is needed but is not on PATH"
}

[ "$(uname -s)" = "Darwin" ] || die "this builds macOS plug-ins"
need git

juce_tag="8.0.4"
juce_commit="51d11a2be6d5c97ccf12b4e5e827006e19f0555a"

# ---- JUCE -----------------------------------------------------------------
juce="$here/third_party/JUCE"
if [ -f "$juce/CMakeLists.txt" ]; then
    grep -Fq "project(JUCE VERSION $juce_tag" "$juce/CMakeLists.txt" \
        || die "$juce exists but is not JUCE $juce_tag; remove it and run this again"
    if [ -d "$juce/.git" ]; then
        actual="$(git -C "$juce" rev-parse HEAD 2>/dev/null || true)"
        [ "$actual" = "$juce_commit" ] \
            || die "$juce is at ${actual:-an unknown commit}, not the pinned JUCE $juce_tag commit $juce_commit; remove it and run this again"
    fi
else
    printf 'fetching JUCE %s (%s) into %s\n' "$juce_tag" "$juce_commit" "$juce"
    mkdir -p "$here/third_party"
    tmp="$juce.bootstrap.$$"
    rm -rf "$tmp"
    if ! git clone --depth 1 --branch "$juce_tag" https://github.com/juce-framework/JUCE "$tmp"; then
        rm -rf "$tmp"
        die "could not clone JUCE $juce_tag"
    fi
    actual="$(git -C "$tmp" rev-parse HEAD 2>/dev/null || true)"
    if [ "$actual" != "$juce_commit" ]; then
        rm -rf "$tmp"
        die "JUCE tag $juce_tag resolved to ${actual:-an unknown commit}, not the pinned $juce_commit"
    fi
    grep -Fq "project(JUCE VERSION $juce_tag" "$tmp/CMakeLists.txt" \
        || { rm -rf "$tmp"; die "the fetched JUCE does not declare version $juce_tag"; }
    rm -rf "$juce"
    mv "$tmp" "$juce"
fi

# ---- icon -----------------------------------------------------------------
out="$root/dist/icon"
tracked="$root/packaging/icon"
if [ -f "$tracked/VoxAtl.icns" ] && [ -d "$tracked/VoxAtl.iconset" ]; then
    printf 'copying the tracked icon from %s\n' "$tracked"
    need rsync
    mkdir -p "$out"
    rsync -a --delete "$tracked/" "$out/"
else
    # A source tree without packaging/ is not expected in this repository, but
    # regenerating the drawing costs nothing and keeps this script useful for an
    # isolated copy of the native tree.
    printf 'packaging/icon is missing; drawing the app icon from %s\n' "$root/tools/icon.py"
    need python3
    need iconutil
    iconset="$out/VoxAtl.iconset"
    mkdir -p "$out"
    rm -rf "$iconset"
    mkdir -p "$iconset"
    python3 "$root/tools/icon.py" "$out/VoxAtl-1024.png" 1024
    for spec in 16:icon_16x16 32:icon_16x16@2x 32:icon_32x32 64:icon_32x32@2x \
                128:icon_128x128 256:icon_128x128@2x 256:icon_256x256 512:icon_256x256@2x \
                512:icon_512x512 1024:icon_512x512@2x; do
        python3 "$root/tools/icon.py" \
            "$iconset/${spec#*:}.png" "${spec%%:*}"
    done
    tmp_icns="$out/VoxAtl.bootstrap.$$.icns"
    iconutil -c icns "$iconset" -o "$tmp_icns"
    mv "$tmp_icns" "$out/VoxAtl.icns"
fi

printf 'bootstrap: JUCE %s and dist/icon/VoxAtl.icns are ready\n' "$juce_tag"
