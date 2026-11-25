#!/bin/bash
# Every suite the packaging run depends on, in one command — not sourced.
#
#   bash tools/packaging_check.sh            # the whole set, about a quarter hour
#   bash tools/packaging_check.sh <name>...  # only the suites named
#
# What tools/build-dmg.sh is worth is held by a dozen suites rather than one: the
# run's own blocks by packaging_gates_test.sh, the exits it takes by
# legacy_swap_test.sh — which the run itself executes — the waits by
# slow_watch_test.sh and auval_step_test.sh, the installer it runs by
# install_auval_test.sh and install_choice_test.sh, and the gate between the run
# and a published image by gate_wiring_test.sh and release_check_test.sh. Running
# the two that felt relevant is how a new exit trap passed locally and the next
# rebuild failed: nothing said which set was the whole set, so "the suites pass"
# meant whichever suites had been picked. This runs the whole set, in one pass,
# and exits non-zero if any of them does.
#
# The order puts the seconds-long suites first and the two long ones last, so a
# broken installer or a stale ceiling is reported in the first minute rather than
# after packaging_gates_test.sh has spent its few minutes on mounted images. A
# failure does not stop the
# pass: the last line says how many there were, and each one's tail is printed.
#
# clean_install_test.sh is not in it. It is MANUAL, installs into this Mac's real
# Library and /Applications, and needs a machine the plug-ins have never been on;
# it is run by hand after a packaging run, and the README says so.
set -u

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root" || exit 2

all=(legacy_swap auval_step legacy_block notarise_path waits_table bundle_rule
     slow_watch legacy_step install_choice install_auval publish_hash floor_rule
     release_check same_source packaging_gates gate_wiring)

logs="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-suites.XXXXXX")"
failed=0

cleanup() { # a passing pass keeps no logs; a failing one leaves them to read
    if [ "$failed" -eq 0 ]; then
        rm -rf "$logs"
    else
        printf '\nlogs kept in %s\n' "$logs"
    fi
}
trap cleanup EXIT

suites=("$@")
[ "$#" -gt 0 ] || suites=("${all[@]}")

ran=0
started=$SECONDS
for suite in "${suites[@]}"; do
    script="tools/${suite}_test.sh"
    if [ ! -f "$script" ]; then
        printf 'FAIL  %s: there is no %s\n' "$suite" "$script"
        failed=$((failed + 1))
        continue
    fi
    printf '\n== %s\n' "$suite"
    status=0
    bash "$script" > "$logs/$suite.log" 2>&1 || status=$?
    ran=$((ran + 1))
    # Each suite ends with its own count. Printing that line here is what makes
    # this command's output a statement about every suite rather than the last.
    summary="$(grep -v '^$' "$logs/$suite.log" | tail -1)"
    if [ "$status" -eq 0 ]; then
        printf 'ok    %s  %s\n' "$suite" "${summary:-(no summary line)}"
    else
        printf 'FAIL  %s (exit %s)  %s\n' "$suite" "$status" "$summary"
        tail -15 "$logs/$suite.log" | sed 's/^/    /'
        failed=$((failed + 1))
    fi
done

printf '\npackaging check  %d suite(s) run, %d failed, %ds\n' \
    "$ran" "$failed" "$((SECONDS - started))"
[ "$failed" -eq 0 ]
