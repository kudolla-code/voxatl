#!/bin/bash
# Install VoxAtl's AU and VST3 for the current user.
#
#   Install Plug-Ins.command            # double-click in Finder, inside the image
#   tools/install-plugins.sh [SOURCE]   # SOURCE defaults to the Plug-Ins folder
#                                       # next to this script, or dist/plugins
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
#   * AudioComponentRegistrar is restarted so the AU list a host reads is the new
#     one, and `auval` runs when it is installed, because "does macOS see it at
#     all" is the first question after an install. That validation is plain and
#     unbounded, because this script is the one file the image ships: the first
#     scan after the restart can rebuild the list of every Audio Unit on the Mac,
#     and a person watching it wait is better than a second file to keep beside
#     this one. It reports rather than fails — the copy and the signature are what
#     was installed — so a packaging run, whose own step is the fatal one and is
#     bounded, sets VOXATL_SKIP_AUVAL=1 and validates once instead of twice.
#
# Nothing here needs an administrator password: both destinations are under the
# user's own ~/Library, and the system-wide /Library folders are deliberately not
# touched.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
SELF=$(basename "$0")
AU_NAME="VoxAtl.component"
VST_NAME="VoxAtl.vst3"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }

case "${1:-}" in
    -h|--help) awk 'NR > 1 { if (/^#/) print; else exit }' "$0"; exit 0 ;;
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
for pair in "$AU_NAME:$AU_DEST" "$VST_NAME:$VST_DEST"; do
    name="${pair%%:*}"
    dest="${pair#*:}"
    from="$SOURCE/$name"
    to="$dest/$name"
    [ -d "$from" ] || continue
    mkdir -p "$dest" || die "cannot create $dest"
    rm -rf "$to" || die "cannot replace $to"
    cp -R "$from" "$to" || die "cannot copy $name into $dest"
    # a downloaded image carries the flag; a host refuses a flagged bundle
    xattr -dr com.apple.quarantine "$to" 2>/dev/null || true
    diff -r "$from" "$to" >/dev/null || die "the installed $name is not the one in $SOURCE"
    # The proof the packaging run ends with fails a bundle that does not verify, so
    # this fails it too: an ad-hoc-signed build verifies like any other, and a
    # signature that no longer matches is not something to install quietly.
    codesign --verify --deep --strict "$to" >/dev/null 2>&1 \
        || die "the installed $name does not verify, so the copy in $SOURCE is damaged — get the image again"
    installed=$((installed + 1))
    say "  installed $to"
done

[ "$installed" -gt 0 ] || die "$SOURCE holds neither $AU_NAME nor $VST_NAME"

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
    # one until this restarts. Failure here is normal with no host running.
    killall -9 AudioComponentRegistrar >/dev/null 2>&1 || true

    # This check reports and never fails the install, because the copy above is
    # compared byte for byte and its signature verified: a scan that refuses says
    # nothing about what was installed. A packaging run has its own step, fatal and
    # bounded, so it asks this one to stand down rather than paying for a second
    # scan and logging two verdicts.
    if [ "${VOXATL_SKIP_AUVAL:-0}" = "1" ]; then
        say ""
        say "  auval left to the packaging run's own step"
    elif [ -d "$AU_DEST/$AU_NAME" ] && command -v auval >/dev/null 2>&1; then
        say ""
        say "  checking that macOS can load the Audio Unit (auval)…"
        auval_log="$(mktemp -t voxatl-auval)"
        auval_rc=0
        # Plain, and it can take minutes on a cold Audio Unit list: this is the
        # install a person started, and waiting is the one thing the image cannot
        # do for them without shipping a second file to bound it. The run's own
        # check is the bounded one, and it skips this scan.
        auval -v aufx Vx01 VxAt > "$auval_log" 2>&1 || auval_rc=$?
        if [ "$auval_rc" -eq 0 ]; then
            say "  auval: AU VALIDATION SUCCEEDED"
            rm -f "$auval_log"
        else
            # The whole report is ~1200 lines, and this window is one a person may
            # close on their way past it: the last lines are the report, so they
            # are printed and the file is dropped.
            say "  auval: failed — last lines:"
            tail -15 "$auval_log" | sed 's/^/    /'
            rm -f "$auval_log"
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
