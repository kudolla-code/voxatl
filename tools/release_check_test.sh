#!/usr/bin/env bash
# The release check's own seam: the two artefacts, and the step that refuses a
# pair built from different source states.
#
#     bash tools/release_check_test.sh        (exit 0 = every check passed)
#
# Each half of the system tests its own record; nothing else in the tree holds
# both records at once, which is why the comparison lives in a dispatched
# workflow rather than in either builder. This suite covers that seam from both
# ends: the step body is read out of release-check.yml and run against fabricated
# image and bundle records, and the two artifacts it downloads are checked to be
# the ones the producing workflows upload. A bundle has two records — the guard's
# <bundle>.validated.txt and, when the AAX run signed the bundle, the signer's
# <bundle>.signed.txt — and the suite holds the step to comparing the signer's
the moment both are in the directory it downloads.
#
# It needs ruby for the YAML and nothing else: no run, no artifact, no network.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\nrelease_check  %d checks, %d failures\n' "$checks" "$failures"; }

work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-release-check.XXXXXX")" && pwd -P)"
trap 'rm -rf "$work"' EXIT

if ! command -v ruby >/dev/null 2>&1; then
    fail "ruby is needed to read the workflows, and is not on PATH"
    summary
    exit 1
fi

# ---- the step that compares -------------------------------------------------
body="$work/compare.sh"
if ruby -ryaml -e '
    job = nil
    (YAML.load_file(ARGV[0])["jobs"] || {}).each do |n, e|
        Array(e.is_a?(Hash) ? e["steps"] : nil).each do |s|
            job = s if s.is_a?(Hash) && s["run"].to_s.include?("same_source.sh")
        end
    end
    abort("no step runs same_source.sh") if job.nil?
    print job["run"]
' "$root/.github/workflows/release-check.yml" > "$body" 2> "$work/ruby.log" \
    && [ -s "$body" ]; then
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

# ---- the refusals, on records laid out as the downloads leave them ----------
# same_source.sh is called by relative path, so the stub tree stands where the
# job stands: tools/ beside image/ and aax/.
tree="$work/release"
mkdir -p "$tree/image/dist/stage" "$tree/aax"
ln -s "$root/tools" "$tree/tools"
commit=4d2b1c9e77a0
clean="none: the tree matches the commit"
printf 'commit          %s\nchanges         %s\n' "$commit" "$clean" \
    > "$tree/image/dist/stage/CHECKS.txt"
printf 'commit          %s\nchanges         %s\ntree_hash       77c0de91\n' "$commit" "$clean" \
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

# The seam itself: each record is well formed, and they describe two builds.
printf 'commit          91a0bb3c55de\nchanges         %s\ntree_hash       77c0de91\n' "$clean" \
    > "$tree/aax/VoxAtl.aaxplugin.validated.txt"
run_step "a bundle from another commit" 1 \
    "the image names $commit and the bundle 91a0bb3c55de"

# A bundle built from a changed tree has no commit to stand on, whatever it
# names: the image may be clean and the pair still not one source.
printf 'commit          %s\nchanges         2 files changed since that commit (diff 5be1)\n' \
    "$commit" > "$tree/aax/VoxAtl.aaxplugin.validated.txt"
run_step "a bundle built from a changed tree" 1 "not from a clean checkout"

# A missing record is not a pass: nothing says which sources the bundle came
# from, which is the failure mode a download directory can produce.
rm "$tree/aax/VoxAtl.aaxplugin.validated.txt"
run_step "no bundle record at all" 1 "is not there"

# A run that signed uploads both records, and the signer's is the one compared:
# a release points at the signature, so a pair that agrees on the guard's record
# and disagrees on the signer's is not one source.
printf 'commit          %s\nchanges         %s\n' "$commit" "$clean" \
    > "$tree/aax/VoxAtl.aaxplugin.validated.txt"
printf 'sha256          21b8\ncommit          %s\nchanges         %s\n' \
    "$commit" "$clean" > "$tree/aax/VoxAtl.aaxplugin.signed.txt"
run_step "a signed bundle from the image's commit" 0 \
    "comparing VoxAtl.aaxplugin.signed.txt"
if grep -qF "same source  $commit" "$work/out"; then
    ok "and the pair passes on the signed record"
else
    fail "and the pair passes on the signed record (got: $(tail -1 "$work/out"))"
fi

printf 'commit          91a0bb3c55de\nchanges         %s\n' "$clean" \
    > "$tree/aax/VoxAtl.aaxplugin.signed.txt"
run_step "a signed bundle from another commit, beside a guard record that agrees" 1 \
    "the image names $commit and the bundle 91a0bb3c55de"

summary
[ "$failures" -eq 0 ]
