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
# The installer that ships in the image keeps its own copy of this rule, inline:
# the image carries this file nowhere, and a second file at the volume's root is a
# contract on everyone who opens it. It reads the same VOXATL_AUVAL_CEILING but not
# the same fallback: its scan is a report a person is watching and never fails the
# install, so it waits 900 seconds, where this file's 120 is a run's step that has a
# job to finish. tools/install_auval_test.sh holds it to both.
#
# AUVAL_CEILING is 120 seconds unless VOXATL_AUVAL_CEILING says otherwise; a value
# that is not a number falls back to 120 rather than turning the comparison into an
# error once a second.

AUVAL_CEILING="${VOXATL_AUVAL_CEILING:-120}"
case "$AUVAL_CEILING" in ''|*[!0-9]*) AUVAL_CEILING=120 ;; esac

# The poll itself, which asks nothing about auval: any command, any ceiling.
# 0 = it finished, and RUN_STATUS holds its exit status; 2 = it was still running
# at the ceiling, so it was stopped, and RUN_STATUS is 143. Either way the group
# the command led is swept, so a finish does not leave a survivor behind and a
# pass cannot be reported over one; a survivor found after a normal exit is
# named on stderr rather than turned into a failure. A poll, because macOS
# has no `timeout`: `kill -0` sees a child until bash reaps it, so a run that
# finishes ends the loop within a second of doing so. auval was its first user —
# tools/build-dmg.sh also puts its host_test launches through it, which is why it
# is a command runner rather than a validator.
# group_survivors <pgid>: the pids still in that group, one per line. The leader
# is reaped before either branch asks, so `kill -0` on it says nothing about what
# it left behind; only the members can.
group_survivors() {
    # -A is not optional: BSD ps lists only the caller's terminal without it, and
    # a command this poll started has no terminal at all.
    ps -A -o pid=,pgid= 2>/dev/null | awk -v group="$1" '$2 == group { print $1 }' || true
}

# stop_group <pgid>: -TERM the group, or the pid where the shell gave the command
# no group of its own, and print how many processes were still there. Both
# branches use it: the ceiling to give up, a normal exit to leave nothing behind.
stop_group() {
    local found
    found="$(group_survivors "$1" | grep -c . || true)"
    kill -TERM -- "-$1" 2>/dev/null || kill -TERM "$1" 2>/dev/null
    printf '%s\n' "$found"
}

# How long a stopped group is given to leave after the TERM before it is killed,
# and 0 for never killing. A command that traps TERM — or scans that keep coming
# back — would otherwise leave the caller waiting for however long it runs, which
# is the pass stopped by the thing it stopped: tools/packaging_check.sh sets five
# seconds around its suites. The run itself leaves this at 0, because a stopped
# ditto or hdiutil leaves half a bundle or a mounted volume behind, and waiting
# there is recoverable where a kill mid-copy is not (see tools/slow-watch.sh).
RUN_KILL_AFTER="${VOXATL_RUN_KILL_AFTER:-0}"
case "$RUN_KILL_AFTER" in ''|*[!0-9]*) RUN_KILL_AFTER=0 ;; esac

RUN_STATUS=0
run_within_ceiling() { # run_within_ceiling <seconds> <log> <command...>
    local ceiling="$1" log="$2" waited=0 pid monitor=0 survivors kill_waited=0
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
        stop_group "$pid" >/dev/null
        # The group gets RUN_KILL_AFTER seconds to leave after that TERM, then it
        # is killed, group first. The default of 0 leaves the stop exactly as it
        # was — one TERM and a wait. The sweep after a normal exit is not covered:
        # nothing waits on that, so its survivors are only reported.
        if [ "$RUN_KILL_AFTER" -gt 0 ]; then
            while [ "$kill_waited" -lt "$RUN_KILL_AFTER" ] && kill -0 "$pid" 2>/dev/null; do
                sleep 1
                kill_waited=$((kill_waited + 1))
            done
            if kill -0 "$pid" 2>/dev/null; then
                kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null
            fi
        fi
        wait "$pid" 2>/dev/null
        RUN_STATUS=143
        return 2
    fi
    wait "$pid" 2>/dev/null
    RUN_STATUS=$?
    # The command answered, so its status is the answer — but anything it left
    # running is stopped here rather than at the end of the job: a pass reported
    # over a process still holding the bundle, the plug-in folder or the log is
    # the leak the ceiling branch exists to stop, one second earlier. It does not
    # change the status, because callers read a non-zero answer as "stopped at the
    # ceiling" and a timeout would name the wrong failure. The leak is reported
    # instead, and a command that leaves nothing says nothing. A child that called
    # setsid left this group and cannot be reached from here.
    survivors="$(stop_group "$pid")"
    case "$survivors" in
        0|'') ;;
        *) printf 'note: the command exited with %s process(es) still running; they were stopped\n' \
               "$survivors" >&2 ;;
    esac
    return 0
}

# 0 = validated, 1 = answered and did not validate, 2 = stopped at the ceiling.
# Validation is the status *and* the banner: on real Macs auval has exited 0 with a
# report that says the load failed, so the AU VALIDATION SUCCEEDED line is required
# and a zero status without it is the refusal, not the pass.
auval_within_ceiling() { # auval_within_ceiling <log> <auval args...>
    local log="$1"
    shift
    run_within_ceiling "$AUVAL_CEILING" "$log" auval "$@" || return 2
    grep -q "AU VALIDATION SUCCEEDED" "$log" && return 0
    return 1
}
