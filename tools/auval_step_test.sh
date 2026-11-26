#!/usr/bin/env bash
# The packaging run's auval step, without a build.
#
#     bash tools/auval_step_test.sh        (exit 0 = every check passed)
#
# tools/build-dmg.sh's auval branch sits inside a 1600-line run that needs CMake,
# JUCE and a bundle before anything reaches it, so the branch itself lives in
# tools/auval-step.sh: the verdict, what it prints, and the sentence the run ends
# with. This drives that file with a stub `auval` on PATH and a ceiling of a
# second or two, so the three answers — validated, refused, and a scan still
# running when the ceiling arrives — are decided here instead of by whatever this
# Mac's registrar happens to be doing.
#
# What it cannot reach is a packaging run against a built AU: the step is run
# here with shims, from the function build-dmg.sh calls, so a dropped call, a
# verdict nothing dies on, or an error that stops naming its log fails here, and
# the skipped runs — no auval on the machine, or no Audio Unit installed for it
# to load, which is what every default run does — are executed rather than read.
# Nothing here needs a Mac, an Audio Unit, or auval itself.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
. "$root/tools/keep-logs.sh"   # a failure keeps its logs where a runner can read them

checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
expect() { # expect <what> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"
    else fail "$1 (expected '$2', got '$3')"; fi
}
has() { # has <what> <text> <line it must hold>
    if printf '%s\n' "$2" | grep -Fq -- "$3"; then ok "$1"
    else fail "$1 (no '$3' in: $(printf '%s' "$2" | tr '\n' '|'))"; fi
}
has_not() { # has_not <what> <text> <line it must not hold>
    if printf '%s\n' "$2" | grep -Fq -- "$3"; then
        fail "$1 (found '$3' in: $(printf '%s' "$2" | tr '\n' '|'))"
    else ok "$1"; fi
}

work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-auval-step.XXXXXX")"
# The runs that empty PATH to hide auval still need a shell: this one, by path.
bash_bin="$(command -v bash)"
cleanup() { keep_logs_if_failed "$failures" "$work"; rm -rf "$work"; }
trap cleanup EXIT

# Three auval's, each in a directory of its own, first on PATH. The slow one
# execs its sleep so the pid it records is the one process there is: the step
# kills that pid, and nothing is left to outlive the case.
mkdir -p "$work/ok" "$work/bad" "$work/slow" "$work/liar"
cat > "$work/ok/auval" <<'STUB'
#!/bin/sh
printf 'AU VALIDATION SUCCEEDED\n'
STUB
cat > "$work/bad/auval" <<'STUB'
#!/bin/sh
printf 'FATAL ERROR: did not find the component\n'
exit 1
STUB
cat > "$work/slow/auval" <<'STUB'
#!/bin/sh
printf '%s\n' "$$" > "$STUB_PID"
exec sleep 20
STUB
# Exits 0 and reports a failure: auval's status and its banner have not always
# agreed, and the banner is the claim a person can read.
cat > "$work/liar/auval" <<'STUB'
#!/bin/sh
printf 'FATAL ERROR: did not find the component\n'
exit 0
STUB
chmod +x "$work/ok/auval" "$work/bad/auval" "$work/slow/auval" "$work/liar/auval"

# A fresh shell per case, because the ceiling is read when the file is sourced:
# the same two files build-dmg.sh sources, and then the step's verdict, its
# output, and the sentence a calling run would die with.
out=""
rc=0
step() { # step <stub dir> <ceiling> <log>
    out=""; rc=0
    out="$(STUB_PID="$work/slow.pid" VOXATL_AUVAL_CEILING="$2" PATH="$work/$1:$PATH" \
        bash -c '. "$1/tools/auval-ceiling.sh"
                 . "$1/tools/auval-step.sh"
                 step_rc=0
                 auval_step "$2" || step_rc=$?
                 printf "PROBLEM=%s\n" "$AUVAL_STEP_PROBLEM"
                 exit "$step_rc"' _ "$root" "$3" 2>&1)" || rc=$?
}

# ---- a validation ---------------------------------------------------------
step ok 5 "$work/ok.log"
expect "a validation is a pass" 0 "$rc"
has "and says what auval said" "$out" "auval: AU VALIDATION SUCCEEDED"
has "with nothing for the run to die with" "$out" 'PROBLEM='

# ---- a refusal ------------------------------------------------------------
step bad 5 "$work/bad.log"
expect "a refusal is not a pass" 1 "$rc"
has "the log's last lines are printed" "$out" "FATAL ERROR: did not find the component"
has_not "and it is not reported as a validation" "$out" "AU VALIDATION SUCCEEDED"
has "the sentence the run ends with says it did not validate" "$out" \
    'PROBLEM=auval did not validate the Audio Unit'

# ---- a zero status without the line ---------------------------------------
# A pass is both halves. The step does not read the exit code on its own —
# auval_within_ceiling also requires AU VALIDATION SUCCEEDED in the log — so this is
# what a scan whose two answers disagree runs into, and it is a refusal rather than
# a validation.
step liar 5 "$work/liar.log"
expect "a zero status without the line is not a pass" 1 "$rc"
has "its report is printed" "$out" "FATAL ERROR: did not find the component"
has_not "and nothing calls it a validation" "$out" "AU VALIDATION SUCCEEDED"
has "the sentence the run ends with says it did not validate" "$out" \
    'PROBLEM=auval did not validate the Audio Unit'

# ---- still running at the ceiling -----------------------------------------
start=$SECONDS
step slow 1 "$work/slow.log"
elapsed=$((SECONDS - start))
expect "a scan still running at the ceiling is a verdict of its own" 2 "$rc"
has "it names the command it was waiting on" "$out" "auval -v aufx Vx01 VxAt"
has "and the ceiling it gave up at" "$out" "still running after 1s, so it was stopped"
has "and why the first scan can be slow" "$out" "restarts AudioComponentRegistrar"
has "and how to raise the ceiling" "$out" "VOXATL_AUVAL_CEILING raises the ceiling"
has "and the sentence the run ends with names the ceiling" "$out" \
    'PROBLEM=auval did not answer in 1s, so whether macOS can load the Audio Unit is unchecked'
has_not "and it does not claim a validation" "$out" "AU VALIDATION SUCCEEDED"
if [ "$elapsed" -le 6 ]; then
    ok "it stopped the scan instead of waiting it out (${elapsed}s for a 20s auval)"
else
    fail "it stopped the scan instead of waiting it out (took ${elapsed}s for a 20s auval)"
fi
slow_pid="$(cat "$work/slow.pid" 2>/dev/null || true)"
if [ -n "$slow_pid" ] && kill -0 "$slow_pid" 2>/dev/null; then
    fail "the auval it started is gone (pid $slow_pid outlived the ceiling)"
else
    ok "the auval it started is gone"
fi

# ---- the ceiling itself ---------------------------------------------------
ceiling() { # ceiling <VOXATL_AUVAL_CEILING> -> what the file settles on
    VOXATL_AUVAL_CEILING="$1" bash -c '. "$1/tools/auval-ceiling.sh"; printf "%s\n" "$AUVAL_CEILING"' \
        _ "$root" 2>&1
}
expect "an unset ceiling is two minutes" 120 "$(ceiling "")"
expect "the environment sets it" 7 "$(ceiling 7)"
expect "a value that is not a number falls back to two minutes" 120 "$(ceiling abc)"

# ---- the run's own step, called out of tools/auval-step.sh ----------------
# The branch lives in the file the verdict lives in, so there is nothing to extract:
# this calls auval_check with the run's own say/note/die/au_skip shimmed, and what
# runs is the step a packaging run takes rather than a copy of it.
#
# Each case owns one part of it: the note by the pass, the call and the die by the
# refusal and the ceiling, because a verdict nothing dies on — or a call that went
# somewhere else — leaves a run that says it passed. The log the sentence names
# cannot be read from any of that, because it lives in the work directory the exit
# trap deletes, so it is asserted from the file the refusal run wrote. The two
# skips are run as themselves; the default run's has a refusing auval on PATH, so
# a branch that fell through to the scan would die in that case rather than pass
# it, and its reason is asserted separately from the missing-auval one because a
# record that skipped the check for the wrong reason reads the same as a right one.
caller="$root/tools/build-dmg.sh"
# The function is only the run's step if the run calls it, and only a function if
# the run has the file it lives in: a dropped call line would leave every case here
# green and a run that never asks, and a dropped source line leaves auval_check
# undefined, which the build meets as "command not found" — nothing this suite
# calls would see either. Both are pinned for that reason, and nothing else about
# the block is.
unsourced=""
for lib in auval-ceiling.sh auval-step.sh; do
    grep -Fxq -- ". \"\$root/tools/$lib\"" "$caller" || unsourced="$unsourced $lib"
done
if [ -z "$unsourced" ]; then
    ok "and build-dmg.sh sources the ceiling and the step it calls"
else
    fail "build-dmg.sh does not source$unsourced, so a run would reach an undefined auval_check"
fi
call_lines=$(grep -Fc 'auval_check "$workdir" "$install"' "$caller" || true)
if [ "$call_lines" -eq 1 ]; then
    ok "and calls it once, with the run's workdir and install mode"
else
    fail "build-dmg.sh calls auval_check $call_lines times, not once"
fi
cat > "$work/run-step.sh" <<'RUN'
set -u
root="$1"; rundir="$2"; install="${3:-here}"
. "$root/tools/auval-ceiling.sh"
. "$root/tools/auval-step.sh"
say()     { printf '%s\n' "$*"; }
note()    { printf 'NOTE %s\n' "$*"; }
die()     { printf 'error: %s\n' "$*" >&2; exit 1; }
au_skip() { printf 'SKIP %s\n' "$*"; }
auval_check "$rundir" "$install"
RUN
run_run() { # run_run <ceiling> <PATH to search auval in> [install]
    out=""; rc=0
    out="$(VOXATL_AUVAL_CEILING="$1" PATH="$2" \
        "$bash_bin" "$work/run-step.sh" "$root" "$work" "${3:-here}" 2>&1)" || rc=$?
}
mkdir -p "$work/no-auval"
run_run 5 "$work/ok:$PATH"
expect "the run passes on a validation" 0 "$rc"
has "and records the check it ran" "$out" "NOTE auval           AU VALIDATION SUCCEEDED"
has_not "with nothing ending it" "$out" "error:"
run_run 5 "$work/bad:$PATH"
expect "the run stops on a refusal" 1 "$rc"
has "with the step's own sentence as its error" "$out" "error: auval did not validate the Audio Unit"
has "and the log a reader can fetch" "$out" "(log: $work/auval.log"
# The sentence and the file have to name one path, and the file has to hold this
# run's scan: the pass case wrote the same path minutes earlier, so existence on
# its own would be satisfied by a log the refusal never touched. The failing
# stub's line is what only this run can have written.
if grep -qF 'FATAL ERROR: did not find the component' "$work/auval.log" 2>/dev/null; then
    ok "and the log the sentence names is the one this run wrote"
else
    fail "the step's error names $work/auval.log, but it does not hold this run's scan ($(tail -1 "$work/auval.log" 2>/dev/null || echo 'no such file'))"
fi
has_not "and no check recorded" "$out" "NOTE auval"
run_run 1 "$work/slow:$PATH"
expect "the run stops at the ceiling too" 1 "$rc"
has "with the ceiling named in the error" "$out" \
    "error: auval did not answer in 1s, so whether macOS can load the Audio Unit is unchecked"
has "under the report of what it was waiting on" "$out" "still running after 1s, so it was stopped"
run_run 5 "$work/no-auval"             # no auval on it, and nothing else needed
expect "a machine with no auval does not fail the run" 0 "$rc"
has "it records the check as skipped instead" "$out" "SKIP auval auval is not installed"
# The default run installs no Audio Unit, so there is nothing for auval to load:
# the branch has to leave before the scan. The refusing stub on PATH is what says
# it did — a run that fell through would die on it — and the reason is asserted
# apart from the missing-auval one, because a record that skipped for the wrong
# reason reads exactly like a record that skipped for the right one.
run_run 5 "$work/bad:$PATH" no-install
expect "a run that installed nothing does not scan" 0 "$rc"
has "and says there was nothing to validate" "$out" \
    "auval skipped: it validates the Audio Unit installed for this Mac, and this run installed none"
has "and records the skip with its own reason" "$out" \
    "SKIP auval no Audio Unit was installed for this Mac (--install-here installs one)"
has_not "and does not reach the refusing auval beside it" "$out" "auval did not validate"
has_not "with nothing ending it" "$out" "error:"

# ---- the poll under the step, which the run's host test uses too ----------
# build-dmg.sh puts five launches through this — the ranges dump, the host test,
# the state round trip, and the Intel pair's own auval and host test — so what it
# reports matters as much as what it stops: a command's own status when it
# finished, and a stopped process's 143 when it did not.
cat > "$work/exit-zero" <<'CMD'
#!/bin/sh
exit 0
CMD
cat > "$work/exit-seven" <<'CMD'
#!/bin/sh
exit 7
CMD
cat > "$work/hang" <<'CMD'
#!/bin/sh
printf '%s\n' "$$" > "$HANG_PID"
exec sleep 20
CMD
chmod +x "$work/exit-zero" "$work/exit-seven" "$work/hang"
cat > "$work/bounded.sh" <<'RUN'
set -u
. "$1/tools/auval-ceiling.sh"
rc=0
run_within_ceiling "$2" "$3" "${@:4}" || rc=$?
printf 'RUN_STATUS=%s\n' "$RUN_STATUS"
exit "$rc"
RUN
bounded() { # bounded <seconds> <log> <command...>
    out=""; rc=0
    out="$(HANG_PID="$work/hang.pid" "$bash_bin" "$work/bounded.sh" "$root" "$@" 2>&1)" || rc=$?
}
bounded 5 "$work/zero.log" "$work/exit-zero"
expect "a command that finishes is not a stall" 0 "$rc"
bounded 5 "$work/seven.log" "$work/exit-seven"
expect "a refusal is still a finish" 0 "$rc"
has "with the command's own status, not the poller's" "$out" "RUN_STATUS=7"
start=$SECONDS
bounded 1 "$work/hang.log" "$work/hang"
hung=$((SECONDS - start))
expect "a command still running at the ceiling is the poller's own verdict" 2 "$rc"
has "and the status it reports is a stop, not a refusal" "$out" "RUN_STATUS=143"
if [ "$hung" -le 6 ]; then ok "the poll stopped it rather than waiting (${hung}s for a 20s command)"
else fail "the poll stopped it rather than waiting (took ${hung}s for a 20s command)"; fi
hang_pid="$(cat "$work/hang.pid" 2>/dev/null || true)"
if [ -n "$hang_pid" ] && kill -0 "$hang_pid" 2>/dev/null; then
    fail "the command it stopped is gone (pid $hang_pid outlived the ceiling)"
else
    ok "the command it stopped is gone"
fi

printf '\nauval step  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
