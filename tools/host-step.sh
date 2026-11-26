#!/bin/bash
# The packaging run's three host_test steps, in one place — sourced, not run.
#
#   . tools/auval-ceiling.sh     # run_within_ceiling and RUN_STATUS
#   . tools/host-step.sh
#   ranges_step                  # the parameter contract, read from a bundle
#   host_test_step               # a host loads the bundles at all
#   state_step                   # a session's state survives a round trip
#
# tools/build-dmg.sh reaches these only after CMake, JUCE, a build, a signature
# and an install, so nothing there could be run on a checkout; the suite that held
# them cut them out of the run's text between two markers, which made a reworded
# comment or a reflowed line a change to the test, and left the question of what
# was actually launched to a grep. Here they are functions: build-dmg.sh keeps one
# call site each, tools/packaging_gates_test.sh calls the functions with stubs and
# the run's primitives shimmed, and the call site is pinned so a step cannot
# quietly leave the run.
#
# The caller provides the run's own pieces, because they belong to the run: the
# binary (`host_test`), the bundles it may open (`host_bundles`), the ceiling
# (`host_ceiling`), the range dump's path (`ranges_dump`), the `dist/plugins` the
# ranges are compared against, and `step`, `say`, `note`, `die`, `au_skip`,
# `skip_note`, `require_headless_start` and `au_not_opened`. build-dmg.sh passes
# its own; the suite passes stubs. Nothing here reads a variable the run does not
# already set on the way in, which is what keeps the two callers honest.
#
# The log paths are /tmp rather than the run's work directory because that is what
# the counts step and the failure trap read afterwards: the trap copies these two
# out beside the work directory it deletes, and a run that wrote them elsewhere
# would certify a figure from an older run. They are literal here so both callers
# name the same file.

ranges_step() {
    # The whole dump, not a window: a refused run prints its refusals before a
    # single row, so on failure this file is only those lines — and the one naming
    # the bundle is what tells an unreadable bundle from one built elsewhere.
    run_within_ceiling "$host_ceiling" "$ranges_dump" \
        "$host_test" --ranges "${host_bundles[@]}" \
        || die "host_test was still running after ${host_ceiling}s, so the range dump was stopped: ${host_test} --ranges (full log: $ranges_dump)"
    [ "$RUN_STATUS" -eq 0 ] \
        || { cat "$ranges_dump"
             die "host_test refused the bundles: their ranges cannot be read, or they were not built from these sources (full log: $ranges_dump)"; }
    # the bundles themselves are passed too: a dist/plugins left over from an
    # earlier build cannot certify the ranges of a tree that has since moved
    ranges_out="$(python3 native/Tools/param_ranges.py native/Tests/param_ids.txt "$ranges_dump" \
        dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3)" \
        || die "the plug-ins in dist/ disagree with Tests/param_ids.txt, or were not built from this tree"
    printf '%s\n' "$ranges_out"
    note "parameter ranges $(printf '%s' "$ranges_out" | sed 's/^ranges //' | paste -sd'; ' -)"
    if [ ${#host_bundles[@]} -eq 1 ]; then
        say "  the AU's ranges were not read: $(au_not_opened)"
        au_skip "AU ranges" "$(au_not_opened)"
    fi
}

host_test_step() {
    # An Audio Unit is reached through the Audio Component registrar, which answers
    # only inside a login session and only for an id some installed copy registered.
    # A VST3 is loaded from its own bundle and needs neither — see host_bundles.
    if [ -x "$host_test" ]; then
        run_within_ceiling "$host_ceiling" /tmp/voxatl-host_test.log \
            "$host_test" "${host_bundles[@]}" \
            || die "the host test was still running after ${host_ceiling}s, so it was stopped: ${host_test} (log: /tmp/voxatl-host_test.log)"
        [ "$RUN_STATUS" -eq 0 ] \
            || { tail -20 /tmp/voxatl-host_test.log; die "the host test failed (full log: /tmp/voxatl-host_test.log)"; }
        require_headless_start /tmp/voxatl-host_test.log "the host test"
        say "host test: $(tail -1 /tmp/voxatl-host_test.log)"
        note "host test       $(tail -1 /tmp/voxatl-host_test.log)"
        if [ ${#host_bundles[@]} -eq 1 ]; then
            say "  the AU was not opened: $(au_not_opened)"
            au_skip "AU host test" "$(au_not_opened)"
        fi
    else
        say "host_test is not built; skipped"
        skip_note "host test" "host_test is not built"
        # The counts step below holds the README to the logs this run wrote, and a
        # log left by an earlier run would certify a figure this one never measured.
        rm -f /tmp/voxatl-host_test.log
    fi
}

state_step() {
    # What a session saves and reloads is not the panel's preset JSON: it is what
    # the wrapper hands out of getStateInformation and puts back through
    # setStateInformation. Nothing else in this build calls either one, so a
    # restore that dropped a parameter, or a non-parameter field that never came
    # back, could ship with every other gate green.
    if [ -x "$host_test" ]; then
        run_within_ceiling "$host_ceiling" /tmp/voxatl-host_state.log \
            "$host_test" --state "${host_bundles[@]}" \
            || die "the state round trip was still running after ${host_ceiling}s, so it was stopped: ${host_test} --state (log: /tmp/voxatl-host_state.log)"
        [ "$RUN_STATUS" -eq 0 ] \
            || { tail -20 /tmp/voxatl-host_state.log; die "the state round trip failed (full log: /tmp/voxatl-host_state.log)"; }
        require_headless_start /tmp/voxatl-host_state.log "the state round trip"
        say "state round trip: $(tail -1 /tmp/voxatl-host_state.log)"
        note "state round trip $(tail -1 /tmp/voxatl-host_state.log)"
    else
        say "host_test is not built; the state round trip is skipped"
        skip_note "state round trip" "host_test is not built"
        rm -f /tmp/voxatl-host_state.log
    fi
}
