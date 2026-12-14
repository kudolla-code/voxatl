#!/bin/bash
# Every suite the packaging run depends on, in one command — not sourced.
#
#   bash tools/packaging_check.sh            # the whole set, about a quarter hour
#   bash tools/packaging_check.sh --fast     # without the two long suites
#   bash tools/packaging_check.sh <name>...  # only the suites named
#
# What tools/build-dmg.sh is worth is held by a dozen suites rather than one: the
# run's own blocks by packaging_gates_test.sh, the exits it takes by
# legacy_swap_test.sh — which the run itself executes — the waits by
# slow_watch_test.sh and auval_step_test.sh, the installer it runs by
# install_auval_test.sh and install_choice_test.sh, the image's root list by
# root_list_test.sh, the stamp a --no-checks run leaves by stamp_name_test.sh,
# the checked-in screenshots by editor_shots_test.sh and the rule they are held
# to by editor_hold_test.sh, and the gate between
# the run and a published image by gate_wiring_test.sh, step_bodies_test.sh and
# release_check_test.sh. Running the two that felt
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
# A suite that never finishes is a failure too, and a different one: each gets a
# ceiling, and one still running at it is stopped — with what it started, and
# killed if it will not go — and reported by name with its log, so a hang costs
# the ceiling rather than every suite after it. The stop is tools/auval-ceiling.sh's run_within_ceiling; the
# ceiling in that file is auval's, not this one. 1800 seconds is what the longest
# suite needs — gate_wiring_test.sh took 1131s on a machine that was rebuilding
# another project — so a lower default would stop a suite that was working.
# VOXATL_SUITE_CEILING lowers it for a suite being watched.
#
# Every suite's seconds are printed beside its result and the slowest are named
# under the count, with their share of the ceiling. A ceiling is only useful as
# a number if a pass that stayed under it says how far under it was: a suite that
# has crept from a minute to twenty reads here, before it trips.
#
# `--fast` leaves those two out — packaging_gates_test.sh mounts an image for
# minutes and gate_wiring_test.sh walks the workflows for four — so a change
# being worked on gets an answer in a minute or two rather than nine. It is not
# the whole set, and its summary says which two it left out, so a green fast
# pass is never read as a packaging run that was held. Names given with it still
# win: `--fast legacy_swap` runs that one suite.
#
# Two lists follow, and the guard between them is what keeps this one honest: a
# suite in tools/ that is in neither is a file nothing here runs, which a green
# pass would never say. That is how this list went stale — root_list_test.sh and
# stamp_name_test.sh both hold the packaging run's own calls, and both were
# written after the list and left out of it.
#
# A suite for a script build-dmg.sh sources or runs is a suite about the run, so
# the second guard reads the run's own text, takes every tools/*.sh it names,
# and fails on one whose `_test.sh` exists and is not in `all` — for these, being
# in the excluded list with a reason beside it is still being left out. The
# lists cannot know a script was added to the run; the run's text always does.
set -u

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root" || exit 2

# The suites this command runs, fastest first.
all=(legacy_swap auval_step legacy_block notarise_path waits_table bundle_rule
     slow_watch hdiutil_step legacy_step install_choice install_auval publish_hash floor_rule
     release_check release_dispatch same_source notarise_block root_list
     stamp_name editor_shots editor_hold editor_capture_step step_bodies postmortem
     packaging_gates gate_wiring)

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

# The two that cost minutes, and what --fast leaves out. Parsed before a log
# directory exists, so a bad flag answers with the usage and leaves nothing.
long=(packaging_gates gate_wiring)
fast=0
named=0
suites=()
for arg in "$@"; do
    case "$arg" in
        --fast) fast=1 ;;
        -*) printf 'usage: bash tools/packaging_check.sh [--fast] [suite...]\n' >&2
            exit 2 ;;
        *) suites+=("$arg"); named=$((named + 1)) ;;
    esac
done
if [ "$named" -eq 0 ]; then
    if [ "$fast" -eq 0 ]; then
        suites=("${all[@]}")
    else
        for suite in "${all[@]}"; do
            case " ${long[*]} " in *" $suite "*) continue ;; esac
            suites+=("$suite")
        done
    fi
fi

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

# The suites covering a script build-dmg.sh sources or runs, read from its own
# text each time: a script and its suite arrive together, and a list written by
# hand here would not know they had. Nothing checks that a run's script has a
# suite; what is checked is that one covering it is not left out.
run_suites=" "
while IFS= read -r script; do
    base="$(basename "$script" .sh)"
    suite="${base//-/_}"
    [ -f "tools/${suite}_test.sh" ] || continue
    case "$run_suites" in *" $suite "*) continue ;; esac
    run_suites="$run_suites$suite "
done < <(grep -o 'tools/[a-zA-Z0-9_.-]*\.sh' tools/build-dmg.sh | sort -u)

# A suite is run here or named as left out. One in neither list is named rather
# than skipped, so a suite added to tools/ cannot be run nowhere and go
# unnoticed — except one covering the run's own script, which is answered below
# by a failure rather than by a sentence, because the run depends on it.
listed() { case " ${all[*]} " in *" $1 "*) return 0 ;; esac; return 1; }
left_out() { case " ${excluded[*]} " in *" $1 "*) return 0 ;; esac; return 1; }
for script in tools/*_test.sh; do
    suite="$(basename "$script" _test.sh)"
    case "$run_suites" in *" $suite "*) continue ;; esac
    if ! listed "$suite" && ! left_out "$suite"; then
        printf 'FAIL  %s: %s is in neither list here, so nothing runs it\n' \
            "$suite" "$script"
        failed=$((failed + 1))
    fi
done
for suite in $run_suites; do
    if listed "$suite"; then continue; fi
    printf 'FAIL  %s: build-dmg.sh sources or runs the script it covers, and\n' \
        "$suite"
    printf '      tools/%s_test.sh exists: a suite about the run cannot be\n' \
        "$suite"
    printf '      left out here, so it is either run or the run stops using it\n'
    failed=$((failed + 1))
done

# The ceiling every suite is held to. A value that is not a number, or is zero,
# falls back rather than turning the comparison into an error once a second or
# stopping every suite the moment it starts.
SUITE_CEILING="${VOXATL_SUITE_CEILING:-1800}"
case "$SUITE_CEILING" in ''|*[!0-9]*) SUITE_CEILING=1800 ;; esac
[ "$SUITE_CEILING" -gt 0 ] || SUITE_CEILING=1800
. "$root/tools/auval-ceiling.sh"
# A suite gets five seconds to leave after the stop's TERM before its group is
# killed: a suite whose trap caught the signal would otherwise hold this pass,
# which is what the ceiling is there to prevent. The run's own ceiling leaves the
# kill off, because there a half-finished copy is worse than a wait.
RUN_KILL_AFTER=5

# A failure's evidence: the path of its log and the tail of it under the FAIL
# line. The path is named because the tail is a window and the whole log is what
# a diagnosis needs.
show_log() { # show_log <suite>
    printf '    log  %s\n' "$logs/$1.log"
    tail -15 "$logs/$1.log" | sed 's/^/    /'
}

ran=0
ran_names=()
ran_secs=()
started=$SECONDS
for suite in "${suites[@]}"; do
    script="tools/${suite}_test.sh"
    if [ ! -f "$script" ]; then
        printf 'FAIL  %s: there is no %s\n' "$suite" "$script"
        failed=$((failed + 1))
        continue
    fi
    printf '\n== %s\n' "$suite"
    # The suite writes its own log and is stopped as a group at the ceiling, so a
    # build or a scan it started cannot outlive the pass that gave up on it. A
    # non-zero return means it was still running and was stopped there.
    stopped=0
    ran_at=$SECONDS
    run_within_ceiling "$SUITE_CEILING" "$logs/$suite.log" bash "$script" || stopped=1
    status=$RUN_STATUS
    took=$((SECONDS - ran_at))
    ran=$((ran + 1))
    ran_names+=("$suite")
    ran_secs+=("$took")
    # Each suite ends with its own count. Printing that line here is what makes
    # this command's output a statement about every suite rather than the last.
    summary="$(grep -v '^$' "$logs/$suite.log" | tail -1)"
    if [ "$stopped" -eq 1 ]; then
        # Not an exit status to read: the suite was still going, so its last line
        # is where it had got to rather than what it found. What its exit trap
        # would have removed may still be there, which is the other reason the
        # log is kept.
        printf 'FAIL  %s  was still running at its %ss ceiling; it and what it started were stopped\n' \
            "$suite" "$SUITE_CEILING"
        show_log "$suite"
        failed=$((failed + 1))
    elif [ "$status" -eq 0 ]; then
        printf 'ok    %s  %ss  %s\n' "$suite" "$took" "${summary:-(no summary line)}"
    else
        # The suite's last line is where it stopped.
        printf 'FAIL  %s (exit %s, %ss)  %s\n' "$suite" "$status" "$took" "$summary"
        show_log "$suite"
        failed=$((failed + 1))
    fi
done

# A fast pass answers a different question from the whole set, so it says so
# before the count rather than after it: a green one is not a held packaging run.
if [ "$fast" -eq 1 ] && [ "$named" -eq 0 ]; then
    printf '\nfast  packaging_gates and gate_wiring were not run\n'
fi

# The three that took longest, with the first one's share of the ceiling: the
# seconds are on each line already, and this is the line a reader keeps.
if [ "$ran" -gt 0 ]; then
    slowest="$(for i in "${!ran_names[@]}"; do
        printf '%s %s\n' "${ran_secs[$i]}" "${ran_names[$i]}"
    done | sort -rn | head -3)"
    line=""
    i=0
    while read -r t name; do
        [ -n "$name" ] || continue
        if [ "$i" -eq 0 ]; then
            # Tenths of a percent, so a suite that costs a minute or two of the
            # half hour reads as hours-short-of, not as a flat zero.
            tenths=$((t * 1000 / SUITE_CEILING))
            line="$name ${t}s ($((tenths / 10)).$((tenths % 10))% of the ${SUITE_CEILING}s ceiling)"
        else
            line="$line, then $name ${t}s"
        fi
        i=$((i + 1))
    done <<<"$slowest"
    [ -z "$line" ] || printf '\nslowest  %s\n' "$line"
fi
printf '\npackaging check  %d suite(s) run, %d failed, %ds\n' \
    "$ran" "$failed" "$((SECONDS - started))"
[ "$failed" -eq 0 ]
