#!/bin/bash
# A ceiling for `auval`, which has none of its own — sourced, not run.
#
#   . tools/auval-ceiling.sh
#   auval_within_ceiling <log> -v aufx Vx01 VxAt   # 0, 1 or 2
#
# auval answers in seconds on a warm Audio Unit list and can take minutes on a cold
# one: AudioComponentRegistrar holds that list, the installer restarts it, and the
# first scan after that rebuilds every Audio Unit on the Mac. Both callers need the
# wait to end — tools/install-plugins.sh, which the image carries and a person may
# be watching, and tools/build-dmg.sh, which is a step of the packaging run — so the
# ceiling lives here and the image carries this file beside the installer.
#
# AUVAL_CEILING is 120 seconds unless VOXATL_AUVAL_CEILING says otherwise; a value
# that is not a number falls back to 120 rather than turning the comparison into an
# error once a second.

AUVAL_CEILING="${VOXATL_AUVAL_CEILING:-120}"
case "$AUVAL_CEILING" in ''|*[!0-9]*) AUVAL_CEILING=120 ;; esac

# 0 = validated, 1 = answered and did not validate, 2 = stopped at the ceiling.
# A poll, because macOS has no `timeout`: `kill -0` sees a child until bash reaps
# it, so a run that finishes ends the loop within a second of doing so.
auval_within_ceiling() { # auval_within_ceiling <log> <auval args...>
    local log="$1" waited=0 pid
    shift
    auval "$@" >"$log" 2>&1 &
    pid=$!
    while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt "$AUVAL_CEILING" ]; do
        sleep 1
        waited=$((waited + 1))
    done
    if kill -0 "$pid" 2>/dev/null; then
        kill "$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
        return 2
    fi
    wait "$pid" 2>/dev/null
    grep -q "AU VALIDATION SUCCEEDED" "$log" && return 0
    return 1
}
