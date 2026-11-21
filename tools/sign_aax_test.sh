#!/usr/bin/env bash
# Drives tools/sign-aax.sh through the refusals it exists for: no bundle, a
# bundle that is not this build's, no wraptool, missing variables, wraptool
# refusing to sign, wraptool's own verify refusing, and a verify that succeeds
# while codesign still reports the ad-hoc signature or none at all. Each case is
# run against a throwaway AAX bundle and a stub wraptool; the last case also
# stubs codesign, because a real Developer ID signature cannot be made on a build
# machine that has no certificate, and requires the script to report the
# signature it was shown.
#
# What the stub cannot prove is that PACE's wraptool signs anything — that needs
# the iLok account and the wrap configuration the script itself documents. What
# it proves is the part that runs before and after: that a missing piece ends the
# run as "nothing attempted", that a refused sign or verify ends it as a failure
# naming which one, and that a signature the bundle does not carry is never
# reported as one. The calls the stub receives are logged, so the arguments the
# script passes — account, GUID, identity, in and out paths — are checked too.
#
# Usage: bash tools/sign_aax_test.sh        (exit 0 = every check passed)
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
subject="$root/tools/sign-aax.sh"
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

make_bundle() { # make_bundle <bundle>
    mkdir -p "$1/Contents/MacOS"
    printf '#!/bin/sh\nexit 0\n' > "$1/Contents/MacOS/VoxAtl"
    chmod +x "$1/Contents/MacOS/VoxAtl"
    # enough of a bundle for codesign to recognise one and report on its seal
    cat > "$1/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.voxatl.sign-aax-test</string>
<key>CFBundleExecutable</key><string>VoxAtl</string>
<key>CFBundlePackageType</key><string>AAXC</string>
</dict></plist>
PLIST
}
make_bundle "$work/plain.aaxplugin"      # unsigned
make_bundle "$work/adhoc.aaxplugin"      # signed the way the build signs
make_bundle "$work/unsigned.aaxplugin"   # no signature at all
mkdir -p "$work/not-ours.aaxplugin/Contents"   # the right name, no binary
codesign --force --sign - "$work/adhoc.aaxplugin" >/dev/null 2>&1

export PACE_ACCOUNT=stub-account
export PACE_PASSWORD=stub-password
export PACE_WCGUID=stub-guid
export PACE_SIGNID="Developer ID Application: Stub (ABCDE12345)"
export WRAPTOOL="$work/wraptool"
export STUB_CALLS="$calls"
plain="$work/plain.aaxplugin"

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

# ---- what wraptool and codesign say ----------------------------------------

(STUB_WRAP=fail-sign bash "$subject" "$plain" > "$work/out" 2>&1); rc=$?
expect "a refused sign exits 1" 1 "$rc"
contains "a refused sign is reported as one" "wraptool could not sign"
absent "a refused sign is not reported as signed" "signed  $plain"

(STUB_WRAP=fail-verify bash "$subject" "$plain" > "$work/out" 2>&1); rc=$?
expect "a refused wraptool verify exits 1" 1 "$rc"
contains "a refused verify names Pro Tools" "Pro Tools would not load it"
absent "a refused verify is not reported as signed" "signed  $plain"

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
contains_calls "the call carries the account" "--account stub-account"
contains_calls "the call carries the wrap configuration" "--wcguid stub-guid"
contains_calls "the call carries the identity to sign with" "--signid Developer ID Application: Stub (ABCDE12345)"
contains_calls "the call names the bundle as both input and output" "--in $plain --out $plain"
if grep -qx 'verify --verbose --in '"$plain" "$calls"; then
    ok "wraptool's own verify is asked about the same bundle"
else
    fail "wraptool's own verify is asked about the same bundle"
fi

printf '\nsign-aax  %d checks, %d failures' "$checks" "$failures"
[ "$skips" -eq 0 ] || printf ', %d skipped' "$skips"
printf '\n'
[ "$failures" -eq 0 ]
