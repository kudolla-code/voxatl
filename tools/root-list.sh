#!/bin/bash
# The image's volume root, as one list — sourced, not run.
#
#   . "$root/tools/root-list.sh"
#   root_allowlist tools/verify-image.sh root_expected   # the names, or a refusal
#   root_allowed_for tools/verify-image.sh dist/stage    # …and what a tree may hold
#   stage_root_check dist/stage CHECKS.txt tools/verify-image.sh
#   stage_root_check dist/stage CHECKS.txt tools/verify-image.sh pending
#
# tools/verify-image.sh refuses an entry in the volume's root that its
# root_expected list does not hold, and it can only refuse what that list holds:
# a name build-dmg.sh stages that the list lacks is an image refused at the end of
# a twenty-minute run, and a name the list keeps that the build has stopped
# staging is an entry a stray could ride in under, refused by nothing. Neither
# file alone can see the disagreement, so the list is read out of the verifier —
# the one place it lives — and the stage is held to it before the image is made.
# tools/clean_install_test.sh reads the same list through these functions, so the
# image's root is answered from three directions by one array, and
# tools/root_list_test.sh drives them on fixture stages.
#
# The verifier ships alone — it is the file a reader of an image runs, and it
# sources nothing — so the one entry it makes conditional it makes itself.
# Plug-Ins-10.11 is allowed for a directory that holds it and required never,
# because only a run that could load the Intel pair stages it. root_allowed_for is
# that decision, once, for both readers, and tools/root_list_test.sh reads the
# verifier's own append line and holds the two together.

# The names in the array, one per line, or a message and status 1 when they could
# not be read. An empty answer is not "no names": a caller that took it for a list
# would require nothing and allow nothing, and both of those pass or fail the
# wrong things. So the parse refuses rather than shrugs.
root_allowlist() { # root_allowlist <verify-image.sh> <array name>
    local file="$1" array="$2" names
    # Comments go before the range, not after it: a note beside the array that
    # quotes a name is prose and not an entry, and a note that happens to end in a
    # bracket would otherwise close the assignment on the line it sits on and lose
    # everything after it. The range then ends only at the line whose ) ends it, so
    # an element holding one cannot end it early either.
    names="$(sed 's/#.*//' "$file" \
        | sed -n "/^$array=(/,/)[[:space:]]*$/p" \
        | grep -o '"[^"]*"' | tr -d '"' || true)"
    [ -n "$names" ] \
        || { printf 'no %s names could be read from %s\n' "$array" "$file" >&2
             return 1; }
    printf '%s\n' "$names"
}

# The names a directory may hold: the array, plus Plug-Ins-10.11 for one that has
# it. Both readers come through here, so the conditional entry has one home beside
# the verifier's rather than a copy in each of them — the copy the two would
# otherwise make cannot drift from this or from the verifier.
root_allowed_for() { # root_allowed_for <verify-image.sh> <dir>
    local verifier="$1" dir="$2"
    root_allowlist "$verifier" root_expected || return 1
    if [ -d "$dir/Plug-Ins-10.11" ]; then
        printf '%s\n' Plug-Ins-10.11
    fi
}

stage_root_check() { # stage_root_check <stage> <record name> <verify-image.sh> [pending]
    # Prints one line per name the two disagree about and returns 1; prints nothing
    # and returns 0 when the stage holds exactly what the verifier allows. The
    # stage's own path is in each sentence, so a fixture reads as itself.
    #
    # `pending` says the record is the one name the run has not written yet: the
    # build asks this question before it writes the record, so that its answer is
    # one of the checks the image carries rather than a line only the terminal
    # saw. Every other name is required exactly as the verifier lists it; the
    # record is required only of a stage that is finished, which is what every
    # caller that names no pending state is asking about.
    local stage="$1" record="$2" verifier="$3" pending="${4:-}" allowed name found want rc=0
    [ -d "$stage" ] || { printf 'the stage %s is not there\n' "$stage"; return 1; }
    allowed="$(root_allowed_for "$verifier" "$stage")" || return 1
    want=""
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        [ "$name" = CHECKS.txt ] && continue
        want="$want$name"$'\n'
    done <<< "$allowed"
    [ "$pending" = pending ] || want="${want}${record}"$'\n'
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
