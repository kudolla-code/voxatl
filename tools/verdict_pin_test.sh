#!/usr/bin/env bash
# The verdict step's own refusals, from stub packaging logs.
#
#     bash tools/verdict_pin_test.sh        (exit 0 = every check passed)
#
# The step after the package counts one passing line out of the run's log. Three
# weakenings would keep every job green with the claim unchecked: a regex that
# stops naming the image, a count loosened until any pass does, and a pattern
# that reads a failing line as a pass. Each is driven here instead of by the run
# that would take an hour to expose it.
#
# The body is read out of .github/workflows/clean-package.yml rather than copied
# here, and the line it must accept is rendered from the summary text
# tools/verify-image.sh prints, so the verifier's spelling and the step's reader
# stay together. It needs ruby for the YAML and nothing else: seconds, no image,
# no mount.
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
# Ruby's YAML is the reader the workflow is written for; python3 has no parser
# in the base install. A Mac without ruby fails here rather than skipping,
# because a suite that quietly does not run is the hole this one was written to
# close.
body="$work/step.sh"
mkdir -p "$work/temp"
if ! command -v ruby >/dev/null 2>&1; then
    fail "ruby is needed to read the step body out of clean-package.yml, and is not on PATH"
    summary
    exit 1
fi
if ruby -ryaml -e '
    steps = (YAML.load_file(ARGV[0])["jobs"]["package"] || {})["steps"] || []
    step = steps.find { |entry| entry["name"].to_s.include?("verifier said") }
    abort("no step matching \"verifier said\"") if step.nil?
    abort("that step has no run: body") if step["run"].to_s.empty?
    print step["run"]
' "$root/.github/workflows/clean-package.yml" > "$body" 2> "$work/ruby.log" \
    && [ -s "$body" ]; then
    ok "clean-package.yml carries the verdict step, and its body is what runs below"
else
    fail "clean-package.yml carries no verdict step this test can run: $(tail -1 "$work/ruby.log")"
    summary
    exit 1
fi

# ---- the line it is given ---------------------------------------------------
# The verifier's own text, found in the script that prints it: a summary that
# stops naming the image, or spells itself differently, is absent here, and this
# fails before the step can read a line that no longer means what it says.
format="$(grep -oF 'verify  %s  %d checks, %d failures' \
    "$root/tools/verify-image.sh" | head -1)"
if [ -n "$format" ]; then
    ok "verify-image.sh still prints the summary this test renders, image first"
else
    fail "verify-image.sh no longer prints 'verify  <image>  N checks, M failures'"
    summary
    exit 1
fi
render() { printf "$format" "$1" "$2" "$3"; } # <image> <checks> <failures>

# ---- the log the step reads -------------------------------------------------
log="$work/temp/package.log"
write_log() { printf '%s\n' "$@" > "$log"; }

run_step() { # run_step <label> <exit it must take> <words its output must carry>
    local label="$1" want="$2" needle="$3" rc=0
    RUNNER_TEMP="$work/temp" bash "$body" > "$work/out" 2>&1 || rc=$?
    if [ "$rc" = "$want" ]; then ok "$label exits $want"
    else fail "$label exits $want (got $rc)"; fi
    if grep -qF -- "$needle" "$work/out"; then ok "$label says why"
    else fail "$label says why (no \"$needle\" in its output)"; fi
}

# ---- the log it accepts -----------------------------------------------------
# First, so the refusals below are known to be its only ways of failing.
write_log "$(render dist/VoxAtl.dmg 183 0)"
run_step "one passing verdict for the image" 0 \
    "verify  the run's verifier passed dist/VoxAtl.dmg once"

# ---- the logs a weakened guard would read as a pass -------------------------
# The image named in the reader, not only in the file: a pass for another image
# says nothing about the one this job uploads.
write_log "$(render /tmp/other.dmg 183 0)"
run_step "a passing verdict for another image" 1 "carries 0 passing verdict(s)"

# Twice is not one: a second line is a second mount, which is the failure the
# step reads the run's own line instead of calling the verifier for.
write_log "$(render dist/VoxAtl.dmg 183 0)" "$(render dist/VoxAtl.dmg 183 0)"
run_step "two passing verdicts" 1 "carries 2 passing verdict(s)"

# A line with failures in it is not a pass, whatever else it says.
write_log "$(render dist/VoxAtl.dmg 183 1)"
run_step "a failing verdict for this image" 1 "carries 0 passing verdict(s)"

# ---- what the suite itself needs to keep working ----------------------------
# An extraction that matched a neighbour would test a different claim, so the
# body has to be the step that reads this file; the refusals above hold its
# behaviour.
if grep -qF -- 'RUNNER_TEMP/package.log' "$body"; then
    ok "the body is the step that reads the log the package step writes"
else
    fail "the body does not read \$RUNNER_TEMP/package.log (it was reworded or moved)"
fi

summary
[ "$failures" -eq 0 ]
