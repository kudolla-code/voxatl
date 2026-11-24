# What a build record states about the tree it was built from: a directory's hash
# and the one line per entry it is made of, then the commit the tree was at and
# whether it still matched. Sourced by tools/build-dmg.sh (which writes the
# image's record), tools/verify-image.sh (which recomputes the hash) and
# tools/aax_validate.py (which writes a bundle's), so no two writers can state
# the same fact two ways — and each is spelled here in the record's columns, so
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

# The source state a build records, in the two lines every record carries: the
# commit, and whether the tree still matched it. build-dmg.sh writes them for the
# disk image, aax_validate.py for a bundle, and tools/same_source.sh compares
# them, so the rule is here rather than in two writers that could drift — the
# same reason tree_hash is. A dirty tree says so with the hash of its diff, not
# with a bare "modified": the diff is what the build actually read.
#
# The columns are the record's: a writer that wants these lines prints them as
# they come, which is why both do. A dirty commit is one value, not two — the
# hash with its state after it — so a record cannot say "clean" in one line and
# "changed" in the next.
source_state() { # source_state <repository root>
    # The commit and the answer to "has anything changed" are two git calls on
    # a clean tree, and both are asked: status names no commit, and the commit
    # says nothing about the files. Neither is asked twice, and the diff — the
    # one call that reads file contents — is read only after status says there
    # is one.
    head="$(git -C "$1" rev-parse --short=12 HEAD 2>/dev/null)"
    if [ -z "$head" ]; then
        # No HEAD is two different situations, and only this second call
        # tells them apart: a directory git does not know, and a repository
        # whose first commit has not been made.
        if git -C "$1" rev-parse --git-dir >/dev/null 2>&1; then
            printf 'commit          a repository with no commits yet\n'
            printf 'changes         a repository with no commits: nothing to diff\n'
        else
            printf 'commit          not a git repository: no commit to name\n'
            printf 'changes         not a git repository: nothing to diff\n'
        fi
    elif [ -n "$(git -C "$1" status --porcelain 2>/dev/null)" ]; then
        printf 'commit          %s, with changes since that commit\n' "$head"
        printf 'changes         sha256 %s over git diff HEAD and untracked files\n' \
            "$( ( cd "$1" && { git diff --binary HEAD
                git ls-files --others --exclude-standard \
                    | LC_ALL=C sort | hash_entries
              } | shasum -a 256 | cut -d' ' -f1 ) )"
    else
        printf 'commit          %s\n' "$head"
        printf 'changes         none: the tree matches the commit\n'
    fi
}
