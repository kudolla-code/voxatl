#!/usr/bin/env bash
# The release check's own seam: the two artefacts, and the step that refuses a
# pair built from different source states.
#
#     bash tools/release_check_test.sh        (exit 0 = every check passed)
#
# Each half of the system tests its own record; nothing else in the tree holds
# both records at once, which is why the comparison lives in a workflow of its own.
# It fires on a dispatch and when either producer finishes, and this suite covers
# that seam from both ends: the step body is read out of release-check.yml and run
# against fabricated image and bundle records, and the two artifacts it downloads
# are checked to be the ones the producing workflows upload. A bundle has two
# records — the guard's <bundle>.validated.txt and, when the AAX run signed the
# bundle, the signer's <bundle>.signed.txt — and the suite holds the step to
# comparing the signer's the moment both are in the directory it downloads.
#
# The runs are found from one commit, not taken as two ids, so the step that asks
# GitHub is run here too: against a stub gh, which checks the question it asks
# (both workflows, one commit, successful runs) and that it refuses, naming the
# workflow, when one of them has no run for that commit.
#
# A dispatch is a person asking for a release pair, so it also holds the image's
# record to an identity a release can ship under: an ad-hoc signature line is
# refused by name, and the step is held to a dispatch alone, because the automatic
# half pairs a tag's two builds as a source check rather than a release.
#
# It also holds the procedure native/README.md states to the files that procedure
# is for: the keys the write-up says the image's record must carry, the one it says
# the record does not carry, and the inputs a dispatch takes — each read out of
# tools/build-dmg.sh, tools/tree_hash.sh and release-check.yml, so a write-up
# naming a key nothing writes, or an input the job grew unnamed, fails here.
#
# It needs ruby for the YAML and nothing else: no run, no artifact, no network.
# The lookup step runs against a stub gh, so no token is read and nothing leaves
# the machine.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
. "$root/tools/keep-logs.sh"   # a failure keeps its logs where a runner can read them
checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\nrelease_check  %d checks, %d failures\n' "$checks" "$failures"; }

work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-release-check.XXXXXX")" && pwd -P)"
trap 'keep_logs_if_failed "$failures" "$work"; rm -rf "$work"' EXIT

if ! command -v ruby >/dev/null 2>&1; then
    fail "ruby is needed to read the workflows, and is not on PATH"
    summary
    exit 1
fi

# ---- the steps, read out of the workflow ------------------------------------
step_body() { # step_body <text its run: block carries> -> that step's script
    ruby -ryaml -e '
        needle = ARGV[1]
        (YAML.load_file(ARGV[0])["jobs"] || {}).each_value do |job|
            Array(job.is_a?(Hash) ? job["steps"] : nil).each do |s|
                print s["run"].to_s if s.is_a?(Hash) && s["run"].to_s.include?(needle)
            end
        end
    ' "$root/.github/workflows/release-check.yml" "$1"
}

step_if() { # step_if <text its run: block carries> -> that step's if:, if any
    ruby -ryaml -e '
        needle = ARGV[1]
        (YAML.load_file(ARGV[0])["jobs"] || {}).each_value do |job|
            Array(job.is_a?(Hash) ? job["steps"] : nil).each do |s|
                print s["if"].to_s if s.is_a?(Hash) && s["run"].to_s.include?(needle)
            end
        end
    ' "$root/.github/workflows/release-check.yml" "$1"
}

step_index() { # step_index <text its run: block carries> -> its place in the job
    ruby -ryaml -e '
        needle = ARGV[1]
        (YAML.load_file(ARGV[0])["jobs"] || {}).each_value do |job|
            Array(job.is_a?(Hash) ? job["steps"] : nil).each_with_index do |s, i|
                print i if s.is_a?(Hash) && s["run"].to_s.include?(needle)
            end
        end
    ' "$root/.github/workflows/release-check.yml" "$1"
}

step_field() { # step_field <text its run: block carries> <field> -> that step's value
    ruby -ryaml -e '
        needle, field = ARGV[1], ARGV[2]
        (YAML.load_file(ARGV[0])["jobs"] || {}).each_value do |job|
            Array(job.is_a?(Hash) ? job["steps"] : nil).each do |s|
                next unless s.is_a?(Hash) && s["run"].to_s.include?(needle)
                print s[field].to_s
            end
        end
    ' "$root/.github/workflows/release-check.yml" "$1" "$2"
}

step_env() { # step_env <text its run: block carries> <name> -> what it is set to
    ruby -ryaml -e '
        needle, key = ARGV[1], ARGV[2]
        (YAML.load_file(ARGV[0])["jobs"] || {}).each_value do |job|
            Array(job.is_a?(Hash) ? job["steps"] : nil).each do |s|
                next unless s.is_a?(Hash) && s["run"].to_s.include?(needle)
                print((s["env"] || {})[key].to_s)
            end
        end
    ' "$root/.github/workflows/release-check.yml" "$1" "$2"
}

checkout_with() { # checkout_with <with: key> -> the checkout step's value for it
    ruby -ryaml -e '
        key = ARGV[1]
        (YAML.load_file(ARGV[0])["jobs"] || {}).each_value do |job|
            Array(job.is_a?(Hash) ? job["steps"] : nil).each do |s|
                next unless s.is_a?(Hash) && s["uses"].to_s.start_with?("actions/checkout")
                print((s["with"] || {})[key].to_s)
            end
        end
    ' "$root/.github/workflows/release-check.yml" "$1"
}

checkout_index() { # where the checkout sits in its job
    ruby -ryaml -e '
        (YAML.load_file(ARGV[0])["jobs"] || {}).each_value do |job|
            Array(job.is_a?(Hash) ? job["steps"] : nil).each_with_index do |s, i|
                print i if s.is_a?(Hash) && s["uses"].to_s.start_with?("actions/checkout")
            end
        end
    ' "$root/.github/workflows/release-check.yml"
}

body="$work/compare.sh"
if step_body same_source.sh > "$body" 2> "$work/ruby.log" && [ -s "$body" ]; then
    ok "release-check.yml has a step that compares the two records"
else
    fail "release-check.yml has no step running same_source.sh: $(tail -1 "$work/ruby.log")"
    summary
    exit 1
fi

# ---- both artifacts, and the file each one must carry -----------------------
# The comparison is only as good as what the runs upload: an artifact name that
# drifts, or an image artifact that stops carrying the record, makes the step
# read nothing while every producer stays green.
upload() { # upload <workflow file> <artifact name> -> the paths it uploads
    ruby -ryaml -e '
        want = ARGV[1]
        (YAML.load_file(ARGV[0])["jobs"] || {}).each_value do |job|
            Array(job.is_a?(Hash) ? job["steps"] : nil).each do |step|
                next unless step.is_a?(Hash) && step["with"].is_a?(Hash)
                next unless step["with"]["name"].to_s == want
                puts step["with"]["path"].to_s
            end
        end
    ' "$1" "$2"
}
image_paths="$(upload "$root/.github/workflows/headless-proof.yml" voxatl-dmg)"
if printf '%s\n' "$image_paths" | grep -qF 'dist/stage/CHECKS.txt'; then
    ok "the proof uploads dist/stage/CHECKS.txt in the artifact the release check reads"
else
    fail "headless-proof.yml's voxatl-dmg artifact no longer carries dist/stage/CHECKS.txt"
fi
if printf '%s\n' "$image_paths" | grep -qF 'dist/VoxAtl.dmg.sha256'; then
    ok "the proof uploads the digest beside the image, in the same artifact"
else
    fail "headless-proof.yml's voxatl-dmg artifact no longer carries dist/VoxAtl.dmg.sha256: the downloaded image would come with nothing saying which bytes the run published"
fi
aax_paths="$(upload "$root/.github/workflows/aax.yml" aax-record)"
if printf '%s\n' "$aax_paths" | grep -qF 'VoxAtl.aaxplugin.validated.txt'; then
    ok "the AAX run uploads the bundle's validation record as aax-record"
else
    fail "aax.yml's aax-record artifact no longer carries VoxAtl.aaxplugin.validated.txt"
fi
if printf '%s\n' "$aax_paths" | grep -qF 'VoxAtl.aaxplugin.signed.txt'; then
    ok "the AAX run uploads the signer's record beside the guard's"
else
    fail "aax.yml's aax-record artifact no longer carries VoxAtl.aaxplugin.signed.txt, so a release would compare the guard's record and never the signature's"
fi
# The step names the two paths it downloads to; a rename there and a producer
# above would still each be green, and the step would read an empty directory.
for under in image/dist/stage/CHECKS.txt aax/VoxAtl.aaxplugin.validated.txt \
             aax/VoxAtl.aaxplugin.signed.txt; do
    if grep -qF -- "$under" "$body"; then
        ok "the comparison reads $under"
    else
        fail "the comparison does not name $under (a rename in either workflow would go unnoticed)"
    fi
done

# ---- the two runs come from one commit --------------------------------------
# Two ids typed from memory can name runs of different commits, which is the
# mistake this job exists to catch, so the step asks GitHub for the newest
# successful run of each workflow at one commit instead. Its body is run here
# against a stub gh: the question it asks is checked, and so is its refusal when
# one workflow has no run for that commit.
lookup="$work/lookup.sh"
if step_body 'gh run list' > "$lookup" && [ -s "$lookup" ]; then
    ok "a step finds both runs from the commit"
else
    fail "release-check.yml has no step that looks the runs up by commit"
fi

# The dispatch takes a commit, and no longer takes run ids.
inputs="$(ruby -ryaml -e '
    doc = YAML.load_file(ARGV[0])
    dispatch = ((doc["on"] || doc[true]) || {})["workflow_dispatch"] || {}
    print((dispatch["inputs"] || {}).keys.join(" "))
' "$root/.github/workflows/release-check.yml" 2>/dev/null)"
case " $inputs " in
    *" commit "*) ok "the dispatch takes a commit" ;;
    *) fail "the dispatch takes no commit (inputs: ${inputs:-none})" ;;
esac
case " $inputs " in
    *"-run "*) fail "the dispatch still takes run ids ($inputs): a pair of typed ids is the mistake the check exists to catch" ;;
    *) ok "and no run ids to type from memory" ;;
esac
# The one image a release can ship is built on the Mac that holds the
# certificate, so a dispatch has to be able to hand one in: a URL to fetch it
# from, and the hash the build wrote beside it.
case " $inputs " in
    *" image "*) ok "the dispatch can name an image of its own" ;;
    *) fail "the dispatch cannot name an image, so a --notarise build has no way in (inputs: ${inputs:-none})" ;;
esac
case " $inputs " in
    *" sha256 "*) ok "and the hash that pins it" ;;
    *) fail "the dispatch takes an image with no sha256: the job would trust whatever the URL served" ;;
esac

# The proof's run title is the only place a run says how it was built, and the
# dispatch's lookup filters on it: a title that stopped naming the switch would
# make every dispatch find nothing, which is the failure this pin is for.
proof_title="$(ruby -ryaml -e 'print(YAML.load_file(ARGV[0])["run-name"].to_s)' \
    "$root/.github/workflows/headless-proof.yml" 2>/dev/null)"
case "$proof_title" in
    *NOTARISE_RELEASE*notarised*)
        ok "the proof names each run after the build it made" ;;
    *)
        fail "headless-proof.yml's run-name does not say notarised from vars.NOTARISE_RELEASE (got: '${proof_title:-none}'): the dispatch's lookup would never match" ;;
esac

stub="$work/bin"
mkdir -p "$stub"
cat > "$stub/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_CALLS"
case "$*" in
    # The notarised lookup asks for displayTitle and has the jq applied here, so
    # the stub answers what that query would: the notarised id, or nothing.
    *displayTitle*) [ -z "${STUB_NOTARISED:-}" ] || printf '%s\n' "$STUB_NOTARISED" ;;
    *headless-proof.yml*) [ -z "${STUB_IMAGE:-}" ] || printf '%s\n' "$STUB_IMAGE" ;;
    *aax.yml*) [ -z "${STUB_AAX:-}" ] || printf '%s\n' "$STUB_AAX" ;;
esac
STUB
chmod +x "$stub/gh"

sha=0123456789abcdef0123456789abcdef01234567
image_sha=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef

# ---- the checkout is the tree under test -----------------------------------
# verify-image.sh hashes the stage and fingerprints the tools out of the files it
# is run from, and same_source.sh compares the records against that same tree. A
# checkout of the branch head therefore asks both questions of a commit nobody
# released: it fails for a reason that is not the change, or passes because the
# head happens not to have moved. So the commit is resolved once — a dispatch's
# input, or the head_sha of the run that finished — and the checkout takes its ref
# from that step's output, which is also what the run lookup reads.
resolve="$(step_body 'the commit under test is not a')"
resolve_id="$(step_field 'the commit under test is not a' id)"
checkout_ref="$(checkout_with ref)"
if [ -n "$resolve" ]; then
    ok "a step resolves the commit under test"
else
    fail "release-check.yml has no step resolving the commit under test"
fi
if [ -n "$resolve_id" ] && [ "$checkout_ref" = "\${{ steps.$resolve_id.outputs.sha }}" ]; then
    ok "and the checkout is pinned to it rather than to the branch head"
else
    fail "the checkout is not pinned to the resolved commit (ref: '${checkout_ref:-none}')"
fi
if [ "$(step_index 'the commit under test is not a')" -lt "$(checkout_index)" ] 2>/dev/null; then
    ok "before the checkout, so its output exists where the ref reads it"
else
    fail "the resolver does not run before the checkout"
fi
if [ "$(step_env 'the commit under test is not a' GIVEN)" = '${{ inputs.commit }}' ]; then
    ok "a dispatch's commit is the one resolved, when one is named"
else
    fail "the resolver does not read inputs.commit"
fi
if [ "$(step_env 'the commit under test is not a' GIVEN_TAG)" = '${{ inputs.tag }}' ]; then
    ok "and the tag a dispatch names, which is what decides that commit"
else
    fail "the resolver does not read inputs.tag"
fi
if [ "$(step_env 'the commit under test is not a' FINISHED_AT)" = '${{ github.event.workflow_run.head_sha }}' ]; then
    ok "and the automatic half takes the head_sha of the run that finished"
else
    fail "the resolver does not read the finished run's head_sha"
fi
if [ "$(step_env 'gh run list --workflow "$1"' UNDER_TEST)" = "\${{ steps.$resolve_id.outputs.sha }}" ]; then
    ok "and the run lookup asks about that commit, not a second copy of it"
else
    fail "the run lookup resolves its own commit instead of the checked-out one"
fi

# The resolver's own body, run in a checkout that has tags: a dispatch names the
# tag and the commit comes from it, a completion brings the head_sha and the tag
# is read off it, and either way the commit has to be one a v* tag was cut from
# and one main carries. A value gh cannot use is refused here rather than
# becoming "no successful run for it" one step later.
resolve_tree="$work/resolve"
mkdir -p "$resolve_tree"
printf '%s\n' "$resolve" > "$resolve_tree/step.sh"
git -C "$resolve_tree" init -q
git -C "$resolve_tree" symbolic-ref HEAD refs/heads/main
commit_in() { # commit_in <date>: an empty commit in the resolver's tree
    GIT_AUTHOR_DATE="$1" GIT_COMMITTER_DATE="$1" \
        git -C "$resolve_tree" -c user.name=test -c user.email=test@example.test \
        commit -q --allow-empty -m "commit"
}
commit_in '2026-01-01T00:00:00Z'
tagged_sha="$(git -C "$resolve_tree" rev-parse HEAD)"
git -C "$resolve_tree" tag v0.9.2
commit_in '2026-01-02T00:00:00Z'
untagged_sha="$(git -C "$resolve_tree" rev-parse HEAD)"
git -C "$resolve_tree" checkout -q -b side "$tagged_sha"
commit_in '2026-01-03T00:00:00Z'
side_sha="$(git -C "$resolve_tree" rev-parse HEAD)"
git -C "$resolve_tree" tag v0.9.3
git -C "$resolve_tree" checkout -q main
git -C "$resolve_tree" update-ref refs/remotes/origin/main "$untagged_sha"

run_resolve() { # run_resolve <tag> <GIVEN> <FINISHED_AT> <GITHUB_SHA> [event]
    rc=0
    : > "$resolve_tree/out"
    ( cd "$resolve_tree" && GIVEN_TAG="$1" GIVEN="$2" FINISHED_AT="$3" \
        GITHUB_SHA="$4" GITHUB_EVENT_NAME="${5:-workflow_dispatch}" \
        GITHUB_OUTPUT="$resolve_tree/out" bash "$resolve_tree/step.sh" ) \
        > "$resolve_tree/log" 2>&1 || rc=$?
}
if [ -n "$resolve" ]; then
    run_resolve v0.9.2 "" "" "$untagged_sha"
    if [ "$rc" -eq 0 ] && grep -qx "sha=$tagged_sha" "$resolve_tree/out" \
            && grep -qx 'tag=v0.9.2' "$resolve_tree/out"; then
        ok "a dispatch's tag is what its commit is resolved from"
    else
        fail "a named tag does not resolve to its commit (exit $rc)"
    fi
    run_resolve v0.9.2 "$tagged_sha" ffffffffffffffffffffffffffffffffffffffff "$untagged_sha"
    if [ "$rc" -eq 0 ] && grep -qx "sha=$tagged_sha" "$resolve_tree/out"; then
        ok "and a commit agreeing with the tag is accepted, over the other two"
    else
        fail "a commit agreeing with its tag is not the one resolved (exit $rc)"
    fi
    run_resolve "" "" "$tagged_sha" "$untagged_sha" workflow_run
    if [ "$rc" -eq 0 ] && grep -qx "sha=$tagged_sha" "$resolve_tree/out" \
            && grep -qx 'tag=v0.9.2' "$resolve_tree/out"; then
        ok "a completion's commit is resolved with the tag read off it"
    else
        fail "the automatic half resolves no tag (exit $rc)"
    fi
    run_resolve "" "" "$untagged_sha" "$untagged_sha" workflow_run
    if [ "$rc" -eq 1 ] && grep -qF 'no tag points at' "$resolve_tree/log"; then
        ok "and a commit no tag points at is refused"
    else
        fail "an untagged commit is resolved (exit $rc)"
    fi
    run_resolve v0.9.2 0123456789ABCDEF0123456789ABCDEF01234567 "" "$untagged_sha"
    if [ "$rc" -eq 1 ] && grep -qF 'no tag points at' "$resolve_tree/log"; then
        ok "a named commit the tag does not point at is refused, in any case"
    else
        fail "a commit of another tag is accepted (exit $rc)"
    fi
    run_resolve v0.9.2 "" "" "$untagged_sha"
    if [ "$rc" -eq 0 ] && grep -qx "sha=$tagged_sha" "$resolve_tree/out"; then
        ok "the tag decides, not the dispatch's own sha"
    else
        fail "the dispatch's sha wins over its tag (exit $rc)"
    fi
    run_resolve "" "" "" "$untagged_sha"
    if [ "$rc" -eq 1 ] && grep -qF 'dispatched at its tag' "$resolve_tree/log"; then
        ok "a dispatch with no tag is refused, because a release is a tag"
    else
        fail "a dispatch with no tag is resolved (exit $rc)"
    fi
    run_resolve v9.9.9 "" "" "$untagged_sha"
    if [ "$rc" -eq 1 ] && grep -qF 'has no tag' "$resolve_tree/log"; then
        ok "and one this checkout does not carry is refused by name"
    else
        fail "an unknown tag is resolved (exit $rc)"
    fi
    run_resolve v0.9.3 "" "" "$untagged_sha"
    if [ "$rc" -eq 1 ] && grep -qF 'is not on main' "$resolve_tree/log"; then
        ok "a tag cut from a branch main never carried is refused"
    else
        fail "a tag off main is resolved (exit $rc)"
    fi
    run_resolve v0.9.2 not-a-sha "" ""
    if [ "$rc" -eq 1 ] && grep -qF 'is not a hex sha' "$resolve_tree/log"; then
        ok "a commit that is not a sha is refused, naming it"
    else
        fail "a commit that is not a sha is accepted (exit $rc)"
    fi
    run_resolve v0.9.2 0123456 "" ""
    if [ "$rc" -eq 1 ] && grep -qF 'full 40-character sha' "$resolve_tree/log"; then
        ok "and a short one is refused for being short, not as a missing run"
    else
        fail "a short sha is accepted (exit $rc)"
    fi
fi

run_lookup() { # run_lookup <image id or empty> <aax id or empty> <commit> [named image] [named sha]
    rc=0
    : > "$work/calls"
    : > "$work/env"
    ( cd "$work" && PATH="$stub:$PATH" GH_CALLS="$work/calls" \
        GITHUB_ENV="$work/env" GITHUB_SHA="$sha" UNDER_TEST="${3:-$sha}" \
        GIVEN_IMAGE="${4:-}" GIVEN_SHA="${5:-}" \
        STUB_IMAGE="$1" STUB_AAX="$2" STUB_NOTARISED="${NOTARISED:-}" \
        bash "$lookup" ) > "$work/out" 2>&1 || rc=$?
}

# A dispatch now wants the run that was built with the certificate, so the cases
# that expect an image run say which one that is; the ad-hoc ids they pass stay
# what a newer run of the same commit would be.
NOTARISED=4111
run_lookup 4111 4222 ""
if [ "$rc" -eq 0 ]; then
    ok "a successful run of each workflow exits 0"
else
    fail "a successful run of each workflow exits 0 (got $rc: $(tail -1 "$work/out"))"
fi
if grep -qx 'IMAGE_RUN=4111' "$work/env" && grep -qx 'AAX_RUN=4222' "$work/env"; then
    ok "and hands both ids to the steps that download them"
else
    fail "and hands both ids on (env: $(tr '\n' ' ' < "$work/env"))"
fi
for asked in headless-proof.yml aax.yml "--commit $sha" "--status success"; do
    if grep -qF -- "$asked" "$work/calls"; then
        ok "it asks for $asked"
    else
        fail "it does not ask for $asked (calls: $(tr '\n' ' ' < "$work/calls"))"
    fi
done

# A run of each has to be the thing the downloads use: an id found and then not
# passed on is the same as no lookup at all.
downloads="$(step_body 'gh run download')"
if printf '%s\n' "$downloads" | grep -qF '"$IMAGE_RUN"' \
        && printf '%s\n' "$downloads" | grep -qF '"$AAX_RUN"'; then
    ok "the downloads take the ids the lookup found"
else
    fail "the downloads do not take the ids the lookup found"
fi

# ---- fetching the image a dispatch named ------------------------------------
# curl, hdiutil and shasum are the three things this step asks of the machine, so
# they are stubs here: what is decided is the order (fetch, hash, read the
# record), the file the record lands in, and that a hash that does not match or
# an image with no record stops the job rather than being verified anyway.
# The pipe is what tells this step's digest check from the proof's, which calls
# shasum without one: before the pipe, the digest step added for the proof's
# artifact matched here too and the fetch case ran both bodies in one shell.
fetch="$(step_body '| shasum -a 256 -c -')"
if [ -n "$fetch" ]; then
    ok "a step fetches the image a dispatch named and checks its hash"
else
    fail "release-check.yml has no step fetching a named image"
fi
fetch_condition="$(step_if '| shasum -a 256 -c -')"
if [ "$fetch_condition" = "env.IMAGE_SOURCE == 'given'" ]; then
    ok "and it runs only for a named image"
else
    fail "the fetch step does not run only for a named image (if: '${fetch_condition:-none}')"
fi
download_condition="$(step_if 'gh run download')"
if [ "$download_condition" = "env.IMAGE_SOURCE == 'proof'" ]; then
    ok "as its download counterpart runs only for the proof's"
else
    fail "the proof's download is not held to IMAGE_SOURCE=proof (if: '${download_condition:-none}')"
fi
fetch_tree="$work/given-image"
mkdir -p "$fetch_tree/bin"
cat > "$fetch_tree/bin/curl" <<'STUB'
#!/bin/sh
out=""
while [ $# -gt 0 ]; do [ "$1" = "-o" ] && { out="$2"; shift; }; shift; done
[ "${CURL_RC:-0}" = 0 ] || exit "${CURL_RC}"
printf 'not really a disk image\n' > "$out"
STUB
cat > "$fetch_tree/bin/shasum" <<'STUB'
#!/bin/sh
cat >/dev/null
exit "${SHASUM_RC:-0}"
STUB
cat > "$fetch_tree/bin/hdiutil" <<'STUB'
#!/bin/sh
case "${1:-}" in
    detach) exit 0 ;;
    attach)
        mnt=""; prev=""
        for a in "$@"; do [ "$prev" = "-mountpoint" ] && mnt="$a"; prev="$a"; done
        [ -n "$mnt" ] || exit 1
        [ "${NO_RECORD:-0}" = 1 ] \
            || printf 'commit          %s\nsignature       Developer ID Application: VoxAtl Ltd (ABCDE12345)\n' \
                "${RECORD_COMMIT:-0123456789ab}" > "$mnt/CHECKS.txt"
        exit 0 ;;
esac
exit 0
STUB
chmod +x "$fetch_tree/bin/curl" "$fetch_tree/bin/shasum" "$fetch_tree/bin/hdiutil"
printf '%s\n' "$fetch" > "$fetch_tree/step.sh"
run_fetch() { # run_fetch <shasum status> <1 = no record> [record's commit] [under test]
    rc=0
    rm -rf "$fetch_tree/image"
    ( cd "$fetch_tree" && PATH="$fetch_tree/bin:$PATH" \
        URL=https://example.test/VoxAtl.dmg SHA="$image_sha" \
        SHASUM_RC="$1" NO_RECORD="$2" RECORD_COMMIT="${3:-0123456789ab}" \
        UNDER_TEST="${4:-$sha}" bash "$fetch_tree/step.sh" ) > "$fetch_tree/out" 2>&1 || rc=$?
}
run_fetch 0 0
if [ "$rc" -eq 0 ] && [ -f "$fetch_tree/image/dist/VoxAtl.dmg" ] \
        && grep -qF 'Developer ID Application' "$fetch_tree/image/dist/stage/CHECKS.txt"; then
    ok "a named image lands where the refusals and the verifier expect it, with its own record"
else
    fail "a named image does not land as the proof's does (exit $rc: $(tail -1 "$fetch_tree/out"))"
fi
if grep -qF "and its identity: Developer ID Application" "$fetch_tree/out"; then
    ok "and the step says which identity the record it read names"
else
    fail "the step does not say what the record names ($(tail -1 "$fetch_tree/out"))"
fi
# An image built at another commit is the ordinary slip, and every later check
# reports it as something else: the stage hash and each tool fingerprint disagree,
# all thirty-nine truths that never say "different commit". The record is inside
# the image, so this is as early as it can be asked — after the mount that reads
# it, ahead of the verifier's own mount and checks.
run_fetch 0 0 91a0bb3c55de
if [ "$rc" -ne 0 ] && grep -qF 'different commit' "$fetch_tree/out" \
        && grep -qF '91a0bb3c55de' "$fetch_tree/out" \
        && grep -qF "$sha" "$fetch_tree/out"; then
    ok "an image of another commit is refused as that, naming both commits"
else
    fail "an image of another commit is left to the fingerprints (exit $rc: $(tail -1 "$fetch_tree/out"))"
fi
if [ ! -f "$fetch_tree/image/dist/stage/CHECKS.txt" ]; then
    fail "the refusal for another commit still left nothing to verify"
else
    ok "and its record is still the one the step copied out, unchanged"
fi
# The gate is about the commit and nothing else: a tree that had moved since still
# names the commit its image was built at, and the pair comparison refuses that
# line later, where both records are in hand to say why.
run_fetch 0 0 '0123456789ab, with changes since that commit'
if [ "$rc" -eq 0 ]; then
    ok "a record whose tree had moved still passes this gate"
else
    fail "a record that names its commit with changes since is refused here (exit $rc: $(tail -1 "$fetch_tree/out"))"
fi
run_fetch 0 0 'no commit to name: not a repository, or one with no commits yet'
if [ "$rc" -ne 0 ] && grep -qF 'names no commit' "$fetch_tree/out"; then
    ok "a record naming no commit at all is refused, saying so"
else
    fail "a record with no commit line is taken as a match (exit $rc: $(tail -1 "$fetch_tree/out"))"
fi
run_fetch 1 0
if [ "$rc" -ne 0 ]; then
    ok "a hash that does not match stops the job"
else
    fail "an image whose hash does not match is verified anyway"
fi
run_fetch 0 1
if [ "$rc" -ne 0 ] && grep -qF 'carries no CHECKS.txt' "$fetch_tree/out"; then
    ok "an image carrying no record is refused, naming what it lacks"
else
    fail "an image with no CHECKS.txt is read as a pair (exit $rc: $(tail -1 "$fetch_tree/out"))"
fi

# The image a dispatch pairs is the one the certificate built, not the newest
# proof run: an ad-hoc rebuild of the same commit is newer by definition, and the
# pair would be refused on its record while the notarised run sat beside it.
NOTARISED=4109
run_lookup 4111 4222 ""
if [ "$rc" -eq 0 ] && grep -qx 'IMAGE_RUN=4109' "$work/env"; then
    ok "an ad-hoc run newer than the notarised one does not shadow it"
else
    fail "the newest proof run is taken even though it is ad-hoc (exit $rc, env: $(tr '\n' ' ' < "$work/env"))"
fi
if grep -qF 'displayTitle' "$work/calls" && grep -qF 'notarised' "$work/calls"; then
    ok "and the run's own title is what picks it"
else
    fail "the lookup does not ask for the run title (calls: $(tr '\n' ' ' < "$work/calls"))"
fi
# Nothing notarised for the commit is a refusal naming the variable, not a pair
# with whatever ad-hoc run happens to be there.
NOTARISED=""
run_lookup 4111 4222 ""
if [ "$rc" -eq 1 ] && grep -qF 'NOTARISE_RELEASE' "$work/out" \
        && ! grep -q '^IMAGE_RUN=' "$work/env"; then
    ok "a dispatch with only ad-hoc runs refuses, naming NOTARISE_RELEASE"
else
    fail "a dispatch with only ad-hoc runs pairs one anyway (exit $rc, env: $(tr '\n' ' ' < "$work/env"))"
fi
NOTARISED=""

# One workflow with no successful run for the commit is a refusal that names it:
# the ordinary way to meet it is dispatching while the proof is still building.
NOTARISED=4111
run_lookup 4111 "" ""
if [ "$rc" -eq 1 ]; then
    ok "no AAX run for the commit exits 1"
else
    fail "no AAX run for the commit exits 1 (got $rc)"
fi
if grep -qF 'no successful aax.yml run' "$work/out"; then
    ok "and names the workflow it could not find"
else
    fail "and names the workflow it could not find ($(tail -1 "$work/out"))"
fi

# A named commit is the one asked about, not the dispatch's own.
NOTARISED=4111
run_lookup 4111 4222 91a0bb3c55de
if grep -qF -- '--commit 91a0bb3c55de' "$work/calls"; then
    ok "a named commit is the one asked about"
else
    fail "a named commit is the one asked about (calls: $(tr '\n' ' ' < "$work/calls"))"
fi

# ---- the image a person hands in -------------------------------------------
# No runner can build a --notarise image, so a dispatch may name one: the lookup
# then asks GitHub for no headless run at all, and the AAX run is still found by
# commit because a release pairs the two artefacts.
run_lookup "" 4222 "" "https://example.test/VoxAtl.dmg" "$image_sha"
if [ "$rc" -eq 0 ]; then
    ok "an image named by the dispatch needs no headless run"
else
    fail "an image named by the dispatch still needs a headless run (exit $rc: $(tail -1 "$work/out"))"
fi
if grep -qx 'IMAGE_SOURCE=given' "$work/env" && ! grep -q '^IMAGE_RUN=' "$work/env" \
        && grep -qx 'AAX_RUN=4222' "$work/env"; then
    ok "and the steps are told to fetch it while the bundle still comes from its run"
else
    fail "the given image is not handed to the steps that fetch it (env: $(tr '\n' ' ' < "$work/env"))"
fi
if ! grep -qF 'headless-proof.yml' "$work/calls"; then
    ok "and no headless run is looked for, because there is nothing there to find"
else
    fail "the lookup still asks for a headless run after the dispatch named an image"
fi

# The URL, the hash and the AAX run are the three things nothing else vouches
# for, so each missing or wrong one is a refusal that says which it was.
run_lookup "" 4222 "" "https://example.test/VoxAtl.dmg" ""
if [ "$rc" -eq 1 ] && grep -qF 'sha256' "$work/out"; then
    ok "an image with no sha256 is refused, naming what is missing"
else
    fail "an image with no sha256 is accepted (exit $rc: $(tail -1 "$work/out"))"
fi
run_lookup "" 4222 "" "https://example.test/VoxAtl.dmg" "png"
if [ "$rc" -eq 1 ] && grep -qF 'hex digest' "$work/out"; then
    ok "a sha256 that is not a digest is refused too"
else
    fail "a sha256 that is not a digest is accepted (exit $rc: $(tail -1 "$work/out"))"
fi
run_lookup "" 4222 "" "https://example.test/VoxAtl.dmg" "${image_sha%?}"
if [ "$rc" -eq 1 ] && grep -qF 'dist/VoxAtl.dmg.sha256' "$work/out"; then
    ok "a sha256 of the wrong length is refused, naming the file it should have come from"
else
    fail "a truncated sha256 is accepted (exit $rc: $(tail -1 "$work/out"))"
fi
run_lookup "" 4222 "" "http://example.test/VoxAtl.dmg" "$image_sha"
if [ "$rc" -eq 1 ] && grep -qF 'https URL' "$work/out"; then
    ok "an image URL that is not https is refused"
else
    fail "an http image URL is fetched anyway (exit $rc: $(tail -1 "$work/out"))"
fi

# And the pair is still a pair: a named image does not excuse a bundle from
# another commit, or from nowhere.
run_lookup "" "" "" "https://example.test/VoxAtl.dmg" "$image_sha"
if [ "$rc" -eq 1 ] && grep -qF 'no successful aax.yml run' "$work/out"; then
    ok "a named image with no bundle run is still refused by workflow name"
else
    fail "a named image pairs with no bundle run (exit $rc: $(tail -1 "$work/out"))"
fi

# ---- the same check, without a person dispatching it -----------------------
# The half that has to work here is the automatic one: whichever producer finishes
# second holds both runs, and the one that finishes first must not look like a
# refusal — a tag would then be red until both ended and the pair would never be
# compared. A failed producer has nothing to pair and says so.
wr="$(ruby -ryaml -e '
    doc = YAML.load_file(ARGV[0])
    wr = ((doc["on"] || doc[true]) || {})["workflow_run"] || {}
    Array(wr["workflows"]).each { |name| puts "fires #{name}" }
    puts "types " + Array(wr["types"]).join(",")
' "$root/.github/workflows/release-check.yml" 2>/dev/null)"
for producer in aax.yml headless-proof.yml; do
    producer_name="$(sed -n 's/^name: *//p' "$root/.github/workflows/$producer")"
    if printf '%s\n' "$wr" | grep -qxF -- "fires $producer_name"; then
        ok "it fires when $producer finishes, by the name that workflow calls itself"
    else
        fail "it does not fire when $producer finishes ($producer_name is not in workflow_run.workflows)"
    fi
done
# And the other way: a name left in the trigger after a producer was renamed is
# a subscription that fires nothing. Every name it lists has to be a workflow in
# the tree, not only the two the loop above knows by file name.
if ! orphans="$(ruby -ryaml -e '
        dir = ARGV[0]
        doc = YAML.load_file(File.join(dir, "release-check.yml"))
        wr = ((doc["on"] || doc[true]) || {})["workflow_run"] || {}
        known = Dir[File.join(dir, "*.yml")].map do |path|
            other = (YAML.load_file(path) rescue nil)
            other["name"].to_s if other.is_a?(Hash) && other["name"]
        end.compact
        puts (Array(wr["workflows"]).map(&:to_s) - known).join(", ")
    ' "$root/.github/workflows" 2>/dev/null)"; then
    fail "the trigger could not be read from release-check.yml"
elif [ -z "$orphans" ]; then
    ok "and every name it waits on is a workflow that exists"
else
    fail "its workflow_run trigger waits on a name nothing in the tree carries: $orphans"
fi
if printf '%s\n' "$wr" | grep -qx 'types completed'; then
    ok "and only on a completed run, so a half-finished one is never read"
else
    fail "workflow_run does not listen for completed runs ($(printf '%s' "$wr" | tr '\n' ' '))"
fi
job_if="$(ruby -ryaml -e '
    (YAML.load_file(ARGV[0])["jobs"] || {}).each_value { |job| print job["if"].to_s }
' "$root/.github/workflows/release-check.yml" 2>/dev/null)"
case "$job_if" in
    *workflow_run.event*push*) ok "and a pull request's run stops before the downloads, where no image exists" ;;
    *) fail "the job runs on every completion, including a pull request's: $job_if" ;;
esac

run_event() { # run_event <image id or empty> <aax id or empty> <head sha> <conclusion>
    rc=0
    : > "$work/calls"
    : > "$work/env"
    ( cd "$work" && PATH="$stub:$PATH" GH_CALLS="$work/calls" \
        GITHUB_ENV="$work/env" GITHUB_SHA="$sha" UNDER_TEST="${3:-$sha}" \
        GITHUB_EVENT_NAME=workflow_run FINISHED="$4" \
        STUB_IMAGE="$1" STUB_AAX="$2" STUB_NOTARISED="${NOTARISED:-}" \
        bash "$lookup" ) > "$work/out" 2>&1 || rc=$?
}

# The automatic half is a source check on a tag's pair, not a choice of what to
# ship: it keeps the newest successful run even when an older one was notarised.
NOTARISED=4109
run_event 4111 4222 91a0bb3c55de success
if [ "$rc" -eq 0 ] && grep -qx 'IMAGE_RUN=4111' "$work/env"; then
    ok "a tag's pairing still takes the newest run of the commit"
else
    fail "the automatic half now filters by title (env: $(tr '\n' ' ' < "$work/env"))"
fi
if ! grep -qF 'displayTitle' "$work/calls"; then
    ok "and asks nothing about how the run was built"
else
    fail "the automatic half asks for run titles, which would leave a tag unpaired when the newest is ad-hoc"
fi
NOTARISED=""
run_event 4111 4222 91a0bb3c55de success
if [ "$rc" -eq 0 ] && grep -qx 'AAX_RUN=4222' "$work/env"; then
    ok "a finished producer with both runs pairs them"
else
    fail "a finished producer with both runs pairs them (exit $rc: $(tail -1 "$work/out"))"
fi
if grep -qF -- '--commit 91a0bb3c55de' "$work/calls"; then
    ok "and asks about the commit that run was for, not the dispatch's"
else
    fail "and asks about the commit that run was for (calls: $(tr '\n' ' ' < "$work/calls"))"
fi

# The same missing run that a dispatch refuses is a notice here.
run_event 4111 "" 91a0bb3c55de success
if [ "$rc" -eq 0 ] && ! grep -q '^AAX_RUN=' "$work/env"; then
    ok "a counterpart that has not finished yet is a notice, not a refusal"
else
    fail "a counterpart that has not finished yet is a notice (exit $rc: $(tail -1 "$work/out"))"
fi
if grep -qF 'aax.yml run for 91a0bb3c55de yet' "$work/out"; then
    ok "and says which workflow it is waiting for, and for which commit"
else
    fail "and says what it is waiting for ($(tail -1 "$work/out"))"
fi

run_event "" "" 91a0bb3c55de failure
if [ "$rc" -eq 0 ] && [ ! -s "$work/env" ] && grep -qF 'did not succeed' "$work/out"; then
    ok "a producer that failed names no pair and says why"
else
    fail "a producer that failed is read as a pair (exit $rc, env: $(tr '\n' ' ' < "$work/env"))"
fi

# ---- the refusals, on records laid out as the downloads leave them ----------
# same_source.sh is called by relative path, so the stub tree stands where the
# job stands: tools/ beside image/ and aax/.
tree="$work/release"
mkdir -p "$tree/image/dist/stage" "$tree/aax"
ln -s "$root/tools" "$tree/tools"
commit=4d2b1c9e77a0
printf 'commit          %s\n' "$commit" > "$tree/image/dist/stage/CHECKS.txt"
printf 'commit          %s\nchecks          117, no failures\n' "$commit" \
    > "$tree/aax/VoxAtl.aaxplugin.validated.txt"

run_step() { # run_step <label> <exit it must take> <words its output must carry>
    local label="$1" want="$2" needle="$3" rc=0
    ( cd "$tree" && bash "$body" ) > "$work/out" 2>&1 || rc=$?
    if [ "$rc" = "$want" ]; then ok "$label exits $want"
    else fail "$label exits $want (got $rc)"; fi
    if grep -qF -- "$needle" "$work/out"; then ok "$label says why"
    else fail "$label says why (no \"$needle\" in its output)"; fi
}

run_step "two records from one commit" 0 "same source  $commit"

# The automatic half's ordinary pair: both artefacts are ad-hoc on a tag with no
# certificate and no PACE credentials, and the comparison is a source check there
# — so the guard's record carrying --allow-adhoc must still compare. The refusal
# for that record is in the dispatch-only step, not in this one.
printf 'commit          %s\nchecks          117, no failures, --allow-adhoc\n' "$commit" \
    > "$tree/aax/VoxAtl.aaxplugin.validated.txt"
run_step "an ad-hoc pair the automatic half compares" 0 "same source  $commit"

# The seam itself: each record is well formed, and they describe two builds.
printf 'commit          91a0bb3c55de\nchecks          117, no failures\n' \
    > "$tree/aax/VoxAtl.aaxplugin.validated.txt"
run_step "a bundle from another commit" 1 \
    "the image names $commit and the bundle 91a0bb3c55de"

# A bundle built from a changed tree has no commit to stand on, whatever it
# names: the image may be clean and the pair still not one source.
printf 'commit          %s, with changes since that commit\n' "$commit" \
    > "$tree/aax/VoxAtl.aaxplugin.validated.txt"
run_step "a bundle built from a changed tree" 1 "not from a clean checkout"

# A missing record is not a pass: nothing says which sources the bundle came
# from, which is the failure mode a download directory can produce.
rm "$tree/aax/VoxAtl.aaxplugin.validated.txt"
run_step "no bundle record at all" 1 "is not there"

# A run that signed uploads both records, and the signer's is the one compared:
# a release points at the signature, so a pair that agrees on the guard's record
# and disagrees on the signer's is not one source.
printf 'commit          %s\n' "$commit" \
    > "$tree/aax/VoxAtl.aaxplugin.validated.txt"
printf 'sha256          21b8\ncommit          %s\n' "$commit" \
    > "$tree/aax/VoxAtl.aaxplugin.signed.txt"
run_step "a signed bundle from the image's commit" 0 \
    "comparing VoxAtl.aaxplugin.signed.txt"
if grep -qF "same source  $commit" "$work/out"; then
    ok "and the pair passes on the signed record"
else
    fail "and the pair passes on the signed record (got: $(tail -1 "$work/out"))"
fi

printf 'commit          91a0bb3c55de\n' > "$tree/aax/VoxAtl.aaxplugin.signed.txt"
run_step "a signed bundle from another commit, beside a guard record that agrees" 1 \
    "the image names $commit and the bundle 91a0bb3c55de"

# The pair can also agree on the commit and disagree on who signed it. Both
# records carry the `signature` line they were signed under, and a release names
# one signature: the comparison holds the identities to each other as well, so a
# bundle signed by another Developer ID is refused before either file is mounted.
id_a='Developer ID Application: Example Ltd (ABCDE12345)'
id_b='Developer ID Application: Someone Else (ABCDE12345)'
printf 'commit          %s\nsignature       %s\n' "$commit" "$id_a" \
    > "$tree/aax/VoxAtl.aaxplugin.signed.txt"
printf 'commit          %s\nsignature       %s\n' "$commit" "$id_a" \
    > "$tree/image/dist/stage/CHECKS.txt"
run_step "a pair signed by one identity" 0 "same identity  $id_a"
printf 'commit          %s\nsignature       %s\n' "$commit" "$id_b" \
    > "$tree/aax/VoxAtl.aaxplugin.signed.txt"
run_step "a pair signed by two identities" 1 "a release carries one signature"
if grep -qF "and the bundle as '$id_b'" "$work/out"; then
    ok "and it names the signature the bundle carries against the image's"
else
    fail "and it names the signature the bundle carries against the image's (got: $(tail -1 "$work/out"))"
fi
# Back to the records the cases after this one set up on their own terms.
printf 'commit          %s\n' "$commit" > "$tree/image/dist/stage/CHECKS.txt"

# ---- the image's record, on a dispatch --------------------------------------
# A dispatch is a person asking for a release pair, so the image's record has to
# name an identity a release can ship under. An ad-hoc signature is the one every
# runner makes, and it describes an image that opens on the Mac that built it and
# nowhere else; the record's own line says so, and it is the cheap refusal, made
# before the bundle is even downloaded. The file answers the same question more
# slowly and more strictly, through tools/verify-image.sh's --release mode, and
# that step is held to a dispatch too: every runner image is ad-hoc, so running
# it unconditionally would refuse the automatic half's pair.
ship="$(step_body 'signature="$(sed')"
if [ -n "$ship" ]; then
    ok "a step holds the image's record to an identity a release can ship under"
else
    fail "release-check.yml has no step reading the image record's signature line: an ad-hoc record would be paired and called a release"
fi
condition="$(step_if 'signature="$(sed')"
if [ "$condition" = "github.event_name == 'workflow_dispatch'" ]; then
    ok "and only a dispatch runs it"
else
    fail "the identity refusal is not dispatch-only (if: '${condition:-none}'): it would refuse the automatic half, whose pairing is a source check"
fi
# The record is a claim about the file, and `--release` is the question the file
# answers: it mounts the image and refuses an ad-hoc signature or a missing
# ticket, which is what a record naming a Developer ID cannot prove by itself.
# The step body is run against a stub verifier, so the flag, the path and a
# refusal that fails the job are decided here rather than in a workflow nobody
# can run.
#
# No case asks whether such a step exists: the body below is what gets executed,
# and a workflow without the step leaves an empty script whose stub never runs, so
# the args assertion fails on a missing file. A separate grep would pass and fail
# with the same input and only add a way to be wrong about it.
verify_step="$(step_body 'verify-image.sh --release')"
verify_condition="$(step_if 'verify-image.sh --release')"
if [ "$verify_condition" = "github.event_name == 'workflow_dispatch'" ]; then
    ok "and only a dispatch runs it, so the automatic half still pairs"
else
    fail "the release-mode step is not dispatch-only (if: '${verify_condition:-none}'): it would refuse every tag's image"
fi
# The record is the claim; the file is what a downloader gets. The claim is
# refused first, so a dispatch naming an image whose record is ad-hoc or silent
# does not pay to mount and signature-check it — and the verifier cannot start
# holding the file to an identity the record never named. The order is the step
# list's, so it is read from there rather than from the prose that says it.
if [ "${verify_condition:-}" = "${condition:-}" ] && [ -n "${condition:-}" ]; then
    ok "and is gated exactly as the record check is, so neither runs without the other"
else
    fail "the verifier and the record check are gated differently (record: '${condition:-none}', verifier: '${verify_condition:-none}')"
fi
record_index="$(step_index 'signature="$(sed')"
verify_index="$(step_index 'verify-image.sh --release')"
if [ -n "$record_index" ] && [ -n "$verify_index" ] && [ "$record_index" -lt "$verify_index" ]; then
    ok "and runs after the record's signature is refused, so a refused image is never mounted"
else
    fail "the release verifier does not follow the record's signature check (record at ${record_index:-none}, verifier at ${verify_index:-none}): the file would be checked before the claim, or a refused record would still mount the image"
fi
verify_tree="$work/verify"
mkdir -p "$verify_tree/tools" "$verify_tree/image/dist"
cat > "$verify_tree/tools/verify-image.sh" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" > "$VERIFY_ARGS"
exit "${VERIFY_RC:-0}"
STUB
chmod +x "$verify_tree/tools/verify-image.sh"
printf '%s\n' "$verify_step" > "$verify_tree/step.sh"
run_verify() { # run_verify <what the stub verifier answers>
    rc=0
    ( cd "$verify_tree" && VERIFY_ARGS="$verify_tree/args" VERIFY_RC="$1" \
        bash "$verify_tree/step.sh" ) > "$verify_tree/out" 2>&1 || rc=$?
}
run_verify 0
if [ "$(cat "$verify_tree/args" 2>/dev/null)" = "--release image/dist/VoxAtl.dmg" ]; then
    ok "and asks about the downloaded image, in release mode"
else
    fail "the step does not run verify-image.sh --release on image/dist/VoxAtl.dmg (args: $(cat "$verify_tree/args" 2>/dev/null))"
fi
if [ "$rc" -eq 0 ]; then
    ok "a release image passes it"
else
    fail "a release image passes that step (exit $rc: $(tail -1 "$verify_tree/out"))"
fi
run_verify 1
if [ "$rc" -ne 0 ]; then
    ok "an image the release mode refuses fails the job"
else
    fail "the verifier's refusal does not fail the job"
fi

ship_tree="$work/ship"
mkdir -p "$ship_tree/image/dist/stage"
record_file="$ship_tree/image/dist/stage/CHECKS.txt"
printf '%s\n' "$ship" > "$ship_tree/step.sh"
run_ship() { # run_ship <signature line, or empty> [version] [tag]
    if [ -n "$1" ]; then
        printf 'commit          %s\nversion         %s\nsignature       %s\n' \
            "$commit" "${2:-0.9.2}" "$1" > "$record_file"
    else
        printf 'commit          %s\nversion         %s\n' \
            "$commit" "${2:-0.9.2}" > "$record_file"
    fi
    rc=0
    ( cd "$ship_tree" && TAG="${3:-v0.9.2}" bash "$ship_tree/step.sh" ) \
        > "$ship_tree/out" 2>&1 || rc=$?
}

run_ship "Developer ID Application: VoxAtl Ltd (ABCDE12345)"
if [ "$rc" -eq 0 ] && grep -qF 'the record names a Developer ID' "$ship_tree/out"; then
    ok "a record naming a Developer ID passes, and the step says which one"
else
    fail "a record naming a Developer ID passes that step (exit $rc: $(tail -1 "$ship_tree/out"))"
fi

run_ship "ad-hoc: runs on this Mac only"
if [ "$rc" -ne 0 ] && grep -qF 'ad-hoc' "$ship_tree/out" \
        && grep -qF -- '--notarise' "$ship_tree/out"; then
    ok "an ad-hoc record is refused, naming the build that would not be"
else
    fail "an ad-hoc record is refused, naming --notarise (exit $rc: $(tail -1 "$ship_tree/out"))"
fi

run_ship ""
if [ "$rc" -ne 0 ] && grep -qF 'states no signature' "$ship_tree/out"; then
    ok "a record that states no signature is refused"
else
    fail "a record with no signature line is refused (exit $rc: $(tail -1 "$ship_tree/out"))"
fi

run_ship "Apple Development: Someone (ABCDE12345)"
if [ "$rc" -ne 0 ] && grep -qF 'not an identity this check knows' "$ship_tree/out"; then
    ok "an identity the check does not know is refused by name"
else
    fail "an unknown signature line is refused (exit $rc: $(tail -1 "$ship_tree/out"))"
fi

# The record's version is the tag's, without the v: a release is a tag, and an
# image built from another version is another release however signed it is.
run_ship "Developer ID Application: VoxAtl Ltd (ABCDE12345)" 0.9.2 v0.9.3
if [ "$rc" -ne 0 ] && grep -qF 'is a build of another version' "$ship_tree/out"; then
    ok "a record whose version is not the tag's is refused, naming both"
else
    fail "a record of another version passes (exit $rc: $(tail -1 "$ship_tree/out"))"
fi

# ---- the bundle's record, on a dispatch -------------------------------------
# The guard's record is written for the ad-hoc bundle the build leaves, and says
# so on its checks line; only the signer's record names a bundle Pro Tools loads.
# A dispatch therefore refuses a pair leaning on the guard's record alone, while
# the automatic half keeps pairing whichever record the run uploaded — a tag's
# AAX run is ad-hoc unless PACE's credentials are there.
bundle_step="$(step_body '--allow-adhoc')"
if [ -n "$bundle_step" ]; then
    ok "a step holds the bundle's record to one a release can ship"
else
    fail "release-check.yml has no step refusing the guard's record for an ad-hoc bundle: a release could pair a bundle Pro Tools will not load"
fi
bundle_condition="$(step_if '--allow-adhoc')"
if [ "$bundle_condition" = "github.event_name == 'workflow_dispatch'" ]; then
    ok "and only a dispatch runs that one too"
else
    fail "the bundle-record refusal is not dispatch-only (if: '${bundle_condition:-none}')"
fi
# The two refusals answer one question about two artefacts, and neither is worth
# much alone: an ad-hoc image with a signed bundle, or a Developer ID image with
# a guard record, still describes a release nobody can install both halves of.
# Both being dispatch-only is what the automatic half depends on, so the pair is
# held to the same condition rather than each to its own literal.
if [ "${condition:-}" = "${bundle_condition:-}" ] && [ -n "${condition:-}" ]; then
    ok "and carries the image refusal's own condition, so the pair cannot drift"
else
    fail "the two dispatch refusals differ (image: '${condition:-none}', bundle: '${bundle_condition:-none}'): one artefact would be held to a release and the other not"
fi

aax_tree="$work/aax-record"
mkdir -p "$aax_tree/aax"
printf '%s\n' "$bundle_step" > "$aax_tree/step.sh"
guard="$aax_tree/aax/VoxAtl.aaxplugin.validated.txt"
signed="$aax_tree/aax/VoxAtl.aaxplugin.signed.txt"
run_bundle() { # run_bundle <the guard's checks line> <a signed record: 1 or 0>
    printf 'sha256          21b8\ncommit          %s\nchecks          %s\n' \
        "$commit" "$1" > "$guard"
    rm -f "$signed"
    [ "$2" = 0 ] \
        || printf 'sha256          33c4\nsignature       Developer ID Application: PACE (ABCDE12345)\n' > "$signed"
    rc=0
    ( cd "$aax_tree" && bash "$aax_tree/step.sh" ) > "$aax_tree/out" 2>&1 || rc=$?
}

run_bundle "117, no failures, --allow-adhoc" 0
if [ "$rc" -ne 0 ] && grep -qF 'sign-aax.sh' "$aax_tree/out"; then
    ok "the guard's record for an ad-hoc bundle is refused, naming the signer"
else
    fail "the guard's record for an ad-hoc bundle is refused (exit $rc: $(tail -1 "$aax_tree/out"))"
fi

run_bundle "117, no failures, --allow-adhoc" 1
if [ "$rc" -eq 0 ] && grep -qF 'the run signed the bundle' "$aax_tree/out"; then
    ok "a run that signed came with the record a release reads, and is not refused"
else
    fail "a signed run's pair is refused (exit $rc: $(tail -1 "$aax_tree/out"))"
fi

run_bundle "117, no failures" 0
if [ "$rc" -eq 0 ]; then
    ok "a guard record from a bundle read without --allow-adhoc passes"
else
    fail "a guard record without --allow-adhoc is refused (exit $rc: $(tail -1 "$aax_tree/out"))"
fi

# The flag has to be carried, not merely named. Before the comma-delimited match
# this line was refused for saying the bundle was read without the flag, which is
# the opposite of what it reports.
run_bundle "117, no failures, read without --allow-adhoc" 0
if [ "$rc" -eq 0 ]; then
    ok "a checks line that names the flag without carrying it is not a refusal"
else
    fail "a checks line naming --allow-adhoc without the flag refuses (exit $rc: $(tail -1 "$aax_tree/out"))"
fi

# ---- each record, held to the run that uploaded it --------------------------
# Nothing in the checkout ties a record to the run it arrived from, and two
# records that agree with each other can both be from some other run — a stale
# artifact, or a record typed by hand. So each run's own head_sha is asked of
# GitHub and held to the commit its record claims, before the pair is compared.
heads="$(step_body 'gh run view')"
if [ -n "$heads" ]; then
    ok "a step holds each record to the head_sha of the run that uploaded it"
else
    fail "release-check.yml never asks which commit a run was for: matching records would pass from any run"
fi
heads_at="$(step_index 'gh run view')"
same_at="$(step_index 'same_source' 2>/dev/null)"
if [ -n "$heads_at" ] && [ -n "$same_at" ] && [ "$heads_at" -lt "$same_at" ]; then
    ok "and it runs before the pair is compared, so a stale record cannot get that far"
else
    fail "the head_sha check is at ${heads_at:-none} and the comparison at ${same_at:-none}"
fi

heads_tree="$work/heads"
mkdir -p "$heads_tree/image/dist/stage" "$heads_tree/aax" "$heads_tree/bin"
printf '%s\n' "$heads" > "$heads_tree/step.sh"
cat > "$heads_tree/bin/gh" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$GH_CALLS"
case "$*" in
    *"view 7001"*) printf '%s\n' "${IMAGE_HEAD-}" ;;
    *"view 7002"*) printf '%s\n' "${AAX_HEAD-}" ;;
esac
STUB
chmod +x "$heads_tree/bin/gh"
write_records() { # write_records <image commit> <bundle commit>
    printf 'commit          %s\nsignature       Developer ID Application: VoxAtl Ltd (ABCDE12345)\n' \
        "$1" > "$heads_tree/image/dist/stage/CHECKS.txt"
    if [ -n "$2" ]; then
        printf 'commit          %s\nchecks          117, no failures\n' "$2" \
            > "$heads_tree/aax/VoxAtl.aaxplugin.validated.txt"
    else
        printf 'signature       Developer ID Application: PACE (ABCDE12345)\n' \
            > "$heads_tree/aax/VoxAtl.aaxplugin.validated.txt"
    fi
    rm -f "$heads_tree/aax/VoxAtl.aaxplugin.signed.txt"
}
run_heads() { # run_heads <image run> <aax run> [image head] [aax head]
    rc=0
    : > "$heads_tree/calls"
    ( cd "$heads_tree" && PATH="$heads_tree/bin:$PATH" GH_CALLS="$heads_tree/calls" \
        IMAGE_RUN="$1" AAX_RUN="$2" IMAGE_HEAD="${3-}" AAX_HEAD="${4-}" \
        sh "$heads_tree/step.sh" ) > "$heads_tree/out" 2>&1 || rc=$?
}
head_full=91a0bb3c55de0123456789abcdef0123456789ab
head_other=0123456789abcdef0123456789abcdef01234567

write_records 91a0bb3c55de 91a0bb3c55de
run_heads 7001 7002 "$head_full" "$head_full"
if [ "$rc" -eq 0 ] && grep -qF -- '--json headSha' "$heads_tree/calls" \
    && grep -qF 'is run 7001' "$heads_tree/out" \
    && grep -qF 'is run 7002' "$heads_tree/out"; then
    ok "a record naming the run's head passes, for both runs"
else
    fail "a matching pair is refused (exit $rc: $(tail -1 "$heads_tree/out"))"
fi

# The case the pair comparison cannot see: both records agree with each other,
# and one of them came from a run for another commit.
write_records 91a0bb3c55de 91a0bb3c55de
run_heads 7001 7002 "$head_full" "$head_other"
if [ "$rc" -eq 1 ] && grep -qF 'run 7002 was for' "$heads_tree/out" \
    && ! grep -qF 'is run 7002' "$heads_tree/out"; then
    ok "a bundle record from a run of another commit is refused, though the pair agrees"
else
    fail "a bundle record of another run is accepted (exit $rc)"
fi

write_records 91a0bb3c55de 91a0bb3c55de
run_heads 7001 7002 "$head_other" "$head_full"
if [ "$rc" -eq 1 ] && grep -qF 'run 7001 was for' "$heads_tree/out"; then
    ok "and so is an image record from a run of another commit"
else
    fail "an image record of another run is accepted (exit $rc)"
fi

write_records 91a0bb3c55de ""
run_heads 7001 7002 "$head_full" "$head_full"
if [ "$rc" -eq 1 ] && grep -qF 'names no commit' "$heads_tree/out"; then
    ok "a record that names no commit is refused for that, not paired anyway"
else
    fail "a record with no commit line is treated as a match (exit $rc)"
fi

# A dispatch that named its own image has no image run, and the step says so
# rather than asking about an id the lookup never set.
write_records 91a0bb3c55de 91a0bb3c55de
run_heads "" 7002 "" "$head_full"
if [ "$rc" -eq 0 ] && grep -qF 'no run uploaded its record' "$heads_tree/out" \
    && ! grep -qF 'view 7001' "$heads_tree/calls"; then
    ok "a named image asks GitHub about no image run, and still holds the bundle's"
else
    fail "a named image asks about a run it does not have (exit $rc: $(tail -1 "$heads_tree/out"))"
fi

write_records 91a0bb3c55de 91a0bb3c55de
run_heads 7001 7002 "" "$head_full"
if [ "$rc" -eq 1 ] && grep -qF 'did not say which commit run 7001 was for' "$heads_tree/out"; then
    ok "a run whose head GitHub will not answer for is refused, not assumed"
else
    fail "an unanswered run is accepted (exit $rc)"
fi

# ---- the proof's image, held to the digest the run published --------------
# The image and its .sha256 come out of one artifact, and the run they came from
# is the one chosen for this commit above: checking the file against the digest
# is what catches a download that stopped short, or bytes that do not match what
# the run wrote, before a mount turns it into a verdict about an image nobody
# published. The step body is executed in a tree laid out as the download leaves
# it, so the path, the basename `shasum -c` expects and the refusal that stops the
# job are all decided here rather than in a workflow nobody can run.
digest_step="$(step_body 'shasum -a 256 -c VoxAtl.dmg.sha256')"
if [ -n "$digest_step" ]; then
    ok "a step holds the proof's image to the digest its artifact carries"
else
    fail "release-check.yml never checks dist/VoxAtl.dmg.sha256: a truncated download would reach the release verifier"
fi
digest_if="$(step_if 'shasum -a 256 -c VoxAtl.dmg.sha256')"
if [ "$digest_if" = "env.IMAGE_SOURCE == 'proof'" ]; then
    ok "and runs on the proof's image, which is how both a tag and a bare dispatch get theirs"
else
    fail "the digest step is gated differently from the download it follows (if: '${digest_if:-none}')"
fi
# Before the verifier, not after it: a check that ran once the image had been
# mounted and signed off would leave the pair and the release verdict resting on
# bytes nothing compared to the run's own file.
digest_at="$(step_index 'shasum -a 256 -c VoxAtl.dmg.sha256')"
release_at="$(step_index 'verify-image.sh --release')"
if [ -n "$digest_at" ] && [ -n "$release_at" ] && [ "$digest_at" -lt "$release_at" ]; then
    ok "and runs before the release verifier, so the image it mounts is the one that matched"
else
    fail "the digest step is at ${digest_at:-none} and the release verifier at ${release_at:-none}: the verifier would mount an image nothing compared"
fi
dig="$work/digest"
mkdir -p "$dig/image/dist/stage"
printf 'not a disk image, but bytes to hash\n' > "$dig/image/dist/VoxAtl.dmg"
( cd "$dig/image/dist" && shasum -a 256 VoxAtl.dmg > VoxAtl.dmg.sha256 )
run_digest() { rc=0; ( cd "$dig" && bash -c "$digest_step" ) > "$dig/out" 2>&1 || rc=$?; }
run_digest
if [ "$rc" -eq 0 ] && grep -qF 'VoxAtl.dmg: OK' "$dig/out"; then
    ok "the image the run published passes it"
else
    fail "the published image does not pass its own digest (exit $rc: $(tail -1 "$dig/out"))"
fi
printf 'bytes from somewhere else\n' > "$dig/image/dist/VoxAtl.dmg"
run_digest
if [ "$rc" -ne 0 ] && grep -qF 'FAILED' "$dig/out"; then
    ok "and an image whose bytes differ fails before anything mounts it"
else
    fail "a replaced image passes the digest step (exit $rc: $(tail -1 "$dig/out"))"
fi
rm -f "$dig/image/dist/VoxAtl.dmg.sha256"
run_digest
if [ "$rc" -ne 0 ] && grep -qF 'carries no dist/VoxAtl.dmg.sha256' "$dig/out"; then
    ok "and an artifact that stopped carrying the digest is refused by name"
else
    fail "an artifact with no digest file passes the step (exit $rc: $(tail -1 "$dig/out"))"
fi

# ---- the procedure the write-up states --------------------------------------
# native/README.md's release section is the procedure a person follows, and it
# states what the image's record must carry, that it carries no build id, and the
# inputs a dispatch takes. Each statement is held here to the file that would have
# to change for it to stop being true: a key nothing writes, or an input the job
# grew that the procedure does not name, is a procedure followed off a cliff.
readme="$root/native/README.md"
writer="$root/tools/build-dmg.sh"
dispatch="$root/.github/workflows/release-check.yml"

said() { grep -qF -- "$1" "$readme"; }   # the write-up still says it
# key_printed <key> <file> [function]: the record writer in that file prints the
# key. The block is cut out first, because build-dmg.sh writes a second record
# elsewhere and a key surviving there must not stand in for the image's.
key_printed() {
    sed -n "/^${3:-write_record}() {/,/^}/p" "$2" | grep -qE "printf '$1 +%s"
}

# The three keys it says the record must carry. `commit` is source_state's line,
# printed whole, so it is held in the file that writes it rather than in the
# writer that passes it through.
if said 'has to carry a' && said 'Developer ID `signature`, a bare `commit`' \
    && said '`--notarise` in' \
    && key_printed signature "$writer" \
    && key_printed arguments "$writer" \
    && grep -qF '${record_state:-commit' "$writer" \
    && key_printed commit "$root/tools/tree_hash.sh" source_state; then
    ok "the record carries signature, commit and arguments, as the write-up says"
else
    fail "the write-up's record keys are not the ones tools/build-dmg.sh prints"
fi

# `--notarise` lands in those arguments because the record keeps the command line
# the run was given, and the flag is parsed before anything reads the record.
if grep -qF 'run_arguments="${*:-none}"' "$writer" \
    && grep -qE '^[[:space:]]+--notarise\)' "$writer"; then
    ok "and a --notarise run says so, because the arguments are its command line"
else
    fail "the record no longer keeps the command line a --notarise build needs"
fi

# The one key the write-up says the record does not carry, held both ways: the
# sentence still there, and no line of the writer putting such a key in a record.
if said 'a record carries no build id' && ! grep -qiE 'build[ _]id' "$writer"; then
    ok "and the key it says is absent, a build id, is still absent"
else
    fail "the write-up says no build id, and tools/build-dmg.sh now prints one"
fi

# The dispatch's inputs, read from the workflow rather than restated here. Both
# directions matter: an input the procedure names and the job dropped is a step
# someone cannot take, and an input the job takes that nobody documents is one
# nobody uses.
inputs="$(ruby -ryaml -e '
    doc = YAML.load_file(ARGV[0])
    on = doc["on"] || doc[true] || {}
    ((on["workflow_dispatch"] || {})["inputs"] || {}).each_key { |k| puts k }
' "$dispatch" 2>/dev/null | sort)"
for input in commit image sha256; do
    if said "\`$input\`" && printf '%s\n' "$inputs" | grep -qx -- "$input"; then
        ok "the dispatch takes $input, as the write-up says it does"
    else
        taken="$(printf '%s' "$inputs" | tr '\n' ' ')"
        fail "the write-up names $input and the dispatch lacks it ($taken)"
    fi
done
unnamed=""
for input in $inputs; do
    said "\`$input\`" || unnamed="$unnamed $input"
done
if [ -z "$unnamed" ]; then
    ok "and every input the job takes is one the procedure names"
else
    fail "the dispatch takes inputs the write-up does not name:$unnamed"
fi

summary
[ "$failures" -eq 0 ]
