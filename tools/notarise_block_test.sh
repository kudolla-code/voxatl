#!/bin/bash
# The notarisation block in tools/build-dmg.sh, driven — the submit, the staple,
# the validate and Gatekeeper's assess, on a checkout with no certificate.
#
#   bash tools/notarise_block_test.sh        (exit 0 = every check passed)
#
# build-dmg.sh reaches this block only with a Developer ID and Apple's
# credentials, so no run here can reach it: a real submit waits on Apple's queue
# and a real staple wants a ticket Apple has issued. The block is cut out of the
# file by its own heading and executed with the run's `step`, `say`, `die` and
# tools/slow-watch.sh around it, against stubbed `xcrun`, `notarytool`, `stapler`
# and `spctl`. What is decided is the order the four commands are called in, that
# a refusal at any of them stops the run before the next, and that Gatekeeper's
# refusal dies with its own sentence. The run's own preflight is cut out beside
# the block, so the two refusals that stop a --notarise run before it submits —
# an ad-hoc identity, and no credentials — are executed too, and the submit is
# held to the array the preflight builds rather than to one written here.
# tools/legacy_block_test.sh does the same for the 10.11 step's blocks.
#
# What it does not decide: that Apple accepts the upload, that a ticket stapled
# here survives a copy, or that Gatekeeper accepts the real image. Those need the
# certificate and the account.
set -u

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root" || exit 2

checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }

work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-notarise-block.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# ---- the block, out of the run -----------------------------------------------
# Cut by its own heading, up to the one that starts the image's verification.
# Nothing is retyped here, so a sentence added to the block is a sentence in the
# case that runs it.
awk '/^# ---- notarisation/ { on = 1 }
     on && /^# ---- the image against the record/ { exit }
     on { print }' tools/build-dmg.sh > "$work/notarise-block.sh"
if grep -qx 'if \[ "\$notarise" -eq 1 \]; then' "$work/notarise-block.sh" \
    && grep -Fq 'xcrun notarytool submit "$dmg" "${notary_auth[@]}" --wait' \
        "$work/notarise-block.sh" \
    && grep -Fq 'spctl --assess --type open --context context:primary-signature' \
        "$work/notarise-block.sh"; then
    ok "the block comes out of the run, with its guard and its four commands"
else
    fail "the notarisation block could not be read out of tools/build-dmg.sh"
fi

# The notary preflight: its heading through its own closing `fi`. It is where the
# identity, the credentials and their ceilings are decided, so it is run rather
# than retyped: what the block submits with is what this says it may.
awk '/^# ---- the notary credentials, before the build/ { on = 1 }
     on { print }
     on && /^fi$/ { exit }' tools/build-dmg.sh > "$work/preflight.sh"
if grep -qF 'An ad-hoc signature cannot be notarised' "$work/preflight.sh" \
    && grep -qF -- '--notarise needs credentials: NOTARY_PROFILE' \
        "$work/preflight.sh" \
    && grep -qF 'notary_auth=(--keychain-profile "$NOTARY_PROFILE")' \
        "$work/preflight.sh" \
    && grep -qF 'xcrun notarytool history' "$work/preflight.sh" \
    && grep -qF 'VOXATL_NOTARY_AUTH_CEILING' "$work/preflight.sh"; then
    ok "the preflight comes out of the run: both refusals, the profile array, the history check"
else
    fail "the notarise preflight could not be read out of tools/build-dmg.sh"
fi

# ---- the tools it calls -------------------------------------------------------
# xcrun hands the call to the tool, as the real one does, so the log holds both
# the name the block used and the tool's own line. Each refusal is one variable,
# because the sentence under test is the block's, not the tool's.
mkdir -p "$work/bin"
cat > "$work/bin/xcrun" <<'STUB'
#!/bin/sh
printf 'xcrun %s\n' "$*" >> "$CALLS"
tool="$1"; shift
exec "$tool" "$@"
STUB
cat > "$work/bin/notarytool" <<'STUB'
#!/bin/sh
printf 'notarytool %s\n' "$*" >> "$CALLS"
if [ "${1:-}" = log ]; then
    [ "${LOG_REFUSE:-0}" = 1 ] && { printf 'Could not download the log\n' >&2; exit 1; }
    [ -n "${3:-}" ] && printf '{ "issues": [] }\n' > "$3"
    exit 0
fi
if [ "${1:-}" = history ]; then
    [ "${HISTORY_HANG:-0}" = 1 ] && sleep 10
    [ "${HISTORY_REFUSE:-0}" = 1 ] \
        && { printf 'Error: No Keychain password item found for profile\n' >&2; exit 1; }
    printf '  createdDate: 2026\n'
    exit 0
fi
printf 'Conducting pre-submission checks\n'
[ -z "${SUBMIT_NO_ID:-}" ] \
    && printf '  id: 00000000-0000-0000-0000-00000000abcd\n'
[ "${SUBMIT_HANG:-0}" = 1 ] && sleep 10
if [ "${SUBMIT_TIMEOUT:-0}" = 1 ]; then
    printf 'Error: Timeout occurred while waiting for submission to be processed\n' >&2
    exit 1
fi
if [ "${SUBMIT_REFUSE:-0}" = 1 ]; then
    printf 'Current status: Invalid\n'
    printf 'Error: the image was rejected\n' >&2
    exit 1
fi
printf '  status: Accepted\n'
STUB
cat > "$work/bin/stapler" <<'STUB'
#!/bin/sh
printf 'stapler %s\n' "$*" >> "$CALLS"
case "${1:-}" in
    staple)   [ "${STAPLE_REFUSE:-0}" = 1 ] \
                  && { printf 'CloudKit query failed\n' >&2; exit 65; } ;;
    validate) [ "${VALIDATE_REFUSE:-0}" = 1 ] \
                  && { printf 'The validate action failed\n' >&2; exit 65; } ;;
esac
exit 0
STUB
cat > "$work/bin/spctl" <<'STUB'
#!/bin/sh
printf 'spctl %s\n' "$*" >> "$CALLS"
if [ "${ASSESS_REFUSE:-0}" = 1 ]; then
    printf '%s: rejected\n' "$*"
    printf 'source=Unnotarized Developer ID\n' >&2
    exit 3
fi
printf '%s: accepted\n' "$*"
printf 'source=Notarized Developer ID\n'
exit 0
STUB
chmod +x "$work/bin/xcrun" "$work/bin/notarytool" "$work/bin/stapler" \
    "$work/bin/spctl"

# run.sh: the run's own shape around the block. `set -euo pipefail` is
# build-dmg.sh's, so a refusal the block does not catch stops the run exactly as
# it does there. The log directory is the case's own, so nothing this suite does
# reaches a checkout's dist/logs.
cat > "$work/run.sh" <<'RUN'
set -euo pipefail
root="$1"; tree="$2"
VOXATL_LOG_DIR="$tree/logs"
. "$root/tools/slow-watch.sh"
. "$root/tools/auval-ceiling.sh"
step() { printf 'STEP %s\n' "$*"; }
say()  { printf '%s\n' "$*"; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }
notarise="${NOTARISE:-1}"
dmg="$tree/VoxAtl.dmg"
identity="${IDENTITY:-Developer ID Application: Example (ABCDE12345)}"
NOTARY_PROFILE="${NOTARY_PROFILE-an.example}"
slow_after=30
. "$tree/preflight.sh"
. "$tree/notarise-block.sh"
printf 'auth %s\n' "${notary_auth[*]:-none}"
printf 'end\n'
RUN

run() { # run <label> [VAR=value...]: the block, once, in its own directory
    local label="$1"
    shift
    case_out="$work/$label.out"
    : > "$work/$label.calls"
    : > "$work/VoxAtl.dmg"
    case_rc=0
    ( cd "$work" && CALLS="$work/$label.calls" PATH="$work/bin:$PATH" env "$@" \
        bash "$work/run.sh" "$root" "$work" ) > "$case_out" 2>&1 || case_rc=$?
}

# The four calls this block makes, in order, each named by the tool that took it.
# Two fields are enough to tell them apart and keep the lines below short.
calls_of() { grep -v 'notarytool history' "$work/$1.calls" | cut -d' ' -f1-2 | paste -sd'|' - ; }
history_of() { grep -c 'notarytool history' "$work/$1.calls" || true; }
order="xcrun notarytool|notarytool submit|xcrun stapler|stapler staple|"
order="${order}xcrun stapler|stapler validate|spctl --assess"
ticket='the image is notarised and the ticket is stapled'

# made_only <label> <n>: the case made the first n of those calls and no more,
# which is how "it stopped here" is said without repeating the list.
made_only() {
    [ "$(calls_of "$1")" = "$(printf '%s' "$order" | cut -d'|' -f1-"$2")" ]
}

# ---- the two refusals ahead of the block --------------------------------------
# Both are the preflight's, and both stop a --notarise run before it can reach a
# submit: an ad-hoc identity is not something Apple accepts, and no credentials
# is a queue waited on with nothing to authenticate. Neither call is made, which
# is what the empty call log says.
run ad-hoc-identity IDENTITY=- NOTARY_PROFILE=
if [ "$case_rc" -eq 1 ] && [ ! -s "$work/ad-hoc-identity.calls" ] \
    && grep -qF 'An ad-hoc signature cannot be notarised' \
        "$work/ad-hoc-identity.out"; then
    ok "an ad-hoc identity is refused before anything is submitted"
else
    fail "an ad-hoc --notarise run reached the block (exit $case_rc)"
fi

run no-credentials NOTARY_PROFILE= APPLE_ID= APPLE_TEAM_ID= APPLE_APP_PASSWORD=
if [ "$case_rc" -eq 1 ] && [ ! -s "$work/no-credentials.calls" ] \
    && grep -qF 'needs credentials: NOTARY_PROFILE, or APPLE_ID' \
        "$work/no-credentials.out"; then
    ok "and a run with no credentials is refused, naming both ways to give it some"
else
    fail "a --notarise run with no credentials submits anyway (exit $case_rc)"
fi

# The credentials are put to notarytool before the build starts, so a profile
# that is not on this Mac, or an Apple ID with a wrong password, is answered in
# seconds rather than after an hour of building an image nobody can send.
run refused-credentials HISTORY_REFUSE=1
if [ "$case_rc" -eq 1 ] && [ -z "$(calls_of refused-credentials)" ] \
    && [ "$(history_of refused-credentials)" = 2 ] \
    && grep -qF "notarytool refuses the keychain profile 'an.example'" \
        "$work/refused-credentials.out" \
    && grep -qF 'No Keychain password item found' "$work/refused-credentials.out"; then
    ok "credentials notarytool refuses die before the build, naming which one"
else
    fail "a refused profile reached the block (exit $case_rc: $(tr '\n' ' ' < "$work/refused-credentials.out"))"
fi

# And an answer that never comes is stopped at its own ceiling, because a
# history that hangs has said nothing about whether the run can notarise.
run stalled-credentials HISTORY_HANG=1 VOXATL_NOTARY_AUTH_CEILING=1
if [ "$case_rc" -eq 1 ] && [ -z "$(calls_of stalled-credentials)" ] \
    && grep -qF 'did not answer within 1s' "$work/stalled-credentials.out" \
    && grep -qF "the keychain profile 'an.example'" "$work/stalled-credentials.out"; then
    ok "a credential check that never answers is stopped at its ceiling"
else
    fail "a hung credential check was waited on (exit $case_rc)"
fi

# The two ways that do work. The submit is held to the array the preflight built,
# so a change there is this case's failure and not a line nobody reads.
run profile-auth NOTARY_PROFILE="another.example"
if [ "$case_rc" -eq 0 ] \
    && grep -qF -- '--keychain-profile another.example --wait' \
        "$work/profile-auth.calls"; then
    ok "a keychain profile is what the submit authenticates with"
else
    fail "the submit does not carry the profile the preflight built (exit $case_rc)"
fi

export APPLE_ID="a@example.test" APPLE_TEAM_ID="TEAM123456"
NOTARY_PROFILE= APPLE_APP_PASSWORD="an.example.password" run apple-id-auth
apple_args='--apple-id a@example.test --team-id TEAM123456'
apple_args="$apple_args --password an.example.password --wait"
if [ "$case_rc" -eq 0 ] && grep -qF -- "$apple_args" "$work/apple-id-auth.calls"; then
    ok "and the three APPLE_ values are the other way in, in the order submit expects"
else
    fail "the submit does not carry the preflight's APPLE_ values (exit $case_rc)"
fi

# ---- the order a notarised image takes ----------------------------------------
run accept
if [ "$case_rc" -eq 0 ] && [ "$(calls_of accept)" = "$order" ]; then
    ok "submit, staple, validate, assess — in that order, and nothing else"
else
    fail "the four calls are not that order (exit $case_rc: $(calls_of accept))"
fi
if grep -Fq "xcrun notarytool submit $work/VoxAtl.dmg" "$work/accept.calls" \
    && grep -Fq -- '--keychain-profile an.example --wait' "$work/accept.calls" \
    && grep -Fq "stapler validate $work/VoxAtl.dmg" "$work/accept.calls" \
    && grep -Fq -- "--context context:primary-signature --verbose $work/VoxAtl.dmg" \
        "$work/accept.calls"; then
    ok "the image, the credentials and the assess flags are the ones the run has"
else
    fail "a call is missing its arguments ($(tr '\n' '|' < "$work/accept.calls"))"
fi
said="$(sed -n 's/^STEP //p' "$work/accept.out" | paste -sd'|' -)"
steps="submitting for notarisation (this waits for Apple)"
steps="$steps|stapling the ticket to the image"
if [ "$said" = "$steps" ] && grep -Fq "$ticket" "$work/accept.out"; then
    ok "and it says so, after Gatekeeper has accepted the stapled image"
else
    fail "the run's words are not the block's ($(tr '\n' '|' < "$work/accept.out"))"
fi

# ---- each refusal, and what is left after it ----------------------------------
# A refusal stops the run before the next command: no ticket is stapled over a
# submit Apple rejected, and no file is assessed that was never stapled. With
# `set -eu` there is no die for the first three — the command's own failure is the
# refusal — so what is asserted is that the run stopped and how far it got.
# A rejected submit is the one refusal with something to read afterwards: the
# status says invalid and the reason is behind the id Apple printed, so both are
# fetched before the run dies. Nothing is stapled over an image Apple refused.
run submit-refused SUBMIT_REFUSE=1
with_log="xcrun notarytool|notarytool submit|xcrun notarytool|notarytool log"
if [ "$case_rc" -eq 1 ] && [ "$(calls_of submit-refused)" = "$with_log" ] \
    && ! grep -Fq "$ticket" "$work/submit-refused.out"; then
    ok "a submit Apple refuses stops before the staple, after asking for its log"
else
    fail "a refused submit went on or skipped its log (exit $case_rc: $(calls_of submit-refused))"
fi
refused_log="$work/logs/notarytool-log.json"
if [ -s "$work/logs/notarisation-submit.txt" ] && [ -s "$refused_log" ] \
    && grep -qF 'submission 00000000-0000-0000-0000-00000000abcd' \
        "$work/submit-refused.out" \
    && grep -qF "Apple's log is $refused_log" "$work/submit-refused.out"; then
    ok "and the submission's own words and Apple's log are in the log directory"
else
    fail "the refusal names no log or left none: $(tr '\n' ' ' < "$work/submit-refused.out")"
fi

# A submission Apple lets time out is not a refusal: it exists, so the id it
# printed is the way to ask about it, and the image it belongs to must not keep
# the name a release is published under. The image is renamed rather than left
# where a later step — or a person looking for dist/VoxAtl.dmg — would ship it.
run submit-timed-out SUBMIT_TIMEOUT=1
if [ "$case_rc" -eq 1 ] \
    && [ "$(calls_of submit-timed-out)" = "xcrun notarytool|notarytool submit" ] \
    && [ ! -e "$work/VoxAtl.dmg" ] && [ -e "$work/VoxAtl.dmg.timed-out" ] \
    && grep -qF 'submission 00000000-0000-0000-0000-00000000abcd' \
        "$work/submit-timed-out.out" \
    && grep -qF 'VoxAtl.dmg.timed-out' "$work/submit-timed-out.out" \
    && ! grep -Fq "$ticket" "$work/submit-timed-out.out"; then
    ok "a submit Apple lets time out dies with its id printed and the image out of the release's name"
else
    fail "a timed-out submit went on, or left VoxAtl.dmg where a release would find it (exit $case_rc: $(calls_of submit-timed-out))"
fi

# The timeout is passed, not assumed: what Apple is given comes from the run's own
# knob, so the bound in the block and the value a run sets are the same number.
run submit-bounded VOXATL_NOTARY_TIMEOUT=90
if [ "$case_rc" -eq 0 ] && grep -Fq -- '--wait --timeout 90' "$work/submit-bounded.calls"; then
    ok "the submit carries an explicit --timeout, from VOXATL_NOTARY_TIMEOUT"
else
    fail "the submit carries no --timeout (exit $case_rc: $(grep 'notarytool submit' "$work/submit-bounded.calls" 2>/dev/null | head -1))"
fi

# The id is what the log is fetched by. A submit that died before printing one
# has nothing to ask with, and saying that is better than an empty filename.
run submit-no-id SUBMIT_REFUSE=1 SUBMIT_NO_ID=1
if [ "$case_rc" -eq 1 ] && [ "$(calls_of submit-no-id)" = "xcrun notarytool|notarytool submit" ] \
    && grep -qF 'printed no submission id' "$work/submit-no-id.out"; then
    ok "a submit that died before printing an id says so, and asks for no log"
else
    fail "a submit with no id did not say so (exit $case_rc: $(calls_of submit-no-id))"
fi

# A submit that never answers is stopped at its ceiling rather than waited on
# for the job's timeout: nothing has been submitted, so there is nothing to
# staple, and what Apple did say is kept in the log directory.
run stalled-submit SUBMIT_HANG=1 VOXATL_NOTARY_CEILING=1
if [ "$case_rc" -eq 1 ] && grep -qF 'did not answer within 1s' "$work/stalled-submit.out" \
    && grep -qF 'submission 00000000-0000-0000-0000-00000000abcd' \
        "$work/stalled-submit.out" \
    && [ -s "$work/logs/notarisation-submit.txt" ] \
    && ! grep -qF "$ticket" "$work/stalled-submit.out"; then
    ok "a submit that never answers is stopped at its ceiling, its words kept"
else
    fail "a hung submit was waited on (exit $case_rc: $(tr '\n' ' ' < "$work/stalled-submit.out"))"
fi

# A log Apple will not hand over must not hide the refusal it was fetched for.
run submit-log-refused SUBMIT_REFUSE=1 LOG_REFUSE=1
if [ "$case_rc" -eq 1 ] && grep -qF 'its log could not be fetched' \
        "$work/submit-log-refused.out" \
    && grep -qF 'notarytool-log.txt' "$work/submit-log-refused.out"; then
    ok "and a log that cannot be fetched is named, with the file its words went to"
else
    fail "the log failure is not named, or the run did not die (exit $case_rc)"
fi

run staple-refused STAPLE_REFUSE=1
if [ "$case_rc" -ne 0 ] && made_only staple-refused 4 \
    && ! grep -Fq "$ticket" "$work/staple-refused.out"; then
    ok "a staple that fails stops the run before the ticket is validated"
else
    fail "a failed staple went on (exit $case_rc: $(calls_of staple-refused))"
fi

run validate-refused VALIDATE_REFUSE=1
if [ "$case_rc" -ne 0 ] && made_only validate-refused 6 \
    && ! grep -Fq "$ticket" "$work/validate-refused.out"; then
    ok "a ticket that does not validate stops the run before Gatekeeper is asked"
else
    fail "a failed validate went on (exit $case_rc: $(calls_of validate-refused))"
fi

# Gatekeeper's refusal is the one the block answers itself, so it has a sentence
# of its own — and it is asked only after all three earlier calls have happened.
run assess-refused ASSESS_REFUSE=1
said="$(tr '\n' '|' < "$work/assess-refused.out")"
if [ "$case_rc" -eq 1 ] \
    && grep -Fq 'error: Gatekeeper still rejects the image after stapling' \
        "$work/assess-refused.out"; then
    ok "a stapled image Gatekeeper still rejects dies with the block's own sentence"
else
    fail "Gatekeeper's refusal is not the block's sentence (exit $case_rc: $said)"
fi
if made_only assess-refused 7 && ! grep -Fq "$ticket" "$work/assess-refused.out"; then
    ok "and it is the fourth call, reached only after the other three have answered"
else
    fail "Gatekeeper was asked something other than last ($(calls_of assess-refused))"
fi

# ---- the run that is not notarising -------------------------------------------
# The else branch is the one every local run takes, and it must call nothing:
# a stray submit there is an upload per build.
run not-notarising NOTARISE=0
signed="not notarised: signed 'Developer ID Application: Example (ABCDE12345)'"
if [ "$case_rc" -eq 0 ] && [ ! -s "$work/not-notarising.calls" ] \
    && grep -Fq "$signed" "$work/not-notarising.out" \
    && ! grep -Fq 'submitting for notarisation' "$work/not-notarising.out"; then
    ok "a run that is not notarising calls none of the four and says what it signed"
else
    fail "the else branch called a tool or said nothing (exit $case_rc: $(calls_of not-notarising))"
fi

printf '\nnotarise block  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
