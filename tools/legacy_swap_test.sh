#!/usr/bin/env bash
# Tests the way back from the Intel (10.11) build: the restore a packaging run
# owes this Mac when it is cancelled between installing dist/legacy and putting
# the shipped bundles back.
#
# The code under test is tools/legacy-swap.sh, the file tools/build-dmg.sh
# sources, and the installer is the real tools/install-plugins.sh, copied the way
# the image carries it. Each case runs a driver in a sandbox HOME, lets it
# install a marked "Intel" bundle over a marked "shipped" one, sends it TERM or
# INT, and requires the shipped AU and VST3 to be back with 143 or 130. One
# control run takes the traps away and requires the same signal to leave the
# Intel build installed, so the assertion is known to be able to fail. One more
# run is not cancelled at all, so the step's own restore is checked too.
#
# One run is killed outright, with SIGKILL, which no trap sees: there the marker
# the arm writes is the only record that the Intel pair is installed, and the two
# readers of it are driven against that state — the image's installer, which a
# person runs, and legacy_swap_recover, which is what the next packaging run does
# before it installs anything. Each has to put the shipped pair back and remove
# the marker.
#
# Nothing here reaches this Mac's plug-ins: HOME is inside the sandbox, and auval
# and killall are stood in for, because the question is what the restore leaves
# on disk rather than whether macOS can load it.
#
# Usage: bash tools/legacy_swap_test.sh        (exit 0 = every check passed)
set -u
# Background jobs get their own process group and default signal dispositions:
# a shell without job control starts them with INT ignored, and a signal ignored
# on entry cannot be trapped, so the INT case could not run.
set -m

root="$(cd "$(dirname "$0")/.." && pwd)"
subject="$root/tools/legacy-swap.sh"
installer_src="$root/tools/install-plugins.sh"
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
    else fail "$1 (no \"$2\" in $3)"; fi
}
absent() { if [ -e "$2" ]; then fail "$1 ($2 is there)"; else ok "$1"; fi }

# ---- the setup this test drives is the packaging's -------------------------

# A test of a shared file proves nothing if the packaging stops using it, so the
# four lines the packaging has to have are checked here: it sources this file,
# puts its workdir in the same exit trap, arms before the Intel build goes on and
# restores after it. The last two are in the 10.11 step, which is where the Intel
# build goes on and comes back off, and the first two are still in build-dmg.sh.
packaging="$root/tools/build-dmg.sh"
contains "the packaging sources the restore setup this test drives" \
         'tools/legacy-swap.sh' "$packaging"
# The trap is `run_cleanup`, which keeps a failed run's logs and then removes the
# workdir: the name alone would pass a cleanup that stopped removing it, and the
# removal alone would pass one no trap calls.
contains "the packaging removes its workdir from the same exit trap" \
         'legacy_swap_traps '\''run_cleanup'\'' failure_status' "$packaging"
contains "and the cleanup that trap names removes it" \
         'rm -rf "$workdir"' "$packaging"
step="$root/tools/legacy-step.sh"
contains "the packaging arms the restore this test interrupts" \
         'legacy_swap_arm "$legacy_installer" dist/plugins' "$step"
contains "the packaging puts the shipped bundles back through it" \
         'legacy_swap_restore \' "$step"
# and what a run killed outright leaves behind is put back by the next one, from
# the same installer and folder it installs with anyway
contains "the packaging puts back what a killed run left, before it installs" \
         'legacy_swap_recover "$register_now" dist/plugins' "$packaging"

marker_of() { # marker_of <box> — the record the arm writes, where it belongs
    printf '%s/Library/Audio/Plug-Ins/.voxatl-legacy-swap\n' "$1/home"
}

au_marker() { # au_marker <box> — what the installed Audio Unit says it is
    "$1/home/Library/Audio/Plug-Ins/Components/VoxAtl.component/Contents/MacOS/VoxAtl" 2>/dev/null
}
vst_marker() { # vst_marker <box> — what the installed VST3 says it is
    "$1/home/Library/Audio/Plug-Ins/VST3/VoxAtl.vst3/Contents/MacOS/VoxAtl" 2>/dev/null
}

# ---- the sandbox -----------------------------------------------------------

fixtures() { # fixtures <dir> <marker>
    local dir="$1" marker="$2" name
    for name in VoxAtl.component VoxAtl.vst3; do
        mkdir -p "$dir/$name/Contents/MacOS"
        # The installer copies, diffs and then verifies what it installed, so a
        # stand-in bundle that is a text file never reaches the swap: it is
        # refused as damaged. These are real (tiny) executables, signed the way
        # the build signs its bundles, and the marker is what one prints.
        printf '#include <stdio.h>\nint main(void) { puts("%s"); return 0; }\n' "$marker" \
            > "$dir/$name/marker.c"
        cc -o "$dir/$name/Contents/MacOS/VoxAtl" "$dir/$name/marker.c" || return 1
        rm -f "$dir/$name/marker.c"
        plutil -create xml1 "$dir/$name/Contents/Info.plist" || return 1
        plutil -insert CFBundleExecutable -string VoxAtl "$dir/$name/Contents/Info.plist" || return 1
        plutil -insert CFBundleIdentifier -string local.voxatl.swap-test \
            "$dir/$name/Contents/Info.plist" || return 1
        plutil -insert CFBundlePackageType -string BNDL "$dir/$name/Contents/Info.plist" || return 1
        codesign --force --deep --sign - "$dir/$name" || return 1
    done
}

# The caller adds the returned directory to $boxes: new_box runs in a command
# substitution, so a write to $boxes here would never reach the parent shell that
# the exit trap cleans up from.
new_box() {
    local box
    box="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-legacy-swap.XXXXXX")"
    mkdir -p "$box/home" "$box/stubs" "$box/installer"

    # The bundles as they sit in the user's folders and in the image.
    fixtures "$box/shipped" shipped
    fixtures "$box/legacy" intel

    # The image's installer is this repository's, byte for byte, so the copy made
    # here is the code a cancelled packaging run would put the bundles back with.
    # It is the only file the image puts at the volume's root, so it stands alone.
    cp "$installer_src" "$box/installer/Install Plug-Ins.command"
    chmod +x "$box/installer/Install Plug-Ins.command"

    # The installer asks the running Mac two questions this test must not ask:
    # whether the Audio Unit validates, and whether the registrar should be
    # restarted. Neither is the restore, and both would reach this Mac's audio.
    cat > "$box/stubs/auval" <<'STUB'
#!/bin/sh
printf 'AU VALIDATION SUCCEEDED\n'
STUB
    cat > "$box/stubs/killall" <<'STUB'
#!/bin/sh
exit 0
STUB
    chmod +x "$box/stubs/auval" "$box/stubs/killall"

    # The packaging run's step, without the Intel build: arm the restore, install
    # the Intel bundles, then wait to be cancelled. SWAP_TRAPS=off is the control.
    # The workdir and the trap that removes it are build-dmg.sh's: its exit trap is
    # `failure_status=$?; legacy_swap_restore || true; run_cleanup`, and a cancelled
    # run that leaves scratch files behind is a leak this test can see. The status
    # is written out here because it is the number the packaging's failure manifest
    # prints, and the restore it runs after answers 0 whatever the run was doing.
    cat > "$box/driver" <<'DRIVER'
#!/usr/bin/env bash
set -u
. "$SWAP_LIB"
mkdir -p "$SWAP_DIR/workdir"
: > "$SWAP_DIR/workdir/keep"
write_status='printf "%s\n" "${SWAP_STATUS:-unset}" > "$SWAP_DIR/status"'
[ "${SWAP_TRAPS:-on}" = on ] && \
    legacy_swap_traps "$write_status; rm -rf \"$SWAP_DIR/workdir\"" SWAP_STATUS
legacy_swap_arm "$SWAP_INSTALLER" "$SWAP_SHIPPED"
"$SWAP_INSTALLER" "$SWAP_LEGACY" </dev/null >"$SWAP_DIR/legacy-install.log" 2>&1 || exit 1
# SWAP_BREAK_INSTALLER stands in for an installer that went away after the swap.
[ "${SWAP_BREAK_INSTALLER:-}" = 1 ] && rm -f "$SWAP_INSTALLER"
: > "$SWAP_DIR/replaced"
while [ ! -e "$SWAP_DIR/go" ]; do sleep 0.05; done
legacy_swap_restore >/dev/null 2>&1
DRIVER
    chmod +x "$box/driver"

    printf '%s\n' "$box"
}

drive() { # drive <box> <TERM|INT|go> <on|off> — returns the driver's exit status
    local box="$1" how="$2" traps="$3" pid rc i
    rm -rf "$box/home/Library" "$box/replaced" "$box/go" "$box/status"
    HOME="$box/home" \
    PATH="$box/stubs:$PATH" \
    SWAP_LIB="$subject" \
    SWAP_TRAPS="$traps" \
    SWAP_INSTALLER="$box/installer/Install Plug-Ins.command" \
    SWAP_SHIPPED="$box/shipped" \
    SWAP_LEGACY="$box/legacy" \
    SWAP_DIR="$box" \
    SWAP_BREAK_INSTALLER="${SWAP_BREAK_INSTALLER:-}" \
    LEGACY_SWAP_LOG="$box/restore.log" \
    bash "$box/driver" >"$box/driver.log" 2>&1 &
    pid=$!
    i=0
    while [ ! -e "$box/replaced" ] && [ "$i" -lt 400 ]; do
        sleep 0.05
        i=$((i + 1))
    done
    if [ ! -e "$box/replaced" ]; then
        printf 'the driver never installed the Intel bundles:\n' >&2
        cat "$box/driver.log" >&2
        kill -9 "$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
        return 99
    fi
    # What the signal is meant to interrupt: the Intel build, already installed,
    # and a workdir the exit trap has yet to remove.
    au_marker "$box" > "$box/installed-before"
    [ -e "$box/workdir/keep" ] && : > "$box/workdir-before"
    # The record of the swap, which has to be there before the pair is: a run
    # killed between the two leaves it and nothing else.
    [ -e "$(marker_of "$box")" ] && : > "$box/marker-before"
    case "$how" in
        go)  : > "$box/go" ;;
        *)   kill -"$how" "$pid" ;;
    esac
    # 2>/dev/null: this shell has job control on, and a job killed by a signal
    # would otherwise print its "Terminated" notice over the results.
    wait "$pid" 2>/dev/null
    rc=$?
    return "$rc"
}

# ---- a cancelled run puts the shipped bundles back -------------------------

cancelled() { # cancelled <signal> <expected exit status>
    local box rc
    box="$(new_box)"
    boxes="$boxes $box"
    drive "$box" "$1" on
    rc=$?
    expect "the Intel AU was installed before the $1" intel "$(cat "$box/installed-before")"
    expect "a run cancelled with $1 exits $2" "$2" "$rc"
    expect "the marker was written before the Intel pair went on" yes \
           "$([ -e "$box/marker-before" ] && echo yes || echo no)"
    expect "the shipped AU is back after $1" shipped "$(au_marker "$box")"
    expect "the shipped VST3 is back after $1" shipped "$(vst_marker "$box")"
    absent "the marker is gone once the shipped pair is back" "$(marker_of "$box")"
    # cleanup: the exit trap removes the run's scratch directory, and the restore
    # is one install pass from the shipped folder rather than a second one.
    # The trap hands the command after the restore the status the shell was leaving
    # with, read before the restore runs. This is the number the packaging's failure
    # manifest prints for the run, so a signal has to arrive as its own code.
    expect "the trap names the status the $1 left with" "$2" \
           "$(cat "$box/status" 2>/dev/null)"
    expect "the run had a workdir before the $1" yes "$([ -e "$box/workdir-before" ] && echo yes)"
    absent "the exit trap removed the run's workdir after $1" "$box/workdir"
    expect "the restore ran as one install pass after $1" 2 \
           "$(grep -c '  installed ' "$box/restore.log" 2>/dev/null || echo 0)"
    contains "the restore installed from the shipped folder after $1" "$box/shipped" "$box/restore.log"
    # The installer's scan is its own, and the run's bounded step has already
    # asked: the restore puts the bytes back, not a second scan.
    contains "the restore leaves the installer's scan out after $1" \
           'auval left to the packaging run' "$box/restore.log"
    if grep -q 'auval: AU VALIDATION SUCCEEDED\|auval: failed' "$box/restore.log"; then
        fail "the restore's installer scanned auval again after $1"
    else
        ok "and nothing in the restore scanned auval after $1"
    fi
    # The log says the installer ran over the shipped folder; this says what it
    # left behind, which is the guarantee the trap exists for.
    for bundle in Components/VoxAtl.component VST3/VoxAtl.vst3; do
        if cmp -s "$box/shipped/${bundle#*/}/Contents/MacOS/VoxAtl" \
                  "$box/home/Library/Audio/Plug-Ins/$bundle/Contents/MacOS/VoxAtl"; then
            ok "the ${bundle#*/} after $1 is the shipped file, byte for byte"
        else
            fail "the ${bundle#*/} after $1 is not the shipped file"
        fi
    done
}

# ---- the step's own restore, and a control that must fail ------------------

uncancelled() {
    local box rc
    box="$(new_box)"
    boxes="$boxes $box"
    drive "$box" go on
    rc=$?
    expect "a run that reaches the restore itself exits 0" 0 "$rc"
    expect "the shipped AU is back after the step's own restore" shipped "$(au_marker "$box")"
    expect "the shipped VST3 is back after the step's own restore" shipped "$(vst_marker "$box")"
    contains "the step's own restore leaves the installer's scan out" \
           'auval left to the packaging run' "$box/restore.log"
}

control() {
    local box rc
    box="$(new_box)"
    boxes="$boxes $box"
    drive "$box" TERM off
    rc=$?
    expect "with no restore armed, TERM is the shell's own 143" 143 "$rc"
    expect "with no restore armed, the Intel AU is still installed" intel "$(au_marker "$box")"
    # This is the state SIGKILL leaves, and the marker has to be in it: without
    # one nothing on the Mac says which pair is installed.
    expect "with no restore armed, the marker is still there to be read" yes \
           "$([ -e "$(marker_of "$box")" ] && echo yes || echo no)"
}

# A restore that cannot run has not restored anything, so it must not disarm and
# leave the Intel build on the Mac with nothing pending.
missing_installer() {
    local box rc
    box="$(new_box)"
    boxes="$boxes $box"
    SWAP_BREAK_INSTALLER=1 drive "$box" go on
    rc=$?
    expect "an armed restore with no installer reports failure" 1 "$rc"
    expect "the Intel AU is still installed when the restore could not run" intel "$(au_marker "$box")"
}

# ---- killed outright: the marker is all there is ---------------------------

killed() {
    local box rc out
    box="$(new_box)"
    boxes="$boxes $box"
    drive "$box" KILL on
    rc=$?
    expect "a run killed with SIGKILL runs no trap, so it exits 137" 137 "$rc"
    expect "the Intel AU is still installed after the kill" intel "$(au_marker "$box")"
    if [ -f "$(marker_of "$box")" ]; then
        ok "the marker survives the kill: the only record of the Intel pair"
    else
        fail "the marker did not survive the kill, so nothing records the swap"
    fi
    contains "and it says when the swap happened" 'installed ' "$(marker_of "$box")"
    contains "and which run it was" 'pid ' "$(marker_of "$box")"
    # The image's installer is the way back a person has, and it is this file.
    out="$(HOME="$box/home" PATH="$box/stubs:$PATH" \
        "$box/installer/Install Plug-Ins.command" "$box/shipped" 2>&1)" || true
    case "$out" in
        *"a packaging run was interrupted while the Intel 10.11 build was installed"*)
            ok "the installer says what interrupted run it is replacing" ;;
        *) fail "the installer says nothing about the interrupted run ($out)" ;;
    esac
    expect "the shipped AU is back after the installer ran" shipped "$(au_marker "$box")"
    expect "the shipped VST3 is back after the installer ran" shipped "$(vst_marker "$box")"
    absent "and the marker is gone, the record answered" "$(marker_of "$box")"
}

# The next packaging run's half of the same: legacy_swap_recover, and nothing else.
recovered() {
    local box rc again out
    box="$(new_box)"
    boxes="$boxes $box"
    drive "$box" KILL on
    cat > "$box/recover" <<'REC'
#!/usr/bin/env bash
set -u
. "$SWAP_LIB"
legacy_swap_recover "$SWAP_INSTALLER" "$SWAP_SHIPPED"
REC
    chmod +x "$box/recover"
    rc=0
    out="$(HOME="$box/home" PATH="$box/stubs:$PATH" SWAP_LIB="$subject" \
        SWAP_INSTALLER="$box/installer/Install Plug-Ins.command" \
        SWAP_SHIPPED="$box/shipped" LEGACY_SWAP_LOG="$box/recover.log" \
        bash "$box/recover" 2>&1)" || rc=$?
    expect "the next run's recovery reports success" 0 "$rc"
    case "$out" in
        *"interrupted while the Intel 10.11 build was installed"*)
            ok "and says which state it found" ;;
        *) fail "the recovery says nothing about what it found ($out)" ;;
    esac
    expect "the shipped AU is back after the next run" shipped "$(au_marker "$box")"
    expect "the shipped VST3 is back after the next run" shipped "$(vst_marker "$box")"
    absent "and the recovery removed the marker" "$(marker_of "$box")"
    # With nothing pending it is a no-op, not an install: a run on a clean Mac
    # must not touch the folders.
    again=0
    HOME="$box/home" PATH="$box/stubs:$PATH" SWAP_LIB="$subject" \
        SWAP_INSTALLER="$box/installer/Install Plug-Ins.command" \
        SWAP_SHIPPED="$box/shipped" LEGACY_SWAP_LOG="$box/recover2.log" \
        bash "$box/recover" >"$box/recover2.out" 2>&1 || again=$?
    expect "a recovery with nothing pending succeeds" 0 "$again"
    absent "and runs no installer for it" "$box/recover2.log"
}

cancelled TERM 143
cancelled INT 130
uncancelled
control
missing_installer
killed
recovered

printf '\nswap  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
