#!/usr/bin/env bash
# The guard-verdict step's own refusals, from stub build logs.
#
#     bash tools/guard_pin_test.sh        (exit 0 = every check passed)
#
# The step after the AAX build counts one passing line out of the build log, and
# every branch of it fires only when the log is not what it should be: the guard
# never ran, its verdict was about another bundle or named none, it passed
# twice, or the line carries failures. A regex loosened to "a passing line
# exists", or a summary
# reworded until it stops naming the bundle, leaves the job green over a claim
# nothing checks — and the link that would exercise it takes minutes and a
# machine with the AAX SDK, so the hole is found by a release rather than by CI.
#
# So the body is read out of .github/workflows/aax.yml rather than copied here,
# and run against logs this test writes. The lines it has to accept are rendered
# from tools/aax_validate.py's own summary format, so a validator whose summary
# is reworded fails here, where the reason is visible, instead of leaving the
# step matching nothing. It needs ruby for the YAML and nothing else: seconds,
# no bundle, no link, no Pro Tools.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\nguard_pin  %d checks, %d failures\n' "$checks" "$failures"; }

work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-guard-pin.XXXXXX")" && pwd -P)"
trap 'rm -rf "$work"' EXIT

# ---- the step body ----------------------------------------------------------
# Ruby's YAML is the reader the workflow itself is written for; python3 has no
# parser in the base install. A Mac without ruby fails here rather than
# skipping, because a suite that quietly does not run is the hole this one was
# written to close.
workflow="$root/.github/workflows/aax.yml"
body="$work/step.sh"
if ! command -v ruby >/dev/null 2>&1; then
    fail "ruby is needed to read the step body out of aax.yml, and is not on PATH"
    summary
    exit 1
fi
if ruby -ryaml -e '
    workflow = YAML.load_file(ARGV[0])
    steps = (workflow["jobs"]["aax"] || {})["steps"] || []
    step = steps.find { |entry| entry["name"].to_s.include?("guard ran once") }
    abort("no step matching \"guard ran once\"") if step.nil?
    abort("that step has no run: body") if step["run"].to_s.empty?
    print step["run"]
' "$workflow" > "$body" 2> "$work/ruby.log" && [ -s "$body" ]; then
    ok "aax.yml carries the guard-verdict step, and its body is what runs below"
else
    fail "aax.yml carries no guard-verdict step this test can run: $(tail -1 "$work/ruby.log")"
    summary
    exit 1
fi

# ---- the lines it is given --------------------------------------------------
# They are the validator's own, not a copy of them: the summary is `aax
# <bundle>  N checks, M failures`, with the bundle named because the step counts
# a verdict about the artefact this job linked and no other. The format is read
# out of tools/aax_validate.py, so a summary that stops naming the bundle, or
# spells itself differently, fails here before the job can read a line that no
# longer means what it says.
validator="$root/tools/aax_validate.py"
summary_format="$(ruby -e '
    line = File.binread(ARGV[0]).lines.find { |l| l.include?("aax   %s  %d checks, %d failure%s") }
    abort("no summary line naming the bundle and the counts") if line.nil?
    print "aax   %s  %d checks, %d failure%s"
' "$validator" 2> "$work/format.log")" || summary_format=""
if [ -n "$summary_format" ]; then
    ok "aax_validate.py still prints the summary this test renders, bundle first"
else
    fail "aax_validate.py no longer prints 'aax   <bundle>  N checks, M failures': $(tail -1 "$work/format.log")"
    summary
    exit 1
fi

# The plural is the validator's one branch; the fixtures use zero failures, and
# the failing one is the singular the validator prints for a single failure.
render() { # render <bundle> <failures>
    local suffix="s"
    [ "$2" -eq 1 ] && suffix=""
    # the format is the validator's own, read above, so its %s and %d are the
    # ones aax_validate.py fills
    printf "$summary_format" "$1" 10 "$2" "$suffix"
}

# ---- the workspace and the log the step reads -------------------------------
# The step asks for the artefact under the directory it is run in, so the test
# runs where a checkout would: a directory at that path is enough, nothing here
# is a bundle anything could load. A build log carries more than the verdict, so
# the fixtures carry a CMake line and one check line as well.
ws="$work/ws"
bundle="$ws/native/build-aax/VoxAtl_artefacts/Release/AAX/VoxAtl.aaxplugin"
log="$work/temp/aax-build.log"
mkdir -p "$ws/native/build-aax/VoxAtl_artefacts/Release/AAX" "$work/temp"
write_log() { # write_log [line]...
    : > "$log"
    printf '[ 72%%] Linking CXX CFBundle shared module VoxAtl.aaxplugin/Contents/MacOS/VoxAtl\n' >> "$log"
    printf 'aax   the bundle is named .aaxplugin (VoxAtl.aaxplugin)\n' >> "$log"
    local line
    for line in "$@"; do printf '%s\n' "$line" >> "$log"; done
}

run_step() { # run_step <label> <exit it must take> <words its output must carry>
    local label="$1" want="$2" needle="$3" rc=0
    ( cd "$ws" && RUNNER_TEMP="$work/temp" bash "$body" ) > "$work/out" 2>&1 || rc=$?
    if [ "$rc" = "$want" ]; then ok "$label exits $want"
    else fail "$label exits $want (got $rc)"; fi
    if grep -qF -- "$needle" "$work/out"; then ok "$label says why"
    else fail "$label says why (no \"$needle\" in its output)"; fi
}

# ---- the log it accepts -----------------------------------------------------
write_log "$(render "$bundle" 0)"
run_step "one passing verdict for the bundle" 0 \
    "the guard ran once, on the bundle this job linked"

# ---- the logs it must refuse ------------------------------------------------
# The gate the claim is about: a link whose guard never ran, or left no line.
write_log
run_step "no verdict at all" 1 "carries 0 passing verdict(s)"

# A path that is not the artefact this job built says nothing about it, even
# when the line itself is a pass — and the refusal names the path it wanted.
write_log "$(render "$work/elsewhere/VoxAtl.aaxplugin" 0)"
run_step "a passing verdict for another bundle" 1 "carries 0 passing verdict(s)"
if grep -qF -- "$bundle" "$work/out"; then
    ok "the refusal names the bundle the step wanted"
else
    fail "the refusal names the bundle the step wanted (it does not)"
fi

# A summary that names no bundle cannot say which one passed: it is the line
# every guard before this change printed, and the one a reverted validator would
# print again. Written out rather than rendered, because the tool in this tree
# no longer prints it.
write_log "aax   10 checks, 0 failures"
run_step "a passing verdict that names no bundle" 1 "carries 0 passing verdict(s)"

# Twice is not one: a second line is a second guard run, which is the failure
# the step reads the build's own log instead of asking the validator again for.
write_log "$(render "$bundle" 0)" "$(render "$bundle" 0)"
run_step "two passing verdicts" 1 "carries 2 passing verdict(s)"

# A line with failures in it is not a pass, whatever else it says.
write_log "$(render "$bundle" 1)"
run_step "a failing verdict for this bundle" 1 "carries 0 passing verdict(s)"

# ---- what the suite itself needs to keep working ----------------------------
# The step has to stay the same step: an extraction that matched a neighbour
# would test a different claim, and a body that stopped naming the log, the
# bundle or the count would pass on a log this test never wrote.
for wanted in "RUNNER_TEMP/aax-build.log" "native/build-aax" "VoxAtl.aaxplugin" \
              "-ne 1" "verdicts:-0"; do
    if grep -qF -- "$wanted" "$body"; then ok "the body still carries \"$wanted\""
    else fail "the body still carries \"$wanted\" (it was reworded or moved)"; fi
done

summary
[ "$failures" -eq 0 ]
