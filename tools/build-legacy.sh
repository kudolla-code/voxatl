#!/bin/bash
# Build VoxAtl for the oldest macOS JUCE 8 can produce.
#
#   bash tools/build-legacy.sh          # -> dist/legacy/{VoxAtl.component,VoxAtl.vst3}
#
# JUCE 8 refuses to compile below 10.11 ("Building for OSX 10.10 and earlier is no
# longer supported!" in juce_TargetPlatform.h), so 10.11 — El Capitan — is the
# floor this source tree has, and it is Intel only: an arm64 slice cannot claim a
# deployment target below 11.0. The main build stays 12.0 and universal; this one
# exists for machines running 10.11 through 11 on Intel.
#
# The build is checked, not assumed: each bundle's minimum is read back out of
# its Mach-O header and the script fails when it is newer than 10.11 or when a
# second architecture crept in. What was read back is written to BUILD.txt beside
# the bundles, and the packaging run's record states that instead of a floor of
# its own: a claim these binaries do not carry is then one nothing makes.
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
BUILD="$HERE/native/build-legacy"
OUT="$HERE/dist/legacy"
MIN="10.11"
AU="$BUILD/VoxAtl_artefacts/Release/AU/VoxAtl.component"
VST="$BUILD/VoxAtl_artefacts/Release/VST3/VoxAtl.vst3"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }

cmake --version >/dev/null 2>&1 && CMAKE=cmake || CMAKE="python3 -m cmake"

$CMAKE -S "$HERE/native" -B "$BUILD" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN" -DCMAKE_OSX_ARCHITECTURES="x86_64" \
    > /tmp/voxatl-legacy-configure.log 2>&1 \
    || { tail -20 /tmp/voxatl-legacy-configure.log; die "configure failed"; }

$CMAKE --build "$BUILD" --target VoxAtl_All -j 4 > /tmp/voxatl-legacy-build.log 2>&1 \
    || { tail -20 /tmp/voxatl-legacy-build.log; die "build failed"; }

built_min=""
built_archs=""
for bundle in "$AU" "$VST"; do
    [ -d "$bundle" ] || die "$bundle was not built"
    binary="$bundle/Contents/MacOS/VoxAtl"
    [ -f "$binary" ] || die "$binary is missing"
    archs=$(lipo -archs "$binary") || die "could not read the architecture of $binary"
    [ "$archs" = "x86_64" ] || die "$(basename "$bundle") is '$archs', not x86_64: 10.11 is Intel only"
    got=$(otool -l "$binary" | awk '/minos/ { print $2; exit } /LC_VERSION_MIN_MACOSX/ { f = 1 } f && /version/ { print $2; exit }')
    [ -n "$got" ] || die "no minimum macOS version in $(basename "$bundle")"
    # "10.11" vs "10.11.0": compare the two components that matter
    newer=$(printf '%s\n%s\n' "$MIN" "$got" | sort -V | tail -1)
    [ "$newer" = "$got" ] || die "$(basename "$bundle") needs macOS $got, newer than $MIN"
    # BUILD.txt states one floor and one architecture for both bundles, so the two
    # have to report the same ones
    if [ -z "$built_min" ]; then
        built_min="$got"
        built_archs="$archs"
    elif [ "$got" != "$built_min" ] || [ "$archs" != "$built_archs" ]; then
        die "$(basename "$bundle") is $archs macOS $got+ and the other bundle is $built_archs macOS $built_min+: BUILD.txt can only state one"
    fi
    say "  $(basename "$bundle")  $archs  macOS $got+"
done

# The version the bundles report, read out of the built Info.plist rather than
# out of CMakeLists.txt, for the same reason the floor comes from the headers:
# the record should state what these bytes say, not what the build asked for.
plist="$AU/Contents/Info.plist"
legacy_version=""
if [ -f "$plist" ]; then
    legacy_version="$(plutil -extract CFBundleShortVersionString raw "$plist" 2>/dev/null || true)"
fi
[ -n "$legacy_version" ] \
    || die "$plist carries no CFBundleShortVersionString, so BUILD.txt cannot say which build this is"
legacy_built="$(date -u '+%Y-%m-%d %H:%M:%S UTC')"

rm -rf "$OUT"
mkdir -p "$OUT"
ditto "$AU" "$OUT/VoxAtl.component" || die "could not copy the AU"
ditto "$VST" "$OUT/VoxAtl.vst3" || die "could not copy the VST3"
codesign --force --deep --sign - "$OUT/VoxAtl.component" >/dev/null 2>&1
codesign --force --deep --sign - "$OUT/VoxAtl.vst3" >/dev/null 2>&1

# From the headers, not from MIN: this is what the packaging run puts in the
# image's record, and the image's verifier reads that claim back against the
# headers. Writing the target it asked for would make the record check itself.
{
    printf 'VoxAtl legacy build — what these bundles report\n\n'
    printf 'arches          %s\n' "$built_archs"
    printf 'deployment      %s\n' "$built_min"
    printf 'version         %s\n' "$legacy_version"
    printf 'built           %s\n' "$legacy_built"
} > "$OUT/BUILD.txt" || die "could not write $OUT/BUILD.txt"

say ""
say "wrote $OUT — $built_archs, macOS $built_min and later"
say "  BUILD.txt records that, and the image's own record takes it from there"
say "install them with: bash tools/install-plugins.sh \"$OUT\""
