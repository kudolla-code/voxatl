#!/usr/bin/env bash
# Every suite in tools/ is run by a step in a workflow and named in the README.
#
#     bash tools/gate_wiring_test.sh        (exit 0 = every check passed)
#
# A suite no job runs is a file, not a gate: tools/legacy_swap_test.sh tested the
# restore a cancelled packaging run owes a Mac and was executed by nothing, so
# the regression it covers could only be found by cancelling a run by hand. A
# suite no bullet names is the same failure one step later — the person who would
# have wired it cannot find it. Neither mistake is visible from any one workflow,
# which is why this reads all of them.
#
# The workflows are grepped for `bash tools/<name>` rather than the plain name:
# a `pull_request.paths` entry is how these files usually appear, and an entry is
# not a step. One name that is not in the tree has to come back uncovered, or a
# grep that matched everything would pass this file too.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\ngate_wiring  %d checks, %d failures\n' "$checks" "$failures"; }

step_in() { # step_in <tools/name.sh> -> the workflow whose step runs it, if any
    grep -lF "bash tools/$1" "$root"/.github/workflows/*.yml 2>/dev/null \
        | head -1 | sed "s|$root/.github/workflows/||"
}
named_in() { # named_in <tools/name.sh>
    grep -qF "tools/$1" "$root/native/README.md"
}

for suite in "$root"/tools/*_test.sh; do
    name="$(basename "$suite")"
    where="$(step_in "$name")"
    if [ -n "$where" ]; then
        ok "$name is run by a step in $where"
    else
        fail "$name is run by no step in any workflow: nothing executes it"
    fi
    if named_in "$name"; then
        ok "$name is named in native/README.md"
    else
        fail "$name is in no bullet of native/README.md: nobody reading it finds this"
    fi
done

# The control, so the two lookups above are known to be able to answer "no".
if [ -z "$(step_in no_such_suite_test.sh)" ] && ! named_in no_such_suite_test.sh
then
    ok "a suite that is not in the tree is found in no step and no bullet"
else
    fail "a name that exists nowhere was reported as wired"
fi

summary
[ "$failures" -eq 0 ]
