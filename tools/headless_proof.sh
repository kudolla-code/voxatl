#!/usr/bin/env bash
#
# The headless packaging proof: one run, for a CI machine with no console login.
#
#     bash tools/headless_proof.sh
#     bash tools/headless_proof.sh --restore
#
# It refuses to start on a Mac with someone logged in at the console, then runs
# `VOXATL_HEADLESS=1 bash tools/build-dmg.sh --no-install` and reports where that
# run stopped.
#
# With VOXATL_NOTARISE=1 — set by the workflow's keychain step, and only when the
# repository carries a Developer ID certificate and Apple's credentials — the
# same command adds `--notarise`: build-dmg.sh signs with the identity that
# keychain holds, submits the image and staples the ticket. This script decides
# nothing about whether those credentials are there; a fork or a pull request has
# neither the variable nor the secrets, so it builds the ad-hoc image as before. VOXATL_HEADLESS=1 makes the test binaries take the display-less
# path; build-dmg.sh is what then insists each log shows it, so this script keeps
# no copy of the gate list, and excuses nothing: a failure exits 1 whatever it says.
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
# reading the line first. Snapshots are kept under
# `~/Library/Application Support/VoxAtl/headless-proof`, one directory per run,
# with `last` pointing at the newest and the ten newest kept. Not /tmp: macOS
# clears it, and a restore whose copies have been cleared restores nothing.
#
# What this proof cannot tell you. It runs build-dmg.sh --no-install, so no
# bundle is ever installed and loaded through the system's Audio Component
# registrar: it shows the build and its tests pass, not that a host can find the
# plug-in. And it says nothing about what a DAW shows — whether the editor opens,
# or whether a project reopens with the settings it saved. Those need a person at
# a host, and this run is not evidence either way.
#
# Exit status, and what each one means:
#   0  packaging finished — it wrote the image, every gate it ran passed, and
#      this machine is as it was before the run
#   1  a gate failed, or packaging exited 0 without a line naming the image it
#      wrote — either way there is no evidence here of a run worth calling a pass
#   2  refused to start: a console login, an argument it does not take, no
#      repository above this script, or it could not record the machine's state
#      before the run
#   4  the run changed this machine, or its state could not be re-read afterwards
#      — the diff is printed and the restore is offered. Never a pass, whatever
#      the packaging said.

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

# The three paths the proof records. They are variables so this script's own test
# (`tools/headless_proof_test.sh`) can point them at a sandbox; nothing else is
# overridable — the console check and the packaging call deliberately are not.
# Where a run is recorded, and why it is not /tmp: macOS clears /tmp on reboot and
# on its own schedule, and a restore script that points at copies there is worth
# nothing by the time anyone reads it. The snapshots, the copied files and the
# restore commands therefore live in the user's Application Support directory, so
# a restore still works after a reboot. HEADLESS_STATE_ROOT points it elsewhere;
# the script's own test uses that to keep a sandbox, and nothing else should.
if [ -n "${HEADLESS_STATE_ROOT:-}" ]; then
    state_root="$HEADLESS_STATE_ROOT"
elif [ -n "${HOME:-}" ]; then
    state_root="$HOME/Library/Application Support/VoxAtl/headless-proof"
else
    say "headless: no HOME to record a run under, and HEADLESS_STATE_ROOT is not set"
    exit 2
fi
ssh_dir="${HEADLESS_SSH_DIR:-/etc/ssh}"
# unquoted on purpose: this is a glob, not a name
launchd_db="${HEADLESS_LAUNCHD_DB:-/var/db/com.apple.xpc.launchd/disabled*.plist}"

# ---- recording what the machine looked like --------------------------------

# One line per path under /etc/ssh: kind, octal mode, owner:group, size, mtime,
# hash (or "-"), path last so `awk '{print $NF}'` is the path. A file this
# script cannot read is recorded as `opaque` with its metadata and no hash —
# that is what a host key looks like, and its arrival still shows.
snapshot_ssh() {
    local dir="$1" p meta hash found=0
    : > "$dir/ssh.txt"
    if [ ! -d "$ssh_dir" ]; then
        printf 'missing - - - - - %s\n' "$ssh_dir" >> "$dir/ssh.txt"
        return 0
    fi
    while IFS= read -r p; do
        found=$((found + 1))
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
    done < <(LC_ALL=C find "$ssh_dir" -mindepth 1 -maxdepth 3 2>/dev/null | LC_ALL=C sort)
    [ "$found" -gt 0 ] || printf 'empty %s\n' "$ssh_dir" >> "$dir/ssh.txt"
}

# The overrides launchd would apply at boot, from launchd's own view, plus the
# hash of the files that view is stored in. Both, because a host can print one
# and write the other, and a change in either is a change to this machine.
snapshot_launchd() {
    local dir="$1" domain p
    : > "$dir/launchd.txt"
    # BSD sed has no \| alternation, so the state is matched as a word rather
    # than as disabled-or-enabled: a pattern that only works under GNU sed would
    # silently record no overrides at all, which reads exactly like none.
    for domain in system "user/$(id -u)"; do
        launchctl print-disabled "$domain" 2>/dev/null |
            sed -n 's/^[[:space:]]*"\(.*\)" => \([a-z]*\)$/\1 \2/p' |
            sed "s|^|$domain |" >> "$dir/launchd.txt"
        # A domain that printed nothing gets a marker rather than no line: the
        # snapshot has to be able to say "nothing was overridden here", and an
        # override arriving later has to read as a change from that.
        grep -q "^$domain " "$dir/launchd.txt" \
            || printf '%s none none\n' "$domain" >> "$dir/launchd.txt"
    done
    for p in $launchd_db; do
        [ -e "$p" ] || continue
        if [ -r "$p" ]; then
            printf 'plist %s %s\n' "$(shasum -a 256 "$p" | cut -d' ' -f1)" "$p" >> "$dir/launchd.txt"
        else
            printf 'plist unreadable %s\n' "$p" >> "$dir/launchd.txt"
        fi
    done
    LC_ALL=C sort -o "$dir/launchd.txt" "$dir/launchd.txt"
}

# The LISTEN set, addresses only. No privilege needed, and no process names:
# a port that appeared is evidence, the owner is the next question, not this one.
snapshot_ports() {
    local ports
    ports="$(netstat -an -p tcp 2>/dev/null | awk '$6 == "LISTEN" { print $4 }' | LC_ALL=C sort -u)"
    printf '%s\n' "${ports:-none}" > "$1/ports.txt"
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

# One comparison of the /etc/ssh snapshots, as tab-separated rows, so the printed
# diff and the restore script are the same comparison: action, path, then the kind
# (for an add) or the before line's kind, mode and owner:group (for a put or del).
ssh_change_rows() {
    LC_ALL=C awk 'FNR == NR { b[$NF] = $0; next }
         {
             p = $NF; seen[p] = 1
             if (!(p in b)) printf "add\t%s\t%s\n", p, $1
             else if (b[p] != $0) emit("put", p, b[p])
         }
         END { for (p in b) if (!(p in seen)) emit("del", p, b[p]) }
         function emit(action, p, line,   f) {
             split(line, f, " ")
             printf "%s\t%s\t%s\t%s\t%s\n", action, p, f[1], f[2], f[3]
         }' "$1/ssh.txt" "$2/ssh.txt" | LC_ALL=C sort
}

# Prints a section per snapshot that differs, then the per-path view of /etc/ssh.
# Returns 1 if anything changed, so the caller cannot forget to look.
describe_changes() {
    local before="$1" after="$2" label dirty=0
    for label in ssh launchd ports; do
        diff -q "$before/$label.txt" "$after/$label.txt" >/dev/null 2>&1 && continue
        dirty=1
        say "changed: $label"
        diff -u "$before/$label.txt" "$after/$label.txt" | sed '1,2d' | sed 's/^/    /' | head -40
    done
    ssh_change_rows "$before" "$after" |
        awk -F'\t' '{ printf "  %-8s %s\n", ($1 == "add" ? "added" : ($1 == "del" ? "removed" : "changed")), $2 }'
    return "$dirty"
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
        printf '# control. launchd rewrites its own database file, so for that one the\n'
        printf '# launchctl lines are the way back, never a copy of the old plist. The\n'
        printf '# snapshots it was generated from are in\n'
        printf '# %s and\n# %s.\n' "$before" "$after"
        printf 'set -u\n'
        printf '[ "$(id -u)" -eq 0 ] || { printf "restore: run this as administrator, nothing was changed\\n" >&2; exit 2; }\n'
        printf '\n# ---- /etc/ssh\n'

        ssh_change_rows "$before" "$after" |
            while IFS=$'\t' read -r action path kind perm owngrp; do
                copy="$before/files/$(printf '%s' "$path" | tr '/' '_')"
                case "$action" in
                    add)
                        if [ "$kind" = dir ]; then
                            printf 'rmdir "%s"   # the run created this directory\n' "$path"
                        else
                            printf 'rm -f "%s"   # the run created this\n' "$path"
                        fi
                        ;;
                    put|del)
                        if [ "$kind" = dir ]; then
                            printf 'mkdir -p -m %s "%s"\n' "$perm" "$path"
                        elif [ -f "$copy" ]; then
                            printf 'install -m %s -o %s -g %s "%s" "%s"\n' \
                                "$perm" "${owngrp%%:*}" "${owngrp##*:}" "$copy" "$path"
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
            # Only the disabled/enabled rows become commands: a `none` marker and the
            # plist hashes carry none, and launchd's own file is never copied back.
            while read -r domain name state; do
                case "$state" in
                    disabled) printf 'launchctl disable "%s/%s"   # disabled before the run\n' "$domain" "$name" ;;
                    enabled)  printf 'launchctl enable "%s/%s"   # enabled before the run\n' "$domain" "$name" ;;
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

# Old runs pile up: each is a few files, and the newest ten is more than enough to
# keep a restore readable long after the run that wrote it.
prune_old_runs() {
    local d
    ls -1dt "$state_root"/*/ 2>/dev/null | tail -n +11 |
        while IFS= read -r d; do rm -rf "$d"; done
}

if ! snapshot "$before"; then
    say "headless: could not record this machine's state before the run, so a run"
    say "  could not be told apart from one that changed it. Not starting."
    exit 2
fi
# before the console gate, so a desk run that refuses does not leave its snapshot
# behind as one more directory nobody prunes
prune_old_runs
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
        if snapshot "$after" && ! describe_changes "$before" "$after"; then
            write_restore "$before" "$after" "$run_dir/restore.sh"
            say "refusing to start, and this machine changed between the two snapshots:"
            say "  the restore commands are in $run_dir/restore.sh"
            exit 4
        fi
        say "refusing to start: $owner is logged in at the console, so this machine"
        say "  has a window server and cannot show a display-less run. Use CI."
        exit 2
        ;;
esac

# `last` points at a run that got past the console gate, not at one that refused:
# --restore answers from it, and a desk run that never started must not repoint it
# away from the run that did. A run with a baseline but no restore.sh reads as
# "changed nothing", which is what happened.
printf '%s\n' "$run_dir" > "$state_root/last" 2>/dev/null

# What this run asks build-dmg.sh for beyond --no-install. `--notarise` is the
# only thing it may add, and the switch is the workflow's: this script forwards
# it, and build-dmg.sh refuses the flag when no identity or credentials are
# present, so a misconfigured release run fails in build-dmg's own words rather
# than halfway through a signing step.
packaging_flags() {
    case "${VOXATL_NOTARISE:-}" in
        1) printf ' --notarise' ;;
    esac
}
pkg_flags="$(packaging_flags)"

say "no console login ($owner): packaging with VOXATL_HEADLESS=1 --no-install$pkg_flags"

pkg_log=/tmp/voxatl-headless-packaging.log

# A stop is the packaging run's own: the last step it entered and the error under
# it are the whole report, because nothing here is excused.
pkg_status=0
# Unquoted on purpose: packaging_flags prints nothing or one whole argument, and
# quoting it would pass an empty argument to build-dmg.
if VOXATL_HEADLESS=1 bash tools/build-dmg.sh --no-install $pkg_flags > "$pkg_log" 2>&1; then
    stop_evidence="packaging finished"
else
    pkg_status=1
    # Where it stopped, in build-dmg.sh's own words: the last step it entered and
    # the error under it. Nothing is excused here, so this is the whole report.
    stopped_in="$(grep '^== ' "$pkg_log" | tail -1 | sed 's/^== //')"
    stopped_on="$(grep '^error: ' "$pkg_log" | tail -1 | sed 's/^error: //')"
    stop_evidence="packaging stopped somewhere${stopped_in:+ in "$stopped_in"}${stopped_on:+: $stopped_on}"
fi

if ! snapshot "$after"; then
    say "headless: could not re-read this machine's state after the run, so nothing"
    say "  here can be reported as a pass. Packaging log: $pkg_log"
    exit 4
fi
if ! describe_changes "$before" "$after"; then
    write_restore "$before" "$after" "$run_dir/restore.sh"
    say ""
    say "this run changed the machine. A pass requires a machine as it was before the"
    say "  run, so this is not one, whatever the packaging said. The commands that put"
    say "  it back are in $run_dir/restore.sh — print them with:"
    say "  bash tools/headless_proof.sh --restore"
    say "  packaging log: $pkg_log"
    exit 4
fi

if [ "$pkg_status" -eq 0 ]; then
    # Exiting 0 is not the same as having written something: the line that names the
    # image is the artefact this run exists to produce. It is read before the pass is
    # announced, so the message cannot claim an image the log does not name.
    image_line="$(grep -m1 '^dist/VoxAtl.dmg ' "$pkg_log")"
    if [ -z "$image_line" ]; then
        say "headless: packaging exited 0 but its log names no image, so there is"
        say "  nothing here to report as written. Packaging log: $pkg_log"
        exit 1
    fi
    say "the proof held: packaging finished, wrote the image, passed every gate it ran,"
    say "  and left this machine's /etc/ssh, launchd overrides and listening ports as"
    say "  they were."
    # Not a list of the gates this mode skips: that list lives in build-dmg and
    # drifts the moment one is added (the Intel build's load is one). The image's
    # own record counts the skips in its first line, so that is what is quoted.
    say "  skipped, not passed: this machine has no login session, so the Audio Unit"
    say "  was never opened — the registrar that finds one answers only inside a"
    say "  session, whatever is installed. The checks that read it through that"
    say "  registrar did not run; the image's first line names them. The host test and"
    say "  its state round trip did run, over the VST3, which loads from its own bundle"
    say "  and needs no registrar. That first line:"
    for stamp in dist/stage/CHECKS.txt dist/stage/CHECKS-NOT-RUN.txt; do
        [ -f "$stamp" ] || continue
        sed -n '1p' "$stamp" | sed 's/^/    /'
        break
    done
    printf '  %s\n' "$image_line"
    exit 0
fi

tail -20 "$pkg_log"
printf 'headless: %s (log: %s)\n' "$stop_evidence" "$pkg_log" >&2
exit 1
