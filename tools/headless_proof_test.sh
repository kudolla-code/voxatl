#!/usr/bin/env bash
# Tests for tools/headless_proof.sh: what it records, what it calls a change, and
# what it writes for the way back.
#
# Everything the proof script touches outside the repository is stood in for
# here — /etc/ssh, launchctl, netstat, the owner of /dev/console and build-dmg.sh
# — so a regression in the recording or the restore fails this test instead of
# needing a person to stub those by hand. Each case gets a fresh copy of the
# script inside its own directory, and the three recorded paths are pointed at it
# with HEADLESS_SSH_DIR, HEADLESS_LAUNCHD_DB and HEADLESS_STATE_ROOT.
#
# Usage: bash tools/headless_proof_test.sh        (exit 0 = every check passed)
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
subject="$root/tools/headless_proof.sh"
checks=0
failures=0
boxes=""

cleanup() { [ -n "$boxes" ] && rm -rf $boxes; }
trap cleanup EXIT

ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
expect() { # expect <what> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}
contains() { # contains <what> <needle> <file>
    if grep -qF -- "$2" "$3" 2>/dev/null; then ok "$1"
    else failures=$((failures + 1)); printf 'FAIL  %s (no "%s" in %s)\n' "$1" "$2" "$3"; fi
}
lacks() { # lacks <what> <needle> <file>
    if grep -qF -- "$2" "$3" 2>/dev/null
    then failures=$((failures + 1)); printf 'FAIL  %s ("%s" is in %s)\n' "$1" "$2" "$3"
    else ok "$1"; fi
}
exists() { if [ -e "$2" ]; then ok "$1"; else fail "$1 ($2 is not there)"; fi }
absent() { if [ -e "$2" ]; then fail "$1 ($2 is there)"; else ok "$1"; fi }

# ---- the sandbox -----------------------------------------------------------

new_box() {
    local box
    box="$(mktemp -d "${TMPDIR:-/tmp}/headless-proof-test.XXXXXX")"
    boxes="$boxes $box"
    mkdir -p "$box/tools" "$box/ssh" "$box/launchd" "$box/chrome" "$box/state" "$box/home"
    cp "$subject" "$box/tools/headless_proof.sh"

    # Stands in for the packaging run. It records the call, and when asked it
    # changes the machine exactly as a run that turned Remote Login on would.
    cat > "$box/tools/build-dmg.sh" <<'STUB'
#!/usr/bin/env bash
printf 'packaging %s\n' "$*" >> "$STUB_DIR/packaging.log"
if [ -n "${STUB_PACKAGING_SAYS:-}" ]; then printf '%b\n' "$STUB_PACKAGING_SAYS"
elif [ "${STUB_PACKAGING_STATUS:-0}" = 0 ]; then printf 'dist/VoxAtl.dmg  4.0M  sha256 deadbeef\n'
fi
case "${STUB_MUTATE:-}" in
    ssh-add)  : > "$STUB_DIR/ssh/authorized_keys" ;;
    ssh-edit) printf 'PermitRootLogin yes\n' >> "$STUB_DIR/ssh/sshd_config" ;;
    ssh-rm)   rm -f "$STUB_DIR/ssh/ssh_host_rsa_key" ;;
    launchd)  printf '"com.openssh.sshd" => enabled\n' > "$STUB_DIR/launchd/system.txt" ;;
    ports)    printf 'tcp4       0      0  *.445                  *.*                    LISTEN\n' >> "$STUB_DIR/netstat.after" ;;
    plist)    printf 'x' >> "$STUB_DIR/launchd/disabled.plist" ;;
esac
exit "${STUB_PACKAGING_STATUS:-0}"
STUB

    # The console's owner is the one thing a test cannot change, so it is read
    # through here; everything else goes to the real stat.
    cat > "$box/chrome/stat" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = -f ] && [ "${2:-}" = %Su ] && [ "${3:-}" = /dev/console ]; then
    printf '%s\n' "${STUB_CONSOLE_OWNER:-loginwindow}"
    exit 0
fi
exec /usr/bin/stat "$@"
STUB

    # launchd's own view, from a fixture per domain ("user/501" -> user-501.txt).
    cat > "$box/chrome/launchctl" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = print-disabled ] || exit 1
f="$STUB_DIR/launchd/$(printf '%s' "${2:-}" | tr '/' '-').txt"
[ -f "$f" ] && cat "$f"
exit 0
STUB

    cat > "$box/chrome/netstat" <<'STUB'
#!/usr/bin/env bash
[ -f "$STUB_DIR/netstat.after" ] || cp "$STUB_DIR/netstat.txt" "$STUB_DIR/netstat.after" 2>/dev/null
cat "$STUB_DIR/netstat.after" 2>/dev/null
exit 0
STUB

    chmod +x "$box/chrome/stat" "$box/chrome/launchctl" "$box/chrome/netstat" "$box/tools/build-dmg.sh"
    reset_machine "$box"
    printf '%s\n' "$box"
}

# The machine as a run finds it: one sshd override, one plist, sshd_config and a
# host key, sshd and SMB listening.
reset_machine() {
    local box="$1"
    printf '"com.openssh.sshd" => disabled\n' > "$box/launchd/system.txt"
    : > "$box/launchd/user-501.txt"
    printf 'ssh-ed25519 AAAA test\n' > "$box/ssh/sshd_config"
    chmod 600 "$box/ssh/sshd_config"
    printf 'PRIVATE KEY\n' > "$box/ssh/ssh_host_rsa_key"
    chmod 640 "$box/ssh/ssh_host_rsa_key"
    printf 'plist' > "$box/launchd/disabled.plist"
    cat > "$box/netstat.txt" <<'NET'
tcp4       0      0  127.0.0.1.22           *.*                    LISTEN
tcp6       0      0  *.22                   *.*                    LISTEN
NET
    rm -f "$box/netstat.after"
}

proof() { # proof <box> [args…]
    local box="$1"; shift
    PATH="$box/chrome:$PATH" \
    HEADLESS_SSH_DIR="$box/ssh" \
    HEADLESS_LAUNCHD_DB="$box/launchd/*.plist" \
    HEADLESS_STATE_ROOT="$box/state" \
    STUB_DIR="$box" \
    STUB_MUTATE="${STUB_MUTATE:-}" \
    STUB_PACKAGING_STATUS="${STUB_PACKAGING_STATUS:-0}" \
    STUB_PACKAGING_SAYS="${STUB_PACKAGING_SAYS:-}" \
    STUB_CONSOLE_OWNER="${STUB_CONSOLE_OWNER:-loginwindow}" \
    bash "$box/tools/headless_proof.sh" "$@"
}

run_dir_of() { cat "$1/state/last" 2>/dev/null; }

# The run the script records when HEADLESS_STATE_ROOT is not set: under HOME, in
# the Application Support directory rather than /tmp.
durable_root() { printf '%s' "$1/home/Library/Application Support/VoxAtl/headless-proof"; }
proof_home() { # proof_home <box> [args…] — no state override, so HOME decides
    local box="$1"; shift
    HOME="$box/home" \
    PATH="$box/chrome:$PATH" \
    HEADLESS_SSH_DIR="$box/ssh" \
    HEADLESS_LAUNCHD_DB="$box/launchd/*.plist" \
    STUB_DIR="$box" \
    STUB_MUTATE="${STUB_MUTATE:-}" \
    STUB_PACKAGING_STATUS="${STUB_PACKAGING_STATUS:-0}" \
    STUB_PACKAGING_SAYS="${STUB_PACKAGING_SAYS:-}" \
    STUB_CONSOLE_OWNER="${STUB_CONSOLE_OWNER:-loginwindow}" \
    bash "$box/tools/headless_proof.sh" "$@"
}

# ---- a run that leaves the machine alone -----------------------------------

clean() {
    local box rc run
    box="$(new_box)"
    STUB_MUTATE= proof "$box" > "$box/out" 2>&1; rc=$?
    expect "a clean run exits 0" 0 "$rc"
    contains "it says the proof held" "the proof held" "$box/out"
    run="$(run_dir_of "$box")"
    exists "the baseline is kept" "$run/before/ssh.txt"
    exists "the second snapshot is kept" "$run/after/ssh.txt"
    absent "no restore is written when nothing changed" "$run/restore.sh"
    contains "the ssh recording names the config" "$box/ssh/sshd_config" "$run/before/ssh.txt"
    exists "a readable ssh file is copied for the way back" \
        "$run/before/files/$(printf '%s' "$box/ssh/sshd_config" | tr '/' '_')"
    contains "the launchd override is recorded" "com.openssh.sshd disabled" "$run/before/launchd.txt"
    contains "the listening port is recorded" "*.22" "$run/before/ports.txt"
    expect "packaging was called once" 1 "$(wc -l < "$box/packaging.log" | tr -d ' ')"
}

# ---- runs that change the machine ------------------------------------------

created() {
    local box rc run
    box="$(new_box)"
    STUB_MUTATE=ssh-add proof "$box" > "$box/out" 2>&1; rc=$?
    expect "a run that creates a file is not a pass" 4 "$rc"
    contains "the diff names the section" "changed: ssh" "$box/out"
    contains "the diff names the file" "added" "$box/out"
    run="$(run_dir_of "$box")"
    contains "the way back deletes it" "rm -f \"$box/ssh/authorized_keys\"" "$run/restore.sh"
}

edited() {
    local box rc run
    box="$(new_box)"
    STUB_MUTATE=ssh-edit proof "$box" > "$box/out" 2>&1; rc=$?
    expect "a run that edits a file is not a pass" 4 "$rc"
    contains "the diff calls it changed" "changed" "$box/out"
    run="$(run_dir_of "$box")"
    contains "the way back reinstalls it with its mode and owner" "install -m 600" "$run/restore.sh"
    contains "the way back uses the copy, not the file" "/files/" "$run/restore.sh"
}

removed_unreadable() {
    local box rc run
    box="$(new_box)"
    chmod 000 "$box/ssh/ssh_host_rsa_key"
    STUB_MUTATE=ssh-rm proof "$box" > "$box/out" 2>&1; rc=$?
    expect "a run that deletes a file is not a pass" 4 "$rc"
    run="$(run_dir_of "$box")"
    contains "an unreadable file is recorded as opaque" "opaque" "$run/before/ssh.txt"
    contains "the way back says it cannot be copied" "cannot restore" "$run/restore.sh"
}

launchd_flip() {
    local box rc run
    box="$(new_box)"
    STUB_MUTATE=launchd proof "$box" > "$box/out" 2>&1; rc=$?
    expect "a launchd override moving is not a pass" 4 "$rc"
    contains "the diff names the section" "changed: launchd" "$box/out"
    run="$(run_dir_of "$box")"
    contains "the way back restores the override" \
        "launchctl disable \"system/com.openssh.sshd\"" "$run/restore.sh"
}

port_appears() {
    local box rc run
    box="$(new_box)"
    STUB_MUTATE=ports proof "$box" > "$box/out" 2>&1; rc=$?
    expect "a port that appears is not a pass" 4 "$rc"
    contains "the diff names the section" "changed: ports" "$box/out"
    run="$(run_dir_of "$box")"
    contains "the way back names the owner lookup" "iTCP:445" "$run/restore.sh"
}

plist_churn() {
    local box rc run
    box="$(new_box)"
    STUB_MUTATE=plist proof "$box" > "$box/out" 2>&1; rc=$?
    expect "launchd's database file changing is not a pass" 4 "$rc"
    run="$(run_dir_of "$box")"
    lacks "the way back never offers to copy launchd's file back" "launchd database file" "$run/restore.sh"
    contains "the header says which way back is used" "launchctl lines are the way back" "$run/restore.sh"
}

# ---- the shapes a quiet machine can take -----------------------------------

quiet_machine() {
    local box rc run
    box="$(new_box)"
    : > "$box/launchd/system.txt"
    : > "$box/netstat.txt"
    STUB_MUTATE= proof "$box" > "$box/out" 2>&1; rc=$?
    expect "a machine with no overrides and no listeners still passes" 0 "$rc"
    run="$(run_dir_of "$box")"
    contains "a domain with nothing overridden gets a marker" "system none none" "$run/before/launchd.txt"
    expect "no listening ports reads as none" "none" "$(cat "$run/before/ports.txt")"
}

# ---- the refusals ----------------------------------------------------------

console_login() {
    local box rc
    box="$(new_box)"
    STUB_MUTATE= STUB_CONSOLE_OWNER=pawn proof "$box" > "$box/out" 2>&1; rc=$?
    expect "a console login refuses to start" 2 "$rc"
    contains "the refusal says why" "refusing to start" "$box/out"
    absent "a refused start records no run" "$box/state/last"
}

unwritable_state() {
    local box rc
    box="$(new_box)"
    rm -rf "$box/state"; : > "$box/state"
    STUB_MUTATE= proof "$box" > "$box/out" 2>&1; rc=$?
    expect "a state root it cannot write refuses to start" 2 "$rc"
    contains "the refusal names the directory" "cannot write" "$box/out"
}

gate_failure() {
    local box rc
    box="$(new_box)"
    STUB_MUTATE= STUB_PACKAGING_STATUS=1 proof "$box" > "$box/out" 2>&1; rc=$?
    expect "an ordinary gate failure exits 1" 1 "$rc"
    contains "it says where packaging stopped" "packaging stopped somewhere" "$box/out"
    exists "the machine is still diffed after a failed gate" "$(run_dir_of "$box")/after/ssh.txt"
}

# ---- nothing a packaging log says is excused -------------------------------
# The proof used to exempt one stop: the parameter-ranges gate on a machine with no
# Audio Component registrar. That gate reads the VST3 now, so nothing is excused —
# and the shapes an exemption would be widened to cover are exactly these. Each is
# a packaging run that failed and printed a log arguing it should not count.
not_excused() { # not_excused <what> <what the log says>
    local box rc
    box="$(new_box)"
    STUB_MUTATE= STUB_PACKAGING_STATUS=1 STUB_PACKAGING_SAYS="$2" \
        proof "$box" > "$box/out" 2>&1; rc=$?
    expect "no exemption for $1" 1 "$rc"
    lacks "and $1 is not reported as a pass" "the proof held" "$box/out"
}

exemption_cases() {
    not_excused "a registrar that cannot answer" \
        'MISSING  no plugin type for aufx Vx01 VxAt: the Audio Component registrar could not answer'
    not_excused "a bundle built from other sources" \
        "STALE  dist/plugins/VoxAtl.component does not carry this tree's editor hash"
    not_excused "a bundle that is not there" \
        'MISSING  dist/plugins/VoxAtl.vst3 is not there'
    not_excused "a VST3 that will not load" \
        'error: host_test refused the bundles: no plugin type in the VST3, which needs no registrar'
}

# The other end of the same question: a run that exits 0 is not evidence that it
# wrote anything. The line naming the image is the artefact, and the pass is not
# announced without it.
no_image() {
    local box rc
    box="$(new_box)"
    STUB_MUTATE= STUB_PACKAGING_STATUS=0 STUB_PACKAGING_SAYS='== packaging finished' \
        proof "$box" > "$box/out" 2>&1; rc=$?
    expect "a run that names no image is not a pass" 1 "$rc"
    lacks "and it does not claim the image was written" "the proof held" "$box/out"
    contains "it says what was missing" "names no image" "$box/out"
}

# The log's own error is the report of a failed run, not this script's guess.
reported_gate() {
    local box rc
    box="$(new_box)"
    STUB_MUTATE= STUB_PACKAGING_STATUS=1 \
    STUB_PACKAGING_SAYS='== running the DSP chain test\nerror: the DSP chain test failed' \
        proof "$box" > "$box/out" 2>&1; rc=$?
    expect "a failed gate exits 1 whatever step it was" 1 "$rc"
    contains "the report names the step" "running the DSP chain test" "$box/out"
    contains "and quotes its error" "the DSP chain test failed" "$box/out"
}

# ---- where the restore's copies live ---------------------------------------

durable_home() {
    local box rc run
    box="$(new_box)"
    STUB_MUTATE=ssh-add proof_home "$box" > "$box/out" 2>&1; rc=$?
    expect "a run with no state override still fails on a change" 4 "$rc"
    run="$(cat "$(durable_root "$box")/last" 2>/dev/null)"
    exists "the run is recorded under HOME, not /tmp" "$run/before/ssh.txt"
    contains "the copies the restore needs are kept there" "$(durable_root "$box")/" "$run/restore.sh"
    lacks "the restore does not point at the sandbox state" "$box/state" "$run/restore.sh"
}

pruning() {
    local box rc run kept i
    box="$(new_box)"
    for i in $(seq -w 1 12); do
        mkdir -p "$box/state/2020$i-000000/before"
        touch -t "20200101""00$i" "$box/state/2020$i-000000" 2>/dev/null
    done
    STUB_MUTATE= proof "$box" > "$box/out" 2>&1; rc=$?
    expect "a run still passes with old runs on disk" 0 "$rc"
    run="$(run_dir_of "$box")"
    exists "the new run survives pruning" "$run/before/ssh.txt"
    kept="$(ls -1d "$box/state"/*/ 2>/dev/null | wc -l | tr -d ' ')"
    expect "old runs are pruned back to ten" 10 "$kept"
}

# ---- --restore -------------------------------------------------------------

restore_path() {
    local box rc
    box="$(new_box)"
    STUB_MUTATE= proof "$box" --restore > "$box/out" 2>&1; rc=$?
    expect "--restore with no recorded run refuses" 2 "$rc"
    contains "and says so" "no recorded run" "$box/out"

    STUB_MUTATE= proof "$box" > /dev/null 2>&1
    STUB_MUTATE= proof "$box" --restore > "$box/out" 2>&1; rc=$?
    expect "--restore after a clean run exits 0" 0 "$rc"
    contains "and reports nothing to put back" "changed nothing" "$box/out"

    STUB_MUTATE=ssh-add proof "$box" > /dev/null 2>&1
    STUB_MUTATE= proof "$box" --restore > "$box/out" 2>&1; rc=$?
    expect "--restore after a changing run exits 0" 0 "$rc"
    contains "and prints the commands" "Read these lines" "$box/out"
    contains "including the delete" "rm -f" "$box/out"
}

# ---- run them --------------------------------------------------------------

clean
created
edited
removed_unreadable
launchd_flip
port_appears
plist_churn
quiet_machine
durable_home
pruning
console_login
unwritable_state
gate_failure
exemption_cases
no_image
reported_gate
restore_path

printf '\n%s checks, %s failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
