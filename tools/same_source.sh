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
# The two records also carry the `signature` line each was signed under, so the
# comparison goes one step further than the commit: a pair signed by two
# Developer IDs is two products even from one checkout, and a release names one
# signature. Ad-hoc lines and records with no signature line are not identities
# to refuse over, and are left to the dispatch's own refusals.
#
# A record whose commit line carries ", with changes since that commit" is
# refused outright rather than compared: two dirty trees are not the same source
# even at one commit, and a build from uncommitted work has no commit for a
# release to stand on.
#
# The records are the image's CHECKS.txt, as verify-image.sh reads it out of the
# mount, and <bundle>.validated.txt beside the bundle (written by
# tools/aax_validate.py --record; tools/sign-aax.sh carries that line into
# <bundle>.signed.txt). Both are written from tools/tree_hash.sh's source_state,
# which leaves the commit bare only when the tree matched it — so "this record
# can be compared" is the shape of one value rather than a second line that
# could disagree with it. A commit may be written as the twelve characters that
# function writes or as a full hash; it is compared by its first twelve either
# way.
set -u

usage() {
    printf 'usage: bash tools/same_source.sh <image record> <bundle>\n' >&2
    printf '       bash tools/same_source.sh --commit <12 hex> <bundle>\n' >&2
    exit 2
}
refuse() { printf 'same_source: %s\n' "$1" >&2; exit 1; }
field() { sed -n "s/^$2[[:space:]]*//p" "$1" | head -1; }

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

# One rule for both records, so the two cannot come to refuse different shapes: a
# clean commit is hex and nothing else. Twelve characters is what source_state
# writes; forty is a full hash another writer may carry, compared by the same
# first twelve, so the widths cannot disagree about the commit they name. Anything
# else — the ", with changes since that commit" suffix included — is a tree no
# commit describes, and a record with no commit line predates the source state.
clean_commit() { # clean_commit <record> <what: image|bundle> -> its first twelve
    local value
    value="$(field "$1" commit)"
    [ -n "$value" ] \
        || refuse "$1 names no commit: it predates the source state these records write, so nothing ties the $2 to a checkout"
    printf '%s\n' "$value" | grep -qxE '[0-9a-f]{12}([0-9a-f]{28})?' \
        || refuse "the $2 was built from $value, not from a clean checkout, so no commit describes it"
    printf '%s\n' "${value:0:12}"
}

bundle_commit="$(clean_commit "$bundle_record" bundle)" || exit 1

if [ -n "$want" ]; then
    [ "$bundle_commit" = "$want" ] \
        || refuse "$bundle_record names $bundle_commit, and this is $want: the bundle was not built from this commit"
    printf 'same source  %s\n' "$bundle_commit"
    exit 0
fi

[ -f "$first" ] || refuse "$first is not there: no image record to compare"
image_commit="$(clean_commit "$first" image)" || exit 1

[ "$image_commit" = "$bundle_commit" ] \
    || refuse "the image names $image_commit and the bundle $bundle_commit: they were not built from one checkout"

# Which identity signed each one. One commit can still be two products: the
# image's record and the signer's record both carry the `signature` line they
# were signed under, and a release names one signature, so a pair signed by two
# Developer IDs is refused for the same reason two commits are. Only a Developer
# ID is compared — an ad-hoc line names no identity to hold anything to, every
# image a runner builds is ad-hoc, and the automatic half must still compare
# those pairs; the dispatch's own refusals deal with an image or a bundle nobody
# signed for release. A record with no signature line is the guard's, and the
# same refusals cover that one too, so the rule speaks only when both records
# name an identity.
developer_id() { # developer_id <record> -> its identity line, or nothing
    local value
    value="$(field "$1" signature)"
    case "$value" in
        "Developer ID Application: "*) printf '%s\n' "$value" ;;
    esac
}
image_signature="$(developer_id "$first")"
bundle_signature="$(developer_id "$bundle_record")"
if [ -n "$image_signature" ] && [ -n "$bundle_signature" ] \
        && [ "$image_signature" != "$bundle_signature" ]; then
    refuse "the image was signed as '$image_signature' and the bundle as '$bundle_signature': a release carries one signature"
fi
printf 'same source  %s\n' "$image_commit"
# Said only when the comparison happened, so an ad-hoc pair's line stays what it
# has always been rather than naming a signature nothing was held to.
[ -z "$image_signature" ] || [ -z "$bundle_signature" ] \
    || printf 'same identity  %s\n' "$image_signature"
