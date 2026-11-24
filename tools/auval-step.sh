#!/bin/bash
# The packaging run's auval step, in one place — sourced, not run.
#
#   . tools/auval-ceiling.sh     # auval_within_ceiling and AUVAL_CEILING
#   . tools/auval-step.sh
#   auval_rc=0
#   auval_step "$log" || auval_rc=$?
#
# tools/build-dmg.sh's auval step is one branch of a 1600-line run that needs
# CMake, JUCE and a bundle before anything reaches it, so the verdict and its
# words live here and tools/auval_step_test.sh drives this file with a stub
# `auval` on PATH. That is the whole reason it is a file of its own: a branch
# nothing can reach is a branch nothing checks.
#
# auval_step prints what it found, in the form tools/build-dmg.sh's say() writes,
# and returns 0 validated / 1 answered and did not validate / 2 stopped at the
# ceiling. For the two that are not a pass it also sets AUVAL_STEP_PROBLEM to the
# sentence the run ends with, so the wording is here rather than in the build
# script. The accounting stays in build-dmg.sh: a 0 is a check that passed and
# goes into the record, and a problem ends the run.

AUVAL_STEP_PROBLEM=""

auval_step() { # auval_step <log>
    local rc=0
    AUVAL_STEP_PROBLEM=""
    auval_within_ceiling "$1" -v aufx Vx01 VxAt || rc=$?
    case "$rc" in
        0) printf 'auval: AU VALIDATION SUCCEEDED\n' ;;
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
