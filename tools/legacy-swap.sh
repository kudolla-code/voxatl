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
#       on the Mac with nothing pending. The installer's own auval scan is stood
#       down: this run's bounded step has already asked, and a run stopped by a
#       signal has no step left to ask, so the restore owes the bytes and not a
#       second scan of a cold list.
#
#   legacy_swap_traps <command to run after the restore> [status variable]
#       Run the restore from EXIT. INT and TERM are turned into an exit — 130 and
#       143, the codes a shell reports for them — because a signal does not run an
#       EXIT trap by itself, so a Ctrl-C would skip the restore entirely.
#       <status variable> is set to the status the shell was leaving with before
#       the restore runs, for a command that has to report it: the restore answers
#       0 whether or not the run that was cancelled had finished, so $? inside the
#       command would call every cancelled run a clean one.
#
#   legacy_swap_recover <installer> <shipped-plugins-dir>
#       Put back what a run that could not run a trap left. SIGKILL and a runner
#       that ends with the job are the two ways a run stops with none of the above
#       running, and between them sits the Intel pair, installed with nothing
#       recording it. The marker below is that record: written by the arm, before
#       the pair goes on, and removed once the shipped bundles are back. This reads
#       it and does the restore a dead run owed. 0 = nothing pending, or it is
#       back; anything else = still pending, and the marker is still there.
#
# The marker sits beside the two folders it describes, at
# ~/Library/Audio/Plug-Ins/.voxatl-legacy-swap, because that is the state it is
# about and it outlives every work directory and every machine a job runs on. Its
# name is written out here and in tools/install-plugins.sh, which the image ships
# alone and cannot source this file: the two have to agree, so
# tools/legacy_swap_test.sh drives both against one sandbox HOME.

legacy_swap_installer=""
legacy_swap_back=""
legacy_swap_marker=""
legacy_swap_pending=0

legacy_swap_marker_path() {
    printf '%s/Library/Audio/Plug-Ins/.voxatl-legacy-swap\n' "${HOME:-}"
}

legacy_swap_arm() {
    legacy_swap_installer="$1"
    legacy_swap_back="$2"
    # Recorded before the Intel pair goes on, because the stop this is for can
    # come between the two and runs no trap at all. A marker a run killed before
    # the install leaves behind is harmless — the next reader installs the shipped
    # pair over the shipped pair — where one written afterwards records nothing.
    legacy_swap_marker="$(legacy_swap_marker_path)"
    legacy_swap_pending=1
    # Every install from here to the restore is the swap in progress, so the
    # installer must not answer the marker: it is this file's record to clear, and
    # answering it would erase the record in the middle of the swap it describes.
    VOXATL_LEGACY_SWAP=1
    export VOXATL_LEGACY_SWAP
    if ! { mkdir -p "$(dirname "$legacy_swap_marker")" 2>/dev/null &&
           printf 'voxatl legacy swap pending\ninstalled %s\npid %s\n' \
               "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$$" > "$legacy_swap_marker" 2>/dev/null; }; then
        printf 'warning: could not write %s, so a run killed outright would leave the Intel pair with no record of it\n' \
               "$legacy_swap_marker" >&2
    fi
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
        # The installer's scan is its own — bounded by its own ceiling, and it
        # reports rather than fails; the run's step has already asked, so this puts
        # the bytes back and leaves that scan out of it rather than scanning twice.
        VOXATL_SKIP_AUVAL=1 \
        "$legacy_swap_installer" "$legacy_swap_back" </dev/null \
            >"${LEGACY_SWAP_LOG:-/tmp/voxatl-legacy-restore.log}" 2>&1 || status=$?
    fi
    if [ "$status" -ne 0 ]; then
        printf 'error: the Intel build may still be installed: put the shipped plug-ins back with %s %s\n' \
               "$legacy_swap_installer" "$legacy_swap_back" >&2
        return "$status"
    fi
    legacy_swap_pending=0
    unset VOXATL_LEGACY_SWAP
    # The record goes with the state it recorded.
    [ -z "$legacy_swap_marker" ] || rm -f "$legacy_swap_marker"
    return 0
}

legacy_swap_traps() { # legacy_swap_traps <command> [status variable]
    # `|| true`: the restore has already said what went wrong, and a script running
    # under set -e must still reach the command after it — build-dmg.sh's workdir
    # is removed there — rather than leave it behind on the way out.
    #
    # The status has to be read first, in the trap body: by the time the command
    # runs, the last thing the shell did was the restore, and `$?` is its 0.
    if [ -n "${2:-}" ]; then
        trap "$2=\$?; legacy_swap_restore || true; $1" EXIT
    else
        trap "legacy_swap_restore || true; $1" EXIT
    fi
    trap 'exit 130' INT
    trap 'exit 143' TERM
}

legacy_swap_recover() { # legacy_swap_recover <installer> <shipped-plugins-dir>
    local marker status=0
    marker="$(legacy_swap_marker_path)"
    [ -f "$marker" ] || return 0
    printf 'a previous run was interrupted while the Intel 10.11 build was installed (%s)\n' \
           "$(sed -n 's/^installed //p' "$marker" | head -1)"
    if [ ! -x "$1" ] || [ ! -d "$2" ]; then
        printf "error: the shipped plug-ins are not at %s, so they could not be put back: run the image's Install Plug-Ins.command\n" \
               "$2" >&2
        return 1
    fi
    "$1" "$2" </dev/null >"${LEGACY_SWAP_LOG:-/tmp/voxatl-legacy-recover.log}" 2>&1 || status=$?
    if [ "$status" -ne 0 ]; then
        printf 'error: putting the shipped plug-ins back failed (log: %s)\n' \
               "${LEGACY_SWAP_LOG:-/tmp/voxatl-legacy-recover.log}" >&2
        return "$status"
    fi
    # The installer answers the marker too; this keeps the promise true of any
    # installer this is handed.
    rm -f "$marker"
    printf 'the shipped plug-ins are back\n'
    return 0
}
