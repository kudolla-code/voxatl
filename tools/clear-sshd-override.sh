#!/usr/bin/env bash
#
# Removes the com.openssh.sshd override from the system launchd database — the
# leftover `tools/headless_proof.sh` reports as a baseline — and prints the checks
# that show, after a reboot, whether the edit held.
#
#     sudo bash tools/clear-sshd-override.sh
#
# The file is /var/db/com.apple.xpc.launchd/disabled.plist: root:wheel 0644 inside
# a root-owned directory, so it can be read here and not written, which is why the
# change is a script a person runs rather than something this tree does. The
# generated plist and a copy of what was there before are kept in dist/launchd/ —
# not /tmp, which macOS clears — so the edit can be inspected or undone after a
# reboot.
#
# launchd holds the overrides it loaded at boot, so its live view goes on reading
# as it did and the reboot is the test. The checks printed at the end read the file,
# launchd's own view and the listening ports, then the proof's baseline line. They
# cover the plist only: the same baseline also counts host keys under /etc/ssh,
# which this script leaves alone.
#
# Exit status: 0 the plist was installed, or already carried no sshd key; 1 the
# generated plist did not validate or lost a key it should have kept, so nothing
# was installed; 2 refused — not root, or there is no disabled plist to read.

set -u

# A copy can stand in for the system file, which is the only way to exercise the
# generation without root: pointed at one, this writes the generated plist and
# stops before the install.
system_plist="${VOXATL_DISABLED_PLIST:-/var/db/com.apple.xpc.launchd/disabled.plist}"
repo="$(cd "$(dirname "$0")/.." && pwd)"
out_dir="$repo/dist/launchd"
stamp="$(date +%Y%m%d-%H%M%S)"
generated="$out_dir/disabled.plist"
before="$out_dir/disabled.plist.before-$stamp.plist"

if [ "$(id -u)" -ne 0 ] && [ -z "${VOXATL_DISABLED_PLIST:-}" ]; then
    printf 'clear-sshd: %s is root-owned. Run this as root:\n\n    sudo bash %s\n\n' \
        "$system_plist" "$0" >&2
    exit 2
fi

if [ ! -f "$system_plist" ]; then
    printf 'clear-sshd: %s is not there, so this machine holds no overrides to\n' "$system_plist"
    printf '  strip and this has nothing to install.\n'
    exit 2
fi

# Under sudo the repository is not ours to leave files in, so anything this writes
# into dist/ goes back to the account that invoked it.
keep_local() {
    [ -n "${SUDO_UID:-}" ] && chown "${SUDO_UID}:${SUDO_GID:-$SUDO_UID}" "$@" 2>/dev/null
    return 0
}

if ! plutil -p "$system_plist" | grep -q '"com\.openssh\.sshd"'; then
    printf 'clear-sshd: %s already carries no com.openssh.sshd override.\n' "$system_plist"
    exit 0
fi

mkdir -p "$out_dir" || exit 1
keep_local "$out_dir"
cp "$system_plist" "$before" || exit 1
cp "$system_plist" "$generated" || exit 1
keep_local "$before" "$generated"

/usr/libexec/PlistBuddy -c 'Delete :com.openssh.sshd' "$generated" >/dev/null || exit 1

if ! plutil -lint "$generated" >/dev/null; then
    printf 'clear-sshd: the generated plist does not validate; nothing was installed.\n'
    exit 1
fi

# Every key that was there except the one removed has to still be there: this is
# meant to be one line of launchd's database, not a rewrite of it.
keys_before="$(plutil -p "$before" | sed -n 's/^  "\([^"]*\)" =>.*/\1/p' |
    grep -v '^com\.openssh\.sshd$' | sort)"
keys_after="$(plutil -p "$generated" | sed -n 's/^  "\([^"]*\)" =>.*/\1/p' | sort)"
if [ "$keys_before" != "$keys_after" ]; then
    printf 'clear-sshd: the generated plist lost or gained a key; nothing was installed.\n'
    printf '%s\n' "$keys_before" | sed 's/^/  was: /'
    printf '%s\n' "$keys_after" | sed 's/^/  now: /'
    exit 1
fi

if [ "$(id -u)" -ne 0 ]; then
    printf 'clear-sshd: wrote %s; not installed, because this is not root.\n' "$generated"
    exit 2
fi

# Staged beside the target so the rename replaces it in one step, and owned and
# moded before it is in place rather than after.
staged="$(dirname "$system_plist")/.disabled.plist.voxatl-$stamp"
cp "$generated" "$staged" || exit 1
if ! chown root:wheel "$staged" || ! chmod 644 "$staged"; then
    rm -f "$staged"
    exit 1
fi
mv -f "$staged" "$system_plist" || exit 1

printf 'clear-sshd: removed com.openssh.sshd; the other overrides are as they were.\n'
printf '  installed  %s (root:wheel 0644)\n' "$system_plist"
printf '  generated  %s\n' "$generated"
printf '  before     %s\n' "$before"

printf '\n'
printf 'launchd holds the overrides it loaded at boot, so its live view reads as before.\n'
printf 'The reboot is the test. Afterwards:\n\n'
printf '  launchctl print-disabled system\n'
printf '      # no "com.openssh.sshd" line in it\n'
printf '  plutil -p %s | grep openssh\n' "$system_plist"
printf '      # prints nothing (grep exits 1)\n'
printf '  stat -f %%Su:%%Sg %%Sp %s\n' "$system_plist"
printf '      # root:wheel -rw-r--r--\n'
printf '  sudo lsof -nP -iTCP:22 -sTCP:LISTEN\n'
printf '      # no listener\n'
printf '  bash tools/headless_proof.sh\n'
printf '      # no "com.openssh.sshd override:" line in its baseline\n\n'
printf "%s\n" "Host keys under /etc/ssh are not this script's: the proof still counts them."
exit 0
