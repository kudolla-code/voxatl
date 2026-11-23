#!/usr/bin/env bash
# The release-gate step's own refusals, from a validator stub where the real one
# would be.
#
#     bash tools/release_gate_test.sh        (exit 0 = every check passed)
#
# The step asks the real validator, without --allow-adhoc, about the bundle the
# job built. Every branch it has only fires when the situation it exists for
# occurs: a validator that said yes to that bundle, one that answered with the
# code for "a value it could not ask", or one that refused for some other reason.
# A weakened branch — the exit test loosened to anything non-zero, the message
# grep dropped — leaves every other suite green, because the real validator
# refuses correctly and the step's passing line is all CI ever prints.
#
# So the body is read out of .github/workflows/aax.yml rather than copied here,
# and run against a stub that answers what the step forbids. The stub records the
# arguments it was called with, which is how the step is held to asking without
# the flag and about the bundle this job built. It needs no bundle, no build and
# no validator: seconds, and nothing Apple's tools have to agree with.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\nrelease_gate  %d checks, %d failures\n' "$checks" "$failures"; }

work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-release-gate.XXXXXX")" && pwd -P)"
trap 'rm -rf "$work"' EXIT

# ---- the step body ----------------------------------------------------------
# Ruby's YAML is the reader the workflow itself is written for; python3 has no
# parser in the base install. A Mac without ruby fails here rather than skipping,
# because a suite that quietly does not run is the hole it was written to close.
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
    step = steps.find { |entry| entry["name"].to_s.include?("release gate") }
    abort("no step matching \"release gate\"") if step.nil?
    abort("that step has no run: body") if step["run"].to_s.empty?
    print step["run"]
' "$workflow" > "$body" 2> "$work/ruby.log" && [ -s "$body" ]; then
    ok "aax.yml carries a release-gate step, and its body is what runs below"
else
    fail "aax.yml carries no release-gate step this test can run: $(tail -1 "$work/ruby.log")"
    summary
    exit 1
fi

# ---- the tree the body expects ----------------------------------------------
# It names the bundle this job builds, calls tools/aax_validate.py, and writes its
# log into $RUNNER_TEMP. A directory at that path and a stub at that one are
# enough; nothing here is a bundle anything could read.
tree="$work/tree"
stub="$tree/tools/aax_validate.py"
calls="$work/temp/calls"
mkdir -p "$tree/tools" "$work/temp" \
    "$tree/native/build-aax/VoxAtl_artefacts/Release/AAX/VoxAtl.aaxplugin"

stub_answering() { # stub_answering <exit code> <line it prints>
    cat > "$stub" <<PY
import os, sys
with open(os.environ["STUB_CALLS"], "w") as handle:
    handle.write(" ".join(sys.argv[1:]))
print("$2")
sys.exit($1)
PY
}

run_step() { # run_step <label> <exit it must take> <words its failure must carry>
    local label="$1" want="$2" needle="$3" rc=0
    rm -f "$calls"
    ( cd "$tree" && RUNNER_TEMP="$work/temp" STUB_CALLS="$calls" bash "$body" ) \
        > "$work/out" 2>&1 || rc=$?
    if [ "$rc" = "$want" ]; then ok "$label exits $want"
    else fail "$label exits $want (got $rc)"; fi
    if grep -qF -- "$needle" "$work/out"; then ok "$label says why"
    else fail "$label says why (no \"$needle\" in its output)"; fi
}

# ---- the one answer it accepts ----------------------------------------------
# First, so the refusals below are known to be its only ways of failing.
stub_answering 1 "FAIL  carries only the ad-hoc signature this build makes, which Pro Tools will not load"
run_step "a refusal that names the ad-hoc signature" 0 \
    "aax   release gate: refused the same bundle for its ad-hoc signature, as it must"

asked="$(cat "$calls" 2>/dev/null || true)"
case " $asked " in
    *" --allow-adhoc "*)
        fail "the step passes --allow-adhoc, so it asks the build gate twice" ;;
    *)
        ok "the step asks the validator with no flag, as the release gate must" ;;
esac
if [ "$asked" = "native/build-aax/VoxAtl_artefacts/Release/AAX/VoxAtl.aaxplugin" ]; then
    ok "it asks about the bundle this job built, by the path the step names"
else
    fail "it asks about '${asked:-nothing}', not the bundle this job built"
fi

# ---- the answers it must not read as a refusal ------------------------------
# 0 is a bundle that passed. The sentence is printed here too, so a step that
# checked only the words would accept a bundle nothing refused.
stub_answering 0 "FAIL  carries only the ad-hoc signature this build makes"
run_step "a validator that passes the bundle" 1 \
    "::error::the release gate answered 0, not 1: it did not refuse the ad-hoc bundle"

stub_answering 2 "aax   the category was not checked: this run does not count as a pass"
run_step "a validator that could not ask" 1 \
    "::error::the release gate answered 2, not 1: it did not refuse the ad-hoc bundle"

# A refusal for another reason is not the gate this step exists for, and the
# refusal behind it has to reach the log or the failure is undiagnosable.
stub_answering 1 "FAIL  the bundle is not named .aaxplugin (VoxAtl.aax)"
run_step "a refusal for another reason" 1 \
    "::error::the release gate refused for something other than the ad-hoc signature"
if grep -qF "FAIL  the bundle is not named .aaxplugin (VoxAtl.aax)" "$work/out"; then
    ok "the refusal behind it is printed, so the log says what happened"
else
    fail "the refusal behind it is printed, so the log says what happened"
fi

# ---- what the suite itself needs to keep working ----------------------------
# The step has to stay the same step: an extraction that matched a different one
# (the guard that reads the build log, say) would test a different refusal set.
for wanted in "aax_validate.py" "RUNNER_TEMP" "-ne 1" \
              "carries only the ad-hoc signature this build makes"; do
    if grep -qF -- "$wanted" "$body"; then ok "the body still carries \"$wanted\""
    else fail "the body still carries \"$wanted\" (it was reworded or moved)"; fi
done

summary
[ "$failures" -eq 0 ]
