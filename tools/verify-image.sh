#!/usr/bin/env bash
# Verify a finished image against the record it carries.
#
#   bash tools/verify-image.sh dist/VoxAtl.dmg
#
# Mounts the image read-only and checks what a person opening it relies on: the
# app, both plug-in folders, the installer and the record are there and readable;
# the app and every bundle verify; the architecture and minimum-version claims in
# the record match the Mach-O headers, for both universal bundles and for the
# Intel 10.11 payload when the image carries it; Editor-SHA.txt is the hash the
# record names; the volume's CHECKS.txt is the app's own sealed BUILD-RECORD.txt;
# and the image's signature matches the record's signature line. The image, the app
# and every bundle must also carry one TeamIdentifier, or none: a bundle signed by
# a different Developer ID still verifies on its own. When the record claims a
# Developer ID, Gatekeeper is asked about the image and each bundle as well, since
# an intact seal is not the same as a file this Mac would open. Every expectation
# is read from the record — nothing here names an architecture or a macOS version.
# Nothing is written to the image or to this Mac's plug-in folders.
#
# Usage: bash tools/verify-image.sh <image.dmg>   (exit 0 = every check passed)
set -euo pipefail

image="${1:-}"
if [ -z "$image" ]; then
    printf 'usage: verify-image.sh <image.dmg>\n' >&2
    exit 2
fi
if [ ! -f "$image" ]; then
    printf 'error: %s is not a file\n' "$image" >&2
    exit 1
fi

for tool in hdiutil codesign lipo vtool cmp spctl; do
    command -v "$tool" >/dev/null 2>&1 \
        || { printf 'error: %s is needed but is not on PATH\n' "$tool" >&2; exit 1; }
done

checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }

# The mount is disposable, so the trap detaches whatever happened — including a
# refused attach — rather than tracking whether it succeeded. A signal does not
# run the EXIT trap by itself, so INT and TERM are turned into an exit.
vol="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-verify.XXXXXX")"
trap 'hdiutil detach "$vol" -force >/dev/null 2>&1 || true; rmdir "$vol" 2>/dev/null || true' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$vol" "$image" >/dev/null \
    || { printf 'error: could not mount %s\n' "$image" >&2; exit 1; }

present() { # present <path> <what>
    if [ -e "$1" ] && [ -r "$1" ]; then
        ok "$2 is present and readable"
    else
        fail "$2 is missing or unreadable ($1)"
    fi
}

verifies() { # verifies <bundle> <what>
    if codesign --verify --deep --strict "$1" >/dev/null 2>&1; then
        ok "$2 verifies"
    else
        fail "$2 does not verify"
    fi
}

# gate <path> <what> [spctl arguments]
# Gatekeeper's verdict, which is not the same question as codesign --verify: a
# seal can be intact while the certificate behind it is revoked, or the bundle is
# one this Mac would refuse to open. Only the record's Developer ID claim can
# justify asking, so this is called from there and nowhere else.
gate() {
    local path="$1" what="$2" verdict detail
    shift 2
    if verdict="$(spctl --assess --verbose "$@" "$path" 2>&1)"; then
        ok "Gatekeeper accepts $what"
    else
        detail="$(printf '%s\n' "$verdict" | grep -E '^(source|origin)=' | paste -sd' ' - || true)"
        fail "Gatekeeper rejects $what${detail:+ ($detail)}"
    fi
}

# team <path>: the TeamIdentifier codesign reports, without a trailing newline or
# the words "not set". An ad-hoc signature has no team, and neither has an
# unsigned file, so both come back empty.
team() {
    local line
    # An unsigned image makes codesign -dv fail, and pipefail would take that as
    # this function's answer; the failure is the answer the callers want (no team).
    line="$(codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p' || true)"
    [ "$line" = "not set" ] && line=""
    printf '%s' "$line"
}

# ---- what has to be there ---------------------------------------------------

present "$vol/VoxAtl.app" "the app"
present "$vol/Plug-Ins/VoxAtl.component" "Plug-Ins/VoxAtl.component"
present "$vol/Plug-Ins/VoxAtl.vst3" "Plug-Ins/VoxAtl.vst3"
present "$vol/Install Plug-Ins.command" "Install Plug-Ins.command"
present "$vol/CHECKS.txt" "CHECKS.txt"

# ---- signatures -------------------------------------------------------------

verifies "$vol/VoxAtl.app" "the app"
verifies "$vol/Plug-Ins/VoxAtl.component" "the AU"
verifies "$vol/Plug-Ins/VoxAtl.vst3" "the VST3"
# The Intel payload is optional: its folder is there only on a run that built
# dist/legacy, and every bundle in it still has to verify when it is.
if [ -d "$vol/Plug-Ins-10.11" ]; then
    for bundle in "$vol/Plug-Ins-10.11"/*; do
        [ -d "$bundle" ] || continue
        verifies "$bundle" "the 10.11 $(basename "$bundle")"
    done
fi

# ---- one identity across the image -----------------------------------------

# The image, the app and every plug-in: one team or none. Each bundle passes
# codesign --verify on its own even when it was signed with a different Developer
# ID, so without this an image can vouch for two identities at once, and a host
# would load a bundle from a team nothing else in the image belongs to.
signed_paths=("$vol/VoxAtl.app" "$vol/Plug-Ins/VoxAtl.component" "$vol/Plug-Ins/VoxAtl.vst3")
if [ -d "$vol/Plug-Ins-10.11" ]; then
    for bundle in "$vol/Plug-Ins-10.11"/*; do
        [ -d "$bundle" ] || continue
        signed_paths+=("$bundle")
    done
fi
image_team="$(team "$image")"
for path in "${signed_paths[@]}"; do
    what="${path#"$vol"/}"
    path_team="$(team "$path")"
    if [ "$path_team" = "$image_team" ]; then
        ok "$what carries the same team as the image (${path_team:-none})"
    else
        fail "$what is signed by team '${path_team:-none}', the image by '${image_team:-none}'"
    fi
done

# ---- what the record claims about the machines it opens on ------------------

record="$vol/CHECKS.txt"

# headers <bundle> <archs the record claims> <minimum it claims>
# Only the Mach-O headers are read, and what they must say comes from the record;
# what they are reported against is the bundle's path in the image.
headers() {
    local bundle="$1" want_archs="$2" want_min="$3"
    local what="${bundle#"$vol"/}" binary="$bundle/Contents/MacOS/VoxAtl" archs mins want_rule
    # 12.0.0 and 12.0 are the same claim, and 12 is what the headers print.
    want_rule="$(printf '%s' "$want_min" | sed -E 's/(\.0)+$//')"
    if [ ! -f "$binary" ]; then
        fail "$what carries no binary to read its headers"
        return 0
    fi
    archs="$(lipo -archs "$binary" 2>/dev/null || true)"
    if [ "$archs" = "$want_archs" ]; then
        ok "$what carries $archs"
    else
        fail "$what carries '${archs}', the record says '$want_archs'"
    fi
    # vtool reads every slice in one call, and names the floor "minos" under
    # LC_BUILD_VERSION and "version" under the older LC_VERSION_MIN_MACOSX, which
    # is what a 10.11 deployment target still writes.
    mins="$(vtool -show-build "$binary" 2>/dev/null \
            | awk '$1 == "minos" { print $2 } /LC_VERSION_MIN_MACOSX/ { legacy = 1; next } legacy && $1 == "version" { print $2; legacy = 0 }' \
            | sed -E 's/(\.0)+$//' | LC_ALL=C sort -u | paste -sd' ' - || true)"
    if [ "$mins" = "$want_rule" ]; then
        ok "$what needs macOS $want_min on every slice"
    else
        fail "$what needs macOS ${mins:-nothing}, the record says $want_min"
    fi
}

# Each folder is held to the line the record writes for it and to nothing else,
# since that line is the only place a floor or an architecture is named: a payload
# with no line is an unchecked payload, not one that passes quietly.
payload() { # payload <folder> <how the record's line starts>
    local folder="$1" start="$2" line minos archs name pattern
    # The dot is made literal, so 10.11 selects its own line and not 10x11.
    pattern="${start//\./\\.}"
    line="$(sed -n "s/^  $pattern macOS \([0-9.]*\)+, \(.*\), both bundles$/\1 \2/p" \
            "$record" | head -1)"
    if [ -z "$line" ]; then
        fail "the record states no '$start macOS X+, Y, both bundles' line"
        return 0
    fi
    minos="${line%% *}"
    archs="${line#* }"
    ok "the record claims macOS $minos+, $archs for $folder"
    for name in VoxAtl.component VoxAtl.vst3; do
        headers "$vol/$folder/$name" "$archs" "$minos"
    done
}

payload Plug-Ins "plug-ins"
# The Intel payload is optional: its folder is there only on a run that built
# dist/legacy, and then its own line has to be too.
if [ -d "$vol/Plug-Ins-10.11" ]; then
    payload Plug-Ins-10.11 "plug-ins 10.11"
fi

# ---- the editor hash the app and its plug-ins share ------------------------

editor="$vol/VoxAtl.app/Contents/Resources/Editor-SHA.txt"
if [ -f "$editor" ] && [ -r "$editor" ]; then
    sha="$(head -1 "$editor" | tr -d '[:space:]')"
    if [ "${#sha}" -eq 64 ] && [ -z "${sha//[0-9a-f]/}" ]; then
        ok "Editor-SHA.txt is a 64-character hash"
    else
        fail "Editor-SHA.txt is not a 64-character hex hash (${#sha} characters)"
    fi
    prefix="$(sed -n 's/.*(\([0-9a-f]\{12\}\)\.\.\.).*/\1/p' "$record" | head -1)"
    if [ -z "$prefix" ]; then
        fail "the record names no editor hash to compare with"
    else
        case "$sha" in
            "$prefix"*) ok "Editor-SHA.txt starts with the record's $prefix" ;;
            *) fail "Editor-SHA.txt is $sha, the record names $prefix..." ;;
        esac
    fi
else
    fail "the app carries no readable Editor-SHA.txt"
fi

# ---- the record in the volume is the one sealed inside the app -------------

app_record="$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
if [ -f "$app_record" ]; then
    if cmp -s "$record" "$app_record"; then
        ok "CHECKS.txt is byte-identical to the app's BUILD-RECORD.txt"
    else
        fail "CHECKS.txt and the app's BUILD-RECORD.txt differ"
    fi
else
    fail "the app carries no BUILD-RECORD.txt to compare with"
fi

# ---- the image's signature is the one the record names ---------------------

record_sig="$(sed -n 's/^signature  *//p' "$record" | head -1)"
image_sig="$(codesign -dv "$image" 2>&1 || true)"
case "$record_sig" in
    ad-hoc*)
        case "$image_sig" in
            *"not signed at all"*|*"Signature=adhoc"*)
                ok "the record says ad-hoc and the image is not Developer ID signed" ;;
            *)
                fail "the record says ad-hoc but the image is signed" ;;
        esac ;;
    Developer\ ID\ *)
        want="${record_sig#Developer ID }"
        case "$image_sig" in
            *"$want"*) ok "the image is signed by $want" ;;
            *) fail "the image is not signed by $want" ;;
        esac
        # A Developer ID is a claim about Gatekeeper, and the seal checks above do
        # not ask it: a certificate that has been revoked, or a bundle this Mac
        # would refuse to open, still verifies. So the claim is put to Gatekeeper
        # itself — the image as a downloaded disk image, each bundle as a host
        # would see it — and a rejection is a failure here like any other.
        gate "$image" "the image as a downloaded disk image" \
            --type open --context context:primary-signature
        for path in "${signed_paths[@]}"; do
            gate "$path" "${path#"$vol"/}"
        done ;;
    "")
        fail "the record states no signature" ;;
    *)
        fail "the record's signature line is not one this script knows: $record_sig" ;;
esac

printf '\nverify  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
