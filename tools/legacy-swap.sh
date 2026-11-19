#!/bin/bash
# The Intel (10.11) build's install, and the way back to the shipped bundles.
#
# tools/build-dmg.sh sources this, and so does the driver tools/legacy_swap_test.sh
# builds: one implementation of the restore and of the traps that run it, so the
# test of "a cancelled run puts the shipped plug-ins back" drives the code the
# packaging runs instead of a copy of it that can drift.
#
#   legacy_swap_arm <installer> <shipped-plugins-dir>
#       From here until legacy_swap_restore succeeds, a run that stops any way —
#       a failed check, Ctrl-C, a CI timeout — owes this Mac the bundles in
#       <shipped-plugins-dir>, and installs them with <installer>.
#
#   legacy_swap_restore
#       Put them back, once. Returns the installer's status and stays armed when
#       it fails, so the exit trap tries again rather than leaving the Intel build
#       on the Mac with nothing pending.
#
#   legacy_swap_traps [<command to run after the restore>]
#       Run the restore from EXIT. INT and TERM are turned into an exit — 130 and
#       143, the codes a shell reports for them — because a signal does not run an
#       EXIT trap by itself, so a Ctrl-C would skip the restore entirely.

legacy_swap_installer=""
legacy_swap_back=""
legacy_swap_pending=0

legacy_swap_arm() {
    legacy_swap_installer="$1"
    legacy_swap_back="$2"
    legacy_swap_pending=1
}

legacy_swap_restore() {
    [ "$legacy_swap_pending" -eq 1 ] || return 0
    local status=0
    # An armed restore whose installer is gone has not put anything back, and must
    # not disarm quietly: that is the one case where this Mac is left with the
    # Intel build and nothing pending.
    if [ ! -x "$legacy_swap_installer" ]; then
        status=1
    else
        "$legacy_swap_installer" "$legacy_swap_back" </dev/null \
            >"${LEGACY_SWAP_LOG:-/tmp/voxatl-legacy-restore.log}" 2>&1 || status=$?
    fi
    if [ "$status" -ne 0 ]; then
        printf 'error: the Intel build may still be installed: put the shipped plug-ins back with %s %s\n' \
               "$legacy_swap_installer" "$legacy_swap_back" >&2
        return "$status"
    fi
    legacy_swap_pending=0
    return 0
}

legacy_swap_traps() { # legacy_swap_traps [<command after the restore>]
    # `|| true`: the restore has already said what went wrong, and a script running
    # under set -e must still reach the command after it — build-dmg.sh's workdir
    # is removed there — rather than leave it behind on the way out.
    if [ -n "${1:-}" ]; then
        trap "legacy_swap_restore || true; $1" EXIT
    else
        trap 'legacy_swap_restore || true' EXIT
    fi
    trap 'exit 130' INT
    trap 'exit 143' TERM
}
