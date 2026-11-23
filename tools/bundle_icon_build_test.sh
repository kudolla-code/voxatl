#!/usr/bin/env bash
# Proves a build of one format leaves its bundle carrying the icon the app
# draws.
#
#     bash tools/bundle_icon_build_test.sh [--fresh] [build-dir]
#
# --fresh configures a throwaway tree and builds VoxAtl_AU in it: the path a
# clean checkout takes, and the one no other check takes. The configure writes
# the bundle with an empty plist, and the build has to name the icon in it. It
# costs a full JUCE build of one format, minutes rather than seconds; LTO is
# off, which shortens the link and leaves the icon steps alone.
#
# Without --fresh the tree is the one tools/build-dmg.sh leaves in native/build
# (or the directory given). It must already be built: configuring it empties
# the plist juceaide wrote, and building the one target has to put the icon
# back, which is what a person working on the AU does and what a dress step
# moved under VoxAtl_All would break. A configure here costs seconds.
#
# Why the icon needs a check at all: the packaging run dresses every format
# through VoxAtl_All and the image gates read the bundles it leaves, but
# neither builds one target on its own, and juceaide writes CFBundleIconFile
# empty every time CMake configures.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"

fresh=0
if [ "${1:-}" = "--fresh" ]; then
    fresh=1
    shift
fi

checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
die()  { printf 'error: %s\n' "$1" >&2; exit 2; }

# The logs live beside a throwaway tree, and a fresh tree is the throwaway.
scratch="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-icon-build.XXXXXX")"
cleanup() { rm -rf "$scratch"; }
trap cleanup EXIT

if [ "$fresh" -eq 1 ]; then
    build="$scratch/build"
else
    build="${1:-$root/native/build}"
    [ -f "$build/CMakeCache.txt" ] \
        || die "no configured $build: run --fresh, or tools/build-dmg.sh --no-install first"
fi

# ---- configure ---------------------------------------------------------------
# The state a build starts from; in a tree that was built, juceaide empties the
# plist here, and in a throwaway tree there is nothing to empty yet.
if [ "$fresh" -eq 1 ]; then
    python3 -m cmake -S "$root/native" -B "$build" \
        -DCMAKE_BUILD_TYPE=Release -DVOXATL_NO_LTO=ON > "$scratch/configure.log" 2>&1
else
    python3 -m cmake -S "$root/native" -B "$build" > "$scratch/configure.log" 2>&1
fi
if [ $? -eq 0 ]; then
    ok "the configure ran"
else
    fail "the configure failed"
    sed 's/^/      /' "$scratch/configure.log" | tail -12
fi

config="$(sed -n 's/^CMAKE_BUILD_TYPE:STRING=//p' "$build/CMakeCache.txt" 2>/dev/null | head -1)"
config="${config:-Release}"
bundle="$build/VoxAtl_artefacts/$config/AU/VoxAtl.component"
plist="$bundle/Contents/Info.plist"
icon_key() { plutil -extract CFBundleIconFile raw "$plist" 2>/dev/null; }

if [ -f "$plist" ]; then
    name="$(icon_key)"
    if [ -z "$name" ]; then
        ok "the configure leaves CFBundleIconFile empty"
    else
        printf 'note  the configure left CFBundleIconFile set (%s), so this run\n' "$name"
        printf '      cannot show the build restoring it; the checks below stand\n'
    fi
else
    printf 'note  no bundle yet: the build below creates one and dresses it\n'
fi

# ---- one format's build ------------------------------------------------------
if python3 -m cmake --build "$build" --target VoxAtl_AU \
        -j "$(sysctl -n hw.ncpu)" > "$scratch/build.log" 2>&1; then
    ok "VoxAtl_AU built"
else
    fail "VoxAtl_AU did not build"
    sed 's/^/      /' "$scratch/build.log" | tail -12
fi

name="$(icon_key)"
if [ -n "$name" ]; then
    ok "the build names an icon: $name"
else
    fail "the build names no icon (CFBundleIconFile is empty)"
fi

carrier="$bundle/Contents/Resources/${name:-none}.icns"
if [ -n "$name" ] && [ -s "$carrier" ]; then
    ok "$name.icns is in the bundle"
else
    fail "the bundle carries no ${name:-icon}.icns"
fi

if [ -n "$name" ] && cmp -s "$carrier" "$root/dist/icon/VoxAtl.icns"; then
    ok "the icon is the drawing the app uses, byte for byte"
else
    fail "the icon is not dist/icon/VoxAtl.icns"
fi

# ---- a configure after a build, and a build with nothing to link -------------
# The throwaway tree has just taken the first-link path above; this is the other
# moment, where the bundle exists and a configure has rewritten its plist, which
# a second configure of the same tree reproduces for seconds.
if [ "$fresh" -eq 0 ]; then
    python3 -m cmake -S "$root/native" -B "$build" > "$scratch/reconfigure.log" 2>&1
    if [ $? -eq 0 ]; then
        ok "the second configure ran"
    else
        fail "the second configure failed"
        sed 's/^/      /' "$scratch/reconfigure.log" | tail -12
    fi

    name="$(icon_key)"
    if [ -z "$name" ]; then
        ok "the second configure leaves CFBundleIconFile empty"
    else
        printf 'note  the second configure left CFBundleIconFile set (%s)\n' "$name"
    fi

    if python3 -m cmake --build "$build" --target VoxAtl_AU \
            -j "$(sysctl -n hw.ncpu)" > "$scratch/rebuild.log" 2>&1; then
        ok "a build with nothing to link ran"
    else
        fail "the build with nothing to link failed"
        sed 's/^/      /' "$scratch/rebuild.log" | tail -12
    fi

    name="$(icon_key)"
    if [ -n "$name" ]; then
        ok "the icon comes back without a link: $name"
    else
        fail "the icon stays out after a configure and a build"
    fi
fi

printf '\nbundle icon build  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
