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
# install_auval_test.sh and install_choice_test.sh, the image's root list by
# root_list_test.sh, the stamp a --no-checks run leaves by stamp_name_test.sh,
# and the gate between the run and a published image by gate_wiring_test.sh,
# step_bodies_test.sh and release_check_test.sh. Running the two that felt
# relevant is how a new exit trap passed locally and the next rebuild failed:
# nothing said which set was the whole set, so "the suites pass" meant whichever
# suites had been picked. This runs the whole set, in one pass, and exits
# non-zero if any of them does.
#
# The order puts the seconds-long suites first and the two long ones last, so a
# broken installer or a stale ceiling is reported in the first minute rather than
# after packaging_gates_test.sh has spent its few minutes on mounted images. A
# failure does not stop the pass: the last line says how many there were, and
# each failing suite's log is named with its tail below.
#
# Two lists follow, and the guard between them is what keeps this one honest: a
# suite in tools/ that is in neither is a file nothing here runs, which a green
# pass would never say. That is how this list went stale — root_list_test.sh and
# stamp_name_test.sh both hold the packaging run's own calls, and both were
# written after the list and left out of it.
set -u

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root" || exit 2

# The suites this command runs, fastest first.
all=(legacy_swap auval_step legacy_block notarise_path waits_table bundle_rule
     slow_watch legacy_step install_choice install_auval publish_hash floor_rule
     release_check same_source root_list stamp_name step_bodies packaging_gates
     gate_wiring)

# The suites it does not, and why. Each one is a decision rather than a gap:
#   clean_install      MANUAL: it installs into this Mac's real Library and
#                      /Applications, so no automated pass may run it.
#   aax_validate       the AAX build's own properties; the image carries the AU
#   sign_aax           and the VST3, never an AAX bundle.
#   bundle_icon_build  builds one format from scratch — minutes — to hold its
#                      bundle to the icon the app draws.
#   headless_proof     the headless proof's record and restore, which its own job
#                      runs.
#   juce_pin           the JUCE cache key the build workflows share.
#   run_workflow       the workflow runner itself, for a tree with no remote.
excluded=(clean_install aax_validate sign_aax bundle_icon_build headless_proof
          juce_pin run_workflow)

logs="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-suites.XXXXXX")"
failed=0

# A pass with nothing to report keeps no logs; anything else leaves them — a
# failure to read, and also a kill, which never reaches the summary and would
# otherwise take its own evidence with it.
cleanup() {
    local status=$?
    if [ "$status" -eq 0 ]; then
        rm -rf "$logs"
    else
        printf '\nlogs kept in %s\n' "$logs"
    fi
}
trap cleanup EXIT

# A suite is run here or named as left out. One in neither list is named rather
# than skipped, so a suite added to tools/ cannot be run nowhere and go unnoticed.
listed() { case " ${all[*]} " in *" $1 "*) return 0 ;; esac; return 1; }
left_out() { case " ${excluded[*]} " in *" $1 "*) return 0 ;; esac; return 1; }
for script in tools/*_test.sh; do
    suite="$(basename "$script" _test.sh)"
    if ! listed "$suite" && ! left_out "$suite"; then
        printf 'FAIL  %s: %s is in neither list here, so nothing runs it\n' \
            "$suite" "$script"
        failed=$((failed + 1))
    fi
done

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
        # The suite's last line is where it stopped; the log is named because
        # the tail is a window and the whole of it is what a diagnosis needs.
        printf 'FAIL  %s (exit %s)  %s\n' "$suite" "$status" "$summary"
        printf '    log  %s\n' "$logs/$suite.log"
        tail -15 "$logs/$suite.log" | sed 's/^/    /'
        failed=$((failed + 1))
    fi
done

printf '\npackaging check  %d suite(s) run, %d failed, %ds\n' \
    "$ran" "$failed" "$((SECONDS - started))"
[ "$failed" -eq 0 ]
