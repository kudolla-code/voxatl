#!/usr/bin/env bash
# A clean-Mac proof of the image: the plug-in folders hold nothing, the image is
# the only input, and the Mac is as it was afterwards.
#
#   bash tools/clean_install_test.sh [IMAGE]      # default dist/VoxAtl.dmg
#
# It mounts the image read-only, runs the Install Plug-Ins.command the image
# carries against the Plug-Ins folder beside it, and checks what landed: both
# bundles are the image's byte for byte, signed, unquarantined, the AU validates
# through the Audio Component registrar and loads in a host, and the VST3 loads in
# the same host. Then it removes both and requires that the AU no longer
# validates and the VST3 no longer loads, so "removes them again" is checked
# rather than assumed.
#
# Anything already installed at those two paths is kept aside first and put back
# on the way out, however this script ends — a failure, Ctrl-C, a TERM — so
# running it on a machine that plays the plug-ins does not cost the build that
# was there. On a Mac that has never had VoxAtl there is nothing to keep aside,
# and the folders are left as empty as they started.
#
# An Audio Unit is reached through the Audio Component registrar, which answers
# only inside a login session. On a Mac with nobody at the console the AU checks
# are recorded as skipped with that reason; the VST3 loads either way, because it
# is loaded from its own bundle.
#
# Needs native/build/host_test_artefacts/Release/host_test — the packaging run
# builds it. The point is a real host loading the installed bundles, not the
# installer agreeing with itself.
#
# Usage: bash tools/clean_install_test.sh [IMAGE]    (exit 0 = every check passed)
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
image="${1:-$root/dist/VoxAtl.dmg}"
host_test="${HOST_TEST:-$root/native/build/host_test_artefacts/Release/host_test}"
au_dest="$HOME/Library/Audio/Plug-Ins/Components/VoxAtl.component"
vst_dest="$HOME/Library/Audio/Plug-Ins/VST3/VoxAtl.vst3"
checks=0
failures=0
skips=0
mnt=""
state=""
restore_pending=0

cleanup() {
    restore_previous
    if [ -n "$mnt" ]; then
        hdiutil detach "$mnt" -force >/dev/null 2>&1
        rmdir "$mnt" 2>/dev/null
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
expect() { # expect <what> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}
contains() { # contains <what> <needle> <file>
    if grep -qF -- "$2" "$3" 2>/dev/null; then ok "$1"
    else fail "$1 (no \"$2\" in $3)"; fi
}
absent() { if [ -e "$2" ]; then fail "$1 ($2 is there)"; else ok "$1"; fi; }

restore_previous() {
    [ "$restore_pending" -eq 1 ] || return 0
    restore_pending=0
    rm -rf "$au_dest" "$vst_dest"
    [ -d "$state/before/au" ] && ditto "$state/before/au" "$au_dest"
    [ -d "$state/before/vst" ] && ditto "$state/before/vst" "$vst_dest"
}

# ---- what this Mac can check ----------------------------------------------

[ "$(uname -s)" = "Darwin" ] || { printf 'these are macOS plug-ins\n' >&2; exit 2; }
[ -e "$image" ] || { printf 'no image at %s: run tools/build-dmg.sh first, or pass one\n' "$image" >&2; exit 2; }
[ -x "$host_test" ] || { printf 'no host at %s: build it with\n  python3 -m cmake -B native/build -S native -DCMAKE_BUILD_TYPE=Release\n  python3 -m cmake --build native/build --target host_test\n' "$host_test" >&2; exit 2; }

# A login session is what the registrar answers in. Nobody at the console means
# no third-party AU is visible, however well it is installed.
session=0
case "$(stat -f '%Su' /dev/console 2>/dev/null)" in
    ""|loginwindow|root|_mbsetupuser) session=0 ;;
    *) session=1 ;;
esac

# ---- the Mac before the image ---------------------------------------------

state="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-clean-install.XXXXXX")"
mkdir -p "$state/before"
[ -e "$au_dest" ] && ditto "$au_dest" "$state/before/au"
[ -e "$vst_dest" ] && ditto "$vst_dest" "$state/before/vst"
restore_pending=1
rm -rf "$au_dest" "$vst_dest"
absent "the Mac starts with no Audio Unit of this name installed" "$au_dest"
absent "the Mac starts with no VST3 of this name installed" "$vst_dest"

# ---- the image, read-only -------------------------------------------------

mnt="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-clean-mount.XXXXXX")"
hdiutil attach "$image" -nobrowse -readonly -mountpoint "$mnt" -quiet \
    || { printf 'could not mount %s read-only\n' "$image" >&2; exit 1; }
ok "the image mounts"

# The claim, not the flag: a Mac running these plug-ins must not be able to write
# to what it was handed.
# The subshell, not the redirect alone: the shell reports a failed redirection
# before the command's own redirections apply, which would put "Read-only file
# system" on this test's stderr as though something had gone wrong.
if ( : > "$mnt/.voxatl-write-test" ) 2>/dev/null; then
    rm -f "$mnt/.voxatl-write-test"
    fail "the image is mounted read-only"
else
    ok "the image is mounted read-only"
fi

for path in "VoxAtl.app" "Plug-Ins/VoxAtl.component" "Plug-Ins/VoxAtl.vst3" \
            "Install Plug-Ins.command" "READ ME FIRST.txt"; do
    if [ -e "$mnt/$path" ]; then ok "the image carries $path"; else fail "the image carries $path"; fi
done
if [ -x "$mnt/Install Plug-Ins.command" ]; then
    ok "the image's installer is executable"
else
    fail "the image's installer is executable"
fi

# ---- the installer, on a Mac that has none of it --------------------------

installer_log="$state/installer.log"
install_status=0
"$mnt/Install Plug-Ins.command" "$mnt/Plug-Ins" </dev/null >"$installer_log" 2>&1 \
    || install_status=$?
expect "the image's installer, run from the image, exits 0" 0 "$install_status"
contains "it installed from the image rather than somewhere else" "  $mnt/Plug-Ins" "$installer_log"
contains "it says where the Audio Unit landed" "installed $au_dest" "$installer_log"
contains "it says where the VST3 landed" "installed $vst_dest" "$installer_log"

# ---- what landed ----------------------------------------------------------

for pair in "$mnt/Plug-Ins/VoxAtl.component:$au_dest:Audio Unit" \
            "$mnt/Plug-Ins/VoxAtl.vst3:$vst_dest:VST3"; do
    from="${pair%%:*}"; rest="${pair#*:}"
    to="${rest%%:*}"; what="${rest#*:}"
    if diff -r "$from" "$to" >/dev/null 2>&1; then
        ok "the installed $what is the image's bundle, byte for byte"
    else
        fail "the installed $what is the image's bundle, byte for byte"
    fi
    if codesign --verify --deep --strict "$to" 2>/dev/null; then
        ok "the installed $what verifies"
    else
        fail "the installed $what verifies"
    fi
    if xattr -p com.apple.quarantine "$to" >/dev/null 2>&1; then
        fail "the installed $what is not quarantined"
    else
        ok "the installed $what is not quarantined"
    fi
done

# ---- and that it loads ----------------------------------------------------

if [ "$session" -eq 1 ]; then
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
host_status=0
"$host_test" "${load_bundles[@]}" >"$host_log" 2>&1 || host_status=$?
expect "a host loads the installed plug-in(s) without failing" 0 "$host_status"
if grep -qE '[0-9]+ checks, 0 failures' "$host_log"; then
    ok "the host run reports $(tail -1 "$host_log")"
else
    fail "the host run reports no failures ($(tail -1 "$host_log"))"
fi
# The host names the image dyld mapped, not the path it was asked for, so this
# is what proves the code that ran came out of this image's copy.
if grep -qF "the host loaded $vst_dest/Contents/MacOS/VoxAtl, the bundle named" "$host_log"; then
    ok "the VST3 the host opened is the one installed from the image"
else
    fail "the VST3 the host opened is the one installed from the image"
fi
if [ "$session" -eq 1 ]; then
    if grep -qF "the host loaded $au_dest/Contents/MacOS/VoxAtl, the bundle named" "$host_log"; then
        ok "the AU the host opened is the one installed from the image"
    else
        fail "the AU the host opened is the one installed from the image"
    fi
fi

# ---- removing them again --------------------------------------------------

rm -rf "$au_dest" "$vst_dest"
# The registrar caches what it found: a removed AU stays visible until this
# restarts it, which is the same refresh the installer does on the way in.
killall -9 AudioComponentRegistrar >/dev/null 2>&1 || true
absent "the Audio Unit is removed" "$au_dest"
absent "the VST3 is removed" "$vst_dest"

vst_after="$state/host-after.log"
status=0
"$host_test" "$vst_dest" >"$vst_after" 2>&1 || status=$?
if [ "$status" -ne 0 ]; then
    ok "a host no longer loads the removed VST3"
else
    fail "a host no longer loads the removed VST3 (it exited 0)"
fi

if [ "$session" -eq 1 ]; then
    auval_after="$(auval -v aufx Vx01 VxAt 2>&1 || true)"
    case "$auval_after" in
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

printf '\nclean  %d checks, %d failures' "$checks" "$failures"
[ "$skips" -gt 0 ] && printf ', %d skipped' "$skips"
printf '\n'
[ "$failures" -eq 0 ]
