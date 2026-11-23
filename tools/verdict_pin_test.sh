#!/usr/bin/env bash
# The verdict step's own refusals, from stub packaging logs.
#
#     bash tools/verdict_pin_test.sh        (exit 0 = every check passed)
#
# The step after the package counts one passing line out of the run's log, and
# every branch of that fires only when the log is not what it should be: a
# verifier that never ran, one whose verdict was about another image, one that
# passed twice. A regex loosened to "a passing line exists", or a summary
# reworded until nothing matches it, leaves the job green over a claim nothing
# checks — and the run that would exercise it takes an hour, so the hole is
# found by a release that shipped unchecked rather than by CI.
#
# So the body is read out of .github/workflows/clean-package.yml rather than
# copied here, and run against logs this test writes. The lines it has to accept
# are rendered from tools/verify-image.sh's own summary format, so a verifier
# whose summary is reworded fails here, where the reason is visible, instead of
# leaving the step matching nothing. It needs ruby for the YAML and nothing
# else: seconds, no image, no mount, no Apple tool.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\nverdict_pin  %d checks, %d failures\n' "$checks" "$failures"; }

work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-verdict-pin.XXXXXX")" && pwd -P)"
trap 'rm -rf "$work"' EXIT

# ---- the step body ----------------------------------------------------------
# Ruby's YAML is the reader the workflow itself is written for; python3 has no
# parser in the base install. A Mac without ruby fails here rather than
# skipping, because a suite that quietly does not run is the hole this one was
# written to close.
workflow="$root/.github/workflows/clean-package.yml"
body="$work/step.sh"
if ! command -v ruby >/dev/null 2>&1; then
    fail "ruby is needed to read the step body out of clean-package.yml, and is not on PATH"
    summary
    exit 1
fi
if ruby -ryaml -e '
    workflow = YAML.load_file(ARGV[0])
    steps = (workflow["jobs"]["package"] || {})["steps"] || []
    step = steps.find { |entry| entry["name"].to_s.include?("verifier said") }
    abort("no step matching \"verifier said\"") if step.nil?
    abort("that step has no run: body") if step["run"].to_s.empty?
    print step["run"]
' "$workflow" > "$body" 2> "$work/ruby.log" && [ -s "$body" ]; then
    ok "clean-package.yml carries the verdict step, and its body is what runs below"
else
    fail "clean-package.yml carries no verdict step this test can run: $(tail -1 "$work/ruby.log")"
    summary
    exit 1
fi

# ---- the lines it is given --------------------------------------------------
# They are the verifier's own, not a copy of them: `verify  <image>  N checks,
# M failures`, the skip count appended when there was one, and the image named
# because the step counts a verdict about dist/VoxAtl.dmg and no other. Both
# formats are read out of tools/verify-image.sh, so a summary that stops naming
# the image, or spells itself differently, fails here before the job can read a
# line that no longer means what it says.
verifier="$root/tools/verify-image.sh"
summary_format="$(ruby -e '
    line = File.binread(ARGV[0]).lines.find { |l| l.include?("verify  %s  %d checks, %d failures") }
    abort("no summary line naming the image and the counts") if line.nil?
    print "verify  %s  %d checks, %d failures"
' "$verifier" 2> "$work/format.log")" || summary_format=""
skip_format="$(ruby -e '
    line = File.binread(ARGV[0]).lines.find { |l| l.include?(", %d skipped") }
    abort("no skip count in the summary") if line.nil?
    print line[/, %d skipped/]
' "$verifier" 2>> "$work/format.log")" || skip_format=""
if [ -n "$summary_format" ] && [ -n "$skip_format" ]; then
    ok "verify-image.sh still prints the summary this test renders, image first"
else
    fail "verify-image.sh no longer prints 'verify  <image>  N checks, M failures[, K skipped]': $(tail -1 "$work/format.log")"
    summary
    exit 1
fi

render() { # render <image> <checks> <failures> [skipped]
    local line
    # the format is the verifier's own, read above, so the %s and %d it fills
    # are the ones verify-image.sh prints
    line="$(printf "$summary_format" "$1" "$2" "$3")"
    [ -z "${4:-}" ] || line="$line$(printf "$skip_format" "$4")"
    printf '%s\n' "$line"
}

# ---- the log the step reads -------------------------------------------------
# A packaging run writes more than the verdict: the step has to pick the line
# out of a log rather than read the whole thing, so the fixtures carry a step
# header, an ok line and the budget line the verifier prints before its summary.
log="$work/temp/package.log"
mkdir -p "$work/temp"
write_log() { # write_log [line]...
    : > "$log"
    printf 'step  verifying the image against its record\n' >> "$log"
    printf 'ok    the image carries no bundle but the AU and the VST3\n' >> "$log"
    printf 'budget  0 skipped, 0 explained by this checkout\n' >> "$log"
    printf '\n' >> "$log"
    local line
    for line in "$@"; do printf '%s\n' "$line" >> "$log"; done
}

run_step() { # run_step <label> <exit it must take> <words its output must carry>
    local label="$1" want="$2" needle="$3" rc=0
    ( cd "$work" && RUNNER_TEMP="$work/temp" bash "$body" ) > "$work/out" 2>&1 || rc=$?
    if [ "$rc" = "$want" ]; then ok "$label exits $want"
    else fail "$label exits $want (got $rc)"; fi
    if grep -qF -- "$needle" "$work/out"; then ok "$label says why"
    else fail "$label says why (no \"$needle\" in its output)"; fi
}

# ---- the log it accepts -----------------------------------------------------
# First, so the refusals below are known to be its only ways of failing. Two
# spells of one pass: the run with nothing skipped, and the one whose skipped
# checks the verifier's budget already explained.
write_log "$(render dist/VoxAtl.dmg 183 0)"
run_step "one passing verdict" 0 \
    "verify  the run's verifier passed dist/VoxAtl.dmg once"

write_log "$(render dist/VoxAtl.dmg 181 0 2)"
run_step "one passing verdict with two skips" 0 \
    "verify  the run's verifier passed dist/VoxAtl.dmg once"

# ---- the logs it must refuse ------------------------------------------------
# The gate the claim is about: a run whose verifier never ran, or left no line.
write_log
run_step "no verdict at all" 1 "carries 0 passing verdict(s)"

# Twice is not one: the second line is a second mount, which is the failure the
# step reads the run's own line instead of calling the verifier for.
write_log "$(render dist/VoxAtl.dmg 183 0)" "$(render dist/VoxAtl.dmg 183 0)"
run_step "two passing verdicts" 1 "carries 2 passing verdict(s)"

# The file this job uploads, not whatever the run happened to open: a pass for
# another image says nothing about dist/VoxAtl.dmg.
write_log "$(render /tmp/other.dmg 183 0)"
run_step "a passing verdict for another image" 1 "carries 0 passing verdict(s)"

# A line with failures in it is not a pass, whatever else it says.
write_log "$(render dist/VoxAtl.dmg 183 1)"
run_step "a failing verdict for this image" 1 "carries 0 passing verdict(s)"

# ---- what the suite itself needs to keep working ----------------------------
# The step has to stay the same step: an extraction that matched a neighbour
# would test a different claim, and a body that stopped naming the log, the
# image or the count would pass on a log this test never wrote.
for wanted in "RUNNER_TEMP/package.log" "dist/VoxAtl.dmg" "-ne 1" "verdicts:-0"; do
    if grep -qF -- "$wanted" "$body"; then ok "the body still carries \"$wanted\""
    else fail "the body still carries \"$wanted\" (it was reworded or moved)"; fi
done

summary
[ "$failures" -eq 0 ]
