#!/usr/bin/env bash
# The headless job's verifier-summary pin, from stub verifier logs.
#
#     bash tools/skip_pin_test.sh        (exit 0 = every check passed)
#
# The self-hosted proof has a console, so verify-image.sh really does skip the
# AU half there and its summary carries a `, N skipped` tail. The pin this drives
# allows that tail only when the verifier's own budget line explains the same
# number: a check that stopped running has to fail the release job, not ride out
# on a count that looks plausible.
#
# The body is read out of .github/workflows/headless-proof.yml rather than copied
# here, and both text fragments it must accept are rendered from the summary text
# tools/verify-image.sh prints, so the verifier's spelling and the step's reader
# stay together. It needs ruby for the YAML and nothing else: seconds, no image.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\nskip_pin  %d checks, %d failures\n' "$checks" "$failures"; }

work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-skip-pin.XXXXXX")" && pwd -P)"
trap 'rm -rf "$work"' EXIT

# ---- the step body ----------------------------------------------------------
body="$work/step.sh"
mkdir -p "$work/temp"
if ! command -v ruby >/dev/null 2>&1; then
    fail "ruby is needed to read the step body out of headless-proof.yml, and is not on PATH"
    summary
    exit 1
fi
if ruby -ryaml -e '
    job = nil
    (YAML.load_file(ARGV[0])["jobs"] || {}).each do |name, entry|
        steps = entry.is_a?(Hash) ? entry["steps"] : nil
        Array(steps).each do |step|
            job = step if step.is_a?(Hash) && step["name"].to_s.include?("skips are explained")
        end
    end
    abort("no step matching \"skips are explained\"") if job.nil?
    abort("that step has no run: body") if job["run"].to_s.empty?
    print job["run"]
' "$root/.github/workflows/headless-proof.yml" > "$body" 2> "$work/ruby.log" \
    && [ -s "$body" ]; then
    ok "headless-proof.yml carries the summary pin, and its body is what runs below"
else
    fail "headless-proof.yml carries no summary pin this test can run: $(tail -1 "$work/ruby.log")"
    summary
    exit 1
fi

# ---- the text it accepts ----------------------------------------------------
# Both halves from verify-image.sh: the summary and the tail it appends when a
# check is skipped. A verifier that stops printing either fails here, before the
# step can read a line that no longer means what it says.
format="$(grep -oF 'verify  %s  %d checks, %d failures' \
    "$root/tools/verify-image.sh" | head -1)"
tail="$(grep -oF ', %d skipped' "$root/tools/verify-image.sh" | head -1)"
if [ -n "$format" ] && [ -n "$tail" ]; then
    ok "verify-image.sh still prints the summary and skip tail this test renders"
else
    fail "verify-image.sh no longer prints both the summary and its ', N skipped' tail"
    summary
    exit 1
fi
render() { # render <image> <checks> <failures> [skipped]
    if [ "$#" -eq 4 ]; then
        printf "$format" "$1" "$2" "$3"
        printf "$tail" "$4"
        printf '\n'
    else
        printf "$format" "$1" "$2" "$3"
        printf '\n'
    fi
}
budget() { printf 'budget  %d skipped, %d explained by this machine\n' "$1" "$2"; }

# ---- the logs the step reads ------------------------------------------------
log="$work/temp/verify.log"
run_step() { # run_step <label> <exit it must take> <words its output must carry>
    local label="$1" want="$2" needle="$3" rc=0
    RUNNER_TEMP="$work/temp" bash "$body" > "$work/out" 2>&1 || rc=$?
    if [ "$rc" = "$want" ]; then ok "$label exits $want"
    else fail "$label exits $want (got $rc)"; fi
    if grep -qF -- "$needle" "$work/out"; then ok "$label says why"
    else fail "$label says why (no \"$needle\" in its output)"; fi
}

# ---- the logs it accepts ----------------------------------------------------
# First, so the refusals below are known to be its only ways of failing.
render dist/VoxAtl.dmg 180 0 > "$log"
run_step "one passing verdict with no skips" 0 \
    "verify  the run's verifier passed dist/VoxAtl.dmg once"

# The case this step exists for: the AU half skipped, and the verifier's budget
# line explaining the same two.
{ render dist/VoxAtl.dmg 178 0 2; budget 2 2; } > "$log"
run_step "a skip tail its budget explains" 0 \
    "verify  the run's verifier passed dist/VoxAtl.dmg once"

# A machine that explains more than this run skipped is not a mismatch: the
# verifier's own rule is that no skip may be unexplained, not that every
# explanation has to be used.
{ render dist/VoxAtl.dmg 176 0 2; budget 2 5; } > "$log"
run_step "a skip tail its budget over-explains" 0 \
    "verify  the run's verifier passed dist/VoxAtl.dmg once"

# ---- the logs it refuses ----------------------------------------------------
# Skips with no budget line at all: the count is the only account of them.
render dist/VoxAtl.dmg 178 0 2 > "$log"
run_step "a skip tail nothing explains" 1 "explains none"

# A budget line that explains fewer than the summary reports is the same hole
# one step along: something stopped running and the numbers disagree.
{ render dist/VoxAtl.dmg 178 0 2; budget 2 1; } > "$log"
run_step "a skip tail its budget under-explains" 1 "explains 1"

# The image named in the reader, not only in the file: a pass for another image
# says nothing about the one this job uploads.
{ render /tmp/other.dmg 180 0; } > "$log"
run_step "a passing verdict for another image" 1 "carries 0 passing"

# Twice is not one: a second line is a second mount, which is the failure the
# step reads the run's own line instead of calling the verifier for.
{ render dist/VoxAtl.dmg 180 0; render dist/VoxAtl.dmg 180 0; } > "$log"
run_step "two passing verdicts" 1 "carries 2 passing"

# A line with failures in it is not a pass, whatever tail it carries.
render dist/VoxAtl.dmg 180 1 > "$log"
run_step "a failing verdict for this image" 1 "carries 0 passing"

# ---- what the suite itself needs to keep working ----------------------------
if grep -qF -- 'RUNNER_TEMP/verify.log' "$body"; then
    ok "the body is the step that reads the log the verifier step writes"
else
    fail "the body does not read \$RUNNER_TEMP/verify.log (it was reworded or moved)"
fi

summary
[ "$failures" -eq 0 ]
