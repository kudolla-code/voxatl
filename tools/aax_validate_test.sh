#!/usr/bin/env bash
# Drives tools/aax_validate.py through everything it refuses, one property at a
# time: a bundle that is not named .aaxplugin, one with a single slice, no icon
# key, an icon key pointing at nothing, no identifier in the executable, one
# export missing, a category the binary was not compiled with, no defines at all,
# no signature even with --allow-adhoc, an ad-hoc signature without it, a
# signature whose authority codesign will not name, no Info.plist, no executable,
# something that is not a bundle, no bundle at all, and the three constants
# against the CMakeLists.txt they copy. Each case is a real bundle — a universal
# Mach-O this test compiles and ad-hoc signs — copied from a template and changed
# in one place, and every case that expects exit 1 also asserts exactly one FAIL
# line: a change that trips a second check would fail the case rather than pass as
# the isolated refusal it claims to be.
#
# That is also what it cannot prove: Pro Tools loads no AAX bundle that PACE has
# not signed, and no bundle here is wrapped, so these are the validator's
# decisions about a bundle's shape — not that Avid's host would open one. What it
# does prove is that a bundle this build could make and Pro Tools would reject is
# reported, by name, with the exit code the build guard reads: 1 for a failure,
# 2 for a value it could not ask (no defines, so no category).
#
# Usage: bash tools/aax_validate_test.sh        (exit 0 = every check passed)
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
subject="$root/tools/aax_validate.py"
# TMPDIR ends in a slash on macOS, which mktemp keeps: the validator prints
# pathlib's form of a path (one slash), so the needles below are given the same.
work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-aax-validate.XXXXXX")" && pwd -P)"
checks=0
failures=0
skips=0

cleanup() { rm -rf "$work"; }
trap cleanup EXIT

ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
skip() { skips=$((skips + 1)); printf 'skip  %s (%s)\n' "$1" "$2"; }
summary() { # the one line both exits print: what ran, what failed, what could not
    printf '\naax_validate  %d checks, %d failures' "$checks" "$failures"
    [ "$skips" -eq 0 ] || printf ', %d skipped' "$skips"
    printf '\n'
}
contains() { # contains <what> <needle>
    if grep -qF -- "$2" "$work/out"; then ok "$1"
    else fail "$1 (no \"$2\" in the output)"; fi
}
matches() { # matches <what> <extended pattern>
    if grep -qE -- "$2" "$work/out"; then ok "$1"
    else fail "$1 (nothing matches \"$2\")"; fi
}
absent() { # absent <what> <needle>
    if grep -qF -- "$2" "$work/out"; then fail "$1 (\"$2\" is in the output)"
    else ok "$1"; fi
}

# run [--path <dir>] <label> <expected exit> [arguments…]
#
# Runs the validator, leaves its output in $work/out for contains/matches/absent,
# and settles the exit code. A case expecting 1 must also print exactly one FAIL
# line — the refusal it names is the only check that fired — which is the claim
# the case's own comment makes; --path puts a stub codesign first, the only way to
# ask about a signature that is not this machine's.
run() {
    local prefix="" label want rc=0 fails
    if [ "$1" = "--path" ]; then prefix="$2"; shift 2; fi
    label="$1"
    want="$2"
    shift 2
    if [ -n "$prefix" ]; then
        PATH="$prefix:$PATH" "$subject" "$@" > "$work/out" 2>&1 || rc=$?
    else
        "$subject" "$@" > "$work/out" 2>&1 || rc=$?
    fi
    if [ "$want" = "$rc" ]; then ok "$label exits $want"
    else fail "$label exits $want (got $rc)"; fi
    [ "$want" = 1 ] || return 0
    fails="$(grep -c '^FAIL' "$work/out" || true)"
    if [ "$fails" = 1 ]; then ok "$label names one failure"
    else fail "$label names one failure (got $fails)"; fi
}

# ---- the fixture ------------------------------------------------------------
# A universal binary exporting the four entry points and carrying the identifier,
# which is what a correct build leaves in Contents/MacOS/VoxAtl. Compiled here
# rather than copied from native/build so the test runs on a checkout that has
# never been built with AAX; the two -D switches take one property out of the same
# source rather than keeping three near-identical files.
cat > "$work/plugin.c" <<'C'
#ifndef NO_IDENTIFIER
__attribute__((used)) const char voxatl_identifier[] = "local.voxatl.aax";
#endif
void ACFRegisterPlugin(void) {}
void ACFRegisterComponent(void) {}
void ACFGetClassFactory(void) {}
#ifndef NO_UNLOAD
void ACFCanUnloadNow(void) {}
#endif
C

if ! command -v cc >/dev/null 2>&1; then
    skip "the validator's refusals" "cc is not on PATH, so no fixture bundle can be built"
    summary
    exit 0
fi

compile() { # compile <binary> [extra cc arguments…]
    cc -arch x86_64 -arch arm64 -dynamiclib -o "$1" "$work/plugin.c" "${@:2}" \
        2>"$work/cc.log" || { fail "the fixture binary compiles ($1): $(tail -2 "$work/cc.log")"; return 1; }
}
compile "$work/full.dylib" || exit 1
compile "$work/no-unload.dylib" -DNO_UNLOAD || exit 1
compile "$work/no-identifier.dylib" -DNO_IDENTIFIER || exit 1

# The template every case copies: the plist, icon and ad-hoc signature the build
# gives the real bundle, and the defines above it the way JuceLibraryCode sits
# above the artefact in a build tree.
template="$work/template/VoxAtl.aaxplugin"
mkdir -p "$template/Contents/MacOS" "$template/Contents/Resources" \
    "$work/template/JuceLibraryCode/Release"
cp "$work/full.dylib" "$template/Contents/MacOS/VoxAtl"
cat > "$template/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>VoxAtl</string>
<key>CFBundleIconFile</key><string>VoxAtl</string>
<key>CFBundleIdentifier</key><string>test.voxatl.fixture</string>
<key>CFBundlePackageType</key><string>AAXC</string>
</dict></plist>
PLIST
printf 'icns, said the fixture\n' > "$template/Contents/Resources/VoxAtl.icns"
codesign --force --sign - "$template" >/dev/null 2>&1
printf 'JucePlugin_AAXCategory=8192;\nJucePlugin_AAXIdentifier=local.voxatl.aax;\n' \
    > "$work/template/JuceLibraryCode/Release/Defs.txt"

case_dir() { # case_dir <name>: a fresh copy of the template in its own directory
    cp -R "$work/template" "$work/$1"
    printf '%s/VoxAtl.aaxplugin' "$work/$1"
}

# ---- the bundle the validator accepts --------------------------------------
bundle="$(case_dir good)"
run "a bundle of this build" 0 --allow-adhoc "$bundle"
contains "the name is named" "aax   the bundle is named .aaxplugin (VoxAtl.aaxplugin)"
contains "both slices are reported" "aax   VoxAtl carries x86_64 arm64"
contains "the icon is resolved" "aax   CFBundleIconFile is VoxAtl and resolves to Contents/Resources/VoxAtl.icns"
matches "the identifier is found" \
    "aax   the executable carries the AAX identifier local\.voxatl\.aax \([0-9]+ occurrences?\)"
contains "the category is read from the defines beside it" "aax   the defines it was built with file it under Effect (8192)"
contains "every entry point is named" "aax   exports the ACF entry points Pro Tools resolves (ACFRegisterPlugin, ACFRegisterComponent, ACFGetClassFactory, ACFCanUnloadNow)"
contains "the ad-hoc signature is accepted with the flag" "aax   carries the ad-hoc signature this build makes (--allow-adhoc): not a bundle Pro Tools would load"

# ---- the signature ---------------------------------------------------------
bundle="$(case_dir adhoc)"
run "an ad-hoc bundle without --allow-adhoc" 1 "$bundle"
contains "the ad-hoc signature is refused in words" "FAIL  carries only the ad-hoc signature this build makes, which Pro Tools will not load: sign it with tools/sign-aax.sh, or pass --allow-adhoc to check a build"

# The flag excuses the signature a build makes, not the absence of one: a bundle
# Pro Tools could never load has no flag that makes it a pass.
bundle="$(case_dir unsigned)"
codesign --remove-signature "$bundle" >/dev/null 2>&1
run "a bundle with no signature, even with --allow-adhoc" 1 --allow-adhoc "$bundle"
contains "the missing signature is named" "FAIL  carries no code signature at all"

mkdir -p "$work/stub-dev-id" "$work/stub-no-authority"
printf '#!/bin/bash\nprintf "Authority=Developer ID Application: Stub (ABCDE12345)\\nTeamIdentifier=ABCDE12345\\n"\n' \
    > "$work/stub-dev-id/codesign"
printf '#!/bin/bash\nprintf "Identifier=local.voxatl.aax\\nFormat=Mach-O universal (x86_64 arm64)\\n"\n' \
    > "$work/stub-no-authority/codesign"
chmod +x "$work/stub-dev-id/codesign" "$work/stub-no-authority/codesign"
bundle="$(case_dir wrapped)"
run --path "$work/stub-dev-id" "a PACE-wrapped bundle" 0 "$bundle"
contains "the authority it carries is named" "aax   is signed by Developer ID Application: Stub (ABCDE12345)"

bundle="$(case_dir unknown-signer)"
run --path "$work/stub-no-authority" "a signature codesign will not name" 1 "$bundle"
contains "the unnamed authority is a failure" "FAIL  codesign names no signing authority for it"

# ---- the name and the slices ----------------------------------------------
cp -R "$work/template" "$work/wrong-name"
mv "$work/wrong-name/VoxAtl.aaxplugin" "$work/wrong-name/VoxAtl.aax"
bundle="$work/wrong-name/VoxAtl.aax"
run "a bundle not named .aaxplugin" 1 --allow-adhoc "$bundle"
contains "the missing extension is named" "FAIL  the bundle is named .aaxplugin (VoxAtl.aax)"

bundle="$(case_dir one-slice)"
lipo -thin arm64 "$bundle/Contents/MacOS/VoxAtl" -output "$work/thin" >/dev/null 2>&1
mv "$work/thin" "$bundle/Contents/MacOS/VoxAtl"
codesign --force --sign - "$bundle" >/dev/null 2>&1
run "a bundle with one slice" 1 --allow-adhoc "$bundle"
contains "the missing slice is named" "FAIL  VoxAtl carries arm64; x86_64 missing"

# ---- the icon -------------------------------------------------------------
bundle="$(case_dir no-icon-key)"
plutil -remove CFBundleIconFile "$bundle/Contents/Info.plist" >/dev/null 2>&1
run "a bundle with no icon key" 1 --allow-adhoc "$bundle"
contains "the empty key is named" "FAIL  CFBundleIconFile is empty, so Finder and the plug-in menu have nothing to draw"

bundle="$(case_dir icon-missing)"
plutil -replace CFBundleIconFile -string "Absent" "$bundle/Contents/Info.plist" >/dev/null 2>&1
run "a bundle whose icon key names nothing" 1 --allow-adhoc "$bundle"
contains "the missing drawing is named" "FAIL  CFBundleIconFile is Absent but Contents/Resources/Absent.icns is missing"

# ---- the identifier and the exports ---------------------------------------
bundle="$(case_dir no-identifier)"
cp "$work/no-identifier.dylib" "$bundle/Contents/MacOS/VoxAtl"
codesign --force --sign - "$bundle" >/dev/null 2>&1
run "a bundle whose binary carries no identifier" 1 --allow-adhoc "$bundle"
contains "the absent identifier is named" "FAIL  the executable does not carry the AAX identifier local.voxatl.aax"

bundle="$(case_dir one-export)"
cp "$work/no-unload.dylib" "$bundle/Contents/MacOS/VoxAtl"
codesign --force --sign - "$bundle" >/dev/null 2>&1
run "a bundle missing an ACF entry point" 1 --allow-adhoc "$bundle"
contains "the missing entry point is named" "FAIL  does not export ACFCanUnloadNow"

# ---- the category ---------------------------------------------------------
bundle="$(case_dir wrong-category)"
printf 'JucePlugin_AAXCategory=1;\n' > "$work/wrong-category/JuceLibraryCode/Release/Defs.txt"
run "a bundle compiled under another category" 1 --allow-adhoc "$bundle"
contains "the category it was filed under is named" "FAIL  the defines it was built with file it under EQ, not Effect (8192)"

bundle="$(case_dir no-defines)"
rm -rf "$work/no-defines/JuceLibraryCode"
run "a bundle with no defines beside it" 2 --allow-adhoc "$bundle"
contains "the category is reported as unasked, not passed" "aax   no defines sit beside this bundle, and a bundle records no category of its own — the wrapper turns it into a number at run time — so Effect (8192) could not be checked; pass --defs"
contains "the run says it does not count as a pass" "the category was not checked: this run does not count as a pass"
absent "an unasked category is not reported as passed" "file it under Effect (8192)"

bundle="$(case_dir explicit-defs)"
rm -rf "$work/explicit-defs/JuceLibraryCode"
printf 'JucePlugin_AAXCategory=8192;\n' > "$work/defs-good.txt"
run "the category from an explicit --defs" 0 --allow-adhoc --defs "$work/defs-good.txt" "$bundle"
contains "the explicit defines are what was read" "aax   the defines it was built with file it under Effect (8192)"

# ---- the shapes that are not a bundle to check ----------------------------
bundle="$(case_dir no-plist)"
rm -f "$bundle/Contents/Info.plist"
run "a bundle with no Info.plist" 2 --allow-adhoc "$bundle"
contains "the unreadable plist is named" "aax   VoxAtl.aaxplugin carries no readable Contents/Info.plist"

bundle="$(case_dir no-binary)"
rm -f "$bundle/Contents/MacOS/VoxAtl"
run "a bundle with no executable" 2 --allow-adhoc "$bundle"
contains "the missing executable is named" "aax   VoxAtl.aaxplugin carries no Contents/MacOS/VoxAtl"

printf 'not a bundle\n' > "$work/plain-file"
run "a path that is not a directory" 2 --allow-adhoc "$work/plain-file"
contains "the path is named as not a directory" "aax   $work/plain-file is not a directory"

run "no bundle at all" 2 --allow-adhoc
contains "the usage asks for the bundle" "give the .aaxplugin bundle to check"

# ---- the constants against the build they describe ------------------------
# IDENTIFIER, CATEGORY and ARCHS are hand-copies of what native/CMakeLists.txt
# hands the wrapper. The validator has one way to ask about that (--check-constants),
# native/CMakeLists.txt turns the answer into a build guard, and this asks it twice:
# once against the real file, and once against a copy edited to disagree, so the
# mechanism is proven to fail rather than only to pass.
run "the constants against native/CMakeLists.txt" 0 --check-constants
contains "the identifier is the one value" \
    "aax   the identifier CMakeLists.txt gives the wrapper is the one this file checks"
contains "the category is the one value" \
    "aax   the category CMakeLists.txt gives the wrapper is the one this file checks"
contains "the architectures are the one value" \
    "aax   the architectures CMakeLists.txt gives the wrapper is the one this file checks"

sed 's/^    AAX_CATEGORY Effect$/    AAX_CATEGORY EQ/' \
    "$root/native/CMakeLists.txt" > "$work/CMakeLists.txt"
if grep -qx '    AAX_CATEGORY EQ' "$work/CMakeLists.txt"; then
    ok "the edited copy changed the category"
else
    fail "the edited copy changed the category (no AAX_CATEGORY line to change)"
fi
run "a CMakeLists.txt that files the plug-in elsewhere" 1 --check-constants --cmake "$work/CMakeLists.txt"
contains "the changed category is named" \
    "FAIL  the category CMakeLists.txt gives the wrapper is EQ, and this file checks Effect"
contains "the values that did not change are still reported" \
    "aax   the identifier CMakeLists.txt gives the wrapper is the one this file checks"

summary
[ "$failures" -eq 0 ]
