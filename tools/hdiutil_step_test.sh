#!/usr/bin/env bash
# hdiutil's ceiling: a mount or a detach that stops answering is stopped at the
# limit, a half-mount is force-detached, and the answer is a timeout sentence
# rather than a suite that waits forever.
#
#     bash tools/hdiutil_step_test.sh        (exit 0 = every check passed)
#
# The incident this exists for: tools/stamp_name_test.sh asks
# tools/verify-image.sh about an image it just made, and one run sat in hdiutil's
# mount for more than ten minutes with nothing to read. hdiutil has no timeout of
# its own, and no real Mac can be made to hang one on demand, so a stub that never
# answers is the only way to hold the ceiling to anything: it sleeps, the helper
# stops it, and the case proves the answer is a 124 with a sentence naming the
# wait — not a suite that hangs.
#
# Each case runs in its own process, under a second, outer ceiling. A helper that
# lost its own limit therefore fails here in fifteen seconds instead of hanging
# this suite the way the incident hung that one; a process rather than a function
# so the outer poll and the helper's own are not two job-control supervisors in
# one shell, which is the shape tools/verify-image.sh actually runs.
set -u

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$root/tools/keep-logs.sh"
. "$root/tools/hdiutil-step.sh"

checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }

work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-hdiutil.XXXXXX")"
trap 'keep_logs_if_failed "$failures" "$work"; rm -rf "$work"' EXIT

# A stub on PATH, because the helper asks hdiutil and nothing else. It records
# every call, so a detach is proven even though the attach never answered: the
# cleanup is a real call, not a sentence saying it happened.
mkdir -p "$work/bin"
cat > "$work/bin/hdiutil" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$HDIUTIL_CALLS"
case "$1" in
    attach)
        case "${HDIUTIL_MODE:-ok}" in
            hang) sleep 300 ;;
            fail) printf 'attach failed: Resource busy\n' >&2; exit 1 ;;
        esac
        ;;
    detach)
        case "${HDIUTIL_MODE:-ok}" in
            hang-detach) sleep 300 ;;
        esac
        ;;
esac
exit 0
STUB
chmod +x "$work/bin/hdiutil"
export PATH="$work/bin:$PATH"

# One case, in a process of its own: source the helper, call the function named,
# and leave its answer in a file the parent reads. Output goes to its own file so
# the sentence is inspected rather than mixed into the outer poll's log.
cat > "$work/case.sh" <<'CASE'
#!/usr/bin/env bash
# A script starts with job control off, and the helper's ceiling depends on that
# to take its own process group back; the outer poll in this suite runs with it
# on while the case is forked, so the case turns it off to be the caller the
# verifier and the packaging run actually are.
set +m
. "$1/tools/hdiutil-step.sh"
fn="$2"
shift 2
"$fn" "$@" > "$HDIUTIL_OUT" 2>&1
printf '%s' "$?" > "$HDIUTIL_RC"
CASE
chmod +x "$work/case.sh"

calls="$work/calls"
export HDIUTIL_CALLS="$calls"
img="$work/input.dmg"
printf 'not a real image; the stub answers for hdiutil\n' > "$img"
mnt="$work/mnt"

CASE_RC=0
# bounded <seconds> <log> <command...>; the answer lands in CASE_RC. The poll
# returns 0 for a command that finished and leaves its own status in RUN_STATUS,
# so only 2 is the outer ceiling's answer.
bounded() {
    local ceiling="$1" log="$2"
    shift 2
    CASE_RC=0
    if run_within_ceiling "$ceiling" "$log" "$@"; then
        CASE_RC="${RUN_STATUS:-0}"
    else
        CASE_RC=$?
    fi
}
hung() { # hung <name>: did the outer ceiling have to stop the case?
    [ "$CASE_RC" -eq 2 ] && fail "$1 did not return within 15s: this suite would have hung on it"
}
helper_case() { # helper_case <mode> <function> <out> <rcfile> <argument to the function...>
    local mode="$1" fn="$2" out="$3" rcfile="$4"
    shift 4
    : > "$rcfile"
    bounded 15 "$work/outer.log" env HDIUTIL_MODE="$mode" HDIUTIL_CALLS="$calls" \
        HDIUTIL_OUT="$out" HDIUTIL_RC="$rcfile" \
        bash "$work/case.sh" "$root" "$fn" "$@"
    # The helper's own answer wins when it made one; an empty file is the outer
    # ceiling having stopped the process before it could answer.
    [ -s "$rcfile" ] && CASE_RC="$(cat "$rcfile")"
}

# 1. The ordinary case: an attach that answers is a mount, no stop, no detach.
#    These two run at the helper's own default ceiling rather than a short one:
#    a mount that answers is not what the ceiling is for, and on a machine busy
#    with something else a short limit reads a slow process start as the hang
#    this fixture is about. The outer 15 s is what still fails a helper that
#    never answers, so no assertion here depends on how fast this Mac is.
rm -rf "$mnt"; mkdir -p "$mnt"
: > "$calls"
start=$SECONDS
helper_case ok mount_image "$work/ok.out" "$work/ok.rc" "$img" "$mnt"
took=$((SECONDS - start))
if [ "$CASE_RC" -eq 2 ]; then
    hung "a mount that answers"
elif [ "$CASE_RC" -eq 0 ] && grep -q '^attach ' "$calls" && ! grep -q '^detach ' "$calls"; then
    ok "a mount that answers returns 0 and leaves no detach behind (${took}s)"
else
    fail "the ordinary mount answered $CASE_RC in ${took}s, calls: $(tr '\n' ';' < "$calls")"
fi

# 2. The incident: attach never answers. The helper has to come back, name the
#    wait, and take the half-mount down before it does.
rm -rf "$mnt"; mkdir -p "$mnt"
: > "$calls"
start=$SECONDS
helper_case hang mount_image "$work/hang.out" "$work/hang.rc" "$img" "$mnt" 1
took=$((SECONDS - start))
if [ "$CASE_RC" -eq 2 ]; then
    hung "a hung attach"
elif [ "$CASE_RC" -eq 124 ] && [ "$took" -le 10 ] \
    && grep -Fq 'hdiutil attach' "$work/hang.out" \
    && grep -Fq 'still running after 1s' "$work/hang.out" \
    && grep -Fq "force-detached $mnt" "$work/hang.out" \
    && grep -q '^detach .* -force' "$calls"; then
    ok "a hung attach is stopped at the ceiling, force-detached and answered 124 (${took}s)"
else
    fail "a hung attach answered $CASE_RC in ${took}s: $(tail -n 2 "$work/hang.out" | tr '\n' '|') calls: $(tr '\n' ';' < "$calls")"
fi

# 3. A detach that never answers is stopped the same way, and says the volume may
#    still be mounted rather than claiming a clean one.
: > "$calls"
start=$SECONDS
helper_case hang-detach detach_image "$work/detach.out" "$work/detach.rc" "$mnt" 1
took=$((SECONDS - start))
if [ "$CASE_RC" -eq 2 ]; then
    hung "a hung detach"
elif [ "$CASE_RC" -eq 124 ] && [ "$took" -le 10 ] \
    && grep -Fq "hdiutil detach $mnt" "$work/detach.out" \
    && grep -Fq 'still running after 1s' "$work/detach.out" \
    && grep -Fq 'may still be mounted' "$work/detach.out"; then
    ok "a hung detach is stopped at the ceiling and answered 124 (${took}s)"
else
    fail "a hung detach answered $CASE_RC in ${took}s: $(tail -n 2 "$work/detach.out" | tr '\n' '|')"
fi

# 4. A mount that refuses is an ordinary failure, not a timeout: the stub's own
#    words reach the sentence, so a busy volume and a hung one read differently.
rm -rf "$mnt"; mkdir -p "$mnt"
: > "$calls"
helper_case fail mount_image "$work/fail.out" "$work/fail.rc" "$img" "$mnt"
if [ "$CASE_RC" -eq 2 ]; then
    hung "a mount that refuses"
elif [ "$CASE_RC" -eq 1 ] && grep -Fq 'could not mount' "$work/fail.out" \
    && grep -Fq 'Resource busy' "$work/fail.out"; then
    ok "a mount that refuses exits 1 with hdiutil's own words, not a timeout"
else
    fail "a mount that refused answered $CASE_RC: $(tail -n 2 "$work/fail.out" | tr '\n' '|')"
fi

# 5. The verifier the stamp test actually asks: its ceiling comes from
#    VOXATL_HDIUTIL_CEILING, and a hung attach ends the run instead of it.
rm -rf "$mnt"; mkdir -p "$mnt"
: > "$calls"
start=$SECONDS
bounded 30 "$work/verifier.log" env VOXATL_HDIUTIL_CEILING=1 HDIUTIL_MODE=hang \
    HDIUTIL_CALLS="$calls" bash "$root/tools/verify-image.sh" "$img"
took=$((SECONDS - start))
if [ "$CASE_RC" -eq 2 ]; then
    hung "tools/verify-image.sh"
elif [ "$CASE_RC" -eq 1 ] && [ "$took" -le 20 ] \
    && grep -Fq 'still running after 1s' "$work/verifier.log" \
    && grep -q '^detach .* -force' "$calls"; then
    ok "verify-image.sh gives up at VOXATL_HDIUTIL_CEILING instead of waiting (${took}s)"
else
    fail "verify-image.sh answered $CASE_RC in ${took}s: $(tail -n 2 "$work/verifier.log" | tr '\n' '|')"
fi

# 6. The ceiling is a number or the default, like every other one in the table: a
#    typo must not turn the comparison into an error once a second.
def="$(env -u VOXATL_HDIUTIL_CEILING bash -c '. "$1/tools/hdiutil-step.sh"; printf "%s" "$HDIUTIL_CEILING"' _ "$root")"
bad="$(VOXATL_HDIUTIL_CEILING=nope bash -c '. "$1/tools/hdiutil-step.sh"; printf "%s" "$HDIUTIL_CEILING"' _ "$root")"
if [ "$def" = "120" ] && [ "$bad" = "120" ]; then
    ok "the ceiling defaults to 120s and falls back to it when the value is not a number"
else
    fail "the ceiling answered '$def' with no value and '$bad' for 'nope', not 120 and 120"
fi

printf '\nhdiutil step  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
