# What a build record states about the tree it was built from: a directory's hash
# and the one line per entry it is made of, then the commit the tree was at.
# Sourced by tools/build-dmg.sh (which writes the image's record),
# tools/verify-image.sh (which recomputes the hash), and tools/aax_validate.py
# and tools/sign-aax.sh (which write a bundle's), so no two writers can state the
# same fact two ways — and each line is spelled here in the record's columns, so
# a writer prints it rather than parsing and re-spacing it.
#
# One "<hash or link target>  <path>" line per entry, sorted by path, then hashed.
# A symlink's target is its entry: hashing what it points at would call two
# different links the same.

hash_entries() {
    while IFS= read -r path; do
        if [ -L "$path" ]; then
            printf 'link  %s  %s\n' "$(readlink "$path")" "$path"
        else
            printf '%s  %s\n' "$(shasum -a 256 "$path" | cut -d' ' -f1)" "$path"
        fi
    done | shasum -a 256 | cut -d' ' -f1
}

tree_hash() { # tree_hash <dir>
    ( cd "$1" && find . \( -type f -o -type l \) | LC_ALL=C sort | hash_entries )
}

# The source state a build records, in the one line every record carries: the
# commit, bare when the tree still matched it and with ", with changes since that
# commit" after it when the tree had moved. One line rather than a commit and a
# separate clean-or-dirty line, because two halves of one fact can disagree: a
# value that is a bare twelve-hex hash is a commit that describes what was built,
# and anything else is not — which is the whole rule tools/same_source.sh applies.
#
# A dirty tree costs one status walk and says only that it had changed. The
# entries that made it dirty are named by `git status` at the gate that refuses
# the build, which is sooner than a release and says more than a hash of a tree
# that no longer exists.
source_state() { # source_state <repository root>
    # Two git calls, one of each: status names no commit, and the commit says
    # nothing about the files. Neither is asked twice, and neither reads file
    # contents, so a tree with hundreds of untracked files costs one walk.
    head="$(git -C "$1" rev-parse --short=12 HEAD 2>/dev/null)"
    if [ -z "$head" ]; then
        # One message for the two situations this cannot tell apart without a
        # third call: a directory git does not know and a repository whose first
        # commit has not been made. A record names no commit either way.
        printf 'commit          no commit to name: not a repository, or one with no commits yet\n'
    elif [ -n "$(git -C "$1" status --porcelain 2>/dev/null)" ]; then
        printf 'commit          %s, with changes since that commit\n' "$head"
    else
        printf 'commit          %s\n' "$head"
    fi
}
