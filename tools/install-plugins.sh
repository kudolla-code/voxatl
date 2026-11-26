#!/bin/bash
# Install VoxAtl's AU and VST3 for the current user.
#
#   Install Plug-Ins.command            # double-click in Finder, inside the image
#   tools/install-plugins.sh [SOURCE]   # SOURCE defaults to the Plug-Ins folder
#                                       # next to this script, or dist/plugins
#
# Nothing here needs an administrator password: both destinations are under your
# own ~/Library. Each copy is compared byte for byte with the one in the image
# before it is left there, and a host that was already open keeps its old list
# until it is reloaded — so the install restarts the Audio Unit list and asks
# macOS whether it can load the copy. That scan is bounded; VOXATL_AUVAL_CEILING
# raises the wait.
#
# ---- notes for whoever maintains this -----------------------------------------
# Everything above prints for `--help`, so it says what a person installing needs
# and nothing about how the checks are built. The rest is for whoever edits this
# file next.
#
# It is the same code the packaging step runs on this Mac (that is how the path a
# user takes is exercised on every build), so the two can agree about what
# "installed" means:
#
#   * the old bundle is removed first, not copied over — a DAW caches the bundle
#     it validated, and files left behind by an earlier build can keep it loading
#     a mixture of the two;
#   * what lands in ~/Library is compared byte for byte with what came out of the
#     image, and its signature is verified, so a half-copied bundle fails here
#     rather than inside a host;
#   * the quarantine flag is cleared from the copies. They came out of a
#     downloaded disk image, and a host asked to load a quarantined bundle refuses
#     it with a message about the developer, which reads as "the plug-in is
#     broken";
#   * AudioComponentRegistrar is restarted when a copy changed something, so the AU
#     list a host reads is the new one, and `auval` runs when it is installed,
#     because "does macOS see it at all" is the first question after an install.
#     A second install of the same bytes restarts nothing: a packaging run with
#     --install-here installs once for its checks and once to leave the build
#     behind, and the second copy has no list to refresh. That scan is bounded
#     here, in the script: the image puts one script at its root and nothing for
#     it to source, and a second file at that root is a contract on everyone who
#     opens the image. The ceiling is a few lines rather than that file, and it
#     reads the same VOXATL_AUVAL_CEILING with a longer fallback of its own (900s,
#     where the run's step takes 120s): the first scan after the restart can
#     rebuild every Audio Unit on the Mac, this is the only scan nobody else will
#     stop, and a person is waiting for the verdict rather than for a job to end.
#     A refusal and a stop at the ceiling both keep their report and print the
#     path to it, because a person who closes that window has nothing else to
#     send. It reports rather than fails
#     — the copy and the signature are what was installed — so a packaging run,
#     whose own step is the fatal one, sets VOXATL_SKIP_AUVAL=1 and validates once
#     instead of twice;
#   * a marker beside the two folders, at
#     ~/Library/Audio/Plug-Ins/.voxatl-legacy-swap, is read and removed. It is what
#     a packaging run leaves when a SIGKILL or a runner that ends with the job stops
#     it mid-swap, with no trap to put the shipped pair back: this install is that
#     way back, and it clears the record it answered.
#
# The system-wide /Library folders are deliberately not touched: both destinations
# are the user's own, and nothing here needs an administrator password.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
AU_NAME="VoxAtl.component"
VST_NAME="VoxAtl.vst3"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }

case "${1:-}" in
    -h|--help)
        # The opening comment is the help text up to the marker the maintainer notes
        # start at; the marker itself and everything after it stay in the file.
        awk 'NR > 1 { if ($0 !~ /^#/) exit
                      if ($0 ~ /^# ---- notes for whoever maintains this/) exit
                      sub(/^# ?/, ""); print }' "$0"
        exit 0 ;;
esac
SOURCE="${1:-}"
if [ -z "$SOURCE" ]; then
    for candidate in "$HERE/Plug-Ins" "$HERE/dist/plugins" "$HERE/../dist/plugins"; do
        if [ -d "$candidate/$AU_NAME" ] || [ -d "$candidate/$VST_NAME" ]; then
            SOURCE="$candidate"
            break
        fi
    done
fi
[ -n "$SOURCE" ] || die "no Plug-Ins folder found: pass the folder that holds $AU_NAME and $VST_NAME"
[ -d "$SOURCE" ] || die "$SOURCE is not a folder"
[ -n "${HOME:-}" ] || die "HOME is not set, so there is nowhere to install to"
[ "$(uname -s)" = "Darwin" ] || die "these are macOS plug-ins"
# The destinations are built from HOME, so they come after its check: under set -u
# a reference to an unset HOME ended the script with bash's own message, and the
# sentence below — which says what is wrong and what to do about it — never ran.
AU_DEST="$HOME/Library/Audio/Plug-Ins/Components"
VST_DEST="$HOME/Library/Audio/Plug-Ins/VST3"

# A Mac on 10.11 through 11 cannot load the bundles in Plug-Ins: their floor is
# 12.0, and the image carries the Intel pair beside them for those systems. Only
# one set is copied, because both use the same two names in the same two folders.
LEGACY="$(cd "$SOURCE/.." && pwd)/Plug-Ins-10.11"
os_version="$(sw_vers -productVersion 2>/dev/null || true)"
if [ -n "$os_version" ] && [ "${os_version%%.*}" -lt 12 ] 2>/dev/null; then
    if [ -d "$LEGACY/$AU_NAME" ] || [ -d "$LEGACY/$VST_NAME" ]; then
        SOURCE="$LEGACY"
        say ""
        say "  macOS $os_version is below the shipped pair's floor of 12.0:"
        say "  copying the 10.11 build in $(basename "$SOURCE")"
    else
        say ""
        say "  macOS $os_version is below the shipped pair's floor of 12.0, and this"
        say "  image carries no 10.11 build: what is copied here will not load"
        say "  until macOS 12"
    fi
fi

say ""
say "VoxAtl — installing the plug-ins from:"
say "  $SOURCE"
say ""

installed=0
copied=0
for pair in "$AU_NAME:$AU_DEST" "$VST_NAME:$VST_DEST"; do
    name="${pair%%:*}"
    dest="${pair#*:}"
    from="$SOURCE/$name"
    to="$dest/$name"
    [ -d "$from" ] || continue
    mkdir -p "$dest" || die "cannot create $dest"
    # The same bytes are left where they are: removing and re-copying them changes
    # nothing a DAW can see, and it is the one moment a host could load a bundle
    # that is half written. It is also what makes the restart below conditional,
    # since a run that installs for its checks and again to leave the build behind
    # copies the same bundles twice.
    same=0
    [ -d "$to" ] && diff -r "$from" "$to" >/dev/null 2>&1 && same=1
    if [ "$same" -eq 0 ]; then
        rm -rf "$to" || die "cannot replace $to"
        cp -R "$from" "$to" || die "cannot copy $name into $dest"
    fi
    # a downloaded image carries the flag; a host refuses a flagged bundle
    xattr -dr com.apple.quarantine "$to" 2>/dev/null || true
    diff -r "$from" "$to" >/dev/null || die "the installed $name is not the one in $SOURCE"
    # The proof the packaging run ends with fails a bundle that does not verify, so
    # this fails it too: an ad-hoc-signed build verifies like any other, and a
    # signature that no longer matches is not something to install quietly.
    codesign --verify --deep --strict "$to" >/dev/null 2>&1 \
        || die "the installed $name does not verify, so the copy in $SOURCE is damaged — get the image again"
    installed=$((installed + 1))
    if [ "$same" -eq 1 ]; then
        say "  already installed $to"
    else
        copied=$((copied + 1))
        say "  installed $to"
    fi
done

[ "$installed" -gt 0 ] || die "$SOURCE holds neither $AU_NAME nor $VST_NAME"

# A packaging run killed outright — a SIGKILL, or a runner that ended with the job
# — runs no trap, so the Intel 10.11 pair its step installed may be what is here,
# and this marker beside the two folders is the only record of it. This install is
# the way back, whether it copied the shipped pair (macOS 12 or later) or the Intel
# one (10.11–11, which is what such a Mac asked for): the folders are now what
# someone asked for by running this, so the record has done its job. The name is
# written out here because the installer is the image's one script and cannot
# source tools/legacy-swap.sh, which writes it.
#
# VOXATL_LEGACY_SWAP is set on the installs a packaging run makes inside the swap
# itself: the record is that run's, written before its Intel pair went on and
# removed when the shipped one is back, so answering it here would erase it in the
# middle of the swap it describes.
swap_marker="$HOME/Library/Audio/Plug-Ins/.voxatl-legacy-swap"
if [ "${VOXATL_LEGACY_SWAP:-0}" != "1" ] && [ -f "$swap_marker" ]; then
    say ""
    say "  a packaging run was interrupted while the Intel 10.11 build was installed:"
    say "  the bundles just installed replace it, so its record is removed."
    rm -f "$swap_marker"
fi

# The Audio Unit list and auval below are about this Mac, not about the folder the
# bundles went into. tools/build-dmg.sh installs into a throwaway HOME to prove
# this script without replacing the plug-ins of the machine that built the image,
# and asks for neither: refreshing a list this copy is not in, or validating
# whatever the machine had before, would say nothing about this copy. So the two
# are one branch of the sandbox test rather than a test each.
if [ "${VOXATL_INSTALL_SANDBOX:-0}" = "1" ]; then
    say ""
    say "  installing into a throwaway HOME: this Mac's Audio Unit list and auval are left alone"
else
    # The AU list is a cache: a host that was open before the copy keeps the old
    # one until this restarts. Failure here is normal with no host running. Only a
    # copy can make the list stale — the Intel pair a run installs and the bundles
    # this run's own auval step then waits on are all copies — so an install of the
    # same bytes leaves the list, and the scan after it, as it found them.
    if [ "$copied" -gt 0 ]; then
        killall -9 AudioComponentRegistrar >/dev/null 2>&1 || true
    fi

    # This check reports and never fails the install: the copy above is compared
    # byte for byte and its signature verified, so a scan that refuses says nothing
    # about what was installed. A packaging run has its own step, fatal and
    # bounded, so it asks this one to stand down.
    if [ "${VOXATL_SKIP_AUVAL:-0}" = "1" ]; then
        say ""
        say "  auval left to the packaging run's own step"
    elif [ -d "$AU_DEST/$AU_NAME" ] && command -v auval >/dev/null 2>&1; then
        say ""
        say "  checking that macOS can load the Audio Unit (auval)…"
        auval_log="$(mktemp -t voxatl-auval)"
        # Bounded here too, and for the reason the run has its own ceiling: the
        # first scan after the restart can take minutes, and nobody else is going
        # to stop it. Same variable, a longer fallback than the run's — this scan
        # is a report a person is watching, and it never fails the install, so
        # waiting a quarter of an hour for a verdict beats taking one away at two
        # minutes; a packaging run's scan is fatal and its job has minutes to
        # spare, so it keeps 120s and asks this one to stand down. The image
        # carries tools/auval-ceiling.sh nowhere, so the rule is these lines here
        # rather than a second file at the volume's root, which would be a
        # contract on everyone who opens the image.
        auval_ceiling="${VOXATL_AUVAL_CEILING:-900}"
        case "$auval_ceiling" in ''|*[!0-9]*) auval_ceiling=900 ;; esac
        auval -v aufx Vx01 VxAt > "$auval_log" 2>&1 </dev/null &
        auval_pid=$!
        auval_waited=0
        while kill -0 "$auval_pid" 2>/dev/null \
            && [ "$auval_waited" -lt "$auval_ceiling" ]; do
            sleep 1
            auval_waited=$((auval_waited + 1))
        done
        auval_rc=0
        if kill -0 "$auval_pid" 2>/dev/null; then
            # auval loads the component in its own process, so the pid is the
            # scan: stopping it stops the work. The run's group sweep exists for
            # host_test, which opens a host of its own; nothing here spawns one.
            kill -TERM "$auval_pid" 2>/dev/null || true
            wait "$auval_pid" 2>/dev/null || true
            auval_rc=143
        else
            wait "$auval_pid" 2>/dev/null || auval_rc=$?
        fi
        # A pass is the status *and* the line: on real Macs auval has exited 0 with
        # a report saying the load failed, so the sentence is read out of the log
        # rather than printed because the exit code was 0.
        if [ "$auval_rc" -eq 0 ] && grep -q 'AU VALIDATION SUCCEEDED' "$auval_log"; then
            say "  auval: AU VALIDATION SUCCEEDED"
            rm -f "$auval_log"
        elif [ "$auval_rc" -eq 0 ]; then
            # The two disagreed. Nothing here is a pass, and the report is what to
            # send: it holds what the scan found while its status said nothing.
            say "  auval: exited 0 without saying AU VALIDATION SUCCEEDED — last lines:"
            tail -15 "$auval_log" | sed 's/^/    /'
            say "  the whole report is kept at $auval_log"
        elif [ "$auval_rc" -eq 143 ]; then
            # Stopped, not answered: the check is unchecked rather than failed, and
            # the report is whatever the scan had written by then.
            say "  auval: did not answer in ${auval_ceiling}s, so it was stopped."
            say "  whether macOS can load the Audio Unit is unchecked."
            # A double-click is how this script is meant to be run, and Finder
            # cannot carry a variable into one — so the way to wait longer is a
            # line to paste, with the script's own path quoted: it has spaces in
            # its name, and this is the copy that was just run.
            say "  to wait longer, paste this in Terminal:"
            say "    VOXATL_AUVAL_CEILING=1800 bash \"$HERE/$(basename "$0")\""
            [ ! -s "$auval_log" ] || tail -15 "$auval_log" | sed 's/^/    /'
            say "  the report is kept at $auval_log"
        else
            # The whole report is ~1200 lines, and this window is one a person
            # may close on their way past it: the last lines are printed, and the
            # file is kept so there is something to send rather than a closed one.
            say "  auval: failed — last lines:"
            tail -15 "$auval_log" | sed 's/^/    /'
            say "  the whole report is kept at $auval_log"
        fi
    fi
fi

say ""
say "Done. Reopen your host, or run its plug-in rescan, and VoxAtl appears"
say "under the manufacturer \"VoxAtl\"."
say ""
say "The app that came with this image shows a notice when the plug-ins"
say "installed here are not the ones it was built beside."

# double-clicked from Finder: leave the window readable instead of closing it
if [ -t 0 ]; then
    printf 'Press return to close this window. '
    read -r _ || true
fi
