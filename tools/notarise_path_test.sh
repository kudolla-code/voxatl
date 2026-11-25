#!/usr/bin/env bash
# The notarised path in the headless proof, and the switch that keeps every other
# run ad-hoc.
#
#     bash tools/notarise_path_test.sh        (exit 0 = every check passed)
#
# The proof's image is ad-hoc unless the repository sets `NOTARISE_RELEASE` and
# carries a Developer ID certificate and Apple's notary credentials. Then a step
# imports the certificate into a keychain that exists for one run, the proof
# builds with `--notarise`, and the job's last step deletes the keychain whatever
# happened. None of that can be decided by a run here: there is no certificate to
# import, no Apple account to submit with, and no runner at all. So the two step
# bodies are read out of `.github/workflows/headless-proof.yml` and executed
# against stubbed `security`, `base64` and `uuidgen`, with `RUNNER_TEMP` and
# `GITHUB_ENV` in a scratch directory: the refusals, the keychain the run makes,
# the identity it exports and the teardown it owes are decided in seconds.
#
# What this suite does not decide: whether Apple accepts the upload, whether the
# certificate in the secret is the right one, and whether GitHub hands the
# secrets to a self-hosted runner. Those need the real material.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
. "$root/tools/keep-logs.sh"   # a failure keeps its logs where a runner can read them
checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\nnotarise path  %d checks, %d failures\n' "$checks" "$failures"; }

work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-notarise.XXXXXX")" && pwd -P)"
trap 'keep_logs_if_failed "$failures" "$work"; rm -rf "$work"' EXIT

workflow="$root/.github/workflows/headless-proof.yml"

if ! command -v ruby >/dev/null 2>&1; then
    fail "ruby is needed to read the steps out of headless-proof.yml, and is not on PATH"
    summary
    exit 1
fi

# ---- reading the steps -------------------------------------------------------
# By the text its `run:` block carries rather than by name: a fragment of the
# body is unique, while "the Developer ID keychain" is the start of two names.
step_body() { # step_body <text its run: block carries> -> that step's script
    ruby -ryaml -e '
        needle = ARGV[1]
        (YAML.load_file(ARGV[0])["jobs"] || {}).each_value do |job|
            Array(job.is_a?(Hash) ? job["steps"] : nil).each do |s|
                print s["run"].to_s if s.is_a?(Hash) && s["run"].to_s.include?(needle)
            end
        end
    ' "$workflow" "$1"
}
step_if() { # step_if <text its run: block carries> -> that step's if:, if any
    ruby -ryaml -e '
        needle = ARGV[1]
        (YAML.load_file(ARGV[0])["jobs"] || {}).each_value do |job|
            Array(job.is_a?(Hash) ? job["steps"] : nil).each do |s|
                print s["if"].to_s if s.is_a?(Hash) && s["run"].to_s.include?(needle)
            end
        end
    ' "$workflow" "$1"
}
step_env() { # step_env <text its run: block carries> -> its env as KEY=value lines
    ruby -ryaml -e '
        needle = ARGV[1]
        (YAML.load_file(ARGV[0])["jobs"] || {}).each_value do |job|
            Array(job.is_a?(Hash) ? job["steps"] : nil).each do |s|
                next unless s.is_a?(Hash) && s["run"].to_s.include?(needle)
                (s["env"] || {}).each { |k, v| puts "#{k}=#{v}" }
            end
        end
    ' "$workflow" "$1"
}
step_count() { # step_count <text its run: block carries> -> steps in the job holding it
    ruby -ryaml -e '
        needle = ARGV[1]
        (YAML.load_file(ARGV[0])["jobs"] || {}).each_value do |job|
            steps = Array(job.is_a?(Hash) ? job["steps"] : nil)
            next unless steps.any? { |s| s.is_a?(Hash) && s["run"].to_s.include?(needle) }
            print steps.length
        end
    ' "$workflow" "$1"
}

step_index() { # step_index <text its run: block carries> -> its place in the job
    ruby -ryaml -e '
        needle = ARGV[1]
        (YAML.load_file(ARGV[0])["jobs"] || {}).each_value do |job|
            Array(job.is_a?(Hash) ? job["steps"] : nil).each_with_index do |s, i|
                print i if s.is_a?(Hash) && s["run"].to_s.include?(needle)
            end
        end
    ' "$workflow" "$1"
}

# ---- the wiring --------------------------------------------------------------
import_body="$(step_body 'create-keychain')"
cleanup_body="$(step_body 'delete-keychain')"
proof_body="$(step_body 'tools/headless_proof.sh')"

if [ -n "$import_body" ]; then
    ok "a step imports the release certificate into a keychain of its own"
else
    fail "headless-proof.yml has no step importing a Developer ID certificate: the gated notarised path is not there"
fi
import_if="$(step_if 'create-keychain')"
if [ "$import_if" = "vars.NOTARISE_RELEASE == 'true'" ]; then
    ok "and only a run the repository asked to release imports one"
else
    fail "the keychain import is not gated on vars.NOTARISE_RELEASE (if: '${import_if:-none}'): a fork or a pull request would try to import a secret it does not have"
fi
import_env="$(step_env 'create-keychain')"
for secret in DEVELOPER_ID_P12 DEVELOPER_ID_PASSWORD APPLE_ID APPLE_TEAM_ID APPLE_APP_PASSWORD; do
    if printf '%s\n' "$import_env" | grep -Fq "secrets.$secret"; then
        ok "and reads secrets.$secret rather than anything on the machine"
    else
        fail "the keychain step does not read secrets.$secret (env: $(printf '%s' "$import_env" | tr '\n' ' '))"
    fi
done

if [ -n "$cleanup_body" ]; then
    ok "a step deletes the keychain when the job ends"
else
    fail "headless-proof.yml has no step deleting the keychain: a certificate would outlive the run"
fi
cleanup_if="$(step_if 'delete-keychain')"
case "$cleanup_if" in
    *"always()"*) ok "and runs whatever the proof did, with always()" ;;
    *) fail "the keychain teardown is not run under always() (if: '${cleanup_if:-none}'): a failed build would leave the certificate behind" ;;
esac
case "$cleanup_if" in
    *"vars.NOTARISE_RELEASE == 'true'"*) ok "and only where the import it undoes ran" ;;
    *) fail "the teardown is not gated on the same switch as the import (if: '${cleanup_if:-none}')" ;;
esac

proof_index="$(step_index 'tools/headless_proof.sh')"
cleanup_index="$(step_index 'delete-keychain')"
last_index=$(( $(step_count 'tools/headless_proof.sh') - 1 ))
if [ -n "$proof_index" ] && [ -n "$cleanup_index" ] && [ "$cleanup_index" -gt "$proof_index" ]; then
    ok "the teardown comes after the proof it protects"
else
    fail "the teardown does not follow the proof step (proof at ${proof_index:-none}, teardown at ${cleanup_index:-none})"
fi
if [ "$cleanup_index" = "$last_index" ]; then
    ok "and is the job's last step, so no failure above can skip it"
else
    fail "the teardown is at step $cleanup_index, not last ($last_index): a later step failing would still reach it, but nothing after it may"
fi

release_body="$(step_body 'verify-image.sh --release')"
if [ -n "$release_body" ]; then
    ok "the image this run notarised is put to the release gate"
else
    fail "headless-proof.yml never runs verify-image.sh --release: a notarised image could reach a dispatch unproven in the one mode a release uses"
fi
release_if="$(step_if 'verify-image.sh --release')"
if [ "$release_if" = "$import_if" ]; then
    ok "and on the same switch as the certificate, so an ad-hoc run is not refused by it"
else
    fail "the release gate is gated differently from the keychain import (keychain: '${import_if:-none}', gate: '${release_if:-none}')"
fi
readback_body="$(step_body 'tools/verify-image.sh dist/VoxAtl.dmg')"
case "$readback_body" in
    *--release*)
        fail "the ordinary read-back runs --release, so every ad-hoc run would have to name a Developer ID" ;;
    *) ok "and the ordinary read-back stays in the mode an ad-hoc image can pass" ;;
esac

proof_env="$(step_env 'tools/headless_proof.sh')"
for secret in APPLE_ID APPLE_TEAM_ID APPLE_APP_PASSWORD; do
    if printf '%s\n' "$proof_env" | grep -Fq "secrets.$secret"; then
        ok "the proof receives secrets.$secret, so build-dmg can submit the image"
    else
        fail "the proof step does not pass secrets.$secret to build-dmg (env: $(printf '%s' "$proof_env" | tr '\n' ' '))"
    fi
done
case "$proof_body" in
    *--notarise*)
        fail "the proof step names --notarise itself, so the switch would not decide it" ;;
    *) ok "and the step does not choose --notarise: the switch does" ;;
esac

# ---- the import, executed ----------------------------------------------------
stub="$work/stub"
mkdir -p "$stub"
SEC_LOG="$work/security.log"
BASE64_LOG="$work/base64.log"
cat > "$stub/security" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${SEC_LOG:?}"
case "$*" in
    "list-keychains -d user")
        printf '    "/Users/tester/Library/Keychains/login.keychain-db"\n'
        exit 0 ;;
    "find-identity -v -p codesigning "*)
        printf '  1) 0123456789ABCDEF "%s"\n     1 valid identities found\n' "${SEC_IDENTITY:-}"
        exit 0 ;;
esac
exit 0
STUB
cat > "$stub/uuidgen" <<'STUB'
#!/usr/bin/env bash
printf 'keychain-password-for-this-run\n'
STUB
# The job runs on macOS, where the decode flag is -D; this suite also runs on
# Linux, where it is -d. The stub is what makes the body portable to both, and
# refusing anything but -D is what holds the body to the flag macOS needs.
cat > "$stub/base64" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${BASE64_LOG:?}"
[ "${1:-}" = "-D" ] || { echo "base64: the body must decode with -D (got '$1')" >&2; exit 2; }
cat > /dev/null
printf 'decoded certificate\n'
STUB
chmod +x "$stub/security" "$stub/uuidgen" "$stub/base64"

printf '%s\n' "$import_body" > "$work/import.sh"
printf '%s\n' "$cleanup_body" > "$work/cleanup.sh"

developer_id='Developer ID Application: VoxAtl Ltd (ABCDE12345)'
SEC_IDENTITY="$developer_id"
P12_B64="$(printf 'certificate bytes\n' | base64)"
P12_PASSWORD='p12-password'
APPLE_ID='apple@example.com'
APPLE_TEAM_ID='ABCDE12345'
APPLE_APP_PASSWORD='app-password'

run_import() { # -> $rc, output in $work/out, GITHUB_ENV in $work/env
    rc=0
    rm -f "$work/env" "$work/developer-id.p12" "$work/keychains.before"
    : > "$SEC_LOG"
    : > "$BASE64_LOG"
    ( cd "$work" && PATH="$stub:$PATH" RUNNER_TEMP="$work" GITHUB_ENV="$work/env" \
        SEC_LOG="$SEC_LOG" BASE64_LOG="$BASE64_LOG" SEC_IDENTITY="$SEC_IDENTITY" \
        P12="$P12_B64" P12_PASSWORD="$P12_PASSWORD" \
        APPLE_ID="$APPLE_ID" APPLE_TEAM_ID="$APPLE_TEAM_ID" \
        APPLE_APP_PASSWORD="$APPLE_APP_PASSWORD" \
        bash "$work/import.sh" ) > "$work/out" 2>&1 || rc=$?
}

run_import
keychain="$work/developer-id.keychain-db"
if [ "$rc" -eq 0 ]; then
    ok "the import step succeeds with a certificate and Apple's credentials"
else
    fail "the import step failed with everything present (exit $rc: $(tail -1 "$work/out"))"
fi
if grep -q "^create-keychain -p keychain-password-for-this-run $keychain$" "$SEC_LOG"; then
    ok "and makes a keychain whose password exists only in this run"
else
    fail "the keychain is not created with the run's password ($(cat "$SEC_LOG"))"
fi
if grep -q "^import $work/developer-id.p12 -k $keychain -P p12-password -T /usr/bin/codesign -T /usr/bin/security$" "$SEC_LOG"; then
    ok "and imports the certificate for codesign and security only"
else
    fail "the import does not name codesign and security as its only users ($(cat "$SEC_LOG"))"
fi
if grep -q "^set-key-partition-list -S apple-tool:,apple:,codesign: -s -k keychain-password-for-this-run $keychain$" "$SEC_LOG"; then
    ok "and lets codesign use the key without a prompt nobody is there to answer"
else
    fail "the keychain has no partition list, so codesign would wait on a dialog ($(cat "$SEC_LOG"))"
fi
if grep -q "^list-keychains -d user -s $keychain /Users/tester/Library/Keychains/login.keychain-db$" "$SEC_LOG"; then
    ok "and puts the run's keychain ahead of the login keychain"
else
    fail "the run's keychain is not added to the search list ($(cat "$SEC_LOG"))"
fi
if grep -qx "SIGN_IDENTITY=$developer_id" "$work/env" 2>/dev/null; then
    ok "and exports the identity the keychain holds, not one typed into the step"
else
    fail "SIGN_IDENTITY is not exported from find-identity (env: $(cat "$work/env" 2>/dev/null))"
fi
if grep -qx 'VOXATL_NOTARISE=1' "$work/env" 2>/dev/null; then
    ok "and tells the proof to ask build-dmg for --notarise"
else
    fail "the import does not set VOXATL_NOTARISE, so the proof would build an ad-hoc image and the certificate would sign nothing"
fi
if [ ! -e "$work/developer-id.p12" ]; then
    ok "and leaves no decoded certificate on disk"
else
    fail "the decoded .p12 is still at $work/developer-id.p12"
fi
if [ -s "$work/keychains.before" ]; then
    ok "and saves the search list it is about to change"
else
    fail "the login keychain's search list was not saved, so the teardown cannot put it back"
fi

SEC_IDENTITY='Apple Development: Someone (ABCDE12345)'
run_import
if [ "$rc" -ne 0 ] && grep -q 'Developer ID Application identity' "$work/out"; then
    ok "an Apple Development certificate is refused by name, not signed with"
else
    fail "a keychain holding no Developer ID identity is not refused (exit $rc: $(tail -1 "$work/out"))"
fi
if ! grep -q '^SIGN_IDENTITY=' "$work/env" 2>/dev/null; then
    ok "and no identity is exported for build-dmg to sign with"
else
    fail "a refused import still exported SIGN_IDENTITY ($(cat "$work/env"))"
fi

SEC_IDENTITY="$developer_id"
P12_B64=""
run_import
if [ "$rc" -ne 0 ] && grep -q 'DEVELOPER_ID_P12 is empty' "$work/out" && ! grep -q create-keychain "$SEC_LOG"; then
    ok "a missing certificate secret is refused before the keychain is made"
else
    fail "an empty secrets.DEVELOPER_ID_P12 is not refused before any keychain work (exit $rc: $(tail -1 "$work/out"))"
fi
P12_B64="$(printf 'certificate bytes\n' | base64)"

P12_PASSWORD=""
run_import
if [ "$rc" -ne 0 ] && grep -q 'DEVELOPER_ID_PASSWORD is empty' "$work/out" && ! grep -q create-keychain "$SEC_LOG"; then
    ok "a missing .p12 password is refused before the keychain is made"
else
    fail "an empty secrets.DEVELOPER_ID_PASSWORD is not refused early (exit $rc: $(tail -1 "$work/out"))"
fi
P12_PASSWORD='p12-password'

APPLE_APP_PASSWORD=""
run_import
if [ "$rc" -ne 0 ] && grep -q 'APPLE_APP_PASSWORD is empty' "$work/out" && ! grep -q create-keychain "$SEC_LOG"; then
    ok "missing notary credentials are refused before a certificate is imported"
else
    fail "an empty secrets.APPLE_APP_PASSWORD is not refused early (exit $rc: $(tail -1 "$work/out"))"
fi
APPLE_APP_PASSWORD='app-password'

# ---- the teardown, executed --------------------------------------------------
printf '/Users/tester/Library/Keychains/login.keychain-db\n' > "$work/keychains.before"
printf 'decoded certificate\n' > "$work/developer-id.p12"
: > "$SEC_LOG"
rc=0
( cd "$work" && PATH="$stub:$PATH" RUNNER_TEMP="$work" SEC_LOG="$SEC_LOG" \
    bash "$work/cleanup.sh" ) > "$work/cleanup.out" 2>&1 || rc=$?
if [ "$rc" -eq 0 ]; then
    ok "the teardown succeeds with the keychain and its saved search list"
else
    fail "the teardown failed (exit $rc: $(tail -1 "$work/cleanup.out"))"
fi
if grep -q "^list-keychains -d user -s /Users/tester/Library/Keychains/login.keychain-db$" "$SEC_LOG"; then
    ok "and puts the login keychain back as the search list"
else
    fail "the search list is not restored, so this Mac keeps a path to a deleted keychain ($(cat "$SEC_LOG"))"
fi
restore_line="$(grep -n '^list-keychains -d user -s /Users/tester' "$SEC_LOG" | cut -d: -f1)"
delete_line="$(grep -n "^delete-keychain $keychain" "$SEC_LOG" | cut -d: -f1)"
if [ -n "$restore_line" ] && [ -n "$delete_line" ] && [ "$restore_line" -lt "$delete_line" ]; then
    ok "and restores it before the keychain is deleted, not after"
else
    fail "the search list is restored after the keychain is gone (restore at ${restore_line:-none}, delete at ${delete_line:-none})"
fi
if [ ! -e "$work/developer-id.keychain-db" ] && [ ! -e "$work/developer-id.p12" ] \
        && [ ! -e "$work/keychains.before" ]; then
    ok "and leaves neither the certificate, the keychain nor the saved list behind"
else
    fail "the teardown left files in $work: $(ls "$work" | tr '\n' ' ')"
fi
: > "$SEC_LOG"
rc=0
( cd "$work" && PATH="$stub:$PATH" RUNNER_TEMP="$work" SEC_LOG="$SEC_LOG" \
    bash "$work/cleanup.sh" ) > "$work/cleanup2.out" 2>&1 || rc=$?
if [ "$rc" -eq 0 ] && ! grep -q '^list-keychains' "$SEC_LOG"; then
    ok "and a second run with nothing to restore is a no-op, not a failure"
else
    fail "the teardown fails when the keychain was already removed (exit $rc: $(tail -1 "$work/cleanup2.out"))"
fi

# ---- the switch in the proof script -----------------------------------------
flags_fn="$(awk '/^packaging_flags\(\) \{/{found=1} found{print} found&&/^\}/{exit}' \
    "$root/tools/headless_proof.sh")"
if [ -n "$flags_fn" ]; then
    ok "the proof decides its extra build-dmg arguments in one place"
else
    fail "tools/headless_proof.sh has no packaging_flags function to read"
fi
on="$(VOXATL_NOTARISE=1 bash -c "$flags_fn
packaging_flags")"
if [ "$on" = " --notarise" ]; then
    ok "and asks for --notarise when the keychain step set the switch"
else
    fail "VOXATL_NOTARISE=1 does not add --notarise (got '$on')"
fi
off="$(env -u VOXATL_NOTARISE bash -c "$flags_fn
packaging_flags")"
if [ -z "$off" ]; then
    ok "and asks for nothing when it is unset, so the ad-hoc image is the default"
else
    fail "an unset switch still asks build-dmg for something (got '$off')"
fi
if grep -q -- '--no-install \$pkg_flags' "$root/tools/headless_proof.sh"; then
    ok "and the packaging call is the only place those arguments arrive"
else
    fail "the proof's build-dmg call does not pass the switch's arguments (expected --no-install \$pkg_flags)"
fi

# ---- the release gate, executed ----------------------------------------------
# Same move as the import: the step body is run in a scratch tree with a stub
# verifier, so the flag, the image and the fact that a refusal fails the step are
# decided here rather than on a Mac with a certificate.
gate_tree="$work/gate"
mkdir -p "$gate_tree/tools"
cat > "$gate_tree/tools/verify-image.sh" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" > "$VERIFY_ARGS"
exit "${VERIFY_RC:-0}"
STUB
chmod +x "$gate_tree/tools/verify-image.sh"
printf '%s\n' "$release_body" > "$gate_tree/step.sh"
run_gate() {
    rc=0
    ( cd "$gate_tree" && VERIFY_ARGS="$gate_tree/args" VERIFY_RC="$1" \
        bash "$gate_tree/step.sh" ) > "$gate_tree/out" 2>&1 || rc=$?
}
run_gate 0
if [ "$(cat "$gate_tree/args" 2>/dev/null)" = "--release dist/VoxAtl.dmg" ]; then
    ok "and asks the verifier about the built image, in release mode"
else
    fail "the release gate does not run --release on dist/VoxAtl.dmg (args: $(cat "$gate_tree/args" 2>/dev/null))"
fi
if [ "$rc" -eq 0 ]; then
    ok "and a release image passes it"
else
    fail "the release gate refuses the image this run built (exit $rc: $(tail -1 "$gate_tree/out"))"
fi
run_gate 1
if [ "$rc" -ne 0 ]; then
    ok "and a refusal fails the run, so no dispatch selects the image"
else
    fail "the release gate's refusal does not fail the step"
fi

summary
[ "$failures" -eq 0 ]
