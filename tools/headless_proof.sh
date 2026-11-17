#!/usr/bin/env bash
#
# The headless packaging proof: one run, for a CI machine with no console login.
#
#     bash tools/headless_proof.sh
#     bash tools/headless_proof.sh --restore
#
# It refuses to start on a Mac with someone logged in at the console, then runs
# `VOXATL_HEADLESS=1 bash tools/build-dmg.sh --no-install` and reports where that
# run stopped. VOXATL_HEADLESS=1 makes the test binaries take the display-less
# path; build-dmg.sh is what then insists each log shows it, so this script keeps
# no copy of the gate list — only the one exemption below.
#
# Why the refusal has no override: VOXATL_HEADLESS=1 exports VOXATL_NO_GUI_INIT,
# so the "no window server" line appears on any machine, a desk included. The
# console owner is the only evidence that this machine really has no window
# server, and an override would let this script report a pass it cannot support.
#
# What it records, and why. Preparing a machine for this run by turning Remote
# Login on leaves two host keys in /etc/ssh and a com.openssh.sshd override in
# the system launchd database; a run that stopped half way left the keys and the
# override behind, and nothing said so. This script cannot assume it knows which
# change is "the leftover" — it never calls systemsetup itself — so it measures
# instead: a snapshot before the run and the same snapshot afterwards, of the
# three places such a change lands.
#
#   /etc/ssh          every path under it, three levels deep — all it has: kind,
#                     mode, owner, size, mtime and a
#                     sha256 where the file can be read. A host key is 0600
#                     root, so its contents are unreadable to this script — but
#                     its presence, size and mtime are not, which is what catches
#                     a key the run generated.
#   launchd overrides `launchctl print-disabled system` and `user/<uid>`, plus the
#                     hash of each disabled*.plist, so an override that appeared
#                     or flipped is caught from either side.
#   listening ports   the LISTEN set from `netstat -an -p tcp`. netstat needs no
#                     privilege and names no process, so this says a port opened,
#                     not who opened it.
#
# Any difference is printed and is a failure: this script does not report success
# on a machine it changed, whatever the packaging did. The differences are also
# written up as a restore script (`…/restore.sh`) holding the exact commands.
# `--restore` prints it. It is not run for you: every command in it edits /etc/ssh
# or the system launchd database, which needs administrator rights and a person
# reading the line first. Snapshots are kept in /tmp/voxatl-headless-state, one
# directory per run, with `last` pointing at the newest.
#
# Exit status, and what each one means:
#   0  packaging finished — it wrote the image, every gate it ran passed, and
#      this machine is as it was before the run
#   1  a gate failed for a reason this script does not excuse
#   2  refused to start: a console login, an argument it does not take, or no
#      repository above this script
#   3  stopped at the parameter-ranges gate although VOXATL_HEADLESS=1 should have
#      skipped it: the log names the Audio Unit host_test found no plugin type in,
#      which is what an absent registrar looks like, and a headless run is supposed
#      to reach the image without that gate at all. No image was written, so 3 is
#      not a pass — it means the skip did not take effect.
#   4  the run changed this machine, or its state could not be re-read afterwards
#      — the diff is printed and the restore is offered. Never a pass, whatever
#      the packaging said.
#
# That exemption is keyed on evidence, not on the gate's exit alone. build-dmg.sh's
# message is the same for every way the gate fails — ranges unreadable, bundles
# built elsewhere, bundles not there at all — so the excuse needs host_test's own
# words: `MISSING` and `STALE` are refusals it makes before it ever asks a format
# for a type, and an absent registrar only produces `no plugin type in
# …VoxAtl.component` with the component still on disk. Anything else is the gate
# failure it is, and exits 1.

set -u

cd "$(dirname "$0")/.." || { printf 'headless: no repository above %s\n' "$0" >&2; exit 2; }

mode=run
case "${1:-}" in
    "") ;;
    -h|--help) awk 'NR > 1 { if (/^#/) print; else exit }' "$0"; exit 0 ;;
    --restore) mode=restore ;;
    *) printf 'headless: unknown argument %s (this script takes none, or --restore)\n' "$1" >&2; exit 2 ;;
esac
if [ "$#" -gt 1 ]; then
    printf 'headless: takes at most one argument (none, or --restore)\n' >&2
    exit 2
fi

say() { printf '%s\n' "$*"; }

state_root=/tmp/voxatl-headless-state

# ---- recording what the machine looked like --------------------------------

# One line per path under /etc/ssh: kind, octal mode, owner:group, size, mtime,
# hash (or "-"), path last so `awk '{print $NF}'` is the path. A file this
# script cannot read is recorded as `opaque` with its metadata and no hash —
# that is what a host key looks like, and its arrival still shows.
snapshot_ssh() {
    local dir="$1" p meta hash
    : > "$dir/ssh.txt"
    if [ ! -d /etc/ssh ]; then
        printf 'missing - - - - - /etc/ssh\n' >> "$dir/ssh.txt"
        return 0
    fi
    LC_ALL=C find /etc/ssh -mindepth 1 -maxdepth 3 2>/dev/null | LC_ALL=C sort > "$dir/.ssh-paths"
    if [ ! -s "$dir/.ssh-paths" ]; then
        printf 'empty /etc/ssh\n' >> "$dir/ssh.txt"
        rm -f "$dir/.ssh-paths"
        return 0
    fi
    while IFS= read -r p; do
        meta="$(stat -f '%Lp %Su:%Sg %z %m' "$p" 2>/dev/null)" || meta='? ? ? ?'
        if [ -d "$p" ]; then
            printf 'dir %s - %s\n' "$meta" "$p" >> "$dir/ssh.txt"
        elif [ -f "$p" ] && [ -r "$p" ]; then
            hash="$(shasum -a 256 "$p" 2>/dev/null | cut -d' ' -f1)"
            printf 'file %s %s %s\n' "$meta" "$hash" "$p" >> "$dir/ssh.txt"
            cp -p "$p" "$dir/files/$(printf '%s' "$p" | tr '/' '_')" 2>/dev/null
        else
            printf 'opaque %s - %s\n' "$meta" "$p" >> "$dir/ssh.txt"
        fi
    done < "$dir/.ssh-paths"
    rm -f "$dir/.ssh-paths"
}

# The overrides launchd would apply at boot, from launchd's own view, plus the
# hash of the files that view is stored in. Both, because a host can print one
# and write the other, and a change in either is a change to this machine.
snapshot_launchd() {
    local dir="$1" domain name state p
    : > "$dir/launchd.txt"
    # BSD sed has no \| alternation, so the state is matched as a word rather
    # than as disabled-or-enabled: a pattern that only works under GNU sed would
    # silently record no overrides at all, which reads exactly like none.
    for domain in system "user/$(id -u)"; do
        launchctl print-disabled "$domain" 2>/dev/null |
            sed -n 's/^[[:space:]]*"\(.*\)" => \([a-z]*\)$/\1 \2/p' |
            while read -r name state; do
                printf '%s %s %s\n' "$domain" "$name" "$state" >> "$dir/launchd.txt"
            done
    done
    # A domain that printed nothing gets a marker rather than no line: the
    # snapshot has to be able to say "nothing was overridden here", and an
    # override arriving later has to read as a change from that.
    for domain in system "user/$(id -u)"; do
        if ! grep -q "^$domain " "$dir/launchd.txt"; then
            printf '%s none none\n' "$domain" >> "$dir/launchd.txt"
        fi
    done
    for p in /var/db/com.apple.xpc.launchd/disabled*.plist; do
        [ -e "$p" ] || continue
        if [ -r "$p" ]; then
            printf 'plist %s %s\n' "$(shasum -a 256 "$p" | cut -d' ' -f1)" "$p" >> "$dir/launchd.txt"
            cp -p "$p" "$dir/files/$(printf '%s' "$p" | tr '/' '_')" 2>/dev/null
        else
            printf 'plist unreadable %s\n' "$p" >> "$dir/launchd.txt"
        fi
    done
    LC_ALL=C sort -o "$dir/launchd.txt" "$dir/launchd.txt"
}

# The LISTEN set, addresses only. No privilege needed, and no process names:
# a port that appeared is evidence, the owner is the next question, not this one.
snapshot_ports() {
    local dir="$1"
    netstat -an -p tcp 2>/dev/null | awk '$6 == "LISTEN" { print $4 }' | LC_ALL=C sort -u > "$dir/ports.txt"
    [ -s "$dir/ports.txt" ] || printf 'none\n' > "$dir/ports.txt"
}

snapshot() {
    local dir="$1" f
    mkdir -p "$dir/files" 2>/dev/null || return 1
    snapshot_ssh "$dir"
    snapshot_launchd "$dir"
    snapshot_ports "$dir"
    for f in ssh.txt launchd.txt ports.txt; do
        if [ ! -s "$dir/$f" ]; then
            printf 'headless: the %s snapshot came back empty\n' "$f" >&2
            return 1
        fi
    done
    return 0
}

# ---- what changed ----------------------------------------------------------

changed=0

# Prints a section per snapshot that differs, then the per-path view of /etc/ssh.
# Sets `changed` so the caller cannot forget to look.
describe_changes() {
    local before="$1" after="$2" label
    for label in ssh launchd ports; do
        if diff -q "$before/$label.txt" "$after/$label.txt" >/dev/null 2>&1; then
            continue
        fi
        changed=1
        say "changed: $label"
        diff -u "$before/$label.txt" "$after/$label.txt" | sed '1,2d' | sed 's/^/    /' | head -40
    done
    if [ -s "$after/ssh.txt" ] && ! diff -q "$before/ssh.txt" "$after/ssh.txt" >/dev/null 2>&1; then
        awk 'FNR == NR { b[$NF] = $0; next } { a[$NF] = $0 }
             END {
                 for (p in a) {
                     if (!(p in b)) printf "  added   %s\n", p
                     else if (a[p] != b[p]) printf "  changed %s\n", p
                 }
                 for (p in b) if (!(p in a)) printf "  removed %s\n", p
             }' "$before/ssh.txt" "$after/ssh.txt" | LC_ALL=C sort
    fi
}

# ---- offering the way back -------------------------------------------------

# Writes the commands that put the recorded state back. It is written, not run:
# every one of them is under /etc or system launchd. Where no copy exists — a
# host key is 0600 root, so it was never readable — the file says so instead of
# pretending, and the way back to the recorded state is to delete what appeared.
write_restore() {
    local before="$1" after="$2" out="$3"
    {
        printf '#!/usr/bin/env bash\n'
        printf '# Generated by tools/headless_proof.sh: what changed while the packaging\n'
        printf '# proof ran, and the commands that put this machine back. Nothing here has\n'
        printf '# been run for you — every line edits /etc/ssh or the system launchd\n'
        printf '# database, so read it, then run it as administrator from a Terminal you\n'
        printf '# control. The snapshots it was generated from are in\n'
        printf '# %s and\n# %s.\n' "$before" "$after"
        printf 'set -u\n'
        printf '[ "$(id -u)" -eq 0 ] || { printf "restore: run this as administrator, nothing was changed\\n" >&2; exit 2; }\n'
        printf '\n# ---- /etc/ssh\n'

        awk 'FNR == NR { b[$NF] = $0; next } { a[$NF] = $0 }
             END {
                 for (p in a) {
                     if (!(p in b)) printf "add\t%s\t%s\n", p, a[p]
                     else if (a[p] != b[p]) printf "put\t%s\t%s\n", p, b[p]
                 }
                 for (p in b) if (!(p in a)) printf "put\t%s\t%s\n", p, b[p]
             }' "$before/ssh.txt" "$after/ssh.txt" | LC_ALL=C sort |
            while IFS=$'\t' read -r action path line; do
                case "$action" in
                    add)
                        case "$line" in
                            dir\ *) printf 'rmdir "%s"   # the run created this directory\n' "$path" ;;
                            *) printf 'rm -f "%s"   # the run created this\n' "$path" ;;
                        esac
                        ;;
                    put)
                        # kind mode owner:group size mtime hash path
                        set -- $line
                        local kind="$1" perm="$2" own="${3%%:*}" grp="${3##*:}"
                        local copy="$before/files/$(printf '%s' "$path" | tr '/' '_')"
                        if [ "$kind" = "dir" ]; then
                            printf 'mkdir -p -m %s "%s"\n' "$perm" "$path"
                        elif [ -f "$copy" ]; then
                            printf 'install -m %s -o %s -g %s "%s" "%s"\n' "$perm" "$own" "$grp" "$copy" "$path"
                        else
                            printf '# cannot restore %s: it was not readable when the snapshot was\n' "$path"
                            printf '# taken (a host key is 0600 root), so no copy exists. Deleting it is\n'
                            printf '# the way back to the recorded state, and it is not in the list above.\n'
                        fi
                        ;;
                esac
            done

        printf '\n# ---- launchd overrides\n'
        awk 'FNR == NR { b[$0] = 1; next } { a[$0] = 1 }
             END { for (l in b) if (!(l in a)) print l }' "$before/launchd.txt" "$after/launchd.txt" |
            LC_ALL=C sort |
            while read -r domain name state; do
                case "$domain" in
                    system|user/*)
                        case "$state" in
                            disabled) printf 'launchctl disable "%s/%s"   # disabled before the run\n' "$domain" "$name" ;;
                            enabled)  printf 'launchctl enable "%s/%s"   # enabled before the run\n' "$domain" "$name" ;;
                        esac
                        ;;
                    plist)
                        printf '# the launchd database file %s changed; the launchctl lines above are\n' "$name"
                        printf '# the way back. Do not copy the old file over it: launchd rewrites it.\n'
                        ;;
                esac
            done

        printf '\n# ---- listening ports\n'
        awk 'FNR == NR { b[$0] = 1; next } { a[$0] = 1 }
             END { for (l in a) if (!(l in b)) print l }' "$before/ports.txt" "$after/ports.txt" |
            LC_ALL=C sort |
            while read -r endpoint; do
                port="${endpoint##*.}"
                printf '# %s started listening during the run. Find the owner with\n' "$endpoint"
                printf '#   lsof -nP -iTCP:%s -sTCP:LISTEN\n' "$port"
                if [ "$port" = "22" ]; then
                    printf '# port 22 is sshd:  launchctl bootout system/com.openssh.sshd\n'
                fi
            done
    } > "$out"
    chmod +x "$out" 2>/dev/null
}

# ---- the restore mode ------------------------------------------------------

if [ "$mode" = restore ]; then
    last="$(cat "$state_root/last" 2>/dev/null || true)"
    if [ -z "$last" ] || [ ! -d "$last" ]; then
        say "headless: no recorded run in $state_root (this script records one per run)"
        exit 2
    fi
    if [ ! -f "$last/restore.sh" ]; then
        say "the run recorded in $last changed nothing this script watches: no restore is needed"
        exit 0
    fi
    say "the run recorded in $last changed this machine. Read these lines, then run"
    say "$last/restore.sh as administrator from a Terminal you control:"
    say ""
    sed 's/^/  /' "$last/restore.sh"
    exit 0
fi

# ---- the run ---------------------------------------------------------------

run_dir="$state_root/$(date +%Y%m%d-%H%M%S)"
before="$run_dir/before"
after="$run_dir/after"

mkdir -p "$state_root" 2>/dev/null || { say "headless: cannot write $state_root"; exit 2; }
printf '%s\n' "$run_dir" > "$state_root/last" 2>/dev/null

if ! snapshot "$before"; then
    say "headless: could not record this machine's state before the run, so a run"
    say "  could not be told apart from one that changed it. Not starting."
    exit 2
fi
# A leftover from an earlier attempt becomes the baseline of the next run, and
# a baseline is invisible by construction. So what the machine already carries is
# said out loud: a host key or an sshd override here is not this run's doing, and
# the comparison afterwards cannot see it either way.
report_baseline() {
    local before="$1" keys sshd
    keys="$(grep -c '/ssh_host_' "$before/ssh.txt" 2>/dev/null || true)"
    sshd="$(awk '$1 == "system" && $2 == "com.openssh.sshd" { print $3 }' "$before/launchd.txt" 2>/dev/null)"
    if [ "${keys:-0}" -gt 0 ] || [ -n "${sshd:-}" ]; then
        say "baseline: this machine already carries what turning Remote Login on leaves:"
        [ "${keys:-0}" -gt 0 ] && say "  ${keys} host key path(s) under /etc/ssh"
        [ -n "${sshd:-}" ] && say "  com.openssh.sshd override: $sshd"
        say "  that is what this run has to leave unchanged. If it is a leftover rather"
        say "  than how the machine is set up, remove it before running: a baseline this"
        say "  run inherits is a change it can no longer catch."
    fi
}

say "recorded /etc/ssh, the launchd overrides and the listening ports in $before"
report_baseline "$before"

# loginwindow owns /dev/console when nobody is logged in; a user name means an
# Aqua session exists. root and _mbsetupuser cover CI images that leave a console
# owner behind without a GUI login, and a stat that fails refuses rather than
# guesses.
owner="$(stat -f '%Su' /dev/console 2>/dev/null || echo unknown)"
case "$owner" in
    loginwindow|root|_mbsetupuser) ;;
    *)
        # Nothing has run yet, so the second snapshot should match the first. It
        # is taken anyway: a refusal after a snapshot is the cheapest place to
        # prove the recording works, and a changed machine is still not a pass.
        if snapshot "$after"; then
            describe_changes "$before" "$after"
            if [ "$changed" -eq 1 ]; then
                write_restore "$before" "$after" "$run_dir/restore.sh"
                say "refusing to start, and this machine changed between the two snapshots:"
                say "  the restore commands are in $run_dir/restore.sh"
                exit 4
            fi
        fi
        say "refusing to start: $owner is logged in at the console, so this machine"
        say "  has a window server and cannot show a display-less run. Use CI."
        exit 2
        ;;
esac

say "no console login ($owner): packaging with VOXATL_HEADLESS=1 --no-install"

pkg_log=/tmp/voxatl-headless-packaging.log

# The one stop this script excuses is the parameter-ranges gate failing because a
# session with no console login has no registrar for the Audio Unit. That has to be
# read from what host_test printed, because the gate's own error covers a bundle
# that is missing, a bundle built from other sources, and an unreadable dump alike;
# excusing any of those as "no registrar" would blame the machine for a broken build.
#
# Prints the evidence line and returns 0 only for the registrar stop. Otherwise it
# prints why this is not one and returns 1, so the run is an ordinary gate failure.
registrar_stop_reason() {
    local line
    grep -q 'error: host_test refused the bundles' "$pkg_log" \
        || { printf 'packaging stopped somewhere other than the parameter-ranges gate'; return 1; }

    # host_test refuses these before it asks any format for a type, so they are
    # never a registrar symptom however the gate words its error.
    if line="$(grep -m1 -E '^(MISSING|STALE) ' "$pkg_log")"; then
        printf "host_test refused a bundle itself (%s), which is this build's failure" "$line"
        return 1
    fi
    if grep -q 'cannot certify their ranges' "$pkg_log"; then
        printf 'host_test could not certify a bundle as built from these sources'
        return 1
    fi
    # The VST3 needs no registrar: it is read straight from the file.
    if grep -q 'no plugin type in .*VoxAtl\.vst3' "$pkg_log"; then
        printf 'host_test found no plugin type in the VST3, which needs no registrar'
        return 1
    fi

    line="$(grep -m1 'no plugin type in .*VoxAtl\.component' "$pkg_log")" || :
    [ -n "$line" ] \
        || { printf 'the log does not show host_test naming the Audio Unit it could not see'; return 1; }

    # "No plugin type" only means "no registrar" while the bundle is there to be
    # seen: a component missing from dist/ is a missing bundle, whatever was said
    # about it.
    [ -d dist/plugins/VoxAtl.component ] \
        || { printf 'dist/plugins/VoxAtl.component is not there, so no registrar can be blamed'; return 1; }

    printf '%s' "$line"
    return 0
}

pkg_status=0
if VOXATL_HEADLESS=1 bash tools/build-dmg.sh --no-install > "$pkg_log" 2>&1; then
    pkg_status=0
    stop_evidence="packaging finished"
elif stop_evidence="$(registrar_stop_reason)"; then
    pkg_status=3
else
    pkg_status=1
fi

if ! snapshot "$after"; then
    say "headless: could not re-read this machine's state after the run, so nothing"
    say "  here can be reported as a pass. Packaging log: $pkg_log"
    exit 4
fi
describe_changes "$before" "$after"
if [ "$changed" -eq 1 ]; then
    write_restore "$before" "$after" "$run_dir/restore.sh"
    say ""
    say "this run changed the machine. A pass requires a machine as it was before the"
    say "  run, so this is not one, whatever the packaging said. The commands that put"
    say "  it back are in $run_dir/restore.sh — print them with:"
    say "  bash tools/headless_proof.sh --restore"
    say "  packaging log: $pkg_log"
    exit 4
fi

case "$pkg_status" in
    0)
        say "the proof held: packaging finished, wrote the image, passed every gate it ran,"
        say "  and left this machine's /etc/ssh, launchd overrides and listening ports as"
        say "  they were."
        say "  skipped, not passed: the parameter ranges (host_test --ranges needs a"
        say "  registrar a session with no console login has not got), auval, and the host"
        say "  test's functional pass, which with --no-install would open the installed"
        say "  plug-ins rather than these. Any other skip is named in the image's"
        say "  CHECKS.txt, which counts them in its first line."
        grep -m1 '^dist/VoxAtl.dmg ' "$pkg_log" | sed 's/^/  /'
        exit 0
        ;;
    3)
        say "stopped at the parameter-ranges gate, which VOXATL_HEADLESS=1 skips:"
        grep -m1 '^error: ' "$pkg_log" | sed 's/^/  /'
        say "  host_test said, and this is the only evidence that excuses the stop:"
        printf '    %s\n' "$stop_evidence"
        say "  it finds the Audio Unit through the system's registrar, a console-session"
        say "  service this machine has no session for. Reaching this gate means the skip"
        say "  did not take effect, which is why this is not a pass: no image was written"
        say "  and the gates after this one — the chain test, the real-time safety test,"
        say "  the editor audit, the panel checks, the README's counts — did not run. A"
        say "  dist/VoxAtl.dmg on disk is from an earlier run."
        exit 3
        ;;
esac

tail -20 "$pkg_log"
printf 'headless: %s (log: %s)\n' "$stop_evidence" "$pkg_log" >&2
exit 1
