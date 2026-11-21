# The hash a build record states for a directory, and the one line per entry it is
# made of. Sourced by tools/build-dmg.sh (which writes the stage field) and by
# tools/verify-image.sh (which recomputes it), so the two cannot hash a tree two
# ways — the reason neither spells the rule out for itself.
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
