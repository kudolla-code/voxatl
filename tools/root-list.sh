#!/bin/bash
# The image's volume root, as one list — sourced, not run.
#
#   . "$root/tools/root-list.sh"
#   root_allowlist tools/verify-image.sh root_expected    # the names it allows
#   stage_root_check dist/stage CHECKS.txt tools/verify-image.sh
#
# tools/verify-image.sh refuses an entry in the volume's root that its
# root_expected list does not hold, and it can only refuse what that list holds:
# a name build-dmg.sh stages that the list lacks is an image refused at the end of
# a twenty-minute run, and a name the list keeps that the build has stopped
# staging is an entry a stray could ride in under, refused by nothing. Neither
# file alone can see the disagreement, so the list is read out of the verifier —
# the one place it lives — and the stage is held to it before the image is made.
# tools/clean_install_test.sh reads the same list through root_allowlist, so the
# image's root is checked from three directions against one array, and
# tools/root_list_test.sh drives stage_root_check on fixture stages.
#
# The two entries that are not a straight name match. CHECKS.txt is the verifier's
# name for the record, and a --no-checks run writes CHECKS-NOT-RUN.txt into the
# stage instead: the caller passes the name this run wrote, and that name is the
# allowed one. Plug-Ins-10.11 is allowed when the stage holds it, the way the
# verifier appends it only when the volume has it, and required never — a run
# that could not load the 10.11 pair takes it back out.

root_allowlist() { # root_allowlist <verify-image.sh> <array name>: the quoted names
    sed -n "/^$2=(/,/)/p" "$1" | grep -o '"[^"]*"' | tr -d '"'
}

stage_root_check() { # stage_root_check <stage> <record name> <verify-image.sh>
    # Prints one line per name the two disagree about and returns 1; prints nothing
    # and returns 0 when the stage holds exactly what the verifier allows. The
    # stage's own path is in each sentence, so a fixture reads as itself.
    local stage="$1" record="$2" verifier="$3" allowed name found want rc=0
    [ -d "$stage" ] || { printf 'the stage %s is not there\n' "$stage"; return 1; }
    allowed="$(root_allowlist "$verifier" root_expected)"
    case "$allowed" in
        '') printf 'no root_expected names could be read from %s\n' "$verifier"
            return 1 ;;
    esac
    want=""
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        [ "$name" = CHECKS.txt ] && continue
        want="$want$name"$'\n'
    done <<< "$allowed"
    want="${want}${record}"$'\n'
    [ -d "$stage/Plug-Ins-10.11" ] && want="${want}Plug-Ins-10.11"$'\n'
    found="$(ls -A "$stage" 2>/dev/null | LC_ALL=C sort)"
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        printf '%s\n' "$found" | grep -qxF "$name" \
            || { printf '%s lists %s, and %s does not stage it\n' \
                     "$verifier" "$name" "$stage"; rc=1; }
    done < <(printf '%s' "$want" | LC_ALL=C sort | sed '/^$/d')
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        printf '%s' "$want" | grep -qxF "$name" \
            || { printf '%s holds %s, which %s does not allow\n' \
                     "$stage" "$name" "$verifier"; rc=1; }
    done <<< "$found"
    return "$rc"
}
