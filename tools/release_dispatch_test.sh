#!/usr/bin/env bash
# A dispatch of .github/workflows/release-check.yml, run the way the job runs it
# and against stubs: no certificate, no network, no mounted image.
#
#     bash tools/release_dispatch_test.sh     (exit 0 = every check passed)
#
# tools/release_check_test.sh decides each step body on its own, against
# fabricated records. What that cannot see is the line the steps form: what the
# run lookup decides (IMAGE_SOURCE=given) is what the fetch runs for, the record
# the fetch copies out is the one the identity step reads, and the file that step
# has just cleared is what the verifier is handed. This suite runs that line for
# one dispatch at a time, in one scratch checkout, so a refusal is exercised
# where it sits and what must not run after it is a fact about the case rather
# than a reading of the YAML.
#
# The stubs are the four things a dispatch asks the machine for. `gh` answers the
# run lookup; `curl` serves the image's bytes, which the fetch holds to the
# sha256 the dispatch named; `hdiutil` mounts the volume those bytes are
# pretending to hold, the record included; and `tools/verify-image.sh` in the
# scratch tree records what it was handed and answers as a verifier would. So the
# https and sha256 refusals, the record's commit and identity, and the hand-off
# to `--release` are all driven, and none of them needs a Developer ID.
#
# What it does not decide: that Apple notarised the image, or that the verifier's
# own checks pass on a real one — those are tools/verify-image.sh's and the
# certificate's, and no stub can stand in for the ticket.
set -u

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root" || exit 2

checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }

work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-release-dispatch.XXXXXX")"
trap 'rm -rf "$work"' EXIT

workflow="$root/.github/workflows/release-check.yml"

# ---- the steps, out of the job ------------------------------------------------
# Read from the file rather than retyped, so a sentence the job grows is a
# sentence the case that reaches it runs.
step_body() { # step_body <text its run: block carries> -> that step's script
    ruby -ryaml -e '
        needle = ARGV[1]
        (YAML.load_file(ARGV[0])["jobs"] || {}).each_value do |job|
            Array(job.is_a?(Hash) ? job["steps"] : nil).each do |s|
                print s["run"].to_s if s.is_a?(Hash) && s["run"].to_s.include?(needle)
            end
        end
    ' "$workflow" "$1"
}

resolve="$(step_body 'the commit under test is not a')"
lookup="$(step_body 'gh run list')"
fetch="$(step_body '| shasum -a 256 -c -')"
identity="$(step_body 'names a Developer ID')"
verify="$(step_body 'verify-image.sh --release')"
for part in resolve lookup fetch identity verify; do
    case "$part" in
        resolve)  body="$resolve" ;;
        lookup)   body="$lookup" ;;
        fetch)    body="$fetch" ;;
        identity) body="$identity" ;;
        verify)   body="$verify" ;;
    esac
    if [ -n "$body" ]; then
        ok "the $part step is where the job has it"
    else
        fail "release-check.yml has no $part step to drive: it has changed"
    fi
done

# ---- the machine, as the dispatch finds it ------------------------------------
# The bytes curl serves are a file, so the digest the fetch checks is a real
# shasum of real bytes; the volume hdiutil mounts is a directory, which is how a
# disk image is mounted without being one.
payload="$work/payload"
printf 'the bytes a dispatch pins, and nothing mountable in them\n' > "$payload"
payload_sha="$(shasum -a 256 "$payload" | cut -d' ' -f1)"
other_sha="$(printf 'some other bytes\n' | shasum -a 256 | cut -d' ' -f1)"
# The tree every case is checked out from: one commit on main with the release
# tag on it, and one on a side branch with a tag of its own that main never
# carried. Fixed dates keep its sha the same on every run, so a failure names
# one commit rather than whichever one that minute made.
repo="$work/repo"
git init -q "$repo" && git -C "$repo" symbolic-ref HEAD refs/heads/main
commit_as() { # commit_as <author-date>: the release commit, identically each run
    GIT_AUTHOR_DATE="$1" GIT_COMMITTER_DATE="$1" \
        git -C "$repo" -c user.name=test -c user.email=test@example.test \
        commit -q --allow-empty -m "the release"
}
commit_as '2026-01-01T00:00:00Z'
sha="$(git -C "$repo" rev-parse HEAD)"
short="${sha:0:12}"
git -C "$repo" tag v0.9.2
version=0.9.2
git -C "$repo" checkout -q -b side
commit_as '2026-01-02T00:00:00Z'
git -C "$repo" tag v0.9.3
git -C "$repo" checkout -q main
url='https://example.test/VoxAtl.dmg'
dev_id='Developer ID Application: VoxAtl Ltd (ABCDE12345)'

mkdir -p "$work/bin"
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_CALLS"
case "$*" in
    *displayTitle*) [ -z "${STUB_NOTARISED:-}" ] || printf '%s\n' "$STUB_NOTARISED" ;;
    *aax.yml*) [ -z "${STUB_AAX:-}" ] || printf '%s\n' "$STUB_AAX" ;;
esac
STUB
cat > "$work/bin/curl" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$CURL_CALLS"
out=""
while [ $# -gt 0 ]; do
    [ "$1" = "-o" ] && { out="$2"; shift; }
    shift
done
[ -n "$out" ] || exit 2
cat "$PAYLOAD" > "$out"
STUB
cat > "$work/bin/hdiutil" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$HDIUTIL_CALLS"
case "${1:-}" in
    detach) exit 0 ;;
    attach)
        mnt=""; prev=""
        for a in "$@"; do
            [ "$prev" = "-mountpoint" ] && mnt="$a"
            prev="$a"
        done
        [ -n "$mnt" ] && [ -d "$VOLUME" ] || exit 1
        cp -R "$VOLUME/." "$mnt/" ;;
esac
exit 0
STUB
chmod +x "$work/bin/gh" "$work/bin/curl" "$work/bin/hdiutil"

# ---- one dispatch, in one scratch checkout ------------------------------------
case_begin() { # case_begin <label>: a checkout with the steps, the stubs, an image
    tree="$work/$1"
    rm -rf "$tree"
    # A clone rather than a copy: the resolver asks git for the tag and for
    # main's history, and a clone of the fixture answers both as a checkout does.
    git clone -q --no-hardlinks "$repo" "$tree"
    mkdir -p "$tree/steps" "$tree/tools" "$tree/bin" "$tree/vol"
    printf '%s\n' "$resolve" > "$tree/steps/resolve.sh"
    printf '%s\n' "$lookup" > "$tree/steps/lookup.sh"
    printf '%s\n' "$fetch" > "$tree/steps/fetch.sh"
    printf '%s\n' "$identity" > "$tree/steps/identity.sh"
    printf '%s\n' "$verify" > "$tree/steps/verify.sh"
    for stub in gh curl hdiutil; do cp "$work/bin/$stub" "$tree/bin/$stub"; done
    cat > "$tree/tools/verify-image.sh" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$VERIFY_CALLS"
if [ "${VERIFY_REFUSE:-0}" = 1 ]; then
    printf 'FAIL  the image carries no notarisation ticket\n' >&2
    exit 1
fi
printf 'verify  %s  40 checks, 0 failures\n' "$2"
STUB
    # The record the image carries: the commit it was built at, and the identity
    # that signed it. RECORD_SIG unset is a Developer ID, set to empty is no
    # signature line at all, and IMAGE_RECORD=0 is an image with no record in it.
    if [ "${IMAGE_RECORD:-1}" = 1 ]; then
        printf 'commit          %s\n' "${RECORD_COMMIT:-$short}" \
            > "$tree/vol/CHECKS.txt"
        printf 'version         %s\n' "${RECORD_VERSION:-$version}" \
            >> "$tree/vol/CHECKS.txt"
        if [ -z "${RECORD_SIG+x}" ]; then
            printf 'signature       %s\n' "$dev_id" >> "$tree/vol/CHECKS.txt"
        elif [ -n "$RECORD_SIG" ]; then
            printf 'signature       %s\n' "$RECORD_SIG" >> "$tree/vol/CHECKS.txt"
        fi
    fi
    for log in gh curl hdiutil verify; do : > "$tree/$log.calls"; done
    export PAYLOAD="$payload" VOLUME="$tree/vol"
    export GH_CALLS="$tree/gh.calls" CURL_CALLS="$tree/curl.calls"
    export HDIUTIL_CALLS="$tree/hdiutil.calls" VERIFY_CALLS="$tree/verify.calls"
    export GITHUB_SHA="$sha" GITHUB_EVENT_NAME=workflow_dispatch
    export GIVEN="" FINISHED_AT="" UNDER_TEST="" STUB_AAX="${STUB_AAX-4222}"
    export STUB_NOTARISED=""
}

step_name=""
step() { # step <name>: that step of the job, run here, its GITHUB_ENV read on
    local name="$1"
    step_name="$name"
    : > "$tree/$name.add"
    step_rc=0
    ( cd "$tree" && PATH="$tree/bin:$PATH" \
        GITHUB_ENV="$tree/$name.add" GITHUB_OUTPUT="$tree/$name.put" \
        /bin/bash "$tree/steps/$name.sh" ) > "$tree/$name.log" 2>&1 || step_rc=$?
    while IFS= read -r kv; do
        [ -n "$kv" ] || continue
        export "${kv%%=*}=${kv#*=}"
    done < "$tree/$name.add"
    return "$step_rc"
}

# The dispatch's inputs are URL and SHA to the fetch, and the commit it is about
# is the one resolved. Both are set from the case, never carried over from it.
resolved() { # resolved <label> <url> <sha> [tag] [commit input]
    case_begin "$1"
    # The same values as the job passes them: inputs.image and inputs.sha256 are
    # GIVEN_IMAGE and GIVEN_SHA to the lookup, URL and SHA to the fetch, and the
    # tag and commit inputs are GIVEN_TAG and GIVEN to the resolver.
    export GIVEN_IMAGE="$2" GIVEN_SHA="$3" URL="$2" SHA="$3"
    export GIVEN_TAG="${4-v0.9.2}" GIVEN="${5:-}"
    step resolve || return "$step_rc"
    UNDER_TEST="$(sed -n 's/^sha=//p' "$tree/resolve.put")"
    TAG="$(sed -n 's/^tag=//p' "$tree/resolve.put")"
    export UNDER_TEST TAG
}

# The line a named image takes: the commit resolved, the runs looked up, and then
# each step run only when the job would run it — the fetch for a named image, the
# record and the verifier on a dispatch.
dispatch() {
    resolved "$1" "$2" "$3" "${4-v0.9.2}" || return "$step_rc"
    step lookup && step fetch && step identity && step verify
}

verify_called() { grep -qF -- '--release image/dist/VoxAtl.dmg' "$tree/verify.calls"; }
unfetched() { # unfetched: nothing was downloaded, mounted or verified
    [ ! -s "$tree/curl.calls" ] && [ ! -s "$tree/hdiutil.calls" ] && ! verify_called
}

# ---- the dispatch that ships --------------------------------------------------
dispatch shipped "$url" "$payload_sha"
if [ "$step_rc" -eq 0 ]; then
    ok "a named https image with its own sha256 goes through all four steps"
else
    why="$(tail -1 "$tree/$step_name.log")"
    fail "a good dispatch stops at the $step_name step: $why"
fi
if verify_called && [ "$(wc -l < "$tree/verify.calls" | tr -d ' ')" = 1 ]; then
    ok "and the verifier is handed the fetched image, once, in release mode"
else
    calls="$(tr '\n' ' ' < "$tree/verify.calls")"
    fail "the verifier was not handed image/dist/VoxAtl.dmg --release: $calls"
fi
if grep -qF "$dev_id" "$tree/image/dist/stage/CHECKS.txt" 2>/dev/null \
    && grep -qx 'IMAGE_SOURCE=given' "$tree/lookup.add"; then
    ok "the record the identity step read is the image's own, and the fetch ran for it"
else
    fail "the image's record is not the one the later steps read"
fi
if grep -qF "the image's own record names commit $short" "$tree/fetch.log"; then
    ok "and the fetch says which commit the image's record names"
else
    fail "the fetch does not say what the record names: $(tail -1 "$tree/fetch.log")"
fi
if grep -qx 'tag=v0.9.2' "$tree/resolve.put" \
    && grep -qF "the record's version $version is the one 'v0.9.2' names" \
        "$tree/identity.log"; then
    ok "the tag it resolved is the release, and the record's version is that tag's"
else
    fail "the tag and the record's version do not agree ($(tr '\n' ' ' < "$tree/identity.log"))"
fi

# ---- the tag a release is cut from --------------------------------------------
# A release is a tag: the dispatch names one and the commit is the one it points
# at. A dispatch with no tag, a tag this checkout does not carry, a commit no tag
# points at and a tag cut from a branch main never took each stop the run before
# an image is fetched.
resolved no-tag "$url" "$payload_sha" ''
if [ "$step_rc" -eq 1 ] && unfetched \
    && grep -qF 'a release is dispatched at its tag' "$tree/resolve.log"; then
    ok "a dispatch with no tag is refused, before anything is looked up"
else
    fail "a dispatch with no tag went on (exit $step_rc: $(tail -1 "$tree/resolve.log"))"
fi

resolved unknown-tag "$url" "$payload_sha" v9.9.9
if [ "$step_rc" -eq 1 ] && unfetched \
    && grep -qF "has no tag 'v9.9.9'" "$tree/resolve.log"; then
    ok "a tag this checkout does not carry is refused by name"
else
    fail "an unknown tag is accepted (exit $step_rc: $(tail -1 "$tree/resolve.log"))"
fi

side="$(git -C "$repo" rev-parse side)"
resolved other-commit-tag "$url" "$payload_sha" v0.9.2 "$side"
if [ "$step_rc" -eq 1 ] && unfetched \
    && grep -qF 'no tag points at' "$tree/resolve.log" \
    && grep -qF "$sha" "$tree/resolve.log"; then
    ok "a named commit no tag points at is refused, naming the tag's own commit"
else
    fail "a commit no tag points at is accepted (exit $step_rc)"
fi

resolved off-main "$url" "$payload_sha" v0.9.3
if [ "$step_rc" -eq 1 ] && unfetched \
    && grep -qF 'is not on main' "$tree/resolve.log"; then
    ok "a tag cut from a branch main never carried is refused"
else
    fail "a tag off main is accepted (exit $step_rc: $(tail -1 "$tree/resolve.log"))"
fi

# ---- what the dispatch refuses before anything is fetched ---------------------
# The URL is the one thing here nothing else can vouch for, so it is held to
# https and the file to the hash the build wrote beside it, before a mount can
# read a record out of it.
resolved https-url 'http://example.test/VoxAtl.dmg' "$payload_sha"
step lookup
if [ "$step_rc" -ne 0 ] && grep -qF 'has to be an https URL' "$tree/lookup.log" \
    && grep -qF 'http://example.test/VoxAtl.dmg' "$tree/lookup.log" && unfetched; then
    ok "a URL that is not https is refused by name, before anything is fetched"
else
    fail "an http image URL is fetched anyway: $(tail -1 "$tree/lookup.log")"
fi

resolved no-sha "$url" ''
step lookup
if [ "$step_rc" -ne 0 ] && grep -qF 'sha256 is missing or is not a hex digest' \
    "$tree/lookup.log" && unfetched; then
    ok "an image named with no sha256 is refused, because the URL vouches for nothing"
else
    fail "an image with no sha256 is fetched: $(tail -1 "$tree/lookup.log")"
fi

resolved not-a-digest "$url" 'not-a-digest'
step lookup
if [ "$step_rc" -ne 0 ] && grep -qF 'is not a hex digest' "$tree/lookup.log" \
    && unfetched; then
    ok "and one that is not a digest is refused for being that"
else
    fail "a sha256 that is not a digest is used: $(tail -1 "$tree/lookup.log")"
fi

resolved short-digest "$url" "${payload_sha%?}"
step lookup
if [ "$step_rc" -ne 0 ] && grep -qF 'comes with its sha256' "$tree/lookup.log" \
    && unfetched; then
    ok "a 63-character digest is refused as a missing one, not as a mismatch"
else
    fail "a short digest reaches the fetch: $(tail -1 "$tree/lookup.log")"
fi

# ---- what the fetch refuses once the bytes are here ---------------------------
# The digest is checked before the mount, so a download that stopped short fails
# as bytes nobody published rather than as a record nobody can find.
resolved wrong-digest "$url" "$other_sha"
step lookup && step fetch
if [ "$step_rc" -ne 0 ] && [ -s "$tree/curl.calls" ] && [ ! -s "$tree/hdiutil.calls" ] \
    && ! verify_called; then
    ok "bytes that do not match the named sha256 are refused before a mount"
else
    fail "a mismatched digest is mounted or verified: $(tail -1 "$tree/fetch.log")"
fi

IMAGE_RECORD=0 dispatch no-record "$url" "$payload_sha"
if [ "$step_rc" -ne 0 ] && grep -qF 'carries no CHECKS.txt' "$tree/fetch.log" \
    && ! verify_called; then
    ok "an image whose root carries no record is refused, naming what is missing"
else
    fail "an image with no record is verified anyway: $(tail -1 "$tree/fetch.log")"
fi

# An image built at another commit is the ordinary slip, and every later check
# would report it as something else — the stage hash and every fingerprint. The
# record is inside the image, so this is the first place it can be asked.
RECORD_COMMIT=91a0bb3c55de dispatch other-commit "$url" "$payload_sha"
if [ "$step_rc" -ne 0 ] && grep -qF 'different commit' "$tree/fetch.log" \
    && grep -qF '91a0bb3c55de' "$tree/fetch.log" && grep -qF "$sha" "$tree/fetch.log" \
    && ! verify_called; then
    ok "an image of another commit is refused as that, naming both commits"
else
    fail "an image of another commit reaches the verifier: $(tail -1 "$tree/fetch.log")"
fi

# ---- what the record refuses, on an image the fetch accepted ------------------
# The fetch has just copied the record out; the identity step is what reads it,
# and the image is never handed on when it says something a release cannot ship.
RECORD_SIG='ad-hoc' dispatch ad-hoc "$url" "$payload_sha"
if [ "$step_rc" -ne 0 ] && grep -qF 'opens only on the Mac that built it' \
        "$tree/identity.log" && grep -qF -- '--notarise' "$tree/identity.log" \
    && [ -s "$tree/curl.calls" ] && ! verify_called; then
    ok "an ad-hoc record is refused after the fetch, naming --notarise, never verified"
else
    fail "an ad-hoc image is handed to the verifier: $(tail -1 "$tree/identity.log")"
fi

RECORD_VERSION=0.9.1 dispatch wrong-version "$url" "$payload_sha"
if [ "$step_rc" -ne 0 ] && grep -qF 'is a build of another version' \
        "$tree/identity.log" && ! verify_called; then
    ok "a record whose version is not the tag's is refused before the verifier"
else
    fail "an image of another version reaches the verifier: $(tail -1 "$tree/identity.log")"
fi

RECORD_SIG='' dispatch no-signature "$url" "$payload_sha"
if [ "$step_rc" -ne 0 ] && grep -qF 'states no signature' "$tree/identity.log" \
    && ! verify_called; then
    ok "a record with no signature line is refused, saying nothing names an identity"
else
    fail "a record with no signature is verified: $(tail -1 "$tree/identity.log")"
fi

apple_dev='Apple Development: somebody (ABCDE12345)'
RECORD_SIG="$apple_dev" dispatch unknown-identity "$url" "$payload_sha"
if [ "$step_rc" -ne 0 ] && grep -qF 'not an identity this check knows' \
    "$tree/identity.log" && ! verify_called; then
    ok "and an identity that is neither a Developer ID nor ad-hoc is refused too"
else
    fail "an unknown identity reaches the verifier: $(tail -1 "$tree/identity.log")"
fi

# ---- and the verifier's own verdict ------------------------------------------
# The hand-off is the last thing a dispatch here can decide: a refusal from the
# verifier fails the job, with its line the one a person reads.
VERIFY_REFUSE=1 dispatch verifier-refuses "$url" "$payload_sha"
if [ "$step_rc" -ne 0 ] && verify_called \
    && grep -qF 'carries no notarisation ticket' "$tree/verify.log"; then
    ok "a verifier's refusal fails the dispatch, with its own line the reason"
else
    fail "the verifier's refusal is not what fails the dispatch (exit $step_rc)"
fi

printf '\nrelease_dispatch  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
