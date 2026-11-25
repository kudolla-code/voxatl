#!/bin/bash
# A command that is still running after a limit is reported, not stopped — sourced,
# not run.
#
#   . tools/slow-watch.sh
#   watch_slow <seconds> <what> <command...>        # the command's output streams
#   watch_slow_quiet <seconds> <what> <command...>  # its output is discarded
#
# The status returned is the command's own, so a caller that dies on a failure
# still dies on the failure and not on the wait.
#
# Two entry points because a redirection on the call would swallow the report: a
# caller writing `watch_slow 120 … hdiutil create … >/dev/null` redirects the
# function's own output too, since shell redirections bind to the command being
# called. A call whose output nobody wants says so in the name instead, and the
# redirect happens inside, around the command alone.
#
# tools/auval-ceiling.sh's run_within_ceiling stops what it waits on, which is
# right for the scans there — a check that has not answered has not run — and
# wrong for the waits here. A stopped ditto leaves half a bundle in the image's
# folder, a stopped hdiutil leaves a volume mounted under a half-written image,
# and a stopped plug-in restore leaves this Mac with the Intel pair installed.
# Waiting late is recoverable; copying halfway is not, so this only says what it
# sees and gets out of the way.
#
# It prints rather than logging: a warning in a file nobody opens is not a report,
# and the run's output is already the record of what happened.

watch_slow() { # watch_slow <seconds> <what> <command...>
    watch_slow_in stream "$@"
}

watch_slow_quiet() { # watch_slow_quiet <seconds> <what> <command...>
    watch_slow_in quiet "$@"
}

watch_slow_in() { # watch_slow_in <stream|quiet> <seconds> <what> <command...>
    local mode="$1" limit="$2" what="$3" waited=0 reported=0 pid=0 status=0
    shift 3
    if [ "$mode" = quiet ]; then
        "$@" >/dev/null 2>&1 &
    else
        "$@" &
    fi
    pid=$!
    # Polled a second at a time with the command in front, so a build's own output
    # keeps arriving as it is produced. `kill -0` sees a child until bash reaps it,
    # so a command that finishes ends the loop within a second of doing so.
    while kill -0 "$pid" 2>/dev/null; do
        sleep 1
        waited=$((waited + 1))
        if [ "$reported" -eq 0 ] && [ "$waited" -ge "$limit" ]; then
            reported=1
            printf 'slow  %s has been running for %ss (pid %s); still waiting, and it is not being stopped\n' \
                "$what" "$waited" "$pid"
        fi
    done
    wait "$pid" || status=$?
    if [ "$reported" -eq 1 ]; then
        printf 'slow  %s finished after %ss, exit %s\n' "$what" "$waited" "$status"
    fi
    return "$status"
}
