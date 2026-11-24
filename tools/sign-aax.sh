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
# The bundle is signed in place and then checked three times: by wraptool's own
# verify; by codesign, which has to name the Developer ID the signature asked
# for; and by tools/aax_validate.py without --allow-adhoc, so the wrapped bundle
# is held to the same gate the build runs with that flag. Anything missing ends
# the run before wraptool starts; a signature that does not arrive, or a bundle
# the strict gate rejects, ends it after with a line saying which did not happen.
# Nothing here reports a signature it did not see.
#
# A bundle is signed only when the build guard has read it. The guard runs
# tools/aax_validate.py --record, which writes the hash it passed beside the
# bundle as <bundle>.validated.txt, and this run refuses a bundle with no such
# record or one that no longer hashes to it: without that tie a bundle rebuilt —
# or already carrying an older signature — since the guard ran would be signed
# here, and no step anywhere would notice nothing had checked it.
#
# What was signed is written beside the bundle as <bundle>.signed.txt: the hash
# the guard read and this run signed, the bundle's hash as it now stands, the
# identity wraptool was given, the wrap configuration, the time and the script
# that wrote it. Both hashes are there because a signature is part of the
# bundle: the second cannot be the first, so a record naming only one would show
# that a bundle was signed without showing it was the bundle a guard had passed.
# The record is written beside the bundle and never inside it, because a file
# added to a signed bundle is a change to what PACE signed. The next VoxAtl_AAX
# build replaces the bundle, and with it this PACE signature, without saying so;
# the record is what a release can show, and its hash is what says whether the
# bundle beside it is still the one that was signed.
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

root="$(cd "$(dirname "${BASH_SOURCE[0]}")"/.. && pwd)"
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
# The bundle this run signs has to be the one the build guard read. The guard
# runs tools/aax_validate.py --record, which writes the hash it passed beside the
# bundle, and nothing else ties a PACE signature to a bundle that was checked: a
# bundle rebuilt between the two, or already carrying an older signature, would
# be signed here with no step saying it had not been read. The hash on both sides
# is tools/tree_hash.sh's, so the record and this check cannot disagree about what
# was read.
[ -f "$root/tools/tree_hash.sh" ] \
    || refuse "tools/tree_hash.sh is missing, and it is what says whether this bundle is the one the guard validated"
. "$root/tools/tree_hash.sh"
# Resolved from the bundle's directory and name rather than from the argument: a
# path that ends in a slash would otherwise point the record at "<bundle>/.txt",
# a file added to the bundle PACE is about to sign.
bundle_dir="$(cd "$(dirname "$bundle")" && pwd)"
bundle_name="$(basename "$bundle")"
bundle_path="$bundle_dir/$bundle_name"
passed="$bundle_path.validated.txt"
[ -f "$passed" ] \
    || refuse "no $bundle_name.validated.txt beside $bundle: tools/aax_validate.py --record writes it for a bundle that passed, and only a bundle the build guard read is signed — build it again (VoxAtl_AAX runs the guard), or record a copy with tools/aax_validate.py --record --allow-adhoc"
validated_hash="$(sed -n 's/^sha256  *//p' "$passed" | head -1)"
[ -n "$validated_hash" ] \
    || refuse "$passed names no sha256: it is not the record tools/aax_validate.py writes, so nothing says which bundle was validated"
read_hash="$(tree_hash "$bundle_path")"
[ "$validated_hash" = "$read_hash" ] \
    || refuse "$bundle is not the bundle the guard validated: $passed names $validated_hash and it hashes to $read_hash, so it was rebuilt or signed after it was read"
# The last check this run makes is tools/aax_validate.py's, so a machine that
# cannot run it would sign a bundle and only then find out the gate never ran.
command -v python3 >/dev/null 2>&1 \
    || refuse "python3 is not on PATH, and tools/aax_validate.py is the strict gate this run ends with"
[ -f "$root/tools/aax_validate.py" ] \
    || refuse "tools/aax_validate.py is missing, and it is the strict gate this run ends with"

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

# Pro Tools reads the signature last, and the bundle that just got one is asked
# the same question the build asks — without --allow-adhoc, because the ad-hoc
# signature that flag excuses is the one this run replaced. Exit 2 is not a
# failure: it is a value the validator could not ask (a bundle copied out of its
# build tree has no defines to read the category from), and it is said here
# rather than counted as a pass.
strict_status=0
strict_out="$(python3 "$root/tools/aax_validate.py" "$bundle" 2>&1)" || strict_status=$?
case "$strict_status" in
    0)
        printf '  %s\n' "$(printf '%s\n' "$strict_out" | tail -1)" ;;
    2)
        printf '  %s\n' "$(printf '%s\n' "$strict_out" | grep 'does not count as a pass' | tail -1 || true)"
        printf '  the signature is the one Pro Tools loads; the rest of the gate could not be asked\n' ;;
    *)
        printf '%s\n' "$strict_out" | grep '^FAIL' | sed 's/^/  /' || true
        failed "the wrapped bundle does not pass tools/aax_validate.py, so Pro Tools would not load it whatever the signature says" ;;
esac

# ---- the record ------------------------------------------------------------
# The signature is in the bundle and nowhere else, and the next VoxAtl_AAX build
# puts the ad-hoc one back without a word. So what was signed is written beside
# it, in the shape the build records use: the hash the guard read, the bundle's
# hash as it now stands, the identity wraptool was given, the wrap configuration
# by GUID, the time and the script that wrote it. The pair of hashes is the
# point — the signature is part of the bundle, so the signed hash cannot be the
# read one, and a record naming only the second says a bundle was signed without
# saying it was a bundle a guard had read. The two keys are `guard sha256` and
# `sha256` rather than one word twice, because the guard's own .validated.txt
# already gives `validated` to the time it ran: a reader taking the first
# `validated` line of both files would get a clock and call it a hash.
# Both stay useful afterwards:
# a bundle rebuilt since hashes to something else, so a record beside it either
# names the signature it carries or does not match it. The signed hash is taken
# here rather than reused from the guard's record above, because the signature
# wraptool just wrote makes it a different one.
record="$bundle_path.signed.txt"
bundle_hash="$(tree_hash "$bundle_path")"
# The commit line the guard's record carries, as it stands: a release compares it
# with the image's, so respelling it here would be a second way to say one thing.
# A guard record from before that line existed carries none, and then neither does
# this one — tools/same_source.sh refuses it as predating the source state, rather
# than this record inventing a sentence for a field a reader would take as a hash.
source_line="$(sed -n '/^commit  /p' "$passed" | head -1)"
signed_at="$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
signer_tool="$(shasum -a 256 "$root/tools/sign-aax.sh" | cut -c1-12)"
tmp="${record}.tmp.$$"
{
    printf '%s, signed for Pro Tools\n\n' "$bundle_name"
    printf 'sha256          %s\n' "$bundle_hash"
    printf 'guard sha256     %s\n' "$validated_hash"
    # The source state the guard's record named, carried through so the signed
    # bundle can still be compared with an image built from the same commit.
    [ -z "$source_line" ] || printf '%s\n' "$source_line"
    printf 'signature       %s\n' "$authority"
    printf 'wrap guid       %s\n' "$PACE_WCGUID"
    printf 'signed          %s\n' "$signed_at"
    printf 'signed by       tools/sign-aax.sh %s\n' "$signer_tool"
    printf '\n# guard sha256 is the bundle the guard read and this signature was\n'
    printf '# made on; sha256 is the signed bundle. A bundle that no longer hashes\n'
    printf '# to that is not the one this record was written for.\n'
} > "$tmp" 2>/dev/null && mv "$tmp" "$record" 2>/dev/null || {
    rm -f "$tmp"
    failed "the bundle is signed, but its record could not be written at $record: without it nothing says which bundle carries this signature"
}

printf '\nsigned  %s\n' "$bundle"
printf '        %s\n' "$authority"
printf 'record  %s\n' "$record"
printf 'Pro Tools reads it from /Library/Application Support/Avid/Audio/Plug-Ins.\n'
printf 'The next VoxAtl_AAX build replaces this signature with the ad-hoc one.\n'
