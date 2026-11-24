#!/usr/bin/env bash
# The JUCE pin, read out of the one file that holds it.
#
#     bash tools/juce_pin.sh            the commit, 40 hex
#     bash tools/juce_pin.sh --tag      the tag it is fetched by
#     bash tools/juce_pin.sh --verify   does the tag still point at it, upstream
#     bash tools/juce_pin.sh <file>     that file instead, for the tests
#
# Three jobs key their actions/cache entry on this commit, and
# native/bootstrap.sh is what demands the clone end at it. One reader rather
# than a sed in each workflow: a bump cannot move two keys and leave the third,
# and a pin line that stops parsing fails the step that needed the key instead
# of writing `juce-` into it, a key every pin would then share.
#
# `--verify` is the one mode that needs network, and that is why it is the one
# nobody runs for you. Everything above answers from the file; a moved tag is
# the question only upstream can answer, and today the build asks it after
# fetching, inside a packaging run that then refuses ninety minutes in. Run it
# by hand before bumping the pin, and after a JUCE release moves a tag.
set -u

die() { printf 'juce_pin: %s\n' "$*" >&2; exit 1; }

what=commit
file=""
remote=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --tag) what=tag ;;
        --verify) what=verify ;;
        --remote) [ "$#" -gt 1 ] || die "--remote needs a repository"
                  shift; remote="$1" ;;
        -*) die "unknown option: $1" ;;
        *) [ -z "$file" ] || die "one file, not two: $file and $1"
           file="$1" ;;
    esac
    shift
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

# Does the tag still point at the commit the pin names? An annotated tag answers
# twice, the tag object and the commit it peels to, so the peeled line wins.
verify() { # verify <remote> <tag> <commit>
    local out peeled named
    command -v git >/dev/null 2>&1 || die "git is needed to ask $1"
    out="$(git ls-remote --tags "$1" "refs/tags/$2" "refs/tags/$2^{}" 2>&1)" \
        || die "could not read $1: $(printf '%s' "$out" | head -1)"
    [ -n "$out" ] || die "$1 has no tag $2"
    peeled="$(printf '%s\n' "$out" \
        | sed -n "s/^\([0-9a-f]\{40\}\)[[:space:]]*refs\/tags\/$2\^{}$/\1/p")"
    named="$(printf '%s\n' "$out" \
        | sed -n "s/^\([0-9a-f]\{40\}\)[[:space:]]*refs\/tags\/$2$/\1/p")"
    [ -n "$peeled$named" ] || die "$1 names no commit for tag $2"
    out="${peeled:-$named}"
    [ "$out" = "$3" ] \
        || die "tag $2 is $out on $1, not the pinned $3: a moved tag, or a pin moved without it"
    printf 'juce_pin: tag %s is %s on %s, the commit the pin names\n' "$2" "$out" "$1"
}

case "$what" in
    tag) printf '%s\n' "$tag" ;;
    verify) verify "${remote:-https://github.com/juce-framework/JUCE}" "$tag" "$commit" ;;
    *) printf '%s\n' "$commit" ;;
esac
