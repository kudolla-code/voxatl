#!/usr/bin/env bash
# Verify a finished image against the record it carries.
#
#   bash tools/verify-image.sh dist/VoxAtl.dmg
#
# Mounts the image read-only and checks what a person opening it relies on: the
# app, both plug-in folders, the installer and the record are there and readable;
# the app and every bundle verify; the architecture and minimum-version claims in
# the record match the Mach-O headers; Editor-SHA.txt is the hash the record
# names; the volume's CHECKS.txt is the app's own sealed BUILD-RECORD.txt; and the
# image's signature matches the record's signature line. Nothing is written to the
# image or to this Mac's plug-in folders.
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

for tool in hdiutil codesign lipo vtool cmp; do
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

# ---- what the record claims about the machines it opens on ------------------

record="$vol/CHECKS.txt"
claim="$(sed -n 's/^  plug-ins macOS \([0-9.]*\)+, \(.*\), both bundles$/\1 \2/p' "$record" | head -1)"
claimed_minos="${claim%% *}"
claimed_archs="${claim#* }"
# 12.0.0 and 12.0 are the same claim, and 12 is what the headers print.
claimed_rule="$(printf '%s' "$claimed_minos" | sed -E 's/(\.0)+$//')"
if [ -n "$claim" ]; then
    ok "the record claims macOS $claimed_minos+, $claimed_archs"
else
    fail "the record states no 'plug-ins macOS X+, Y, both bundles' line"
fi

for name in VoxAtl.component VoxAtl.vst3; do
    binary="$vol/Plug-Ins/$name/Contents/MacOS/VoxAtl"
    if [ ! -f "$binary" ]; then
        fail "$name carries no binary to read its headers"
        continue
    fi
    archs="$(lipo -archs "$binary" 2>/dev/null || true)"
    if [ "$archs" = "$claimed_archs" ]; then
        ok "$name carries $archs"
    else
        fail "$name carries '${archs}', the record says '$claimed_archs'"
    fi
    # vtool reads every slice of a fat binary in one call, so slices that disagree
    # come out as two versions here rather than being missed by reading the ones
    # the record happens to name.
    mins="$(vtool -show-build "$binary" 2>/dev/null \
            | awk '$1 == "minos" { print $2 }' \
            | sed -E 's/(\.0)+$//' | LC_ALL=C sort -u | paste -sd' ' - || true)"
    if [ "$mins" = "$claimed_rule" ]; then
        ok "$name needs macOS $claimed_minos on every slice"
    else
        fail "$name needs macOS ${mins:-nothing}, the record says $claimed_minos"
    fi
done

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
        esac ;;
    "")
        fail "the record states no signature" ;;
    *)
        fail "the record's signature line is not one this script knows: $record_sig" ;;
esac

printf '\nverify  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
