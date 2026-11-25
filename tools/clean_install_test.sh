#!/usr/bin/env bash
# A clean-Mac proof of the image: the plug-in folders hold nothing, the image is
# the only input, and the Mac is as it was afterwards.
#
# MANUAL: it installs into the real user Library and /Applications and needs a
# host binary built beside the tree, so no hosted runner may execute it. Run it by
# hand after a packaging run.
#
#   bash tools/clean_install_test.sh [IMAGE]      # default dist/VoxAtl.dmg
#                                        (exit 0 = every check passed)
#
# It mounts the image read-only, runs the Install Plug-Ins.command the image
# carries against the Plug-Ins folder beside it, and checks what landed: both
# bundles are the image's byte for byte, signed, unquarantined, the AU validates
# through the Audio Component registrar and loads in a host, and the VST3 loads in
# the same host. Then it removes both and requires that the AU no longer
# validates and the VST3 no longer loads, so "removes them again" is checked
# rather than assumed. The quarantine clear is exercised the same way: the folder
# is installed from a second time with the flag set on it, since an image built on
# this Mac never carries one, and both bundles have to land clean.
#
# Anything already installed at those two paths is copied aside and compared
# with the original before either is removed — a copy that fails stops the run
# with nothing deleted — and put back on the way out, however this script ends —
# a failure, Ctrl-C, a TERM — so running it on a machine that plays the plug-ins
# does not cost the build that was there. On a Mac that has never had VoxAtl there
# is nothing to keep aside, and the folders are left as empty as they started.
#
# An Audio Unit is reached through the Audio Component registrar, which answers
# only inside a login session. On a Mac with nobody at the console the AU checks
# are recorded as skipped with that reason; the VST3 loads either way, because it
# is loaded from its own bundle. Those two skips are the most that machine can
# explain, and the run fails when there are more: a skip is counted without
# replacing the check it stands in for, so a check that stopped running would
# leave the summary reading exactly as a clean run does.
#
# Needs native/build/host_test_artefacts/Release/host_test — the packaging run
# builds it. The point is a real host loading the installed bundles, not the
# installer agreeing with itself.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
image="${1:-$root/dist/VoxAtl.dmg}"
host_test="${HOST_TEST:-$root/native/build/host_test_artefacts/Release/host_test}"
# host_test holds dyld's real path for the bundle it loaded against the path it was
# given, and dyld reports the real one: a HOME spelled through a symlink (a mktemp
# -d under /var/folders, whose real path is /private/var/folders) would make an
# installed bundle look like another file and fail checks on a good image.
[ -n "${HOME:-}" ] && [ -d "$HOME" ] || { printf 'no HOME to install into\n' >&2; exit 2; }
HOME="$(cd "$HOME" && pwd -P)"
au_dest="$HOME/Library/Audio/Plug-Ins/Components/VoxAtl.component"
vst_dest="$HOME/Library/Audio/Plug-Ins/VST3/VoxAtl.vst3"
checks=0
failures=0
skips=0
vol=""
state=""
restore_pending=0

cleanup() {
    restore_previous
    if [ -n "$vol" ]; then
        hdiutil detach "$vol" -force >/dev/null 2>&1
        rmdir "$vol" 2>/dev/null
    fi
    [ -n "$state" ] && rm -rf "$state"
}
trap cleanup EXIT
# A signal does not run an EXIT trap by itself, and this script replaces a user's
# plug-ins: INT and TERM are turned into an exit so the cleanup above still runs.
trap 'exit 130' INT
trap 'exit 143' TERM

ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
skip() { checks=$((checks + 1)); skips=$((skips + 1)); printf 'skip  %s\n' "$1"; }
present() { if [ -e "$2" ]; then ok "$1"; else fail "$1 (nothing at $2)"; fi; }
absent()  { if [ -e "$2" ]; then fail "$1 ($2 is there)"; else ok "$1"; fi; }

restore_previous() {
    [ "$restore_pending" -eq 1 ] || return 0
    restore_pending=0
    rm -rf "$au_dest" "$vst_dest"
    [ -d "$state/before/au" ] && ditto "$state/before/au" "$au_dest"
    [ -d "$state/before/vst" ] && ditto "$state/before/vst" "$vst_dest"
}

# ditto can stop on a full disk or a permission it does not have, and whatever it
# wrote then is not the plug-in: diff -r is the proof that the copy is the original
# before the rm below deletes the only one this Mac has.
backup() { # installed bundle, where its copy goes
    [ -e "$1" ] || return 0
    ditto "$1" "$2" && diff -r "$1" "$2" >/dev/null
}

# ---- what this Mac can check ----------------------------------------------

[ "$(uname -s)" = "Darwin" ] || { printf 'these are macOS plug-ins\n' >&2; exit 2; }
[ -e "$image" ] || { printf 'no image at %s: run tools/build-dmg.sh first, or pass one\n' "$image" >&2; exit 2; }
[ -x "$host_test" ] || { printf 'no host at %s: build it with\n  python3 -m cmake -B native/build -S native -DCMAKE_BUILD_TYPE=Release\n  python3 -m cmake --build native/build --target host_test\n' "$host_test" >&2; exit 2; }

# A login session is what the registrar answers in. Nobody at the console means
# no third-party AU is visible, however well it is installed.
case "$(stat -f '%Su' /dev/console 2>/dev/null)" in
    ""|loginwindow|root|_mbsetupuser) logged_in=0 ;;
    *) logged_in=1 ;;
esac

# The skips this machine can explain: without a login session the registrar
# cannot see an Audio Unit, so the two auval checks — before and after removal —
# have nothing to ask. Everything else here is checkable on any Mac.
if [ "$logged_in" -eq 1 ]; then
    expected_skips=0
else
    expected_skips=2
fi

# ---- the Mac before the image ---------------------------------------------

state="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-clean-install.XXXXXX")"
mkdir -p "$state/before"
if backup "$au_dest" "$state/before/au" && backup "$vst_dest" "$state/before/vst"; then
    restore_pending=1
    rm -rf "$au_dest" "$vst_dest"
else
    printf 'could not copy an installed plug-in to %s, so nothing was removed\n' "$state/before" >&2
    exit 1
fi
absent "the Mac starts with no Audio Unit of this name installed" "$au_dest"
absent "the Mac starts with no VST3 of this name installed" "$vst_dest"

# ---- the image, read-only -------------------------------------------------

vol="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-clean-mount.XXXXXX")"
hdiutil attach "$image" -nobrowse -readonly -mountpoint "$vol" -quiet \
    || { printf 'could not mount %s read-only\n' "$image" >&2; exit 1; }
ok "the image mounts"

# The claim, not the flag: a Mac running these plug-ins must not be able to write
# to what it was handed. The subshell, not the redirect alone: the shell reports a
# failed redirection before the command's own redirections apply, which would put
# "Read-only file system" on this test's stderr as though something had gone wrong.
if ( : > "$vol/.voxatl-write-test" ) 2>/dev/null; then
    rm -f "$vol/.voxatl-write-test"
    fail "the image is mounted read-only"
else
    ok "the image is mounted read-only"
fi

# The image's root is the verifier's list, not a second copy of it: a name added
# to tools/verify-image.sh's allowlist is required here too, and one removed stops
# being required, so the two cannot contradict each other after a change to what
# the image carries. Two entries are not required of any one image — the
# --no-checks stamp is written instead of CHECKS.txt, and Plug-Ins-10.11 is only
# staged by a run that could load it, and the verifier appends it only when the
# volume has it — so nothing outside the verifier's list may ride in the root, and
# neither of those two is required of an image that does not carry it.
verifier_list() { # verifier_list <array>: the quoted names that array holds
    sed -n "/^$1=(/,/)/p" "$root/tools/verify-image.sh" | grep -o '"[^"]*"' | tr -d '"'
}
verifier_root=()
while IFS= read -r name; do
    verifier_root+=("$name")
done < <(verifier_list root_expected)
verifier_system=()
while IFS= read -r name; do
    verifier_system+=("$name")
done < <(verifier_list root_system)
if [ "${#verifier_system[@]}" -ge 3 ]; then
    ok "the verifier's system list could be read (${#verifier_system[@]} names)"
else
    fail "the verifier's system list could be read (${#verifier_system[@]} names)"
fi
if [ "${#verifier_root[@]}" -ge 5 ]; then
    ok "the verifier's root list could be read (${#verifier_root[@]} names)"
else
    fail "the verifier's root list could be read (${#verifier_root[@]} names)"
fi
# the app's own copy of the Intel plug-ins is in the image only when the run that
# staged it could load them, so it counts as allowed when it is there and is never
# required; the verifier makes the same conditional append for the same reason
[ -d "$vol/Plug-Ins-10.11" ] && verifier_root+=("Plug-Ins-10.11")
for name in "${verifier_root[@]}"; do
    case "$name" in
        CHECKS-NOT-RUN.txt) continue ;;
    esac
    present "the image carries $name" "$vol/$name"
done
for path in "Plug-Ins/VoxAtl.component" "Plug-Ins/VoxAtl.vst3"; do
    present "the image carries $path" "$vol/$path"
done
# One file beside the bundles, not a pair: the installer used to ship with the
# auval-ceiling.sh it sourced, and a tree staged before that revert can still
# carry the copy, which nothing in the image reads. The verifier refuses the same
# names from the same list; this run refuses them on the volume a person actually
# opens, so the one-file image is proven where it is installed from and not only
# where it was built.
absent "the image carries no auval-ceiling.sh beside the installer" "$vol/auval-ceiling.sh"
strays=""
while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    allowed=0
    for name in "${verifier_root[@]}" "${verifier_system[@]}"; do
        [ "$entry" = "$name" ] && { allowed=1; break; }
    done
    [ "$allowed" -eq 1 ] || strays="${strays}${strays:+, }$entry"
done < <(ls -A "$vol" 2>/dev/null | LC_ALL=C sort)
if [ -z "$strays" ]; then
    ok "nothing else rides in the image's root"
else
    fail "the image's root carries $strays, which nothing in the image reads"
fi
if [ -x "$vol/Install Plug-Ins.command" ]; then
    ok "the image's installer is executable"
else
    fail "the image's installer is executable"
fi

# ---- the installer, on a Mac that has none of it --------------------------

installer_log="$state/installer.log"
if "$vol/Install Plug-Ins.command" "$vol/Plug-Ins" </dev/null >"$installer_log" 2>&1; then
    ok "the image's installer, run from the image, exits 0"
else
    fail "the image's installer, run from the image, exits 0"
    tail -5 "$installer_log" | sed 's/^/    /'
fi

# ---- what landed ----------------------------------------------------------
# Where it landed is checked by these: a bundle at the destination that is the
# image's byte for byte could not have come from anywhere else.

installed_bundle() { # installed_bundle <label> <in the image> <installed>
    local label="$1" from="$2" to="$3"
    if diff -r "$from" "$to" >/dev/null 2>&1; then
        ok "the installed $label is the image's bundle, byte for byte"
    else
        fail "the installed $label is the image's bundle, byte for byte"
    fi
    if codesign --verify --deep --strict "$to" >/dev/null 2>&1; then
        ok "the installed $label verifies"
    else
        fail "the installed $label verifies"
    fi
    if xattr -p com.apple.quarantine "$to" >/dev/null 2>&1; then
        fail "the installed $label is not quarantined"
    else
        ok "the installed $label is not quarantined"
    fi
}

installed_bundle "Audio Unit" "$vol/Plug-Ins/VoxAtl.component" "$au_dest"
installed_bundle "VST3" "$vol/Plug-Ins/VoxAtl.vst3" "$vst_dest"

# ---- and that it loads ----------------------------------------------------

if [ "$logged_in" -eq 1 ]; then
    auval_out="$(auval -v aufx Vx01 VxAt 2>&1 || true)"
    case "$auval_out" in
        *"AU VALIDATION SUCCEEDED"*) ok "macOS validates the installed Audio Unit (auval)" ;;
        *) fail "macOS validates the installed Audio Unit (auval): $(printf '%s\n' "$auval_out" | tail -3 | paste -sd' ' -)" ;;
    esac
    load_bundles=("$au_dest" "$vst_dest")
else
    skip "auval skipped: no console login, so the registrar cannot see an Audio Unit"
    load_bundles=("$vst_dest")
fi

host_log="$state/host.log"
if "$host_test" "${load_bundles[@]}" >"$host_log" 2>&1; then
    ok "a host loads the installed plug-in(s) without failing"
else
    fail "a host loads the installed plug-in(s) without failing ($(tail -1 "$host_log"))"
fi
if grep -qE '[0-9]+ checks, 0 failures' "$host_log"; then
    ok "the host run reports $(tail -1 "$host_log")"
else
    fail "the host run reports failures ($(tail -1 "$host_log"))"
fi
# The host names the image dyld mapped, not the path it was asked for, so this
# is what proves the code that ran came out of this image's copy.
if grep -qF "the host loaded $vst_dest/Contents/MacOS/VoxAtl, the bundle named" "$host_log"; then
    ok "the VST3 the host opened is the one installed from the image"
else
    fail "the VST3 the host opened is the one installed from the image"
fi
if [ "$logged_in" -eq 1 ]; then
    if grep -qF "the host loaded $au_dest/Contents/MacOS/VoxAtl, the bundle named" "$host_log"; then
        ok "the AU the host opened is the one installed from the image"
    else
        fail "the AU the host opened is the one installed from the image"
    fi
fi

# ---- the flag a download carries, which an image built here never does -----
# The two "is not quarantined" checks above hold whatever the installer does: an
# image built on this Mac was never flagged, so the clear has had nothing to
# clear. The image's folder is therefore copied out, flagged, and installed from
# again. cp -R is the copy the installer makes, so the first check proves the flag
# survives it: without that, a clean destination would say nothing about the
# clearing. This comes after the loads because a bundle whose flag was not cleared
# does not merely fail to load — a host handed one blocks until someone answers a
# security question on a machine that has nobody to answer it.

quarantined() { xattr -p com.apple.quarantine "$1" >/dev/null 2>&1; }
flagged="$state/flagged"
ditto "$vol/Plug-Ins" "$flagged"
xattr -w -r com.apple.quarantine '0083;00000000;VoxAtl;' "$flagged"
cp -R "$flagged/VoxAtl.vst3/Contents/MacOS/VoxAtl" "$state/flag-probe"
if quarantined "$flagged/VoxAtl.vst3" && quarantined "$flagged/VoxAtl.vst3/Contents/MacOS/VoxAtl" \
        && quarantined "$state/flag-probe"; then
    ok "the folder the installer is given is quarantined, and a copy keeps the flag"
else
    fail "the folder the installer is given is quarantined, and a copy keeps the flag"
fi

if "$vol/Install Plug-Ins.command" "$flagged" </dev/null >"$state/installer-flagged.log" 2>&1; then
    ok "the installer, given a quarantined folder, exits 0"
else
    fail "the installer, given a quarantined folder, exits 0"
    tail -5 "$state/installer-flagged.log" | sed 's/^/    /'
fi

# Anywhere in the bundle, not just at its root: a download flags every file it
# writes, and a host can be given a flagged binary inside a clean bundle.
cleared() { # label, installed bundle
    local label="$1" to="$2" left
    left="$(xattr -r -l "$to" 2>/dev/null | grep -c 'com.apple.quarantine')"
    if [ "$left" -eq 0 ]; then
        ok "the installer cleared the quarantine flag from the $label it was given"
    else
        fail "the installer cleared the quarantine flag from the $label it was given ($left entries still flagged)"
    fi
}
cleared "Audio Unit" "$au_dest"
cleared "VST3" "$vst_dest"

# ---- removing them again --------------------------------------------------

rm -rf "$au_dest" "$vst_dest"
# The registrar caches what it found: a removed AU stays visible until this
# restarts it, which is the same refresh the installer does on the way in.
killall -9 AudioComponentRegistrar >/dev/null 2>&1 || true
absent "the Audio Unit is removed" "$au_dest"
absent "the VST3 is removed" "$vst_dest"

if "$host_test" "$vst_dest" >"$state/host-after.log" 2>&1; then
    fail "a host no longer loads the removed VST3 (it exited 0)"
else
    ok "a host no longer loads the removed VST3"
fi

if [ "$logged_in" -eq 1 ]; then
    case "$(auval -v aufx Vx01 VxAt 2>&1 || true)" in
        *"AU VALIDATION SUCCEEDED"*) fail "macOS no longer validates the removed Audio Unit" ;;
        *) ok "macOS no longer validates the removed Audio Unit" ;;
    esac
else
    skip "auval after removal skipped: no console login"
fi

# ---- the Mac afterwards ---------------------------------------------------

restore_previous
if [ -d "$state/before/au" ]; then
    if diff -r "$state/before/au" "$au_dest" >/dev/null 2>&1; then
        ok "the Audio Unit installed before this test is back"
    else
        fail "the Audio Unit installed before this test is back"
    fi
else
    absent "the Mac is left with no Audio Unit of this name" "$au_dest"
fi
if [ -d "$state/before/vst" ]; then
    if diff -r "$state/before/vst" "$vst_dest" >/dev/null 2>&1; then
        ok "the VST3 installed before this test is back"
    else
        fail "the VST3 installed before this test is back"
    fi
else
    absent "the Mac is left with no VST3 of this name" "$vst_dest"
fi

# A skip replaces a pass without changing the count, so a check that stopped
# running leaves the summary reading exactly as it does on a clean run: the same
# checks, the same zero failures, the same skips — which is also what a run looks
# like whose AU checks were never made. Held to the number above, one more skip
# fails the run rather than hiding inside that line.
if [ "$skips" -le "$expected_skips" ]; then
    ok "the run skipped $skips checks, and $expected_skips is what this machine explains"
else
    fail "the run skipped $skips checks, more than the $expected_skips this machine explains: a check that used to run now says skipped"
fi

printf '\nclean  %d checks, %d failures' "$checks" "$failures"
[ "$skips" -gt 0 ] && printf ', %d skipped' "$skips"
printf '\n'
[ "$failures" -eq 0 ]
