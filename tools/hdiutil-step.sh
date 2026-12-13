#!/bin/bash
# hdiutil's own waits, bounded — sourced, not run.
#
#   . tools/hdiutil-step.sh
#   mount_image  <image> <mountpoint> [seconds]   # 0, 1 or 124
#   detach_image <mountpoint> [seconds]           # 0, 1 or 124
#
# hdiutil has no ceiling of its own. A mount that stops answering holds the run
# open for as long as the OS lets it: tools/stamp_name_test.sh asks
# tools/verify-image.sh about an image it just made, and one run sat in hdiutil's
# mount for more than ten minutes with nothing to read. A mount that never
# produced a volume has produced nothing worth keeping, so unlike `hdiutil
# create` it can be stopped — but stopping it leaves a half-mount behind, so the
# mount takes the mountpoint down with it (detach -force) before it answers 124.
# A detach that stalls is stopped the same way; whether the volume is still
# mounted then is not something the stop can decide, and the sentence says so.
#
# The poll is tools/auval-ceiling.sh's run_within_ceiling, which asks nothing
# about auval, already stops the process group rather than the pid, and has the
# one thing hdiutil needs that a plain `kill` does not: a command that spawns
# helpers leaves none of them behind. The ceiling is VOXATL_HDIUTIL_CEILING
# (120 s); a value that is not a number falls back to it rather than turning the
# comparison into an error once a second.

hdiutil_step_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$hdiutil_step_dir/auval-ceiling.sh"

HDIUTIL_CEILING="${VOXATL_HDIUTIL_CEILING:-120}"
case "$HDIUTIL_CEILING" in ''|*[!0-9]*) HDIUTIL_CEILING=120 ;; esac

mount_image() { # mount_image <image> <mountpoint> [seconds]
    local image="$1" mnt="$2" limit="${3:-$HDIUTIL_CEILING}" log="${2%/}.attach.log"
    local rc=0 cleanup=0
    if run_within_ceiling "$limit" "$log" \
            hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mnt" "$image"; then
        rc=0
    else
        rc=$?
    fi
    if [ "$rc" -eq 2 ]; then
        # The half-mount goes before the message: the caller's trap may run in a
        # shell that no longer knows which mountpoint this was, and a volume left
        # mounted under a timeout is the failure this cleanup exists to prevent.
        # Its own wait is shorter — a detach that hangs too should not double the
        # time the mount already spent — and a detach that fails is ignored,
        # since the mount's sentence is the one that explains the stop.
        cleanup="$limit"
        [ "$cleanup" -le 30 ] || cleanup=30
        detach_image "$mnt" "$cleanup" >/dev/null 2>&1 || true
        printf 'error: hdiutil attach %s was still running after %ss; stopped it and force-detached %s (its words are in %s)\n' \
            "$image" "$limit" "$mnt" "$log" >&2
        return 124
    fi
    if [ "$rc" -ne 0 ] || [ "${RUN_STATUS:-0}" -ne 0 ]; then
        printf 'error: could not mount %s: hdiutil answered %s%s\n' \
            "$image" "${RUN_STATUS:-1}" \
            "$(tail -n 1 "$log" 2>/dev/null | sed 's/^/: /')" >&2
        return 1
    fi
    rm -f "$log"
    return 0
}

detach_image() { # detach_image <mountpoint> [seconds]
    local mnt="$1" limit="${2:-$HDIUTIL_CEILING}" log="${1%/}.detach.log" rc=0
    if run_within_ceiling "$limit" "$log" hdiutil detach "$mnt" -force; then
        rc=0
    else
        rc=$?
    fi
    rm -f "$log"
    if [ "$rc" -eq 2 ]; then
        printf 'error: hdiutil detach %s was still running after %ss; stopped it, and the volume may still be mounted\n' \
            "$mnt" "$limit" >&2
        return 124
    fi
    [ "${RUN_STATUS:-0}" -eq 0 ]
}
