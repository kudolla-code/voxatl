#!/bin/bash
# The packaging run's auval step, in one place — sourced, not run.
#
#   . tools/auval-ceiling.sh     # auval_within_ceiling and AUVAL_CEILING
#   . tools/auval-step.sh
#   auval_rc=0
#   auval_step "$log" || auval_rc=$?     # the verdict
#   auval_check "$workdir" "$install"    # the run's step, verdict and all
#
# tools/build-dmg.sh's auval step is one branch of a 1600-line run that needs
# CMake, JUCE and a bundle before anything reaches it, so the branch itself lives
# here — auval_check, the whole step — and tools/auval_step_test.sh calls it with
# the run's say/note/die/au_skip shimmed and a stub `auval` on PATH. That is the
# whole reason it is a file of its own: a branch nothing can reach is a branch
# nothing checks.
#
# auval_step prints what it found, in the form tools/build-dmg.sh's say() writes,
# and returns 0 validated / 1 answered and did not validate / 2 stopped at the
# ceiling. Validated is both halves: a zero status and the AU VALIDATION SUCCEEDED
# line in the log, which auval_within_ceiling requires together because on real
# Macs the two have not always agreed. For the two that are not a pass it also sets AUVAL_STEP_PROBLEM to the
# sentence the run ends with, so the wording is here rather than in the build
# script: a function can return one thing, and a captured stdout would swallow the
# report it prints. It is the same shape as the ceiling file's RUN_STATUS, which is
# set on every call and read straight after. The accounting stays in build-dmg.sh:
# a 0 is a check that passed and goes into the record, and a problem ends the run.
#
# The installer runs the same scan in its own terms. It is the image's one
# script, so it cannot source this file and its copy of the wait is inline; what
# it does with the answer is a report, not a verdict — a scan that reaches the
# ceiling is stopped and called unchecked rather than failed, the last fifteen
# lines of the report are printed, and the install still exits 0. This is the
# fatal half: the same scan under a ceiling the run can raise with
# VOXATL_AUVAL_CEILING, where a refusal or a stop at it ends the run.

auval_step() { # auval_step <log>
    local rc=0
    # Set on every call, so a caller reading it after one never reads the last
    # call's sentence, and reading it before one is an error worth having.
    AUVAL_STEP_PROBLEM=""
    auval_within_ceiling "$1" -v aufx Vx01 VxAt || rc=$?
    case "$rc" in
        0) # Not reachable on the status alone: auval_within_ceiling answers 0 only
           # when the log carries the line as well.
           printf 'auval: AU VALIDATION SUCCEEDED\n' ;;
        2) printf 'auval: still running after %ss, so it was stopped:\n' "$AUVAL_CEILING"
           printf '  auval -v aufx Vx01 VxAt\n'
           printf '  the installer restarts AudioComponentRegistrar, and the first scan\n'
           printf "  after that rebuilds this Mac's Audio Unit list; it can take minutes\n"
           printf '  once. VOXATL_AUVAL_CEILING raises the ceiling.\n'
           AUVAL_STEP_PROBLEM="auval did not answer in ${AUVAL_CEILING}s, so whether macOS can load the Audio Unit is unchecked" ;;
        *) tail -20 "$1"
           AUVAL_STEP_PROBLEM="auval did not validate the Audio Unit" ;;
    esac
    return "$rc"
}

# The run's step, whole: what it records when the AU validates, what ends the run
# when it does not, and the two ways it is skipped before auval is reached. The
# primitives are the caller's — say, note, die and au_skip — so what runs here is
# the step a packaging run takes, not a copy of it: build-dmg.sh calls it with its
# own, and tools/auval_step_test.sh calls it with shims.
#
# The workdir is an argument rather than a global: the log this step names is in the
# run's work directory, and a caller that passes a different one gets a sentence
# pointing where it looked.
auval_check() { # auval_check <workdir> <install mode>
    local workdir="$1" install="$2"
    if [ "$install" != "here" ]; then
        say "auval skipped: it validates the Audio Unit installed for this Mac, and this run installed none"
        au_skip "auval" "no Audio Unit was installed for this Mac (--install-here installs one)"
    elif command -v auval >/dev/null; then
        # Bounded, and fatal when it runs out. Unlike the installer, which has the
        # copied bytes and the signature to stand on, this step is the only place
        # the run asks whether macOS can load the AU: a scan that never answers is
        # a check that did not run, and with --install-here the skip budget fails
        # the run over one anyway. Saying so in seconds beats holding the run.
        if auval_step "$workdir/auval.log"; then
            note "auval           AU VALIDATION SUCCEEDED"
        else
            # The scan's output is in the work directory, which the exit trap
            # deletes: the cleanup copies it out first and names the directory at
            # the end, so the path in this sentence is one a reader can ask for.
            die "$AUVAL_STEP_PROBLEM (log: $workdir/auval.log, copied out if this run fails)"
        fi
    else
        say "auval is not installed; skipped"
        au_skip "auval" "auval is not installed"
    fi
}
