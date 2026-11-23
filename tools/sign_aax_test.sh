#!/usr/bin/env bash
# Drives tools/sign-aax.sh through the refusals it exists for: no bundle, a
# bundle that is not this build's, no wraptool, missing variables, wraptool
# refusing to sign, wraptool's own verify refusing, a verify that succeeds while
# codesign still reports the ad-hoc signature or none at all, and the strict
# validator that runs last — one wrapped bundle it rejects, and one whose
# category it cannot ask because no defines sit beside it. Two more are the tie
# to the build guard: a bundle no run recorded, and one whose record names a bundle
# rebuilt since, both refused before wraptool starts. Each case is run against a
# throwaway AAX bundle and a stub wraptool; the success case also stubs
# codesign, because a real Developer ID signature cannot be made on a build
# machine that has no certificate, and requires the script to report the
# signature it was shown.
#
# What the stub cannot prove is that PACE's wraptool signs anything — that needs
# the iLok account and the wrap configuration the script itself documents. What
# it proves is the part that runs before and after: that a missing piece ends the
# run as "nothing attempted", that a refused sign or verify ends it as a failure
# naming which one, that a signature the bundle does not carry is never reported
# as one, and that a wrapped bundle the strict validator rejects is not called
# signed either. The calls the stub receives are logged, so the arguments the
# script passes — account, GUID, identity, in and out paths — are checked too.
#
# Usage: bash tools/sign_aax_test.sh        (exit 0 = every check passed)
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
subject="$root/tools/sign-aax.sh"
. "$root/tools/tree_hash.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-sign-aax.XXXXXX")"
calls="$work/calls"
checks=0
failures=0
skips=0

cleanup() { rm -rf "$work"; }
trap cleanup EXIT

ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
skip() { skips=$((skips + 1)); printf 'skip  %s (%s)\n' "$1" "$2"; }
expect() { # expect <what> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}
contains() { # contains <what> <needle>
    if grep -qF -- "$2" "$work/out"; then ok "$1"
    else fail "$1 (no \"$2\" in the output)"; fi
}
contains_calls() { # contains_calls <what> <needle>
    if grep -qF -- "$2" "$calls"; then ok "$1"
    else fail "$1 (no \"$2\" in the wraptool calls)"; fi
}
absent() { # absent <what> <needle>
    if grep -qF -- "$2" "$work/out"; then fail "$1 (\"$2\" is in the output)"
    else ok "$1"; fi
}
record_has() { # record_has <what> <whole-line>
    if grep -qxF -- "$2" "$record" 2>/dev/null; then ok "$1"
    else fail "$1 (no '$2' in $record)"; fi
}

# ---- the pieces the script is given ----------------------------------------
# The stub does what STUB_WRAP says and remembers how it was called. It signs
# nothing: the bundle it is pointed at is the one the case set up.
cat > "$work/wraptool" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$STUB_CALLS"
case "${1:-}" in
    sign)
        if [ "${STUB_WRAP:-ok}" = fail-sign ]; then
            echo "stub: this account cannot sign the bundle"
            exit 1
        fi
        if [ "${STUB_WRAP:-ok}" = rewrite ]; then
            # A signature is part of the bundle, so signing changes its hash.
            in_path=""
            prev=""
            for arg in "$@"; do
                if [ "$prev" = "--in" ]; then in_path="$arg"; fi
                prev="$arg"
            done
            printf 'a PACE signature\n' > "$in_path/Contents/Resources/VoxAtl.pace"
        fi
        echo "stub: wrapped"
        exit 0 ;;
    verify)
        if [ "${STUB_WRAP:-ok}" = fail-verify ]; then
            echo "stub: the bundle does not verify as wrapped"
            exit 1
        fi
        echo "stub: wrapped and verified"
        exit 0 ;;
esac
echo "stub: unknown command ${1:-}" >&2
exit 2
STUB
chmod +x "$work/wraptool"

# What codesign prints for a Developer ID signature. Only the success case needs
# this: everywhere else the real codesign answers about the real (unsigned or
# ad-hoc signed) bundle the case built.
mkdir -p "$work/codesign-ok"
cat > "$work/codesign-ok/codesign" <<'STUB'
#!/bin/bash
case "${1:-}" in
    -dv) printf 'Authority=Developer ID Application: Stub (ABCDE12345)\nTeamIdentifier=ABCDE12345\n' ;;
esac
exit 0
STUB
chmod +x "$work/codesign-ok/codesign"

# The script ends by running tools/aax_validate.py on the wrapped bundle, so the
# fixture has to be the bundle that validator accepts: a universal binary carrying
# the identifier and exporting the ACF entry points, an icon, the floor this tree
# builds for and the version it gives the plist, and the defines the category is
# read from. Building that needs a compiler, as the build does;
# without one the whole suite is a skip rather than a pass of nothing.
if ! command -v cc >/dev/null 2>&1; then
    skip "sign-aax's refusals and its strict gate" "cc is not on PATH, so no fixture bundle can be built"
    printf '\nsign-aax  %d checks, %d failures, %d skipped\n' "$checks" "$failures" "$skips"
    exit 0
fi
cat > "$work/full.c" <<'C'
__attribute__((used)) const char voxatl_identifier[] = "local.voxatl.aax";
void ACFRegisterPlugin(void) {}
void ACFRegisterComponent(void) {}
void ACFGetClassFactory(void) {}
void ACFCanUnloadNow(void) {}
C
cc -arch x86_64 -arch arm64 -mmacosx-version-min=12.0 -dynamiclib \
    -o "$work/full.dylib" "$work/full.c" 2>"$work/cc.log" \
    || { fail "the fixture binary compiles: $(tail -2 "$work/cc.log")"
         printf '\nsign-aax  %d checks, %d failures\n' "$checks" "$failures"; exit 1; }

make_bundle() { # make_bundle <bundle>: the shape tools/aax_validate.py accepts
    mkdir -p "$1/Contents/MacOS" "$1/Contents/Resources"
    cp "$work/full.dylib" "$1/Contents/MacOS/VoxAtl"
    cat > "$1/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.voxatl.sign-aax-test</string>
<key>CFBundleExecutable</key><string>VoxAtl</string>
<key>CFBundleIconFile</key><string>VoxAtl</string>
<key>CFBundlePackageType</key><string>AAXC</string>
<key>CFBundleShortVersionString</key><string>1.0.0</string>
<key>CFBundleVersion</key><string>1.0.0</string>
</dict></plist>
PLIST
    printf 'icns, said the fixture\n' > "$1/Contents/Resources/VoxAtl.icns"
}
mkdir -p "$work/good"
make_bundle "$work/good/VoxAtl.aaxplugin"   # the bundle a signature is made for
mkdir -p "$work/good/JuceLibraryCode/Release"
printf 'JucePlugin_AAXCategory=8192;\n' > "$work/good/JuceLibraryCode/Release/Defs.txt"
make_bundle "$work/adhoc.aaxplugin"      # signed the way the build signs
make_bundle "$work/unsigned.aaxplugin"   # no signature at all
mkdir -p "$work/not-ours.aaxplugin/Contents"   # the right name, no binary
# The bundle the signing cases use is signed the way a build leaves one: the
# validator refuses a bundle with no signature at all, and the guard would never
# have recorded it, so the fixture has to be what a build really writes.
codesign --force --sign - "$work/good/VoxAtl.aaxplugin" "$work/adhoc.aaxplugin" \
    >/dev/null 2>&1
# Two more shapes for the strict gate: one the validator rejects (no icon), and
# one with no defines anywhere above it, so its category cannot be asked.
mkdir -p "$work/bad" "$work/nodefs"
cp -R "$work/good/VoxAtl.aaxplugin" "$work/bad/VoxAtl.aaxplugin"
rm -f "$work/bad/VoxAtl.aaxplugin/Contents/Resources/VoxAtl.icns"
cp -R "$work/good/VoxAtl.aaxplugin" "$work/nodefs/VoxAtl.aaxplugin"

export PACE_ACCOUNT=stub-account
export PACE_PASSWORD=stub-password
export PACE_WCGUID=stub-guid
export PACE_SIGNID="Developer ID Application: Stub (ABCDE12345)"
export WRAPTOOL="$work/wraptool"
export STUB_CALLS="$calls"
plain="$work/good/VoxAtl.aaxplugin"
# TMPDIR can end in a slash, and the script prints the record path resolved.
plain_abs="$(cd "$(dirname "$plain")" && pwd)/$(basename "$plain")"
# What the bundle holds before anything signs it: the record must not change it.
plain_before="$(tree_hash "$plain")"

# ---- the guard's record ----------------------------------------------------
# The script signs only a bundle tools/aax_validate.py read and recorded: the
# build guard writes that record beside the bundle, and a bundle without one, or
# with one naming another bundle, is refused before wraptool is asked. Three
# fixtures get the record from the validator itself — the bundle a signature is
# made for, the ad-hoc one, and the copy with no defines above it, which has to
# be told where they are. The two the validator refuses (no signature, no icon)
# get one in the guard's format, written here, because their cases are about what
# the script does once a bundle has a record beside it.
printf 'JucePlugin_AAXCategory=8192;\n' > "$work/defs.txt"
recorded() { # recorded <what> <bundle> [defs-file]
    local what="$1" bundle="$2" defs="${3:-}"
    if [ -n "$defs" ]; then
        python3 "$root/tools/aax_validate.py" --allow-adhoc --record --defs "$defs" \
            "$bundle" > "$work/out" 2>&1 || fail "$what ($(tail -1 "$work/out"))"
    else
        python3 "$root/tools/aax_validate.py" --allow-adhoc --record "$bundle" \
            > "$work/out" 2>&1 || fail "$what ($(tail -1 "$work/out"))"
    fi
}
record_for() { # record_for <bundle>: a record in the guard's format, by hand
    local dir name
    dir="$(cd "$(dirname "$1")" && pwd)"
    name="$(basename "$1")"
    {
        printf '%s, read by tools/aax_validate.py\n\n' "$name"
        printf 'sha256          %s\n' "$(tree_hash "$dir/$name")"
        printf 'checks          written in tools/sign_aax_test.sh\n'
    } > "$dir/$name.validated.txt"
}
recorded "the validator records the fixture the signing uses" "$plain"
recorded "the validator records the ad-hoc fixture" \
    "$work/adhoc.aaxplugin" "$work/defs.txt"
recorded "the validator records the fixture with no defines" \
    "$work/nodefs/VoxAtl.aaxplugin" "$work/defs.txt"
record_for "$work/unsigned.aaxplugin"
record_for "$work/bad/VoxAtl.aaxplugin"

run() { # run <label> <expected exit> <bundle-or-option> [environment…]
    local label="$1" want="$2" target="$3"
    shift 3
    env "$@" bash "$subject" "$target" > "$work/out" 2>&1
    local rc=$?
    if [ "$want" = "$rc" ]; then ok "$label exits $want"; else fail "$label exits $want (got $rc)"; fi
}

# ---- the refusals ----------------------------------------------------------

"$subject" --help > "$work/out" 2>&1; rc=$?
expect "the usage it prints from its own header still exits 0" 0 "$rc"
contains "the header is what it prints" "Sign a built AAX bundle"

run "no bundle at the default path" 2 /dev/null
contains "no bundle says what is missing" "no AAX bundle at"

run "a bundle with no executable" 2 "$work/not-ours.aaxplugin"
contains "that refusal names the reason" "not the bundle this build makes"

if [ -x /Applications/PACEAntiPiracy/Eden/Fusion/Current/bin/wraptool ] \
    || command -v wraptool >/dev/null 2>&1; then
    skip "no wraptool, and the refusal that answers it" \
        "this Mac has one, so the run cannot reach the refusal without hiding a real tool"
else
    run "no wraptool" 2 "$plain" -u WRAPTOOL PATH=/usr/bin:/bin:/usr/sbin:/sbin
    contains "no wraptool is refused by name" "wraptool is not on this Mac"
fi

run "one variable missing" 2 "$plain" -u PACE_ACCOUNT
contains "the one missing variable is named" "PACE_ACCOUNT unset"
absent "the one that is set is not called missing" "PACE_PASSWORD unset"

run "every variable missing" 2 "$plain" \
    -u PACE_ACCOUNT -u PACE_PASSWORD -u PACE_WCGUID -u PACE_SIGNID
contains "the refusal lists the account" "PACE_ACCOUNT"
contains "the refusal lists the password" "PACE_PASSWORD"
contains "the refusal lists the GUID" "PACE_WCGUID"
contains "the refusal lists the identity" "PACE_SIGNID"

# ---- the bundle the guard recorded -----------------------------------------
# A bundle nothing recorded is one no run checked, and a record naming another
# bundle is a bundle that changed after it was read; neither is signed, and both
# are "nothing attempted", not a failure, because wraptool is never asked.
fresh="$work/unrecorded/VoxAtl.aaxplugin"
mkdir -p "$work/unrecorded"
cp -R "$work/good/VoxAtl.aaxplugin" "$fresh"
run "a bundle no run recorded" 2 "$fresh"
contains "the missing record is named" "no VoxAtl.aaxplugin.validated.txt beside"
contains "the refusal says how a record is made" \
    "record a copy with tools/aax_validate.py --record"
absent "an unrecorded bundle is not signed" "signed  $fresh"

stale="$work/wrong-record/VoxAtl.aaxplugin"
mkdir -p "$work/wrong-record"
cp -R "$work/good/VoxAtl.aaxplugin" "$stale"
record_for "$stale"
stale_record="$(sed -n 's/^sha256  *//p' "$stale.validated.txt")"
printf 'later\n' >> "$stale/Contents/MacOS/VoxAtl"
run "a bundle that changed after it was recorded" 2 "$stale"
contains "the refusal names the hash the record holds" "$stale_record"
contains "the refusal names the hash the bundle has" "$(tree_hash "$stale")"
contains "the refusal says which changed it" "rebuilt or signed after it was read"
absent "a changed bundle is not signed" "signed  $stale"

# ---- what wraptool and codesign say ----------------------------------------

(STUB_WRAP=fail-sign bash "$subject" "$plain" > "$work/out" 2>&1); rc=$?
expect "a refused sign exits 1" 1 "$rc"
contains "a refused sign is reported as one" "wraptool could not sign"
absent "a refused sign is not reported as signed" "signed  $plain"
absent "a refused sign points at no record" "record  "
if [ -e "$plain.signed.txt" ]; then fail "a refused sign writes no record"; else ok "a refused sign writes no record"; fi

(STUB_WRAP=fail-verify bash "$subject" "$plain" > "$work/out" 2>&1); rc=$?
expect "a refused wraptool verify exits 1" 1 "$rc"
contains "a refused verify names Pro Tools" "Pro Tools would not load it"
absent "a refused verify is not reported as signed" "signed  $plain"
if [ -e "$plain.signed.txt" ]; then fail "a refused verify writes no record"; else ok "a refused verify writes no record"; fi

# wraptool's verify accepts, but the signature the build made is still there.
bash "$subject" "$work/adhoc.aaxplugin" > "$work/out" 2>&1; rc=$?
expect "verify OK but an ad-hoc signature exits 1" 1 "$rc"
contains "the ad-hoc signature is named" "still reports the ad-hoc signature the build made"
absent "an ad-hoc bundle is not reported as signed" "signed  $work/adhoc.aaxplugin"

bash "$subject" "$work/unsigned.aaxplugin" > "$work/out" 2>&1; rc=$?
expect "verify OK but no signature at all exits 1" 1 "$rc"
contains "the missing signature is named" "reports no signature for it at all"
absent "an unsigned bundle is not reported as signed" "signed  $work/unsigned.aaxplugin"

# ---- the one case where the script is allowed to say "signed" --------------

: > "$calls"
PATH="$work/codesign-ok:$PATH" bash "$subject" "$plain" > "$work/out" 2>&1; rc=$?
expect "a signature codesign names exits 0" 0 "$rc"
contains "the authority is printed" "Developer ID Application: Stub (ABCDE12345)"
contains "the bundle is named as signed" "signed  $plain"
contains "the record is pointed at" "record  $plain_abs.signed.txt"
expect "signing and its record leave the bundle's own contents alone" "$plain_before" "$(tree_hash "$plain")"
contains_calls "the call carries the account" "--account stub-account"
contains_calls "the call carries the wrap configuration" "--wcguid stub-guid"
contains_calls "the call carries the identity to sign with" "--signid Developer ID Application: Stub (ABCDE12345)"
contains_calls "the call names the bundle as both input and output" "--in $plain --out $plain"
if grep -qx 'verify --verbose --in '"$plain" "$calls"; then
    ok "wraptool's own verify is asked about the same bundle"
else
    fail "wraptool's own verify is asked about the same bundle"
fi

# ---- the strict gate the run ends with --------------------------------------
# The build's check passes --allow-adhoc because the build leaves an ad-hoc
# signature; this run replaced it, so the wrapped bundle is asked without the
# flag. One the validator rejects is not reported as signed, whatever wraptool
# said; one whose category it cannot ask still signs, and says what was not read.
bad="$work/bad/VoxAtl.aaxplugin"
PATH="$work/codesign-ok:$PATH" bash "$subject" "$bad" > "$work/out" 2>&1; rc=$?
expect "a wrapped bundle the strict gate rejects exits 1" 1 "$rc"
contains "the validator's own line is shown" \
    "FAIL  CFBundleIconFile is VoxAtl but Contents/Resources/VoxAtl.icns is missing"
contains "the strict gate is named" "does not pass tools/aax_validate.py"
absent "a rejected bundle is not reported as signed" "signed  $bad"
if [ -e "$bad.signed.txt" ]; then fail "a rejected bundle writes no record"; else ok "a rejected bundle writes no record"; fi

nodefs="$work/nodefs/VoxAtl.aaxplugin"
PATH="$work/codesign-ok:$PATH" bash "$subject" "$nodefs" > "$work/out" 2>&1; rc=$?
expect "a wrapped bundle whose category cannot be asked exits 0" 0 "$rc"
contains "the unasked value is named" "the category was not checked: this run does not count as a pass"
contains "the signature is not overclaimed" \
    "the signature is the one Pro Tools loads; the rest of the gate could not be asked"

# ---- the record a signed bundle leaves beside it ---------------------------
# The next VoxAtl_AAX build replaces the PACE signature without a word, so what
# was signed has to be readable afterwards: which bundle, by which identity, for
# which wrap configuration, at what time. It sits beside the bundle and never in
# it, because a file inside a signed bundle is a change to what PACE signed.
record="$plain.signed.txt"
if [ -f "$record" ]; then ok "a signed bundle leaves a record beside it"
else fail "a signed bundle leaves a record beside it ($record is missing)"; fi
if find "$plain" -name '*signed*' | grep -q .
    then fail "the record is written beside the bundle, never inside it"
    else ok "the record is written beside the bundle, never inside it"
fi
record_has "the record holds the hash of the signed bundle" "sha256          $(tree_hash "$plain")"
record_has "the record names the signature wraptool was given" "signature       Developer ID Application: Stub (ABCDE12345)"
record_has "the record names the wrap configuration" "wrap guid       stub-guid"
record_has "the record names the tool that wrote it" \
    "signed by       tools/sign-aax.sh $(shasum -a 256 "$subject" | cut -c1-12)"
if grep -Eq '^signed          [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} UTC$' "$record"; then
    ok "the record carries the time in UTC"
else
    fail "the record carries the time in UTC (got: $(grep '^signed ' "$record" 2>/dev/null))"
fi

# A bundle path as tab completion writes it ends in a slash. The record still has
# to land beside the bundle, and the bundle has to be the one that was signed.
rm -f "$record"
PATH="$work/codesign-ok:$PATH" bash "$subject" "$plain/" > "$work/out" 2>&1; rc=$?
expect "a bundle path with a trailing slash still signs" 0 "$rc"
if [ -f "$record" ]; then ok "the trailing-slash run leaves the record beside the bundle"
else fail "the trailing-slash run leaves the record beside the bundle"; fi
expect "the trailing-slash run leaves the bundle itself alone" "$plain_before" "$(tree_hash "$plain")"

# The hash is what a later build cannot fake: a rebuilt bundle does not match it.
printf 'later\n' >> "$plain/Contents/MacOS/VoxAtl"
if [ "$(tree_hash "$plain")" = "$(sed -n 's/^sha256          //p' "$record")" ]; then
    fail "a bundle rebuilt after the record hashes to something else"
else
    ok "a bundle rebuilt after the record hashes to something else"
fi

# ---- the record ties a signature to the bundle the guard read --------------
# The signature is part of the bundle, so the signed bundle is not the bytes the
# guard read, and a record naming only the signed hash would let a release show
# that some bundle was signed. Both hashes have to be there, and the stub writes
# a file into the bundle here the way a real signature arrives.
signed="$work/rewritten/VoxAtl.aaxplugin"
mkdir -p "$work/rewritten/JuceLibraryCode/Release"
make_bundle "$signed"
printf 'JucePlugin_AAXCategory=8192;\n' > "$work/rewritten/JuceLibraryCode/Release/Defs.txt"
codesign --force --sign - "$signed" >/dev/null 2>&1
recorded "the validator records the bundle a signature will change" "$signed"
validated_hash="$(sed -n 's/^sha256  *//p' "$signed.validated.txt" | head -1)"
PATH="$work/codesign-ok:$PATH" STUB_WRAP=rewrite bash "$subject" "$signed" > "$work/out" 2>&1; rc=$?
expect "a signature that changes the bundle still exits 0" 0 "$rc"
record="$signed.signed.txt"
record_has "the record names the hash the guard validated" "guard sha256     $validated_hash"
record_has "and the hash the bundle has with the signature in it" "sha256          $(tree_hash "$signed")"
if [ -n "$validated_hash" ] && [ "$validated_hash" != "$(tree_hash "$signed")" ]; then
    ok "the signature changed the bundle, so the two hashes differ"
else
    fail "the signature changed the bundle, so the two hashes differ (validated '$validated_hash')"
fi

printf '\nsign-aax  %d checks, %d failures' "$checks" "$failures"
[ "$skips" -eq 0 ] || printf ', %d skipped' "$skips"
printf '\n'
[ "$failures" -eq 0 ]
