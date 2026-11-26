#!/bin/bash
# The logs a failing suite's messages point at, copied somewhere a runner keeps —
# sourced, not run.
#
#   . tools/keep-logs.sh
#   keep_logs_now <dir> [<dir>...]           # this run's logs, now
#   keep_logs_if_failed <status> <dir>...    # only when the run failed
#
# A suite writes its scans into a work directory its own exit trap removes, and
# the sentences its failing cases print name files in it — a scan's last lines,
# "probe log: $workdir/intel-probe.log", the fixture a verifier refused. On a
# developer's machine the suite can be run again; on a hosted runner the machine
# goes with the job, so those paths name nothing by the time anyone reads the
# failure. This copies the .log files out first, into ${VOXATL_LOG_DIR:-dist/logs}
# relative to where the suite was run, and prints each by name: the entry for a
# failure says what to open rather than only where to look. A passing suite keeps
# nothing, so a checkout does not grow a directory nobody asked for.
#
# .github/workflows/gate-wiring.yml uploads that directory when a job fails, and
# .github/workflows/clean-package.yml does the same for the packaging run, whose
# own copy of this question lives in tools/build-dmg.sh: it keeps the step that
# failed's logs rather than every log in the run and names its files relative to
# the tree it builds in, neither of which a suite needs, and it runs before this
# file could be sourced by it.
keep_logs_now() { # keep_logs_now <dir>...
    local kept="${VOXATL_LOG_DIR:-dist/logs}" dir log copied=0
    [ "$#" -gt 0 ] || return 0
    for dir in "$@"; do
        [ -d "$dir" ] || continue
        for log in "$dir"/*.log; do
            [ -f "$log" ] || continue
            # Emptied on the first file, so what a reader is handed is this run's
            # logs rather than one from a failure that was already diagnosed.
            if [ "$copied" -eq 0 ]; then
                rm -rf "$kept"
                mkdir -p "$kept" || return 0
                copied=1
            fi
            cp "$log" "$kept/" 2>/dev/null || true
        done
    done
    [ "$copied" -eq 1 ] || return 0
    printf 'logs kept in %s\n' "$kept"
    for log in "$kept"/*.log; do
        printf '  %s\n' "$log"
    done
    return 0
}

keep_logs_if_failed() { # keep_logs_if_failed <status> <dir>...
    local status="$1"
    shift
    [ "$status" = 0 ] || keep_logs_now "$@"
}
