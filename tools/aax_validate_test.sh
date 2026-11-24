#!/usr/bin/env bash
# Drives tools/aax_validate.py through everything it refuses, one property
# at a time: a bundle that is not named .aaxplugin, one with a single slice,
# a header floor above the one the tree builds for, a floor written the old
# way beside one written as minos, no icon key, an icon key pointing at
# nothing, no identifier in the executable, one export missing, a category
# the binary was not compiled with, no defines at all, a version and a build
# number the tree does not build, no signature even with --allow-adhoc, an
# ad-hoc signature without it, a signature whose authority codesign will not
# name, no Info.plist, no executable, something that is not a bundle, no
# bundle at all, and the five constants against the CMakeLists.txt they copy.
# Each case is a real bundle — a universal Mach-O this test compiles and
# ad-hoc signs — copied from a template and changed in one place, and every
# case that expects exit 1 also asserts exactly one FAIL line: a change that
# trips a second check would fail the case rather than pass as the isolated
# refusal it claims to be.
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
. "$root/tools/tree_hash.sh"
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
record_has() { # record_has <what> <whole-line>
    if grep -qxF -- "$2" "$record" 2>/dev/null; then ok "$1"
    else fail "$1 (no '$2' in $record)"; fi
}
record_matches() { # record_matches <what> <extended pattern>
    if grep -qE -- "$2" "$record" 2>/dev/null; then ok "$1"
    else fail "$1 (nothing in $record matches \"$2\")"; fi
}
expect() { # expect <what> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"; else fail "$1 (expected '$2', got '$3')"; fi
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

run_state() { # run_state <state file> <label> <expected exit> [arguments…]
    # The variable a workflow build exports: local to this function, exported to
    # the validator, and gone again for the next case.
    local VOXATL_SOURCE_STATE="$1"
    export VOXATL_SOURCE_STATE
    shift
    run "$@"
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

compile() { # compile <binary> <deployment target> [extra cc arguments…]
    cc -arch x86_64 -arch arm64 -mmacosx-version-min="$2" -dynamiclib \
        -o "$1" "$work/plugin.c" "${@:3}" \
        2>"$work/cc.log" || { fail "the fixture binary compiles ($1): $(tail -2 "$work/cc.log")"; return 1; }
}
# The floor the tree promises, so the fixture is a bundle this build could make;
# one binary above it is what a cache-raised deployment target leaves behind.
compile "$work/full.dylib" 12.0 || exit 1
compile "$work/no-unload.dylib" 12.0 -DNO_UNLOAD || exit 1
compile "$work/no-identifier.dylib" 12.0 -DNO_IDENTIFIER || exit 1
compile "$work/newer-floor.dylib" 14.0 || exit 1
# A deployment target below 10.12 is recorded as LC_VERSION_MIN_MACOSX rather than
# LC_BUILD_VERSION, and ld will not put arm64 below its first macOS, so one 10.11
# link carries both load commands in one bundle.
compile "$work/legacy-floor.dylib" 10.11 || exit 1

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
<key>CFBundleShortVersionString</key><string>1.0.0</string>
<key>CFBundleVersion</key><string>1.0.0</string>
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
contains "the headers' floor is the tree's" "aax   VoxAtl needs macOS 12.0 on every slice"
contains "the short version is the tree's" "aax   CFBundleShortVersionString is 1.0.0, the version this tree builds"
contains "the build number is the tree's" "aax   CFBundleVersion is 1.0.0, the version this tree builds"
contains "the icon is resolved" "aax   CFBundleIconFile is VoxAtl and resolves to Contents/Resources/VoxAtl.icns"
matches "the identifier is found" \
    "aax   the executable carries the AAX identifier local\.voxatl\.aax \([0-9]+ occurrences?\)"
contains "the category is read from the defines beside it" "aax   the defines it was built with file it under Effect (8192)"
contains "every entry point is named" "aax   exports the ACF entry points Pro Tools resolves (ACFRegisterPlugin, ACFRegisterComponent, ACFGetClassFactory, ACFCanUnloadNow)"
contains "the ad-hoc signature is accepted with the flag" "aax   carries the ad-hoc signature this build makes (--allow-adhoc): not a bundle Pro Tools would load"
contains "the summary names the bundle it read" "aax   $bundle  "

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

# ---- the record a passing run leaves beside the bundle ---------------------
# The build guard passes --record, and tools/sign-aax.sh signs only a bundle
# whose hash is still the one recorded here: without it nothing says the bundle
# the PACE signature lands on is the one the guard read. Written only for a run
# that passed — a skip and a failure both leave nothing, because a record beside a
# bundle is read as "this one was checked".
bundle="$(case_dir recorded)"
before="$(tree_hash "$bundle")"
run "a bundle the run records" 0 --allow-adhoc --record "$bundle"
record="$work/recorded/VoxAtl.aaxplugin.validated.txt"
if [ -f "$record" ]; then ok "a passing run writes its record beside the bundle"
else fail "a passing run writes its record beside the bundle ($record is missing)"; fi
record_has "the record holds the hash of what passed" "sha256          $before"
record_matches "the record says how many checks passed" \
    "^checks          [0-9]+, no failures, --allow-adhoc$"
record_matches "the record carries the time in UTC" \
    "^validated       [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} UTC$"
record_has "the record names the validator that wrote it" \
    "validated by    tools/aax_validate.py $(shasum -a 256 "$subject" | cut -c1-12)"
# The line a release compares, written by the same call that hashes the bundle.
# Outside a repository there is no commit to name, and the record says so rather
# than quoting one it could not see.
record_has "a bundle outside a repository records no commit" \
    "commit          no commit to name: not a repository, or one with no commits yet"
if command -v git > /dev/null 2>&1; then
    mkdir -p "$work/repo" && git -C "$work/repo" init -q .
    cp -R "$work/template" "$work/repo/case"
    bundle="$work/repo/case/VoxAtl.aaxplugin"
    git -C "$work/repo" add -A
    git -C "$work/repo" -c user.name=fixture -c user.email=fixture@local \
        commit -qm fixture
    run "a bundle inside a repository" 0 --allow-adhoc --record "$bundle"
    record="$bundle.validated.txt"
    # The bare hash is the whole claim: anything after it would say the tree had
    # moved since, and this fixture's tree had not.
    record_matches "inside one the record names the commit it was built from" \
        "^commit          [0-9a-f]{12}$"

    # The state the build recorded itself wins over one taken at record time: a
    # file the build wrote is not something it was built from, and a line taken
    # after the link would call the sources changed because of it. The capture is
    # carried verbatim in both directions, so a build that started from a changed
    # tree still says so.
    head="$(git -C "$work/repo" rev-parse --short=12 HEAD)"
    printf 'commit          %s, with changes since that commit\n' "$head" \
        > "$work/captured-dirty.txt"
    run_state "$work/captured-dirty.txt" "a build that recorded a changed tree" 0 \
        --allow-adhoc --record "$bundle"
    record="$bundle.validated.txt"
    record_has "the recorded line is the one the record carries" \
        "commit          $head, with changes since that commit"

    printf 'commit          %s\n' "$head" > "$work/captured-clean.txt"
    : > "$work/repo/a-file-the-build-left"
    run_state "$work/captured-clean.txt" "a build that recorded a clean tree, on one that moved since" 0 \
        --allow-adhoc --record "$bundle"
    record="$bundle.validated.txt"
    record_matches "and the file the build left does not enter the record" \
        "^commit          [0-9a-f]{12}$"
    rm -f "$work/repo/a-file-the-build-left"

    # A capture that is not a state line is a caller's bug: no record, and the
    # build that asked for one fails rather than logging a claim nothing supports.
    printf 'not a state\n' > "$work/captured-bad.txt"
    run_state "$work/captured-bad.txt" "a capture holding no state line" 1 \
        --allow-adhoc --record "$bundle"
    contains "and the variable it names is the one reported" \
        "VOXATL_SOURCE_STATE names $work/captured-bad.txt"

    # The check after this block reads a passing run's output, so one is left in
    # it: a build with no capture at all, which is the path a person's takes.
    run "a build that recorded no state" 0 --allow-adhoc --record "$bundle"
else
    skip "the record's source state" "git is not on PATH"
fi
contains "the run says where the record went" "aax   the hash of what passed is in $record"
expect "recording leaves the bundle's own contents alone" "$before" "$(tree_hash "$bundle")"
if find "$bundle" -name '*validated*' | grep -q .
    then fail "the record is written beside the bundle, never inside it"
    else ok "the record is written beside the bundle, never inside it"
fi

# A run that refused wrote nothing to record, and a run that could not ask
# every value is not one either: exit 2 is the validator saying so in words.
bundle="$(case_dir recorded-after-failure)"
plutil -remove CFBundleIconFile "$bundle/Contents/Info.plist" >/dev/null 2>&1
run "a bundle the run rejects, asked to record" 1 --allow-adhoc --record "$bundle"
if [ -f "$work/recorded-after-failure/VoxAtl.aaxplugin.validated.txt" ]; then
    fail "a run that failed writes no record"
else
    ok "a run that failed writes no record"
fi

bundle="$(case_dir recorded-after-skip)"
rm -rf "$work/recorded-after-skip/JuceLibraryCode"
run "a bundle whose category could not be asked, asked to record" 2 --allow-adhoc --record "$bundle"
if [ -f "$work/recorded-after-skip/VoxAtl.aaxplugin.validated.txt" ]; then
    fail "a run that could not ask every value writes no record"
else
    ok "a run that could not ask every value writes no record"
fi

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

# ---- the floor and the version ---------------------------------------------
# A cache that quietly raised the deployment target builds a bundle that opens
# only above the macOS the README promises, and a plist left by a configure can
# name a version this tree never built. Both are read from the bundle, and both are
# held to the values native/CMakeLists.txt builds with.
bundle="$(case_dir newer-floor)"
cp "$work/newer-floor.dylib" "$bundle/Contents/MacOS/VoxAtl"
codesign --force --sign - "$bundle" >/dev/null 2>&1
run "a bundle linked against a newer macOS" 1 --allow-adhoc "$bundle"
contains "the floor its headers need is named" "FAIL  VoxAtl needs macOS 14.0 on x86_64 arm64, and this tree's deployment target is macOS 12.0"

# The x86_64 slice is on the older load command and the arm64 one is at 11.0, and
# the failure has to name both floors, so neither branch of floors_of can be
# skipped. This is the only case that reaches the LC_VERSION_MIN_MACOSX one,
# whose marker vtool writes on a line beginning `cmd`.
bundle="$(case_dir legacy-floor)"
cp "$work/legacy-floor.dylib" "$bundle/Contents/MacOS/VoxAtl"
codesign --force --sign - "$bundle" >/dev/null 2>&1
run "a bundle whose older slice records its floor the old way" 1 --allow-adhoc "$bundle"
contains "the pre-10.12 floor is read, per slice" "FAIL  VoxAtl needs macOS 10.11 and 11.0 on x86_64 arm64, and this tree's deployment target is macOS 12.0"

bundle="$(case_dir other-version)"
plutil -replace CFBundleShortVersionString -string "1.0.1" "$bundle/Contents/Info.plist" >/dev/null 2>&1
run "a bundle reporting a version the tree does not build" 1 --allow-adhoc "$bundle"
contains "the disagreeing short version is named" "FAIL  CFBundleShortVersionString is 1.0.1, and this tree builds 1.0.0"

bundle="$(case_dir other-build-version)"
plutil -replace CFBundleVersion -string "2" "$bundle/Contents/Info.plist" >/dev/null 2>&1
run "a bundle whose build number is another" 1 --allow-adhoc "$bundle"
contains "the disagreeing build number is named" "FAIL  CFBundleVersion is 2, and this tree builds 1.0.0"

bundle="$(case_dir no-version)"
plutil -remove CFBundleShortVersionString "$bundle/Contents/Info.plist" >/dev/null 2>&1
run "a plist with no short version" 1 --allow-adhoc "$bundle"
contains "the missing short version is named" "FAIL  CFBundleShortVersionString is empty, and this tree builds 1.0.0"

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
# IDENTIFIER, CATEGORY, ARCHS, MINIMUM_MACOS and VERSION are hand-copies of what
# native/CMakeLists.txt builds with. The validator has one way to ask about that (--check-constants),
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
contains "the deployment target is the one value" \
    "aax   the deployment target CMakeLists.txt gives the wrapper is the one this file checks"
contains "the project version is the one value" \
    "aax   the project version CMakeLists.txt gives the wrapper is the one this file checks"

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

mkdir -p "$work/version-copy" "$work/floor-copy"
sed 's/^project(VoxAtl VERSION 1.0.0 /project(VoxAtl VERSION 1.0.1 /' \
    "$root/native/CMakeLists.txt" > "$work/version-copy/CMakeLists.txt"
if grep -qx 'project(VoxAtl VERSION 1.0.1 LANGUAGES C CXX)' "$work/version-copy/CMakeLists.txt"; then
    ok "the edited copy changed the version"
else
    fail "the edited copy changed the version (no project() VERSION line to change)"
fi
run "a CMakeLists.txt that builds another version" 1 --check-constants --cmake "$work/version-copy/CMakeLists.txt"
contains "the changed version is named" \
    "FAIL  the project version CMakeLists.txt gives the wrapper is 1.0.1, and this file checks 1.0.0"

sed 's/^    set(CMAKE_OSX_DEPLOYMENT_TARGET "12.0"/    set(CMAKE_OSX_DEPLOYMENT_TARGET "13.0"/' \
    "$root/native/CMakeLists.txt" > "$work/floor-copy/CMakeLists.txt"
if grep -qx '    set(CMAKE_OSX_DEPLOYMENT_TARGET "13.0" CACHE STRING "Minimum macOS version")' \
    "$work/floor-copy/CMakeLists.txt"; then
    ok "the edited copy raised the floor"
else
    fail "the edited copy raised the floor (no deployment target line to change)"
fi
run "a CMakeLists.txt that raises the deployment target" 1 --check-constants --cmake "$work/floor-copy/CMakeLists.txt"
contains "the changed floor is named" \
    "FAIL  the deployment target CMakeLists.txt gives the wrapper is 13.0, and this file checks 12.0"

summary
[ "$failures" -eq 0 ]
