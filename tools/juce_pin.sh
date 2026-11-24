#!/usr/bin/env bash
# The JUCE pin, read out of the one file that holds it.
#
#     bash tools/juce_pin.sh            the commit, 40 hex
#     bash tools/juce_pin.sh --tag      the tag it is fetched by
#     bash tools/juce_pin.sh <file>     that file instead, for the tests
#
# Three jobs key their actions/cache entry on this commit, and
# native/bootstrap.sh is what demands the clone end at it. One reader rather
# than a sed in each workflow: a bump cannot move two keys and leave the third,
# and a pin line that stops parsing fails the step that needed the key instead
# of writing `juce-` into it, a key every pin would then share.
set -u

die() { printf 'juce_pin: %s\n' "$*" >&2; exit 1; }

what=commit
file=""
for arg in "$@"; do
    case "$arg" in
        --tag) what=tag ;;
        -*) die "unknown option: $arg" ;;
        *) [ -z "$file" ] || die "one file, not two: $file and $arg"
           file="$arg" ;;
    esac
done
if [ -z "$file" ]; then
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    file="$here/../native/bootstrap.sh"
fi
[ -f "$file" ] || die "no such file: $file"

# Exactly one line, so a half-finished bump — the old line left beside the new
# one — is refused rather than read as whichever came first.
value() { # value <variable> -> what that one line assigns
    local found count
    found="$(grep -oE "^$1=\"[^\"]*\"$" "$file" || true)"
    count="$(printf '%s' "$found" | grep -c '' || true)"
    [ "$count" = 1 ] || die "$file carries $count $1= lines, not one"
    printf '%s' "$found" | sed -e "s/^$1=\"//" -e 's/"$//'
}

commit="$(value juce_commit)" || exit 1
tag="$(value juce_tag)" || exit 1

# That the tag still points at the commit is upstream's to say, and the build
# finds out by asking it. Here: a commit-shaped value, because a cache key built
# from a line that is not a commit is worse than no cache at all.
printf '%s' "$commit" | grep -qE '^[0-9a-f]{40}$' \
    || die "$file: juce_commit is \"$commit\", not a 40-hex commit"
[ -n "$tag" ] || die "$file: juce_tag is empty"

case "$what" in
    tag) printf '%s\n' "$tag" ;;
    *) printf '%s\n' "$commit" ;;
esac
