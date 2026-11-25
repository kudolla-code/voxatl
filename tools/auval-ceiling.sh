#!/bin/bash
# A ceiling for `auval`, which has none of its own — sourced, not run.
#
#   . tools/auval-ceiling.sh
#   auval_within_ceiling <log> -v aufx Vx01 VxAt   # 0, 1 or 2
#
# auval answers in seconds on a warm Audio Unit list and can take minutes on a cold
# one: AudioComponentRegistrar holds that list, the installer restarts it, and the
# first scan after that rebuilds every Audio Unit on the Mac. The run's wait has to
# end, because a job that stops there says nothing about the build — so its step and
# its long launches come through here.
#
# The installer that ships in the image does not: it runs plain auval and reports
# it. Bounding that wait would mean a second file at the volume's root, which is a
# contract on everyone who opens the image for a wait only the person running the
# install is actually watching.
#
# AUVAL_CEILING is 120 seconds unless VOXATL_AUVAL_CEILING says otherwise; a value
# that is not a number falls back to 120 rather than turning the comparison into an
# error once a second.

AUVAL_CEILING="${VOXATL_AUVAL_CEILING:-120}"
case "$AUVAL_CEILING" in ''|*[!0-9]*) AUVAL_CEILING=120 ;; esac

# The poll itself, which asks nothing about auval: any command, any ceiling.
# 0 = it finished, and RUN_STATUS holds its exit status; 2 = it was still running
# at the ceiling, so it was stopped, and RUN_STATUS is 143. A poll, because macOS
# has no `timeout`: `kill -0` sees a child until bash reaps it, so a run that
# finishes ends the loop within a second of doing so. auval was its first user —
# tools/build-dmg.sh also puts its host_test launches through it, which is why it
# is a command runner rather than a validator.
RUN_STATUS=0
run_within_ceiling() { # run_within_ceiling <seconds> <log> <command...>
    local ceiling="$1" log="$2" waited=0 pid monitor=0
    shift 2
    RUN_STATUS=0
    # The command is given a process group of its own, so the ceiling stops what
    # it started as well as the command itself. A plain `kill $pid` reached only
    # the child: host_test opens a host and a plug-in scan can start a second
    # process, and those outlived a step that had already said it gave up — still
    # holding the bundle, the plug-in folder or the log. macOS has no setsid, and
    # job control is what gives a background job its own group, so it is switched
    # on for the launch alone, and restored rather than switched off in case the
    # caller already had it.
    case $- in *m*) monitor=1 ;; esac
    [ "$monitor" -eq 1 ] || set -m
    # stdin from /dev/null as a background job has it with job control off: a job
    # in its own group that read the terminal would be stopped, not answered.
    "$@" >"$log" 2>&1 </dev/null &
    pid=$!
    [ "$monitor" -eq 1 ] || set +m
    while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt "$ceiling" ]; do
        sleep 1
        waited=$((waited + 1))
    done
    if kill -0 "$pid" 2>/dev/null; then
        # The group, not the pid: the child leads the group that holds what it
        # spawned, so -TERM reaches both. A group that was never created — a
        # shell without job control, a command that left it — falls back to the
        # pid, which is what this always did.
        kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
        RUN_STATUS=143
        return 2
    fi
    wait "$pid" 2>/dev/null
    RUN_STATUS=$?
    return 0
}

# 0 = validated, 1 = answered and did not validate, 2 = stopped at the ceiling.
auval_within_ceiling() { # auval_within_ceiling <log> <auval args...>
    local log="$1"
    shift
    run_within_ceiling "$AUVAL_CEILING" "$log" auval "$@" || return 2
    grep -q "AU VALIDATION SUCCEEDED" "$log" && return 0
    return 1
}
