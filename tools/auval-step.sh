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
# script: a function can return one thing, and a captured stdout would swallow the
# report it prints. It is the same shape as the ceiling file's RUN_STATUS, which is
# set on every call and read straight after. The accounting stays in build-dmg.sh:
# a 0 is a check that passed and goes into the record, and a problem ends the run.
#
# The installer carries its own sentence for the same wait, and that is deliberate:
# the image ships it alone, so it cannot source this file, and what the two share
# is one fact — the first scan after a registrar restart can take minutes. Around
# that fact the audiences want different things (this one raises a ceiling the run
# owns; the installer has just proved a copy and says so), which is why a third
# shipped file of prose would buy nothing.

auval_step() { # auval_step <log>
    local rc=0
    # Set on every call, so a caller reading it after one never reads the last
    # call's sentence, and reading it before one is an error worth having.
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
