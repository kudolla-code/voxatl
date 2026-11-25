#!/usr/bin/env bash
# The wait supervisor: what it says about a slow command, and what it leaves the
# command free to do.
#
#     bash tools/slow_watch_test.sh        (exit 0 = every check passed)
#
# tools/slow-watch.sh watches the copies and Apple tools a packaging run makes —
# hdiutil, ditto, codesign, stapler, the compiler. The point of it is that it does
# not kill: a stopped ditto leaves half a bundle in the image's folder, a stopped
# hdiutil a volume mounted under a half-written image, a stopped restore the Intel
# pair on this Mac. So each case runs a stub that would have been killed by
# run_within_ceiling and asks three things: was it reported, did it still finish,
# and did the caller get the stub's own status.
#
# It needs nothing but bash: no bundle, no image, no macOS-only tool. About ten
# seconds, because the stubs really do sleep.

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

work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-slow-watch.XXXXXX")"
trap 'rm -rf "$work"' EXIT

. "$root/tools/slow-watch.sh"

# A stub shaped like a copy that took longer than its limit and finished anyway:
# it announces its pid, sleeps past the limit, writes its last line, and exits
# with a status that is not 0.
cat > "$work/slow" <<'STUB'
#!/bin/sh
printf '%s\n' "$$" > "$MARKER.pid"
sleep 3
printf 'copied\n' > "$MARKER"
exit 7
STUB
chmod +x "$work/slow"

# ---- a command that outlives its limit ------------------------------------
marker="$work/marker"
started=$SECONDS
rc=0
out="$(MARKER="$marker" watch_slow 1 "the slow copy" "$work/slow" 2>&1)" || rc=$?
elapsed=$((SECONDS - started))

expect "a slow command's own status comes back unchanged" 7 "$rc"
if [ "$elapsed" -ge 3 ]; then
    ok "and it was waited for, not stopped ($elapsed s for a 3s stub)"
else
    fail "the supervisor returned after ${elapsed}s, so the command was stopped"
fi
if [ -f "$marker" ]; then
    ok "and the command reached its last line, so nothing killed it"
else
    fail "the command never wrote its marker, so it did not finish"
fi
pid="$(cat "$marker.pid" 2>/dev/null || true)"
has "it reports what is still running, the limit and the pid" "$out" \
    "slow  the slow copy has been running for 1s (pid $pid); still waiting, and it is not being stopped"
# Not the exact second: the supervisor measures the command's own duration, and a
# machine that is also building can put a second between that and this script's
# clock. What has to be there is a finish line with a duration and the status.
if printf '%s\n' "$out" | grep -Eq 'slow  the slow copy finished after [0-9]+s, exit 7'; then
    ok "and says when that command did finish, and how"
else
    fail "and says when that command did finish, and how (no finish line in: $(printf '%s' "$out" | tr '\n' '|'))"
fi
order="$(printf '%s\n' "$out" | grep -n 'slow ' | sed 's/:.*//' | tr '\n' ' ' | sed 's/ $//')"
expect "the report comes before the finish, never after it" "1 2" "$order"

# ---- a command whose own output nobody wants -----------------------------
# The quiet entry point exists because a redirection on the call would swallow
# the report too: the command's chatter is discarded inside, the report is not.
cat > "$work/noisy" <<'STUB'
#!/bin/sh
printf 'chatter from the copy\n'
sleep 2
exit 0
STUB
chmod +x "$work/noisy"
rc=0
out="$(watch_slow_quiet 1 "a noisy copy" "$work/noisy" 2>&1)" || rc=$?
expect "a quiet command's status comes back unchanged" 0 "$rc"
has "and its chatter is discarded" "$(printf '%s' "$out" | grep -c 'chatter' || true)" "0"
has "but the report still names it" "$out" "slow  a noisy copy finished after"

# ---- a command inside its limit ------------------------------------------
rc=0
out="$(watch_slow 5 "a quick copy" true 2>&1)" || rc=$?
expect "a command under its limit still returns 0" 0 "$rc"
expect "and is not mentioned at all" "" "$out"

# ---- a command that fails fast -------------------------------------------
rc=0
out="$(watch_slow 5 "a refusing copy" sh -c 'exit 3' 2>&1)" || rc=$?
expect "a fast failure's status comes back unchanged" 3 "$rc"
expect "and a failure inside the limit is not a slow wait" "" "$out"

printf '\nslow watch  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
