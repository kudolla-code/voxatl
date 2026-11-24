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
# What it cannot reach is the run around the step: that build-dmg.sh calls it at
# all, and that a non-zero verdict ends the run, are still exercised only by a
# packaging run. Nothing here needs a Mac, an Audio Unit, or auval itself.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"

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
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

# Three auval's, each in a directory of its own, first on PATH. The slow one
# execs its sleep so the pid it records is the one process there is: the step
# kills that pid, and nothing is left to outlive the case.
mkdir -p "$work/ok" "$work/bad" "$work/slow"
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
chmod +x "$work/ok/auval" "$work/bad/auval" "$work/slow/auval"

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

printf '\nauval step  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
