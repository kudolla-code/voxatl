#!/usr/bin/env bash
# The step bodies CI reads out of the workflows, held to their own refusals.
#
#     bash tools/step_bodies_test.sh        (exit 0 = every check passed)
#
# Four steps read a log or a validator's answer and pass only when it is exactly
# what they claim: the guard verdict and the release gate after the AAX build,
# the verifier-summary pin in the headless job, and the packaging verdict after
# the image. Every branch of each fires only when what it reads is wrong, so a
# regex loosened to "a passing line exists", a count that reads a failure as a
# pass, an exit test widened past the code it wants, or a summary reworded until
# the step matches nothing leaves the job green over a claim nothing checks —
# and the runs that would expose them take minutes to an hour on a machine with
# an AAX SDK or a console, so the hole is found by a release rather than by CI.
#
# The bodies are read out of .github/workflows/aax.yml, headless-proof.yml and
# clean-package.yml rather than copied here, and the lines they must accept are
# rendered from the tools that print them — aax_validate.py's summary and
# verify-image.sh's — so a tool that is reworded fails here, where the reason is
# visible, instead of leaving a step matching nothing.
#
# One suite rather than four: every case is the same three moves — read a `run:`
# body out of a workflow with ruby, run it in a scratch tree against a log or a
# stub, hold it to the answers it must accept and refuse — and only the fixtures
# differ. It needs ruby for the YAML and nothing else: seconds, no bundle, no
# image, no Pro Tools.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
. "$root/tools/keep-logs.sh"   # a failure keeps its logs where a runner can read them
checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\nstep_bodies  %d checks, %d failures\n' "$checks" "$failures"; }

work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-step-bodies.XXXXXX")" && pwd -P)"
trap 'keep_logs_if_failed "$failures" "$work"; rm -rf "$work"' EXIT
mkdir -p "$work/temp"

# Ruby's YAML is the reader the workflows themselves are written for; python3
# has no parser in the base install. A machine without ruby fails here rather
# than skipping, because a suite that quietly does not run is the hole all four
# of these were written to close.
if ! command -v ruby >/dev/null 2>&1; then
    fail "ruby is needed to read the step bodies out of aax.yml, headless-proof.yml and clean-package.yml, and is not on PATH"
    summary
    exit 1
fi

# ---- reading a step body ----------------------------------------------------
# The job is named where the step is known to live in one: an extraction that
# matched a neighbour would test a different claim, which is why the release
# gate is not the guard that reads the same job's build log. It is left empty
# where the step may sit in either job of a workflow, as the headless proof's
# does. And a fragment only names one step: two names carrying it would test
# whichever comes first, so that is a failure naming both, not a choice.
body=""
body_of() { # body_of <workflow> <job or ""> <name fragment> <what it is> <out file> -> $body, 1 when unread
    local workflow="$1" job="$2" match="$3" what="$4" out="$5" w
    w="$(basename "$workflow")"
    body="$out"
    if ruby -ryaml -e '
        w = YAML.load_file(ARGV[0])
        steps = if ARGV[1].to_s.empty?
                  (w["jobs"] || {}).values.flat_map { |j|
                    j.is_a?(Hash) ? Array(j["steps"]) : [] }
                else
                  Array((w["jobs"][ARGV[1]] || {})["steps"])
                end
        found = steps.select { |s| s.is_a?(Hash) && s["name"].to_s.include?(ARGV[2]) }
        abort("no step matching \"#{ARGV[2]}\"") if found.empty?
        if found.size > 1
            abort("#{found.size} steps match \"#{ARGV[2]}\": " +
                  found.map { |s| s["name"].to_s }.join(" | "))
        end
        step = found.first
        abort("that step has no run: body") if step["run"].to_s.empty?
        print step["run"]
    ' "$workflow" "$job" "$match" > "$out" 2> "$work/ruby.log" && [ -s "$out" ]; then
        ok "$w carries the $what, and its body is what runs below"
    else
        fail "$w carries no $what this test can run: $(tail -1 "$work/ruby.log")"
        return 1
    fi
}

# The refusal, on a workflow of two twin steps: the four fragments below name one
# step each today, so the case a rename would create has to be tried on its own.
# body_of answers through ok() and fail(), hence the subshell — one check here,
# not a stray "carries no verdict step" counted twice.
cat > "$work/twins.yml" <<'YML'
jobs:
  a:
    steps:
      - name: the first verdict
        run: echo first
      - name: the second verdict
        run: echo second
YML
control="$( ( body_of "$work/twins.yml" "" verdict "verdict step" "$work/twins.sh" ) 2>&1 )"
control_rc=$?
if [ "$control_rc" -eq 0 ] || ! printf '%s' "$control" | grep -qF '2 steps match "verdict"'; then
    fail "a name fragment two steps carry was read as one step: $control"
else
    ok "a name fragment two steps carry is refused, naming both"
fi

# ---- running it -------------------------------------------------------------
# Every body is handed RUNNER_TEMP and runs in $step_cd, which the section sets:
# the AAX steps want a checkout shape under them, the two verifier steps only
# their log. STUB_CALLS comes from $step_calls and is read by the one stub below.
step_cd="$work"
step_calls=""
run_step() { # run_step <label> <exit it must take> <words its output must carry>
    local label="$1" want="$2" needle="$3" rc=0
    [ -z "$step_calls" ] || rm -f "$step_calls"
    ( cd "$step_cd" && STUB_CALLS="$step_calls" RUNNER_TEMP="$work/temp" \
        bash "$body" ) > "$work/out" 2>&1 || rc=$?
    if [ "$rc" = "$want" ]; then ok "$label exits $want"
    else fail "$label exits $want (got $rc)"; fi
    if grep -qF -- "$needle" "$work/out"; then ok "$label says why"
    else fail "$label says why (no \"$needle\" in its output)"; fi
}

# ---- the tree both AAX steps run over ---------------------------------------
# A checkout shape under the body, nothing more: the guard asks for the bundle
# under its own directory and the release gate runs the validator stub from
# tools/, and neither path is a bundle anything could load.
aax_tree="$work/aax-tree"
bundle="$aax_tree/native/build-aax/VoxAtl_artefacts/Release/AAX/VoxAtl.aaxplugin"
mkdir -p "$aax_tree/tools" "$aax_tree/native/build-aax/VoxAtl_artefacts/Release/AAX/VoxAtl.aaxplugin"

# ---- the guard verdict after the AAX build ----------------------------------
# It counts one passing line out of the build log, and every branch of it fires
# only when the log is not what it should be: the guard never ran, its verdict
# was about another bundle or named none, it passed twice, or the line carries
# failures. A regex loosened to "a passing line exists", or a summary reworded
# until it stops naming the bundle, leaves the job green over a claim nothing
# checks — and the link that would exercise it takes minutes and a machine with
# the AAX SDK.
guard_verdict() {
    local format log line wanted
    body_of "$root/.github/workflows/aax.yml" aax "guard ran once" \
        "guard-verdict step" "$work/guard.sh" || return 0

    # The lines are the validator's own, not a copy of them: the summary is `aax
    # <bundle>  N checks, M failures`, with the bundle named because the step
    # counts a verdict about the artefact this job linked and no other. The
    # format is read out of aax_validate.py, so a summary that stops naming the
    # bundle, or spells itself differently, fails here before the job can read a
    # line that no longer means what it says.
    format="$(ruby -e '
        line = File.binread(ARGV[0]).lines.find { |l| l.include?("aax   %s  %d checks, %d failure%s") }
        abort("no summary line naming the bundle and the counts") if line.nil?
        print "aax   %s  %d checks, %d failure%s"
    ' "$root/tools/aax_validate.py" 2> "$work/aax-format.log")" || format=""
    if [ -n "$format" ]; then
        ok "aax_validate.py still prints the summary this test renders, bundle first"
    else
        fail "aax_validate.py no longer prints 'aax   <bundle>  N checks, M failures': $(tail -1 "$work/aax-format.log")"
        return 0
    fi

    # The plural is the validator's one branch; the fixtures pass zero failures,
    # and the failing one is the singular the validator prints for a single one.
    aax_line() { # aax_line <bundle> <failures>
        local suffix="s"
        [ "$2" -eq 1 ] && suffix=""
        # the format is the validator's own, read above, so its %s and %d are the
        # ones aax_validate.py fills
        printf "$format" "$1" 10 "$2" "$suffix"
    }

    # The step asks for the artefact under the directory it is run in, so the
    # test runs where a checkout would. A build log carries more than the
    # verdict, so the fixtures carry a CMake line and one check line as well.
    log="$work/temp/aax-build.log"
    write_log() { # write_log [line]...
        : > "$log"
        printf '[ 72%%] Linking CXX CFBundle shared module VoxAtl.aaxplugin/Contents/MacOS/VoxAtl\n' >> "$log"
        printf 'aax   the bundle is named .aaxplugin (VoxAtl.aaxplugin)\n' >> "$log"
        for line in "$@"; do printf '%s\n' "$line" >> "$log"; done
    }
    step_cd="$aax_tree"; step_calls=""

    # The one log it accepts, first, so the refusals below are known to be its
    # only ways of failing.
    write_log "$(aax_line "$bundle" 0)"
    run_step "one passing verdict for the bundle" 0 \
        "the guard ran once, on the bundle this job linked"

    # The gate the claim is about: a link whose guard never ran, or left no line.
    write_log
    run_step "no verdict at all" 1 "carries 0 passing verdict(s)"

    # A path that is not the artefact this job built says nothing about it, even
    # when the line itself is a pass — and the refusal names the path it wanted.
    write_log "$(aax_line "$work/elsewhere/VoxAtl.aaxplugin" 0)"
    run_step "a passing verdict for another bundle" 1 "carries 0 passing verdict(s)"
    if grep -qF -- "$bundle" "$work/out"; then
        ok "the refusal names the bundle the step wanted"
    else
        fail "the refusal names the bundle the step wanted (it does not)"
    fi

    # A summary that names no bundle cannot say which one passed: it is the line
    # every guard before this change printed, and the one a reverted validator
    # would print again. Written out rather than rendered, because the tool in
    # this tree no longer prints it.
    write_log "aax   10 checks, 0 failures"
    run_step "a passing verdict that names no bundle" 1 "carries 0 passing verdict(s)"

    # Twice is not one: a second line is a second guard run, which is the failure
    # the step reads the build's own log instead of asking the validator again for.
    write_log "$(aax_line "$bundle" 0)" "$(aax_line "$bundle" 0)"
    run_step "two passing verdicts" 1 "carries 2 passing verdict(s)"

    # A line with failures in it is not a pass, whatever else it says.
    write_log "$(aax_line "$bundle" 1)"
    run_step "a failing verdict for this bundle" 1 "carries 0 passing verdict(s)"

    # What the suite itself needs to keep working: the step has to stay the same
    # step, and a body that stopped naming the log, the bundle or the count would
    # pass on a log this test never wrote.
    for wanted in "RUNNER_TEMP/aax-build.log" "native/build-aax" "VoxAtl.aaxplugin" \
                  "-ne 1" "verdicts:-0"; do
        if grep -qF -- "$wanted" "$body"; then ok "the body still carries \"$wanted\""
        else fail "the body still carries \"$wanted\" (it was reworded or moved)"; fi
    done
}

# ---- the release gate after the AAX build -----------------------------------
# The step asks the real validator, without --allow-adhoc, about the bundle the
# job built. Every branch it has only fires when the situation it exists for
# occurs: a validator that said yes to that bundle, one that answered with the
# code for "a value it could not ask", or one that refused for some other
# reason. A weakened branch — the exit test loosened to anything non-zero, the
# message grep dropped — leaves every other suite green, because the real
# validator refuses correctly and the step's passing line is all CI ever prints.
release_gate() {
    local stub calls wanted asked
    body_of "$root/.github/workflows/aax.yml" aax "release gate" \
        "release-gate step" "$work/release.sh" || return 0

    # It names the bundle this job builds, calls tools/aax_validate.py, and
    # writes its log into $RUNNER_TEMP: a stub where the validator would be is
    # all it needs, and the calls it records are how the step is held to asking
    # without the flag and about the bundle this job built.
    stub="$aax_tree/tools/aax_validate.py"
    calls="$work/temp/calls"

    stub_answering() { # stub_answering <exit code> <line it prints>
        cat > "$stub" <<PY
import os, sys
with open(os.environ["STUB_CALLS"], "w") as handle:
    handle.write(" ".join(sys.argv[1:]))
print("$2")
sys.exit($1)
PY
    }
    step_cd="$aax_tree"; step_calls="$calls"

    # The one answer it accepts, first, so the refusals below are known to be its
    # only ways of failing.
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

    # The step has to stay the same step: an extraction that matched a different
    # one (the guard that reads the same job's build log, say) would test a
    # different refusal set.
    for wanted in "aax_validate.py" "RUNNER_TEMP" "-ne 1" \
                  "carries only the ad-hoc signature this build makes"; do
        if grep -qF -- "$wanted" "$body"; then ok "the body still carries \"$wanted\""
        else fail "the body still carries \"$wanted\" (it was reworded or moved)"; fi
    done
}

# ---- the verifier's text, shared by the two steps that read it --------------
# Both the summary and the `, N skipped` tail verify-image.sh appends when a
# check is skipped, found in the script that prints them: a verifier that stops
# printing either fails the check below, before a step can read a line that no
# longer means what it says.
verify_format="$(grep -oF 'verify  %s  %d checks, %d failures' \
    "$root/tools/verify-image.sh" | head -1)"
verify_tail="$(grep -oF ', %d skipped' "$root/tools/verify-image.sh" | head -1)"
verify_line() { # verify_line <image> <checks> <failures> [skipped]
    printf "$verify_format" "$1" "$2" "$3"
    [ "$#" -lt 4 ] || printf "$verify_tail" "$4"
    printf '\n'
}

# ---- the verifier-summary pin in the headless job ---------------------------
# The self-hosted proof has a console, so verify-image.sh really does skip the AU
# half there and its summary carries that tail. The pin this drives allows the
# tail only when the verifier's own budget line explains the same number: a check
# that stopped running has to fail the release job, not ride out on a count that
# looks plausible.
verifier_summary_pin() {
    local log
    body_of "$root/.github/workflows/headless-proof.yml" "" "skips are explained" \
        "summary pin" "$work/pin.sh" || return 0
    if [ -n "$verify_format" ] && [ -n "$verify_tail" ]; then
        ok "verify-image.sh still prints the summary and skip tail this test renders"
    else
        fail "verify-image.sh no longer prints both the summary and its ', N skipped' tail"
        return 0
    fi
    budget() { printf 'budget  %d skipped, %d explained by this machine\n' "$1" "$2"; }

    log="$work/temp/verify.log"
    step_cd="$work"; step_calls=""

    # The one verdict it accepts, first, so the refusals below are known to be
    # its only ways of failing.
    verify_line dist/VoxAtl.dmg 180 0 > "$log"
    run_step "one passing verdict with no skips" 0 \
        "verify  the run's verifier passed dist/VoxAtl.dmg once"

    # The case this step exists for: the AU half skipped, and the verifier's
    # budget line explaining the same two.
    { verify_line dist/VoxAtl.dmg 178 0 2; budget 2 2; } > "$log"
    run_step "a skip tail its budget explains" 0 \
        "verify  the run's verifier passed dist/VoxAtl.dmg once"

    # A machine that explains more than this run skipped is not a mismatch: the
    # verifier's own rule is that no skip may be unexplained, not that every
    # explanation has to be used.
    { verify_line dist/VoxAtl.dmg 176 0 2; budget 2 5; } > "$log"
    run_step "a skip tail its budget over-explains" 0 \
        "verify  the run's verifier passed dist/VoxAtl.dmg once"

    # Skips with no budget line at all: the count is the only account of them.
    verify_line dist/VoxAtl.dmg 178 0 2 > "$log"
    run_step "a skip tail nothing explains" 1 "explains none"

    # A budget line that explains fewer than the summary reports is the same hole
    # one step along: something stopped running and the numbers disagree.
    { verify_line dist/VoxAtl.dmg 178 0 2; budget 2 1; } > "$log"
    run_step "a skip tail its budget under-explains" 1 "explains 1"

    # The image named in the reader, not only in the file: a pass for another
    # image says nothing about the one this job uploads.
    verify_line /tmp/other.dmg 180 0 > "$log"
    run_step "a passing verdict for another image" 1 "carries 0 passing"

    # Twice is not one: a second line is a second mount, which is the failure the
    # step reads the run's own line instead of calling the verifier for.
    { verify_line dist/VoxAtl.dmg 180 0; verify_line dist/VoxAtl.dmg 180 0; } > "$log"
    run_step "two passing verdicts" 1 "carries 2 passing"

    # A line with failures in it is not a pass, whatever tail it carries.
    verify_line dist/VoxAtl.dmg 180 1 > "$log"
    run_step "a failing verdict for this image" 1 "carries 0 passing"

    if grep -qF -- 'RUNNER_TEMP/verify.log' "$body"; then
        ok "the body is the step that reads the log the verifier step writes"
    else
        fail "the body does not read \$RUNNER_TEMP/verify.log (it was reworded or moved)"
    fi
}

# ---- the packaging verdict after the image ----------------------------------
# Three weakenings would keep every job green with the claim unchecked: a regex
# that stops naming the image, a count loosened until any pass does, and a
# pattern that reads a failing line as a pass. Each is driven here instead of by
# the packaging run that would take an hour to expose it.
packaging_verdict() {
    local log
    body_of "$root/.github/workflows/clean-package.yml" package "verifier said" \
        "verdict step" "$work/verdict.sh" || return 0
    if [ -n "$verify_format" ]; then
        ok "verify-image.sh still prints the summary this test renders, image first"
    else
        fail "verify-image.sh no longer prints 'verify  <image>  N checks, M failures'"
        return 0
    fi

    log="$work/temp/package.log"
    step_cd="$work"; step_calls=""

    # The one log it accepts, first, so the refusals below are known to be its
    # only ways of failing.
    verify_line dist/VoxAtl.dmg 183 0 > "$log"
    run_step "one passing verdict for the image" 0 \
        "verify  the run's verifier passed dist/VoxAtl.dmg once"

    # The image named in the reader, not only in the file: a pass for another
    # image says nothing about the one this job uploads.
    verify_line /tmp/other.dmg 183 0 > "$log"
    run_step "a passing verdict for another image" 1 "carries 0 passing verdict(s)"

    # Twice is not one: a second line is a second mount, which is the failure the
    # step reads the run's own line instead of calling the verifier for.
    { verify_line dist/VoxAtl.dmg 183 0; verify_line dist/VoxAtl.dmg 183 0; } > "$log"
    run_step "two passing verdicts" 1 "carries 2 passing verdict(s)"

    # A line with failures in it is not a pass, whatever else it says.
    verify_line dist/VoxAtl.dmg 183 1 > "$log"
    run_step "a failing verdict for this image" 1 "carries 0 passing verdict(s)"

    # An extraction that matched a neighbour would test a different claim, so the
    # body has to be the step that reads this file; the refusals above hold its
    # behaviour.
    if grep -qF -- 'RUNNER_TEMP/package.log' "$body"; then
        ok "the body is the step that reads the log the package step writes"
    else
        fail "the body does not read \$RUNNER_TEMP/package.log (it was reworded or moved)"
    fi
}

guard_verdict
release_gate
verifier_summary_pin
packaging_verdict

summary
[ "$failures" -eq 0 ]
