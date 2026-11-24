#!/usr/bin/env bash
# tools/same_source.sh's refusals, on records written the way the two builders
# write them.
#
#     bash tools/same_source_test.sh        (exit 0 = every check passed)
#
# The pairs that matter are the quiet ones: two records naming different commits
# that both look complete, and a record that says the tree had changed. The last
# is refused rather than compared, so it is checked for the message that says why
# rather than only for the exit code.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
subject="$root/tools/same_source.sh"
checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\nsame_source  %d checks, %d failures\n' "$checks" "$failures"; }

work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-same-source.XXXXXX")" && pwd -P)"
trap 'rm -rf "$work"' EXIT

record() { # record <file> <commit value>
    { printf 'VoxAtl, read by a builder\n\n'
      printf 'commit          %s\n' "$2"
      printf 'sha256          %s\n' "0123456789abcdef"
    } > "$1"
}
bundle_with() { # bundle_with <dir> <commit value>
    # The directory is there to be passed as a bundle, which is how a person runs
    # this; nothing in it is read, because the record sits beside it.
    mkdir -p "$1/VoxAtl.aaxplugin"
    record "$1/VoxAtl.aaxplugin.validated.txt" "$2"
}
run() { # run <arguments...> -> sets code and out
    code=0
    out="$(bash "$subject" "$@" 2>&1)" || code=$?
}
says() { # says <what the output has to contain>
    case "$out" in
        *"$1"*) ok "and it says $2" ;;
        *) fail "and it says $2 (no '$1' in: $out)" ;;
    esac
}

# One commit, both clean: the only pair that may pass.
bundle_with "$work/same" 0123456789ab
record "$work/same-image.txt" 0123456789ab
run "$work/same-image.txt" "$work/same/VoxAtl.aaxplugin"
[ "$code" -eq 0 ] && ok "one commit and two clean records passes" \
    || fail "one commit and two clean records passes (exit $code: $out)"
case "$out" in
    "same source  0123456789ab") ok "and it names the commit they agree on" ;;
    *) fail "and it names the commit they agree on (got: $out)" ;;
esac

# Different commits, both clean: the mismatch this exists for.
bundle_with "$work/other" fedcba987654
run "$work/same-image.txt" "$work/other/VoxAtl.aaxplugin"
[ "$code" -eq 1 ] && ok "two commits exits 1" || fail "two commits exits 1 (got $code)"
says "the image names 0123456789ab and the bundle fedcba987654" "which record named which commit"

# A dirty image is refused rather than compared, because no commit describes it.
record "$work/dirty-image.txt" "0123456789ab, with changes since that commit"
run "$work/dirty-image.txt" "$work/same/VoxAtl.aaxplugin"
[ "$code" -eq 1 ] && ok "an image built from a changed tree exits 1" \
    || fail "an image built from a changed tree exits 1 (got $code)"
says "the image was built from 0123456789ab, with changes since that commit" \
    "that the image's tree had changed"

bundle_with "$work/dirty" "0123456789ab, with changes since that commit"
run "$work/same-image.txt" "$work/dirty/VoxAtl.aaxplugin"
[ "$code" -eq 1 ] && ok "a bundle built from a changed tree exits 1" \
    || fail "a bundle built from a changed tree exits 1 (got $code)"
says "the bundle was built from 0123456789ab, with changes since that commit" \
    "that the bundle's tree had changed"

# A record without the line cannot be tied to a checkout at all.
bundle_with "$work/silent" ""
run "$work/same-image.txt" "$work/silent/VoxAtl.aaxplugin"
[ "$code" -eq 1 ] && ok "a bundle record naming no commit exits 1" \
    || fail "a bundle record naming no commit exits 1 (got $code)"
says "names no commit" "that the record predates the source state"

run "$work/same-image.txt" "$work/nothing/VoxAtl.aaxplugin"
[ "$code" -eq 1 ] && ok "a bundle with no record exits 1" \
    || fail "a bundle with no record exits 1 (got $code)"
says "is not there" "which record is missing"

# The single-artefact form, for a job that holds one half and its checkout.
run --commit 0123456789ab "$work/same/VoxAtl.aaxplugin"
[ "$code" -eq 0 ] && ok "--commit matching the record passes" \
    || fail "--commit matching the record passes (exit $code: $out)"
run --commit fedcba987654 "$work/same/VoxAtl.aaxplugin"
[ "$code" -eq 1 ] && ok "--commit naming another commit exits 1" \
    || fail "--commit naming another commit exits 1 (got $code)"
says "was not built from this commit" "that the bundle is not from this commit"
run --commit 0123456789abfedcba987654 "$work/same/VoxAtl.aaxplugin"
[ "$code" -eq 0 ] && ok "a full hex commit is compared by its first twelve" \
    || fail "a full hex commit is compared by its first twelve (exit $code: $out)"

# A record may name a full hash as well, and then the pair has to agree about
# the commit rather than about the width it was written in.
record "$work/full-image.txt" 0123456789abfedcba9876543210fedcba987654
run "$work/full-image.txt" "$work/same/VoxAtl.aaxplugin"
[ "$code" -eq 0 ] && ok "a full hash in one record pairs with a short one in the other" \
    || fail "a full hash in one record pairs with a short one in the other (exit $code: $out)"
case "$out" in
    "same source  0123456789ab") ok "and it names the commit, not the width" ;;
    *) fail "and it names the commit, not the width (got: $out)" ;;
esac

# Hex of any other length is not a commit this tree writes, and is refused as the
# shape it is rather than compared.
record "$work/odd-image.txt" 0123456789abc
run "$work/odd-image.txt" "$work/same/VoxAtl.aaxplugin"
[ "$code" -eq 1 ] && ok "a thirteen-character hash is not a commit, and is refused" \
    || fail "a thirteen-character hash is not a commit, and is refused (got $code)"
says "the image was built from 0123456789abc, not from a clean checkout" \
    "and the record is refused for its shape, not its commit"

# A release check downloads the record, not the bundle it was written beside.
run "$work/same-image.txt" "$work/same/VoxAtl.aaxplugin.validated.txt"
[ "$code" -eq 0 ] && ok "a record path is read as the bundle's record" \
    || fail "a record path is read as the bundle's record (exit $code: $out)"

run
[ "$code" -eq 2 ] && ok "no arguments is a usage error, not a pass" \
    || fail "no arguments is a usage error, not a pass (got $code)"

summary
[ "$failures" -eq 0 ]
