#!/usr/bin/env bash
# Refuse an image and an AAX bundle built from different source states.
#
#     bash tools/same_source.sh <image record> <bundle>
#     bash tools/same_source.sh --commit <12 hex> <bundle>
#
# "Same source" here means the same commit, with both records saying the tree
# matched it. Not the same tree hash: the image record's hashes cover the files
# it staged and packaged, the bundle's covers the bundle, and neither says
# anything about the sources the other one read. Not a file manifest either,
# which would only work if both builds covered the same files: each record
# carries one hash for what it built, and no list of them. Not "built the same
# day" either. Commit plus an unmodified tree is the one claim both records can
# make, it is the claim a release is, and a person can check it with git.
#
# A record saying "with changes since that commit" is refused outright rather
# than compared. The files it read are named only by the hash of a diff, so two
# dirty trees are not the same source even at one commit, and a build from
# uncommitted work has no commit for a release to stand on.
#
# The records are the image's CHECKS.txt, as verify-image.sh reads it out of the
# mount, and <bundle>.validated.txt beside the bundle (written by
# tools/aax_validate.py --record; tools/sign-aax.sh carries the same two lines into
# <bundle>.signed.txt). Both are written from tools/tree_hash.sh's source_state.
set -u

usage() {
    printf 'usage: bash tools/same_source.sh <image record> <bundle>\n' >&2
    printf '       bash tools/same_source.sh --commit <12 hex> <bundle>\n' >&2
    exit 2
}
refuse() { printf 'same_source: %s\n' "$1" >&2; exit 1; }
field() { sed -n "s/^$2[[:space:]]*//p" "$1" | head -1; }
clean() { [ "$1" = "none: the tree matches the commit" ]; }

[ "$#" -ge 2 ] || usage
want=""
if [ "$1" = "--commit" ]; then
    [ "$#" -eq 3 ] || usage
    want="${2:0:12}"
    shift
fi
[ "$#" -eq 2 ] || usage

first="$1"
bundle="$2"
# A release check holds the record, not the bundle it was written beside: the
# artifact a job uploads is that text file. A bundle is a directory, so the two
# cannot be confused and no name has to be assumed.
if [ -f "$bundle" ]; then
    bundle_record="$bundle"
else
    bundle_record="$bundle.validated.txt"
fi

[ -f "$bundle_record" ] \
    || refuse "$bundle_record is not there: nothing says which sources the bundle was built from"
bundle_commit="$(field "$bundle_record" commit)"
bundle_changes="$(field "$bundle_record" changes)"
[ -n "$bundle_commit" ] \
    || refuse "$bundle_record names no commit: it predates the source state these records carry, so the bundle cannot be tied to a checkout"
[ -n "$bundle_changes" ] || refuse "$bundle_record names no changes state"
clean "$bundle_changes" \
    || refuse "the bundle was built from $bundle_changes, not from a clean checkout, so no commit describes it"

if [ -n "$want" ]; then
    [ "$bundle_commit" = "$want" ] \
        || refuse "$bundle_record names $bundle_commit, and this is $want: the bundle was not built from this commit"
    printf 'same source  %s\n' "$bundle_commit"
    exit 0
fi

[ -f "$first" ] || refuse "$first is not there: no image record to compare"
image_commit="$(field "$first" commit)"
image_changes="$(field "$first" changes)"
[ -n "$image_commit" ] \
    || refuse "$first names no commit: it is not a record this tree wrote, or it predates the source state"
[ -n "$image_changes" ] || refuse "$first names no changes state"
clean "$image_changes" \
    || refuse "the image was built from $image_changes, not from a clean checkout, so no commit describes it"

[ "$image_commit" = "$bundle_commit" ] \
    || refuse "the image names $image_commit and the bundle $bundle_commit: they were not built from one checkout"
printf 'same source  %s\n' "$image_commit"
