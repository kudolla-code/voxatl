#!/bin/bash
# The 10.11 step's blocks, driven — the probe, the two scans and the installer
# call that skips the installer's own — on a checkout with no bundles built.
#
#   bash tools/legacy_block_test.sh        (exit 0 = every check passed)
#
# tools/packaging_gates_test.sh needs native/build: it makes images out of the
# bundles it finds there, which is why it runs in the packaging job. Nothing here
# needs one. These are the parts of tools/legacy-step.sh that decide whether this
# Mac can run the Intel build at all and what it then runs on it, and every one is
# a file to read or a command to drive with a stub, so they live here, where a bare
# checkout runs them with the rest of the wiring job. tools/legacy_step_test.sh is
# the other half and a heavier one: it drives the whole staging path against stub
# bundles, end to end.
set -u

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root" || exit 2

checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }

work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-legacy-block.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# ---- the two scans the step runs, under the run's ceilings -----------------

# The Intel auval has to be the poll's, under the auval ceiling — not the command
# substitution it used to be. Its own line is the one the poll runs, so the line
# before the launch is where that shows; the ceiling's name in the sentence a stall
# prints is a second occurrence and says nothing about the call.
if grep -Fq 'legacy_auval="$(arch -x86_64 auval' tools/legacy-step.sh \
    || ! grep -B1 -F 'arch -x86_64 auval -v aufx Vx01 VxAt' tools/legacy-step.sh \
        | grep -Fq 'run_within_ceiling "$AUVAL_CEILING"'; then
    fail "the Intel auval is not the poll's, so nothing bounds it"
else
    ok "the Intel auval is the poll's, under the auval ceiling"
fi

# The Intel host test the same way, under the ceiling the run hands the step. Its
# launch and the poll are one statement split over two lines, so neither can move
# without the other.
if ! grep -B1 -F 'arch -x86_64 "$host_test" "$au_installed" "$legacy_vst"' \
        tools/legacy-step.sh \
        | grep -Fq 'run_within_ceiling "$host_ceiling" /tmp/voxatl-legacy-host_test.log'; then
    fail "the Intel host test is not the poll's, so nothing bounds it"
else
    ok "the Intel host test is the poll's, under the run's host ceiling"
fi

# ---- the installer call the step makes -------------------------------------

# Both scans above are of a cold list, and the installer restarts the registrar
# before either: running its own scan as well would be two scans and two verdicts
# in one log, so the call it is handed has to say VOXATL_SKIP_AUVAL=1. The variable
# may sit on the call's line or the one before it, since the call wraps.
if awk -v call='"$legacy_installer" dist/legacy' '
    FNR == 1 { prev = "" }
    {
        if (index($0, call) &&
            (index($0, "VOXATL_SKIP_AUVAL=1") || index(prev, "VOXATL_SKIP_AUVAL=1")))
            found = 1
        prev = $0
    }
    END { exit !found }' tools/legacy-step.sh; then
    ok "the Intel pair is installed with the installer's own scan stood down"
else
    fail "nothing hands the Intel installer call a VOXATL_SKIP_AUVAL=1"
fi

# ---- the probe, executed ---------------------------------------------------

# A grep can say the wait is bounded, not that the bound stops a hanging arch or
# that a Mac which refuses is told apart from one that only asked. The probe and
# its default are extracted, auval's poll is sourced, and a stub `arch` gives the
# three answers macOS can give.
probe_tree="$work/intel-probe"
mkdir -p "$probe_tree/bin" "$probe_tree/work"
awk '/^legacy_probe=""$/ {on=1} on {print} on && /^}$/ {exit}' \
    tools/legacy-step.sh > "$probe_tree/probe-block.sh"
if grep -q '^legacy_intel_runs() {' "$probe_tree/probe-block.sh" \
    && [ "$(tail -1 "$probe_tree/probe-block.sh")" = '}' ]; then
    ok "the probe and its ceiling come out of the 10.11 step"
else
    fail "the Intel probe could not be extracted from legacy-step.sh"
fi
cat > "$probe_tree/bin/arch" <<'STUB'
#!/bin/sh
case "${PROBE_MODE:-runs}" in
    hang)   exec /bin/sleep 60 ;;
    refuse) exit 1 ;;
    *)      exit 0 ;;
esac
STUB
chmod +x "$probe_tree/bin/arch"
cat > "$probe_tree/run.sh" <<'RUN'
set -u
root="$1"; tree="$2"
. "$root/tools/auval-ceiling.sh"
. "$tree/probe-block.sh"
workdir="$tree/work"
rc=0
legacy_intel_runs || rc=$?
printf 'rc=%s status=%s ceiling=%s\n' "$rc" "$RUN_STATUS" "$legacy_probe_ceiling"
printf 'why=%s\n' "$legacy_probe"
RUN
probe() { # probe <mode> <ceiling>: one answer, with the ceiling asked for
    local mode="$1" ceiling="$2"
    ( cd "$probe_tree" && PATH="$probe_tree/bin:$PATH" PROBE_MODE="$mode" \
        VOXATL_INTEL_PROBE_CEILING="$ceiling" \
        bash run.sh "$root" "$probe_tree" 2>&1 )
}

# A Mac that runs the Intel build answers at once, and the ceiling it did not need
# is the 30s default — read out of the running block, not the line that writes it.
runs_out="$(probe runs "")"
if printf '%s\n' "$runs_out" | grep -qx 'rc=0 status=0 ceiling=30' \
    && [ -z "$(printf '%s\n' "$runs_out" | sed -n 's/^why=//p')" ]; then
    ok "a Mac that can run it answers at once, under the 30s default"
else
    fail "the probe did not answer at once under its default ($(printf '%s' "$runs_out" | tr '\n' '|'))"
fi

# A prompt that never answers: the ceiling stops it, the reason says what waited
# and for how long, and the log the skip names is where the answer would have been.
hang_start=$SECONDS
hang_out="$(probe hang 1)"
hang_wait=$((SECONDS - hang_start))
if printf '%s\n' "$hang_out" | grep -qx 'rc=1 status=143 ceiling=1' \
    && printf '%s\n' "$hang_out" \
        | grep -Fq 'why=did not answer whether it can run the Intel build in 1s (arch -x86_64 /usr/bin/true, which waits on a Rosetta prompt)' \
    && [ -f "$probe_tree/work/intel-probe.log" ] && [ "$hang_wait" -le 5 ]; then
    ok "a prompt still waiting is stopped at the ceiling, in ${hang_wait}s, and says why"
else
    fail "a hanging probe was not stopped at its ceiling ($(printf '%s' "$hang_out" | tr '\n' '|'), ${hang_wait}s)"
fi

# And a Mac that answers no is not reported as a prompt: the two reasons are
# different repairs (install Rosetta, or find an Intel Mac), so they are read
# apart here as well as written apart.
refuse_out="$(probe refuse 30)"
if printf '%s\n' "$refuse_out" | grep -qx 'rc=1 status=1 ceiling=30' \
    && printf '%s\n' "$refuse_out" \
        | grep -Fq 'why=cannot execute the x86_64 build and has no Rosetta'; then
    ok "a Mac that answers no is a different answer from a Mac that never did"
else
    fail "a refusing Mac was not told apart from a hanging one ($(printf '%s' "$refuse_out" | tr '\n' '|'))"
fi

# What the extraction cannot show is that the stage still asks: one line at the
# call site, since a bounded probe the step never asks is no bound at all.
if grep -Fq 'elif ! legacy_intel_runs' tools/legacy-step.sh; then
    ok "and the 10.11 step still asks it before staging the Intel pair"
else
    fail "the 10.11 step no longer asks the bounded probe"
fi

printf '\nlegacy block  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
