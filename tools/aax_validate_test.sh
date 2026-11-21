#!/usr/bin/env bash
# Drives tools/aax_validate.py through everything it refuses, one property at a
# time: a bundle that is not named .aaxplugin, one with a single slice, no icon
# key, an icon key pointing at nothing, no identifier in the executable, one
# export missing, a category the binary was not compiled with, no defines at all,
# no signature, an ad-hoc signature without --allow-adhoc, no Info.plist, no
# executable, and something that is not a bundle at all. Each case is a real
# bundle — a universal Mach-O this test compiles and ad-hoc signs — copied from a
# template and changed in one place, so a FAIL line can only come from the check
# that property belongs to.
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
work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-aax-validate.XXXXXX")"
checks=0
failures=0
skips=0

cleanup() { rm -rf "$work"; }
trap cleanup EXIT

ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
skip() { skips=$((skips + 1)); printf 'skip  %s (%s)\n' "$1" "$2"; }
expect() { # expect <what> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"
    else fail "$1 (expected '$2', got '$3')"; fi
}
expect_rc() { # expect_rc <label> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1 exits $2"; else fail "$1 exits $2 (got $3)"; fi
}
contains() { # contains <what> <needle>
    if grep -qF -- "$2" "$work/out"; then ok "$1"
    else fail "$1 (no \"$2\" in the output)"; fi
}
absent() { # absent <what> <needle>
    if grep -qF -- "$2" "$work/out"; then fail "$1 (\"$2\" is in the output)"
    else ok "$1"; fi
}

# ---- the fixture ------------------------------------------------------------
# A universal binary exporting the four entry points and carrying the identifier,
# which is what a correct build leaves in Contents/MacOS/VoxAtl. Compiled here
# rather than copied from native/build so the test runs on a checkout that has
# never been built with AAX.
cat > "$work/full.c" <<'C'
__attribute__((used)) const char voxatl_identifier[] = "local.voxatl.aax";
void ACFRegisterPlugin(void) {}
void ACFRegisterComponent(void) {}
void ACFGetClassFactory(void) {}
void ACFCanUnloadNow(void) {}
C
cat > "$work/no-unload.c" <<'C'
__attribute__((used)) const char voxatl_identifier[] = "local.voxatl.aax";
void ACFRegisterPlugin(void) {}
void ACFRegisterComponent(void) {}
void ACFGetClassFactory(void) {}
C
cat > "$work/no-identifier.c" <<'C'
void ACFRegisterPlugin(void) {}
void ACFRegisterComponent(void) {}
void ACFGetClassFactory(void) {}
void ACFCanUnloadNow(void) {}
C

if ! command -v cc >/dev/null 2>&1; then
    skip "the validator's refusals" "cc is not on PATH, so no fixture bundle can be built"
    printf '\naax_validate  %d checks, %d failures, %d skipped\n' "$checks" "$failures" "$skips"
    exit 0
fi

compile() { # compile <source> <binary>
    cc -arch x86_64 -arch arm64 -dynamiclib -o "$2" "$1" 2>"$work/cc.log" \
        || { fail "the fixture binary compiles ($1): $(tail -2 "$work/cc.log")"; return 1; }
}
compile "$work/full.c" "$work/full.dylib" || exit 1
compile "$work/no-unload.c" "$work/no-unload.dylib" || exit 1
compile "$work/no-identifier.c" "$work/no-identifier.dylib" || exit 1

# make_bundle <bundle> <binary>: the same plist, icon, defines and ad-hoc
# signature the build gives the real bundle, with the binary the case needs.
make_bundle() {
    mkdir -p "$1/Contents/MacOS" "$1/Contents/Resources"
    cp "$2" "$1/Contents/MacOS/VoxAtl"
    cat > "$1/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>VoxAtl</string>
<key>CFBundleIconFile</key><string>VoxAtl</string>
<key>CFBundleIdentifier</key><string>test.voxatl.fixture</string>
<key>CFBundlePackageType</key><string>AAXC</string>
</dict></plist>
PLIST
    printf 'icns, said the fixture\n' > "$1/Contents/Resources/VoxAtl.icns"
    codesign --force --sign - "$1" >/dev/null 2>&1
}

# Every case starts from this: a bundle the validator passes, with the defines
# above it the way JuceLibraryCode sits above the artefact in a build tree.
make_bundle "$work/template/VoxAtl.aaxplugin" "$work/full.dylib"
mkdir -p "$work/template/JuceLibraryCode/Release"
printf 'JucePlugin_AAXCategory=8192;\nJucePlugin_AAXIdentifier=local.voxatl.aax;\n' \
    > "$work/template/JuceLibraryCode/Release/Defs.txt"

case_dir() { # case_dir <name>: a fresh copy of the template in its own directory
    cp -R "$work/template" "$work/$1"
    printf '%s/VoxAtl.aaxplugin' "$work/$1"
}

run() { # run <label> <expected exit> [arguments…]
    local label="$1" want="$2"
    shift 2
    "$subject" "$@" > "$work/out" 2>&1
    local rc=$?
    if [ "$want" = "$rc" ]; then ok "$label exits $want"; else fail "$label exits $want (got $rc)"; fi
}

# ---- the bundle the validator accepts --------------------------------------
bundle="$(case_dir good)"
"$subject" --allow-adhoc "$bundle" > "$work/out" 2>&1; rc=$?
expect_rc "a bundle of this build" 0 "$rc"
contains "the name is named" "aax   the bundle is named .aaxplugin (VoxAtl.aaxplugin)"
contains "both slices are reported" "aax   VoxAtl carries x86_64 arm64"
contains "the icon is resolved" "aax   CFBundleIconFile is VoxAtl and resolves to Contents/Resources/VoxAtl.icns"
contains "the identifier is found" "aax   the executable carries the AAX identifier local.voxatl.aax (2 occurrences)"
contains "the category is read from the defines beside it" "aax   the defines it was built with file it under Effect (8192)"
contains "every entry point is named" "aax   exports the ACF entry points Pro Tools resolves (ACFRegisterPlugin, ACFRegisterComponent, ACFGetClassFactory, ACFCanUnloadNow)"
contains "the ad-hoc signature is accepted with the flag" "aax   carries the ad-hoc signature this build makes (--allow-adhoc): not a bundle Pro Tools would load"
contains "the summary counts seven checks" "aax   7 checks, 0 failures"

# ---- the signature ---------------------------------------------------------
bundle="$(case_dir adhoc)"
"$subject" "$bundle" > "$work/out" 2>&1; rc=$?
expect_rc "an ad-hoc bundle without --allow-adhoc" 1 "$rc"
contains "the ad-hoc signature is refused in words" "FAIL  carries only the ad-hoc signature this build makes, which Pro Tools will not load: sign it with tools/sign-aax.sh, or pass --allow-adhoc to check a build"

bundle="$(case_dir unsigned)"
codesign --remove-signature "$bundle" >/dev/null 2>&1
"$subject" --allow-adhoc "$bundle" > "$work/out" 2>&1; rc=$?
expect_rc "a bundle with no signature, even with --allow-adhoc" 1 "$rc"
contains "the missing signature is named" "FAIL  carries no code signature at all"

mkdir -p "$work/stub-dev-id" "$work/stub-no-authority"
printf '#!/bin/bash\nprintf "Authority=Developer ID Application: Stub (ABCDE12345)\\nTeamIdentifier=ABCDE12345\\n"\n' \
    > "$work/stub-dev-id/codesign"
printf '#!/bin/bash\nprintf "Identifier=local.voxatl.aax\\nFormat=Mach-O universal (x86_64 arm64)\\n"\n' \
    > "$work/stub-no-authority/codesign"
chmod +x "$work/stub-dev-id/codesign" "$work/stub-no-authority/codesign"
bundle="$(case_dir wrapped)"
PATH="$work/stub-dev-id:$PATH" "$subject" "$bundle" > "$work/out" 2>&1; rc=$?
expect_rc "a PACE-wrapped bundle" 0 "$rc"
contains "the authority it carries is named" "aax   is signed by Developer ID Application: Stub (ABCDE12345)"

bundle="$(case_dir unknown-signer)"
PATH="$work/stub-no-authority:$PATH" "$subject" "$bundle" > "$work/out" 2>&1; rc=$?
expect_rc "a signature codesign will not name" 1 "$rc"
contains "the unnamed authority is a failure" "FAIL  codesign names no signing authority for it"

# ---- the name and the slices ----------------------------------------------
case_dir wrong-name > /dev/null
mv "$work/wrong-name/VoxAtl.aaxplugin" "$work/wrong-name/VoxAtl.aax"
bundle="$work/wrong-name/VoxAtl.aax"
"$subject" --allow-adhoc "$bundle" > "$work/out" 2>&1; rc=$?
expect_rc "a bundle not named .aaxplugin" 1 "$rc"
contains "the missing extension is named" "FAIL  the bundle is named .aaxplugin (VoxAtl.aax)"

bundle="$(case_dir one-slice)"
lipo -thin arm64 "$bundle/Contents/MacOS/VoxAtl" -output "$work/thin" >/dev/null 2>&1
mv "$work/thin" "$bundle/Contents/MacOS/VoxAtl"
codesign --force --sign - "$bundle" >/dev/null 2>&1
"$subject" --allow-adhoc "$bundle" > "$work/out" 2>&1; rc=$?
expect_rc "a bundle with one slice" 1 "$rc"
contains "the missing slice is named" "FAIL  VoxAtl carries arm64; x86_64 missing"

# ---- the icon --------------------------------------------------------------
bundle="$(case_dir no-icon-key)"
plutil -remove CFBundleIconFile "$bundle/Contents/Info.plist" >/dev/null 2>&1
codesign --force --sign - "$bundle" >/dev/null 2>&1
"$subject" --allow-adhoc "$bundle" > "$work/out" 2>&1; rc=$?
expect_rc "a bundle with no icon key" 1 "$rc"
contains "the empty key is named" "FAIL  CFBundleIconFile is empty, so Finder and the plug-in menu have nothing to draw"

bundle="$(case_dir icon-missing)"
plutil -replace CFBundleIconFile -string "Absent" "$bundle/Contents/Info.plist" >/dev/null 2>&1
codesign --force --sign - "$bundle" >/dev/null 2>&1
"$subject" --allow-adhoc "$bundle" > "$work/out" 2>&1; rc=$?
expect_rc "a bundle whose icon key names nothing" 1 "$rc"
contains "the missing drawing is named" "FAIL  CFBundleIconFile is Absent but Contents/Resources/Absent.icns is missing"

# ---- the identifier and the exports ---------------------------------------
bundle="$(case_dir no-identifier)"
cp "$work/no-identifier.dylib" "$bundle/Contents/MacOS/VoxAtl"
codesign --force --sign - "$bundle" >/dev/null 2>&1
"$subject" --allow-adhoc "$bundle" > "$work/out" 2>&1; rc=$?
expect_rc "a bundle whose binary carries no identifier" 1 "$rc"
contains "the absent identifier is named" "FAIL  the executable does not carry the AAX identifier local.voxatl.aax"

bundle="$(case_dir one-export)"
cp "$work/no-unload.dylib" "$bundle/Contents/MacOS/VoxAtl"
codesign --force --sign - "$bundle" >/dev/null 2>&1
"$subject" --allow-adhoc "$bundle" > "$work/out" 2>&1; rc=$?
expect_rc "a bundle missing an ACF entry point" 1 "$rc"
contains "the missing entry point is named" "FAIL  does not export ACFCanUnloadNow"

# ---- the category ----------------------------------------------------------
bundle="$(case_dir wrong-category)"
printf 'JucePlugin_AAXCategory=1;\n' > "$work/wrong-category/JuceLibraryCode/Release/Defs.txt"
"$subject" --allow-adhoc "$bundle" > "$work/out" 2>&1; rc=$?
expect_rc "a bundle compiled under another category" 1 "$rc"
contains "the category it was filed under is named" "FAIL  the defines it was built with file it under EQ, not Effect (8192)"

bundle="$(case_dir no-defines)"
rm -rf "$work/no-defines/JuceLibraryCode"
"$subject" --allow-adhoc "$bundle" > "$work/out" 2>&1; rc=$?
expect_rc "a bundle with no defines beside it" 2 "$rc"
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
"$subject" --allow-adhoc "$bundle" > "$work/out" 2>&1; rc=$?
expect_rc "a bundle with no Info.plist" 2 "$rc"
contains "the unreadable plist is named" "carries no readable Contents/Info.plist"

bundle="$(case_dir no-binary)"
rm -f "$bundle/Contents/MacOS/VoxAtl"
"$subject" --allow-adhoc "$bundle" > "$work/out" 2>&1; rc=$?
expect_rc "a bundle with no executable" 2 "$rc"
contains "the missing executable is named" "carries no Contents/MacOS/VoxAtl"

printf 'not a bundle\n' > "$work/plain-file"
"$subject" --allow-adhoc "$work/plain-file" > "$work/out" 2>&1; rc=$?
expect_rc "a path that is not a directory" 2 "$rc"
contains "the path is named as not a directory" "is not a directory"

"$subject" --allow-adhoc > "$work/out" 2>&1; rc=$?
expect_rc "no bundle at all" 2 "$rc"
contains "the usage asks for the bundle" "give the .aaxplugin bundle to check"

# ---- the constants against the build they describe --------------------------
# IDENTIFIER, CATEGORY and ARCHS are hand-copies of what native/CMakeLists.txt
# hands the wrapper. A validator checking the wrong identifier would pass a
# bundle Pro Tools refuses to load, and a stale one is exactly what nobody
# notices: the build and the check would agree with themselves. So the three are
# read from the two files and required to be the same values, not merely
# plausible ones.
drift="$(python3 - "$root" 2>&1 <<'PY'
import importlib.util
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
cmake = (root / "native" / "CMakeLists.txt").read_text()
spec = importlib.util.spec_from_file_location("aax_validate", root / "tools" / "aax_validate.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

def find(pattern, what):
    found = re.search(pattern, cmake, re.M)
    if not found:
        sys.exit("native/CMakeLists.txt names no %s" % what)
    return found.group(1).strip()

identifier = find(r"^\s*AAX_IDENTIFIER\s+(\S+)", "AAX_IDENTIFIER")
category = find(r"^\s*AAX_CATEGORY\s+(\S+)", "AAX_CATEGORY")
archs = find(r'set\(CMAKE_OSX_ARCHITECTURES\s+"([^"]+)"', "CMAKE_OSX_ARCHITECTURES")
archs = " ".join(sorted(archs.split(";")))
print("identifier\t%s\t%s" % (identifier, module.IDENTIFIER))
print("category\t%s\t%s" % (category, module.CATEGORY))
print("architectures\t%s\t%s" % (archs, " ".join(sorted(module.ARCHS))))
PY
)" || { fail "the three values could be read from native/CMakeLists.txt and tools/aax_validate.py ($(printf '%s' "$drift" | tail -1))"; drift=""; }
if [ -n "$drift" ]; then
    ok "the values could be read from native/CMakeLists.txt and tools/aax_validate.py"
    while IFS="$(printf '\t')" read -r what built checked; do
        [ -n "$what" ] || continue
        expect "the $what CMakeLists.txt gives the wrapper is the one the validator checks" "$built" "$checked"
    done <<< "$drift"
fi

printf '\naax_validate  %d checks, %d failures' "$checks" "$failures"
[ "$skips" -eq 0 ] || printf ', %d skipped' "$skips"
printf '\n'
[ "$failures" -eq 0 ]
