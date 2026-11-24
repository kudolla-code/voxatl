#!/usr/bin/env bash
# The installer's auval branch: the three answers, and what it says about them.
#
#     bash tools/install_auval_test.sh        (exit 0 = every check passed)
#
# tools/install-plugins.sh is the only script a user runs, and its auval branch
# has three outcomes — validated, answered and refused, and still running when the
# ceiling arrives — which no other suite reaches: install_choice_test sets
# VOXATL_INSTALL_SANDBOX=1, which leaves the branch alone by design, and
# legacy_swap_test only ever sees a stub that succeeds. So they are pinned here,
# with a stub `auval` on PATH and a one-second VOXATL_AUVAL_CEILING.
#
# The Mac's own audio is not part of this: `killall` and `codesign` are stubs too,
# so the registrar this script restarts is a file of recorded calls, HOME is a
# throwaway per case, and TMPDIR is per case so the report's temp file is visible.
# It needs macOS — the installer refuses anywhere else — and nothing else.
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

work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-install-auval.XXXXXX")"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

# The image's root: the installer, the ceiling it reads, and a payload shaped like
# the real one. The bundles are folders with one marker file each — enough for the
# copy, the byte-for-byte diff and the destination test, with codesign stubbed.
image="$work/image"
mkdir -p "$image/Plug-Ins"
cp "$root/tools/install-plugins.sh" "$image/Install Plug-Ins.command"
cp "$root/tools/auval-ceiling.sh" "$image/auval-ceiling.sh"
chmod +x "$image/Install Plug-Ins.command"
bundle() { # bundle <name>
    mkdir -p "$image/Plug-Ins/$1/Contents/MacOS"
    printf '%s\n' "$1" > "$image/Plug-Ins/$1/Contents/MacOS/shape"
}
bundle VoxAtl.component
bundle VoxAtl.vst3

# Everything the installer would ask this Mac: its version, a signature verdict,
# the registrar restart, and auval itself. Each stub writes what it was asked into
# $CALLS, so the order those two happen in is checkable.
stubs="$work/stubs"
mkdir -p "$stubs" "$work/auval-ok" "$work/auval-bad" "$work/auval-slow" "$work/no-auval"
cat > "$stubs/sw_vers" <<'STUB'
#!/bin/sh
[ "${1:-}" = "-productVersion" ] && printf '14.0\n'
STUB
cat > "$stubs/codesign" <<'STUB'
#!/bin/sh
exit 0
STUB
cat > "$stubs/killall" <<'STUB'
#!/bin/sh
printf 'killall\n' >> "$CALLS"
STUB
cat > "$work/auval-ok/auval" <<'STUB'
#!/bin/sh
printf 'auval\n' >> "$CALLS"
printf 'AU VALIDATION SUCCEEDED\n'
STUB
cat > "$work/auval-bad/auval" <<'STUB'
#!/bin/sh
printf 'auval\n' >> "$CALLS"
printf 'FATAL ERROR: did not find the component\n'
exit 1
STUB
cat > "$work/auval-slow/auval" <<'STUB'
#!/bin/sh
printf 'auval\n' >> "$CALLS"
printf '%s\n' "$$" > "$AUVAL_PID"
exec sleep 20
STUB
chmod +x "$stubs/sw_vers" "$stubs/codesign" "$stubs/killall" \
         "$work/auval-ok/auval" "$work/auval-bad/auval" "$work/auval-slow/auval"

# A fresh HOME and TMPDIR per case, so one case's plug-ins and one case's report
# are not the next case's. Everything the installer would run is stubbed above.
out=""
rc=0
home=""
logs=0
calls=""
install() { # install <case> <auval stub dir> <ceiling> <sandbox 0|1> [skip auval 0|1]
    local dir="$work/$1"
    rm -rf "$dir"
    mkdir -p "$dir/home" "$dir/tmp"
    : > "$dir/calls"
    out=""; rc=0
    out="$(CALLS="$dir/calls" AUVAL_PID="$dir/auval.pid" TMPDIR="$dir/tmp" \
        VOXATL_AUVAL_CEILING="$3" VOXATL_INSTALL_SANDBOX="$4" \
        VOXATL_SKIP_AUVAL="${5:-0}" HOME="$dir/home" \
        PATH="$work/$2:$stubs:$PATH" \
        bash "$image/Install Plug-Ins.command" "$image/Plug-Ins" 2>&1)" || rc=$?
    home="$dir/home"
    calls="$dir/calls"
    logs="$(ls "$dir/tmp" 2>/dev/null | grep -c voxatl-auval || true)"
}

# ---- it validates ---------------------------------------------------------
install ok auval-ok 5 0
expect "a validation leaves the installer at exit 0" 0 "$rc"
has "it says what auval said" "$out" "auval: AU VALIDATION SUCCEEDED"
expect "and the report it kept is removed" 0 "$logs"
expect "the AU is where a host looks for it" yes \
    "$([ -f "$home/Library/Audio/Plug-Ins/Components/VoxAtl.component/Contents/MacOS/shape" ] && echo yes || echo no)"
expect "the registrar was restarted before auval ran, and not the other way" \
    "killall auval" "$(paste -sd' ' "$calls")"

# ---- it refuses -----------------------------------------------------------
install bad auval-bad 5 0
expect "a refusal is not a failed install" 0 "$rc"
has "the failure is named with the report's path" "$out" \
    "auval: failed — last lines, whole report in"
has "and the report's last lines are printed under it" "$out" \
    "FATAL ERROR: did not find the component"
report="$(printf '%s\n' "$out" | sed -n 's/.*whole report in \(.*\):$/\1/p' | head -1)"
if [ -n "$report" ] && [ -f "$report" ]; then ok "the report it points at is a file that is there"
else fail "the report it points at is a file that is there (got '$report')"; fi
expect "the VST3 landed too, so the refusal is about the check and not the copy" yes \
    "$([ -f "$home/Library/Audio/Plug-Ins/VST3/VoxAtl.vst3/Contents/MacOS/shape" ] && echo yes || echo no)"

# ---- it does not answer before the ceiling --------------------------------
start=$SECONDS
install slow auval-slow 1 0
elapsed=$((SECONDS - start))
expect "a scan still running is not a failed install either" 0 "$rc"
has "it gives up in one line and names the command" "$out" \
    "auval: gave up after 1s, still running: auval -v aufx Vx01 VxAt"
has "it says the registrar restart is why a first scan is slow" "$out" \
    "it rescans every Audio Unit on this Mac, and the registrar was"
has "and how long that can take" "$out" \
    "restarted above, so a first scan after a replace can be minutes."
has "it says the copy is not being judged" "$out" \
    "The copy above is compared and verified, so this is not a verdict"
has "in the words that finish that sentence" "$out" "  on it."
has_not "it does not claim a validation" "$out" "AU VALIDATION SUCCEEDED"
expect "the partial report is removed, since it says nothing" 0 "$logs"
if [ "$elapsed" -le 8 ]; then
    ok "it stopped the scan instead of waiting it out (${elapsed}s for a 20s auval)"
else
    fail "it stopped the scan instead of waiting it out (took ${elapsed}s for a 20s auval)"
fi
slow_pid="$(cat "$work/slow/auval.pid" 2>/dev/null || true)"
if [ -n "$slow_pid" ] && kill -0 "$slow_pid" 2>/dev/null; then
    fail "the auval it started is gone (pid $slow_pid outlived the ceiling)"
else
    ok "the auval it started is gone"
fi

# ---- a throwaway HOME asks for none of it ---------------------------------
install sandbox auval-slow 1 1
expect "a sandbox install still exits 0" 0 "$rc"
has "and says the list and auval were left alone" "$out" \
    "installing into a throwaway HOME: this Mac's Audio Unit list and auval are left alone"
has_not "it did not wait on auval at all" "$out" "gave up after"
# ---- a packaging run leaves the scan to its own fatal step ---------------
# build-dmg.sh sets this for --install-here, because its own auval step is the one
# that can fail the build: the installer's would be a second scan of the same cold
# list and a second verdict in the same log.
install skip auval-slow 1 0 1
expect "the installer still succeeds when the scan is left to the run" 0 "$rc"
has "and says where it went" "$out" "auval left to the packaging run's own step"
has_not "it does not scan" "$out" "AU VALIDATION SUCCEEDED"
has_not "or give up on one" "$out" "gave up after"
expect "the registrar is still restarted: the run's step needs the new list" \
    "killall" "$(paste -sd' ' "$calls")"
expect "and no auval was started at all" 0 "$(grep -c '^auval$' "$calls" || true)"
expect "no report file is left either" 0 "$logs"

printf '\ninstaller auval  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
