#!/usr/bin/env bash
# Sign a built AAX bundle with PACE's wraptool, the signature Pro Tools loads.
#
#   bash tools/sign-aax.sh [<VoxAtl.aaxplugin>]
#
# The build leaves the AAX bundle ad-hoc signed, like the AU and VST3, and Pro
# Tools opens only a bundle that carries a PACE signature as well. Making one
# takes PACE's Eden tools, which Avid's developer programme hands out with the
# AAX SDK, and an iLok account that owns the wrap configuration PACE Central
# keeps for this plug-in. None of that belongs in this repository, so every piece
# is named here rather than assumed:
#
#   PACE_ACCOUNT     the iLok account that owns the wrap configuration
#   PACE_PASSWORD    that account's password; wraptool needs it to sign
#   PACE_WCGUID      the wrap configuration's GUID, from PACE Central
#   PACE_SIGNID      the identity to sign with, e.g.
#                    "Developer ID Application: Name (TEAMID)"
#   WRAPTOOL         wraptool itself, if it is not where PACE's tools put it
#   WRAPTOOL_FLAGS   optional extra arguments, e.g. "--dsig1-compat off"
#
# The bundle is signed in place and then checked twice: by wraptool's own verify,
# and by codesign, which has to name the Developer ID the signature asked for —
# the ad-hoc one the build made is not a signature Pro Tools loads. Anything
# missing ends the run before wraptool starts; a signature that does not arrive
# ends it after, with a line saying which of the two did not happen. Nothing here
# reports a signature it did not see.
#
# A cloud iLok needs `iloktool cloud --open --account <account> --password
# <password>` before this and `iloktool cloud --close` after it; a plugged-in
# iLok does not. Pro Tools reads the bundle from
# /Library/Application Support/Avid/Audio/Plug-Ins.
#
# Usage: bash tools/sign-aax.sh [<bundle>]   (exit 0 = signed and verified,
#                                            1 = signing or verification failed,
#                                            2 = nothing was attempted)
set -euo pipefail

def_bundle="native/build/VoxAtl_artefacts/Release/AAX/VoxAtl.aaxplugin"
case "${1:-}" in
    # The usage is the header above, printed from the file so the two cannot
    # drift apart: every comment line after the shebang, up to the first that is
    # not one.
    -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
esac

bundle="${1:-$def_bundle}"

refuse() { printf 'error: %s\n' "$1" >&2; exit 2; }
failed() { printf 'FAIL  %s\n' "$1" >&2; exit 1; }

[ -d "$bundle" ] || refuse "no AAX bundle at $bundle: build it with -DVOXATL_BUILD_AAX=ON (Pro Tools (AAX), native/README.md)"
[ -f "$bundle/Contents/MacOS/VoxAtl" ] \
    || refuse "$bundle is not the bundle this build makes: no Contents/MacOS/VoxAtl inside"

# PACE's tools install wraptool under a version-named folder, so the path is
# looked for as well as PATH, and WRAPTOOL overrides both.
wraptool="${WRAPTOOL:-}"
if [ -z "$wraptool" ]; then
    for candidate in "/Applications/PACEAntiPiracy/Eden/Fusion/Current/bin/wraptool" \
                     "$(command -v wraptool 2>/dev/null || true)"; do
        if [ -n "$candidate" ] && [ -x "$candidate" ]; then
            wraptool="$candidate"
            break
        fi
    done
fi
[ -n "$wraptool" ] \
    || refuse "wraptool is not on this Mac: PACE's Eden tools carry it (Avid's developer programme ships them with the AAX SDK), and WRAPTOOL=<path> points at a copy somewhere else"

missing=()
for name in PACE_ACCOUNT PACE_PASSWORD PACE_WCGUID PACE_SIGNID; do
    [ -n "${!name:-}" ] || missing+=("$name")
done
if [ "${#missing[@]}" -gt 0 ]; then
    refuse "not signing: ${missing[*]} unset — wraptool signs against the iLok account that owns the wrap configuration, its password, the configuration's GUID and the Developer ID identity"
fi

printf 'signing %s\n' "$bundle"
# WRAPTOOL_FLAGS is split on purpose: its words are wraptool's arguments, and
# quoting the variable whole would pass one argument no flag recognises.
if ! "$wraptool" sign --verbose --account "$PACE_ACCOUNT" --password "$PACE_PASSWORD" \
        --wcguid "$PACE_WCGUID" --signid "$PACE_SIGNID" ${WRAPTOOL_FLAGS:-} \
        --in "$bundle" --out "$bundle"; then
    failed "wraptool could not sign $bundle (its own output is above): the bundle is whatever that left behind, and rebuild it before trying again"
fi

if ! "$wraptool" verify --verbose --in "$bundle"; then
    failed "wraptool verify rejected $bundle: Pro Tools would not load it, whatever the signing run said"
fi

details="$(codesign -dv "$bundle" 2>&1 || true)"
case "$details" in
    *"Signature=adhoc"*)
        failed "wraptool verify accepted $bundle, but codesign still reports the ad-hoc signature the build made: this run does not call that signed" ;;
    *"not signed at all"*|"")
        failed "wraptool verify accepted $bundle, but codesign reports no signature for it at all: this run does not call that signed" ;;
esac
authority="$(printf '%s\n' "$details" | sed -n 's/^Authority=//p' | head -1)"
[ -n "$authority" ] \
    || failed "wraptool verify accepted $bundle, but codesign names no signing authority for it: this run does not call that signed"

printf '\nsigned  %s\n' "$bundle"
printf '        %s\n' "$authority"
printf 'Pro Tools reads it from /Library/Application Support/Avid/Audio/Plug-Ins.\n'
printf 'The next VoxAtl_AAX build replaces this signature with the ad-hoc one.\n'
