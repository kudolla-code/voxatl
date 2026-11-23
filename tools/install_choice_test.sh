#!/usr/bin/env bash
# Which pair the installer copies, and why.
#
#     bash tools/install_choice_test.sh        (exit 0 = every check passed)
#
# The image carries two sets of the same two bundles in the same two names: the
# shipped pair, whose floor is macOS 12.0, and Plug-Ins-10.11, the Intel build for
# the systems below it. The installer has to copy one, since a folder holds one
# VoxAtl.component and one VoxAtl.vst3, so this proves the choice: 11 takes the
# 10.11 pair and says so, 12 takes the shipped pair and says nothing, and 11 with
# no 10.11 folder in the image takes the shipped pair and says it will not load.
#
# The Mac's version is stood in for with a sw_vers on PATH and codesign with a
# stub, so no real system is pretended to; everything else — the copy, the
# byte-for-byte diff, the destination folders — is the installer's own code, run
# out of a fixture folder shaped like the image's root.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"

checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
expect() { # expect <what> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"
    else fail "$1 (expected '$2', got '$3')"; fi
}
has() { # has <what> <text> <line it must hold>
    if printf '%s\n' "$2" | grep -Fq -- "$3"; then ok "$1"
    else fail "$1 (no '$3' in: $(printf '%s' "$2" | tr '\n' '|'))"; fi
}
has_not() { # has_not <what> <text> <line it must not hold>
    if printf '%s\n' "$2" | grep -Fq -- "$3"; then
        fail "$1 (found '$3' in: $(printf '%s' "$2" | tr '\n' '|'))"
    else ok "$1"; fi
}

work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-install-choice.XXXXXX")"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

stubs="$work/stubs"
mkdir -p "$stubs"
cat > "$stubs/sw_vers" <<'STUB'
#!/bin/bash
[ "${1:-}" = "-productVersion" ] && printf '%s\n' "$STUB_OS"
STUB
cat > "$stubs/codesign" <<'STUB'
#!/bin/bash
exit 0
STUB
chmod +x "$stubs/sw_vers" "$stubs/codesign"

# The image's root: the installer and the two payload folders beside it.
image="$work/image"
mkdir -p "$image"
cp "$root/tools/install-plugins.sh" "$image/Install Plug-Ins.command"
chmod +x "$image/Install Plug-Ins.command"

stage() { # stage <folder> <marker>: the two bundles, each carrying the marker
    mkdir -p "$image/$1/VoxAtl.component/Contents/MacOS" \
             "$image/$1/VoxAtl.vst3/Contents/MacOS"
    printf '%s\n' "$2" > "$image/$1/VoxAtl.component/Contents/MacOS/VoxAtl"
    printf '%s\n' "$2" > "$image/$1/VoxAtl.vst3/Contents/MacOS/VoxAtl"
}

install() { # install <version> <home>: the image's installer, as a user runs it
    mkdir -p "$2"
    STUB_OS="$1" HOME="$2" VOXATL_INSTALL_SANDBOX=1 PATH="$stubs:$PATH" \
        bash "$image/Install Plug-Ins.command" 2>&1
}

landed() { # landed <home> <bundle path under the folder the host reads>
    cat "$1/Library/Audio/Plug-Ins/$2" 2>/dev/null || true
}

stage Plug-Ins shipped
stage Plug-Ins-10.11 legacy

out="$(install 11.7.10 "$work/home-11")"
expect "macOS 11 gets the 10.11 AU" legacy \
    "$(landed "$work/home-11" Components/VoxAtl.component/Contents/MacOS/VoxAtl)"
expect "macOS 11 gets the 10.11 VST3" legacy \
    "$(landed "$work/home-11" VST3/VoxAtl.vst3/Contents/MacOS/VoxAtl)"
has "and the run says which pair it copied, and why" "$out" \
    "macOS 11.7.10 is below the shipped pair's floor of 12.0: copying the 10.11 build"

out="$(install 12.6.1 "$work/home-12")"
expect "macOS 12 gets the shipped AU" shipped \
    "$(landed "$work/home-12" Components/VoxAtl.component/Contents/MacOS/VoxAtl)"
expect "macOS 12 gets the shipped VST3" shipped \
    "$(landed "$work/home-12" VST3/VoxAtl.vst3/Contents/MacOS/VoxAtl)"
has_not "and says nothing about a 10.11 build" "$out" "10.11"

rm -rf "$image/Plug-Ins-10.11"
out="$(install 11.7.10 "$work/home-11-bare")"
expect "an image with no 10.11 pair still installs the shipped AU" shipped \
    "$(landed "$work/home-11-bare" Components/VoxAtl.component/Contents/MacOS/VoxAtl)"
has "and says the copy will not load below 12.0" "$out" \
    "carries no 10.11 build: what is copied here will not load until macOS 12"

printf '\ninstall choice  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
