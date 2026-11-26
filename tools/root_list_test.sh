#!/usr/bin/env bash
# Proves the image's root list stays one list: tools/verify-image.sh's
# root_expected, read by the packaging run before it builds the image and by
# tools/clean_install_test.sh against the volume, on fixture stages where each
# case is a disagreement a hand edit would otherwise leave behind.
#
#     bash tools/root_list_test.sh        (exit 0 = every check passed)
#
# The two directions the verifier's own check cannot see are the cases here: a
# name the build stages that the list lacks, which is an image refused at the end
# of a twenty-minute run, and a name the list keeps that the build has stopped
# staging, which is an entry a stray could ride in under. Both stages are built
# from the real array, so a list that gains or loses a name moves the fixtures
# with it and only a broken check fails. The last checks hold build-dmg.sh to
# calling the check once, before the image is made.
#
# What it proves is the comparison, not the run: a real stage, a built image and a
# mounted volume are tools/packaging_gates_test.sh's job.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
. "$root/tools/root-list.sh"

work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-root-list.XXXXXX")"
checks=0
failures=0

cleanup() { rm -rf "$work"; }
trap cleanup EXIT

ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }

verifier="$root/tools/verify-image.sh"

# stage_names <dir>: one entry per line of stdin, a trailing slash making a
# directory of it — `ls -A` reads the names, and Plug-Ins-10.11 has to be a
# directory for the conditional allowance to see it. Read a line at a time because
# two of the verifier's names have spaces in them.
stage_names() {
    local dir="$1" name
    mkdir -p "$dir"
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        case "$name" in
            */) mkdir -p "${dir}/${name%/}" ;;
            *)  : > "$dir/$name" ;;
        esac
    done
}
# run_check <dir> <record>: runs the check on that stage, leaving its status in
# $rc and its words in $said — silence being the half a disagreement would hide in.
run_check() { # run_check <dir> <record> -> status in $rc, output in $said
    rc=0
    said="$(stage_root_check "$1" "$2" "$verifier")" || rc=$?
}

names="$(root_allowlist "$verifier" root_expected)"
count="$(printf '%s\n' "$names" | sed '/^$/d' | wc -l | tr -d ' ')"
if [ "$count" -ge 5 ]; then
    ok "the verifier's root list could be read ($count names)"
else
    fail "the verifier's root list could be read ($count names)"
fi
if printf '%s\n' "$names" | grep -qxF CHECKS.txt \
    && printf '%s\n' "$names" | grep -qxF VoxAtl.app; then
    ok "and it holds the record and the app, so the parse found the array and not a line near it"
else
    fail "the parse missed names the array holds: $(printf '%s ' $names)"
fi
# The control: an array the file does not have is no names at all, which is what
# every case below would read as agreement if the scan had matched anything.
if [ -z "$(root_allowlist "$verifier" no_such_array)" ]; then
    ok "an array the verifier does not have reads as no names"
else
    fail "a name the verifier does not have was reported as a list"
fi

printf '%s\n' "$names" | stage_names "$work/agrees"
run_check "$work/agrees" CHECKS.txt
if [ "$rc" -eq 0 ] && [ -z "$said" ]; then
    ok "a stage holding exactly the list passes, and says nothing"
else
    fail "a stage holding exactly the list was refused ($rc): $(printf '%s' "$said" | tr '\n' '|')"
fi

# A name the build adds and the list does not have: the direction that costs the
# run its last step today, and nothing before the image caught it.
{ printf '%s\n' "$names"; printf '%s\n' leftover-helper.sh; } \
    | stage_names "$work/extra"
run_check "$work/extra" CHECKS.txt
if [ "$rc" -ne 0 ] && printf '%s\n' "$said" | grep -qF 'leftover-helper.sh'; then
    ok "a name the build stages and the list lacks is refused, named"
else
    fail "a name the list lacks was not refused by name ($rc): $(printf '%s' "$said" | tr '\n' '|')"
fi

# A name the list keeps and the build has stopped staging: nothing in the verifier
# can see it, because its check only refuses what the volume holds.
dropped="$(printf '%s\n' "$names" | grep -vx CHECKS.txt | head -1)"
printf '%s\n' "$names" | grep -vxF "$dropped" | stage_names "$work/missing"
run_check "$work/missing" CHECKS.txt
if [ "$rc" -ne 0 ] && printf '%s\n' "$said" | grep -qF "$dropped"; then
    ok "a name the list keeps and the build stopped staging is refused, named ($dropped)"
else
    fail "a name nothing stages was not refused by name ($rc): $(printf '%s' "$said" | tr '\n' '|')"
fi

# --no-checks writes the other record name into the same slot, and the verifier
# refuses such an image before it mounts one, so the name this run wrote is the
# allowed one rather than the name on the list.
printf '%s\n' "$names" | grep -vx CHECKS.txt | stage_names "$work/no-checks"
: > "$work/no-checks/CHECKS-NOT-RUN.txt"
run_check "$work/no-checks" CHECKS-NOT-RUN.txt
if [ "$rc" -eq 0 ] && [ -z "$said" ]; then
    ok "a --no-checks stage passes with its own record name in place of the list's"
else
    fail "a --no-checks stage was refused ($rc): $(printf '%s' "$said" | tr '\n' '|')"
fi
run_check "$work/no-checks" CHECKS.txt
if [ "$rc" -ne 0 ]; then
    ok "and the same stage under the list's record name is refused, both ways round"
else
    fail "a stage without CHECKS.txt passed while the caller named CHECKS.txt"
fi

# The 10.11 pair: allowed where the stage holds it, as the verifier appends it
# only for a volume that carries it, and required nowhere.
{ printf '%s\n' "$names"; printf '%s\n' 'Plug-Ins-10.11/'; } \
    | stage_names "$work/legacy"
run_check "$work/legacy" CHECKS.txt
if [ "$rc" -eq 0 ] && [ -z "$said" ]; then
    ok "a stage carrying Plug-Ins-10.11 passes, and one without it did above"
else
    fail "a stage carrying Plug-Ins-10.11 was refused ($rc): $(printf '%s' "$said" | tr '\n' '|')"
fi

# And the call the run makes: once, before the image is written, with the module
# sourced. A check nothing calls is a file.
calls="$(grep -c 'stage_root_check dist/stage "\$stamp_name" tools/verify-image.sh' \
    "$root/tools/build-dmg.sh" || true)"
if [ "${calls:-0}" -eq 1 ]; then
    ok "build-dmg.sh calls the check once, on the stage and the record it wrote"
else
    fail "build-dmg.sh calls the check ${calls:-0} time(s), not once"
fi
call_at="$(grep -n 'stage_root_check dist/stage' "$root/tools/build-dmg.sh" | cut -d: -f1 | head -1)"
image_at="$(grep -n 'hdiutil create -volname VoxAtl' "$root/tools/build-dmg.sh" | cut -d: -f1 | head -1)"
if [ -n "$call_at" ] && [ -n "$image_at" ] && [ "$call_at" -lt "$image_at" ]; then
    ok "before the image is made, so the run stops with the two names rather than at its last check"
else
    fail "the check is not before 'hdiutil create' (call ${call_at:-none}, image ${image_at:-none})"
fi
if grep -qxF '. "$root/tools/root-list.sh"' "$root/tools/build-dmg.sh"; then
    ok "and the run sources the module that defines it"
else
    fail "build-dmg.sh does not source tools/root-list.sh"
fi

printf '\nroot list  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
