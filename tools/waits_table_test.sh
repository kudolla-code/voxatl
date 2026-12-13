#!/usr/bin/env bash
# The waits table in native/README.md, held to the call sites it claims to list.
#
#     bash tools/waits_table_test.sh        (exit 0 = every check passed)
#
# The table's first line says it is `tools/build-dmg.sh` plus the modules it
# sources — `tools/host-step.sh`, `tools/legacy-step.sh` and
# `tools/hdiutil-step.sh` — and it earns that only while every
# `run_within_ceiling`, `watch_slow` and `watch_slow_quiet` call site has a row.
# A launch guarded by `if` counts: a step that asks whether its wait came back
# early is still waiting on something, and the mount in `tools/hdiutil-step.sh`
# is written that way.
# When it did not, four unbounded validators were missing from a table a person
# reads to know what a stalled run is waiting on — and nothing failed.
#
# Two invariants, and the second is what makes the first more than a wish. Each
# call site is named by a token only its own line carries, and every token has to
# be in the scripts and be matched by a row; and the number of call sites has to
# equal the number of tokens. So a launch added without a row fails on the count,
# and a launch that replaced another fails on the missing token — the mapping
# cannot be satisfied by editing one entry.
#
# A row with no call site is not a failure: the table also lists launches that
# are not supervised — notarytool, `spctl`, `codesign --sign`, the cmake
# configure, the image's installer and the verifier — and this suite says nothing
# about them.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
. "$root/tools/keep-logs.sh"
checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\nwaits table  %d checks, %d failures\n' "$checks" "$failures"; }

work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-waits.XXXXXX")" && pwd -P)"
trap 'keep_logs_if_failed "$failures" "$work"; rm -rf "$work"' EXIT

readme="$root/native/README.md"
scripts="$root/tools/build-dmg.sh $root/tools/host-step.sh $root/tools/legacy-step.sh $root/tools/hdiutil-step.sh"

# The first column of every row in the waits table, one row per line. Read from
# the heading rather than from a line number, so a section added above it cannot
# move the answer.
awk '/^\| *Waited on *\|/ { rows = 1; next }
     rows && /^\|/ { print; next }
     rows { exit }' "$readme" > "$work/rows"
if [ -s "$work/rows" ]; then
    ok "the waits table is in native/README.md and has rows"
else
    fail "native/README.md has no waits table: the header '| Waited on |' is not there"
fi
cut -d'|' -f2 "$work/rows" > "$work/names"

# One line per supervised launch: the token only its call site carries, then the
# text a row has to name. The token is chosen from the line itself, not from the
# command it runs, because two call sites run the same command — the app's
# `codesign --verify` and the installed copy's.
cat > "$work/sites" <<'SITES'
$build_slow_after|the cmake build
codesign --verify $bundle|codesign --verify
$ranges_dump|host_test --ranges
/tmp/voxatl-host_test.log|`host_test`
/tmp/voxatl-host_state.log|host_test --state
hdiutil attach -readonly|hdiutil attach
hdiutil detach "$mnt" -force|hdiutil detach
codesign --verify $app|codesign --verify
hdiutil create $dmg|hdiutil create
xcrun stapler staple|stapler staple
xcrun stapler validate|stapler validate
copying the app to $target|the app copy
codesign --verify $target|codesign --verify
staging the 10.11 AU|Intel pair staging
staging the 10.11 VST3|Intel pair staging
xcrun notarytool history|notarytool history
notarytool submit "$dmg"|`xcrun notarytool submit --wait --timeout`
intel-probe.log|Rosetta probe
legacy-auval.log|Intel `auval`
voxatl-legacy-host_test.log|Intel `host_test`
SITES
mapped="$(grep -c . "$work/sites")"

sites=0
for file in $scripts; do
    n="$(grep -cE '^[[:space:]]*(if[[:space:]]+)?(watch_slow|watch_slow_quiet|run_within_ceiling)[[:space:]]' "$file")"
    sites=$((sites + n))
done
if [ "$sites" -eq "$mapped" ]; then
    ok "every supervised launch has an entry: $sites call site(s), $mapped mapped"
else
    fail "build-dmg.sh and its sourced steps have $sites supervised launch(es) and this suite maps $mapped: a new call site needs a row in the waits table and an entry here"
fi

# The per-site checks. Read as token|needle, so a token may contain spaces.
listed=""
named=0
while IFS='|' read -r token needle; do
    [ -n "$token" ] || continue
    if grep -qF -- "$token" $scripts 2>/dev/null; then
        listed="${listed}${token}
"
    else
        fail "no call site carries '$token' any more: the mapping names a launch that is gone, or a token that was edited with it"
    fi
    if grep -Fq -- "$needle" "$work/names"; then
        named=$((named + 1))
    else
        fail "the waits table has no row naming '$needle', which '$token' waits on: a run that stalls there is not explained by the table"
    fi
done < "$work/sites"
missing="$(printf '%s' "$listed" | grep -c . || true)"
[ "$missing" -eq "$mapped" ] && ok "and each mapped launch's token is in one of the two scripts"
if [ "$named" -eq "$mapped" ]; then
    ok "and a row names every one of them"
else
    fail "only $named of $mapped launches are named by a row"
fi

summary
[ "$failures" -eq 0 ]
