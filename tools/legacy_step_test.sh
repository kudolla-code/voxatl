#!/usr/bin/env bash
# The Intel 10.11 step, driven: what it swaps, what it waits on, what it puts back
# before it stops, and the three ways it reports rather than loads.
#
#     bash tools/legacy_step_test.sh        (exit 0 = every check passed)
#
# tools/legacy-step.sh holds the step, because reaching it on a real tree needs an
# Intel pair from tools/build-legacy.sh, CMake, JUCE and a Mac that can execute
# x86_64. Here `arch`, `auval`, `host_test` and the image's installer are stubs
# that record what they were asked into one ordered file, so the ordering this
# step's safety rests on — the restore armed before the Intel copy goes on, run
# whatever the scan said, before anything may stop — is read from what happened
# rather than from its text.
#
# `arch` is stubbed in the form the step calls it: it drops its flags and execs, so
# `arch -x86_64 auval` and `arch -x86_64 host_test` reach the stubs without Rosetta
# and the process the step bounds is the one it started. Its three answers — runs,
# cannot run, and no answer at all — are chosen per case.
#
# It needs bash and about five seconds: no bundle, no image, and nothing installed.

set -u

root="$(cd "$(dirname "$0")/.." && pwd)"

checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
expect() { # expect <what> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"
    else fail "$1 (expected '$2', got '$3')"; fi
}
has() { # has <what> <text> <line it must hold>
    if printf '%s\n' "$2" | grep -Fq -- "$3"; then ok "$1"
    else fail "$1 (no '$3' in: $(printf '%s' "$2" | tr '\n' '|'))"; fi
}
has_not() { # has_not <what> <text> <line it must not hold>
    if printf '%s\n' "$2" | grep -Fq -- "$3"; then
        fail "$1 (found '$3' in: $(printf '%s' "$2" | tr '\n' '|'))"
    else ok "$1"; fi
}

# The ceilings the cases set. Three seconds, not one: on a machine that is also
# building, `sh` startup for the stub can outlast a one-second ceiling, and the
# case would then be watching a killed interpreter rather than a stopped scan.
ceiling=3

work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-legacy-step.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# ---- the driver -----------------------------------------------------------
# Everything the step reads from the run, and the run's own printers and traps,
# stood in for. What is asserted is the step's behaviour, not the run's wording.
cat > "$work/run.sh" <<'RUN'
set -u
root="$1"; tree="$2"
. "$root/tools/auval-ceiling.sh"
. "$root/tools/legacy-step.sh"
checks="${CHECKS:-1}"
install="${INSTALL:-here}"
host_test="$tree/bin/host_test"
host_ceiling="${VOXATL_HOST_CEILING:-600}"
au_installed="$tree/home/Library/Audio/Plug-Ins/Components/VoxAtl.component"
workdir="$tree/work"
legacy_archs=x86_64
legacy_min=10.13
legacy_version=0.9.0
legacy_built=2026-01-01
step()    { printf 'STEP %s\n' "$*"; }
say()     { printf '%s\n' "$*"; }
note()    { printf 'NOTE %s\n' "$*"; }
skip_note() { printf 'SKIP %s: %s\n' "$1" "$2"; }
die()     { printf 'error: %s\n' "$*" >&2; exit 1; }
require_headless_start() { :; }
legacy_swap_arm()     { printf 'arm\n' >> "$CALLS"; }
legacy_swap_restore() { printf 'restore\n' >> "$CALLS"; }
legacy_stage
RUN

# make_tree <name> [legacy 0|1]: a tree shaped like the run's cwd at this point
make_tree() {
    local dir="$work/$1"
    rm -rf "$dir"
    mkdir -p "$dir/bin" "$dir/work" "$dir/dist/stage/Plug-Ins-10.11" \
             "$dir/home/Library/Audio/Plug-Ins/Components/VoxAtl.component"
    cp "$work/run.sh" "$dir/"
    if [ "${2:-1}" = 1 ]; then
        mkdir -p "$dir/dist/legacy/VoxAtl.component/Contents/MacOS" "$dir/dist/legacy/VoxAtl.vst3"
        printf 'intel\n' > "$dir/dist/legacy/VoxAtl.component/Contents/MacOS/VoxAtl"
    fi
    # the image's installer, which records the skip it was handed and the folder
    cat > "$dir/dist/stage/Install Plug-Ins.command" <<'STUB'
#!/bin/sh
printf 'install:%s:%s\n' "${VOXATL_SKIP_AUVAL:-unset}" "$1" >> "$CALLS"
[ "${INSTALL_FAIL:-0}" = 1 ] && { printf 'the installer refused\n'; exit 1; }
exit 0
STUB
    # host_test, as the run calls it through arch: the installed copy and the VST3
    cat > "$dir/bin/host_test" <<'STUB'
#!/bin/sh
printf 'host\n' >> "$CALLS"
[ "${HOST_FAIL:-0}" = 1 ] && { printf 'host_test: the copy did not load\n'; exit 1; }
printf 'host_test: the installed 10.11 build loaded\n'
STUB
    # arch: drop the flags, then run what follows — or answer the probe for it
    cat > "$dir/bin/arch" <<'STUB'
#!/bin/sh
first=""
for arg in "$@"; do case "$arg" in -*) ;; *) first="$arg"; break ;; esac; done
case "$first:${INTEL_MODE:-runs}" in
    /usr/bin/true:hang)   exec sleep 60 ;;
    /usr/bin/true:refuse) exit 1 ;;
    /usr/bin/true:runs)   exit 0 ;;
esac
while [ "${1#-}" != "$1" ]; do shift; done
exec "$@"
STUB
    chmod +x "$dir/dist/stage/Install Plug-Ins.command" "$dir/bin/host_test" "$dir/bin/arch"
    printf '%s\n' "$dir"
}

ok_auval() { # ok_auval <dir>: a scan that validates
    cat > "$1/bin/auval" <<'STUB'
#!/bin/sh
printf 'auval\n' >> "$CALLS"
printf 'AU VALIDATION SUCCEEDED\n'
STUB
    chmod +x "$1/bin/auval"
}
refuse_auval() { # refuse_auval <dir>: a scan that answers and does not validate
    cat > "$1/bin/auval" <<'STUB'
#!/bin/sh
printf 'auval\n' >> "$CALLS"
printf 'FATAL ERROR: did not find the component\n'
exit 0
STUB
    chmod +x "$1/bin/auval"
}
hang_auval() { # hang_auval <dir>: a scan that never answers, and its pid
    cat > "$1/bin/auval" <<'STUB'
#!/bin/sh
printf '%s\n' "$$" > "$AUVAL_PID"
printf 'auval\n' >> "$CALLS"
exec sleep 60
STUB
    chmod +x "$1/bin/auval"
}

case_rc=0
case_wait=0
run_case() { # run_case <dir> [VAR=value...]
    local dir="$1"
    shift
    case_rc=0
    : > "$dir/calls"
    rm -f /tmp/voxatl-legacy-host_test.log /tmp/voxatl-legacy-install.log
    local started=$SECONDS
    ( cd "$dir" && env "$@" CALLS="$dir/calls" HOME="$dir/home" TMPDIR="$dir" \
        PATH="$dir/bin:$PATH" bash "$dir/run.sh" "$root" "$dir" ) > "$dir/out" 2>&1 \
        || case_rc=$?
    case_wait=$((SECONDS - started))
}
calls_of() { tr '\n' ' ' < "$1/calls" | sed 's/ $//'; }

# ---- a build that loads ---------------------------------------------------
ok_tree="$(make_tree ok)"
ok_auval "$ok_tree"
run_case "$ok_tree"
expect "a 10.11 build that loads leaves the step at 0" 0 "$case_rc"
expect "the swap is armed, the installer told not to scan, both waits run, and the restore comes last" \
    "arm install:1:dist/legacy auval host restore" "$(calls_of "$ok_tree")"
has "the scan is reported as it answered" "$(cat "$ok_tree/out")" \
    "auval on the 10.11 build: AU VALIDATION SUCCEEDED"
has "and the load is reported in host_test's own words" "$(cat "$ok_tree/out")" \
    "the 10.11 build loaded: host_test: the installed 10.11 build loaded"
has "and the pair is described with what dist/legacy says it is" "$(cat "$ok_tree/out")" \
    "staged Plug-Ins-10.11 (x86_64, macOS 10.13+, version 0.9.0, built 2026-01-01)"
has "and the record is given both bundles' floor and the pair's build" "$(cat "$ok_tree/out")" \
    "NOTE plug-ins 10.11 macOS 10.13+, x86_64, both bundles"
if [ -d "$ok_tree/dist/stage/Plug-Ins-10.11" ]; then
    ok "the payload folder is still there for the image"
else
    fail "the step removed Plug-Ins-10.11 after staging it"
fi

# ---- a scan that never answers -------------------------------------------
# The ceiling stops the scan, the shipped plug-ins are put back, and only then may
# the step stop: that order is the whole reason the restore is armed first.
slow_tree="$(make_tree slow)"
hang_auval "$slow_tree"
run_case "$slow_tree" VOXATL_AUVAL_CEILING="$ceiling" AUVAL_PID="$slow_tree/auval.pid"
expect "a stalled 10.11 auval stops the step" 1 "$case_rc"
has "and the error names the ceiling and the command it waited on" "$(cat "$slow_tree/out")" \
    "error: auval on the 10.11 build was still running after ${ceiling}s"
# The scan's log is in the work directory the run's trap deletes, so the sentence
# has to name it: the cleanup copies it out, and a reader is told what to ask for.
has "and it names the scan's log, which the run copies out" "$(cat "$slow_tree/out")" \
    "legacy-auval.log"
case "$(calls_of "$slow_tree")" in
    *restore*) ok "and the shipped plug-ins are put back before it dies" ;;
    *) fail "the restore did not run after the stall: $(calls_of "$slow_tree")" ;;
esac
slow_pid="$(cat "$slow_tree/auval.pid" 2>/dev/null || true)"
if [ -z "$slow_pid" ]; then
    fail "the auval stub never ran, so there was nothing for the ceiling to stop"
elif kill -0 "$slow_pid" 2>/dev/null; then
    fail "the auval it started outlived the ceiling (pid $slow_pid)"
else
    ok "and the auval it started is gone"
fi
if [ "$case_wait" -lt 45 ]; then
    ok "and it stopped the scan rather than waiting the stub out (${case_wait}s for a 60s stub)"
else
    fail "the ceiling did not stop the scan (${case_wait}s for a 60s stub)"
fi

# ---- a host test that never answers --------------------------------------
host_tree="$(make_tree hosts)"
ok_auval "$host_tree"
# the host_test stub above answers at once, so this case uses a hanging one
cat > "$host_tree/bin/host_test" <<'STUB'
#!/bin/sh
printf 'host\n' >> "$CALLS"
exec sleep 60
STUB
chmod +x "$host_tree/bin/host_test"
run_case "$host_tree" VOXATL_HOST_CEILING="$ceiling"
expect "a host test still running at its ceiling stops the step" 1 "$case_rc"
has "and the error names that ceiling too" "$(cat "$host_tree/out")" \
    "the host test on the 10.11 build was still running after ${ceiling}s"
case "$(calls_of "$host_tree")" in
    *restore*) ok "and the plug-ins are put back before this stop as well" ;;
    *) fail "no restore after the host test stalled: $(calls_of "$host_tree")" ;;
esac
if [ "$case_wait" -lt 45 ]; then
    ok "and the host test was stopped, not waited out (${case_wait}s for a 60s stub)"
else
    fail "the host ceiling did not stop the host test (${case_wait}s for a 60s stub)"
fi

# ---- this Mac cannot execute the pair ------------------------------------
probe_tree="$(make_tree probe)"
ok_auval "$probe_tree"
run_case "$probe_tree" INTEL_MODE=hang VOXATL_INTEL_PROBE_CEILING="$ceiling"
expect "a probe that never answers is a skip, not a stop" 0 "$case_rc"
has "and says how long it waited and what it was waiting on" "$(cat "$probe_tree/out")" \
    "did not answer whether it can run the Intel build in ${ceiling}s"
has "and names the probe's own log, which it wrote to" "$(cat "$probe_tree/out")" \
    "probe log: $probe_tree/work/intel-probe.log"
expect "and nothing was installed or restaged for it" "" "$(calls_of "$probe_tree")"
if [ ! -d "$probe_tree/dist/stage/Plug-Ins-10.11" ]; then
    ok "and the payload folder comes back out of the stage"
else
    fail "the payload folder stayed in the stage after a probe that could not answer"
fi
if [ "$case_wait" -lt 45 ]; then
    ok "and the probe was bounded, not waited out (${case_wait}s for a 60s stub)"
else
    fail "the probe ceiling did not stop the probe (${case_wait}s for a 60s stub)"
fi

refuse_tree="$(make_tree refuse)"
ok_auval "$refuse_tree"
run_case "$refuse_tree" INTEL_MODE=refuse
expect "an Intel build this Mac cannot run is a skip" 0 "$case_rc"
has "and names the reason the probe found" "$(cat "$refuse_tree/out")" \
    "cannot execute the x86_64 build and has no Rosetta"
expect "and nothing is installed for it" "" "$(calls_of "$refuse_tree")"
if [ ! -d "$refuse_tree/dist/stage/Plug-Ins-10.11" ]; then
    ok "and the pair is dropped from the stage"
else
    fail "the pair was left in the stage for a build that cannot run here"
fi

# ---- a run that cannot load an installed AU ------------------------------
noload_tree="$(make_tree noload)"
ok_auval "$noload_tree"
run_case "$noload_tree" CHECKS=0
expect "a run with no installed AU skips the pair rather than testing it" 0 "$case_rc"
has "and says which of its own limits did it" "$(cat "$noload_tree/out")" \
    "this run could not load an installed Audio Unit"
expect "and installs nothing" "" "$(calls_of "$noload_tree")"

# ---- no Intel build at all ----------------------------------------------
none_tree="$(make_tree none 0)"
ok_auval "$none_tree"
run_case "$none_tree"
expect "an image with no Intel build is a skip, not a failure" 0 "$case_rc"
has "and says so in its own words" "$(cat "$none_tree/out")" \
    "no Plug-Ins-10.11: no Intel build staged from dist/legacy"
has "and records it as a skip, so the summary cannot read as a pass" "$(cat "$none_tree/out")" \
    "SKIP 10.11 build: no Intel build staged from dist/legacy"
expect "and touches no installer" "" "$(calls_of "$none_tree")"

# ---- an installer that refuses ------------------------------------------
install_tree="$(make_tree installfail)"
ok_auval "$install_tree"
run_case "$install_tree" INSTALL_FAIL=1
expect "an installer that refuses stops the step" 1 "$case_rc"
case "$(calls_of "$install_tree")" in
    *restore*) ok "and the restore still runs before the stop" ;;
    *) fail "no restore after the installer refused: $(calls_of "$install_tree")" ;;
esac
has "and the error names all three logs a reader needs, one of them in the work directory" \
    "$(cat "$install_tree/out")" \
    "logs: $install_tree/work/legacy-auval.log, /tmp/voxatl-legacy-host_test.log, /tmp/voxatl-legacy-install.log, all copied out if this run fails"
expect "and the scan never ran on a copy that was not installed" 0 \
    "$(grep -c '^auval$' "$install_tree/calls" || true)"

# ---- a scan that answers and does not validate --------------------------
refused_scan="$(make_tree scanrefused)"
refuse_auval "$refused_scan"
run_case "$refused_scan"
expect "a scan that refuses stops the step" 1 "$case_rc"
has "and prints the report's own last lines" "$(cat "$refused_scan/out")" \
    "FATAL ERROR: did not find the component"
case "$(calls_of "$refused_scan")" in
    *restore*) ok "and the plug-ins are put back before the stop" ;;
    *) fail "no restore after a scan that refused: $(calls_of "$refused_scan")" ;;
esac

printf '\nlegacy step  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
