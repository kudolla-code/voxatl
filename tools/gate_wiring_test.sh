#!/usr/bin/env bash
# Every suite in tools/ is run by a step in a workflow, named in the README, and
# every path a workflow says wakes it is still in the tree.
#
#     bash tools/gate_wiring_test.sh        (exit 0 = every check passed)
#
# A suite no job runs is a file, not a gate: tools/legacy_swap_test.sh tested the
# restore a cancelled packaging run owes a Mac and was executed by nothing, so
# the regression it covers could only be found by cancelling a run by hand. A
# suite no bullet names is the same failure one step later — the person who would
# have wired it cannot find it. And a `pull_request.paths` entry for a suite that
# has been renamed or deleted fails nothing by itself: it just stops waking the
# job it was meant to wake, silently, until someone wonders why a change landed
# unguarded.
#
# Neither mistake is visible from any one workflow, which is why this reads all of
# them. The workflows are grepped for `bash tools/<name>` rather than the plain
# name: a paths entry is how these files usually appear, and an entry is not a
# step. One name that is not in the tree has to come back uncovered, or a grep
# that matched everything would pass this file too.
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
paths_of() { # paths_of <workflow> -> its pull_request path entries, one per line
    ruby -ryaml -e '
        w = YAML.load_file(ARGV[0])
        on = w["on"] || w[true]
        pr = on.is_a?(Hash) ? on["pull_request"] : nil
        Array(pr.is_a?(Hash) ? pr["paths"] : nil).each { |p| puts p }
    ' "$1"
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

# A path names a file that has to exist. Globs are skipped — `tools/**` cannot be
# checked for existence and does not need to be — and so is everything outside
# tools/, which this test has nothing to say about.
entries=0
for wf in "$root"/.github/workflows/*.yml; do
    while IFS= read -r entry; do
        [ -n "$entry" ] || continue
        entries=$((entries + 1))
        case "$entry" in *[\*\?\[]*) continue ;; esac
        case "$entry" in tools/*) ;; *) continue ;; esac
        if [ -e "$root/$entry" ]; then
            ok "$(basename "$wf") wakes on $entry, which is in the tree"
        else
            fail "$(basename "$wf") lists $entry in its pull_request paths, and the tree has no such file"
        fi
    done <<< "$(paths_of "$wf")"
done

# Two controls, so the lookups above are known to be able to answer "no" and to
# have looked somewhere.
if [ -z "$(step_in no_such_suite_test.sh)" ] && ! named_in no_such_suite_test.sh
then
    ok "a suite that is not in the tree is found in no step and no bullet"
else
    fail "a name that exists nowhere was reported as wired"
fi
if [ "$entries" -gt 0 ]; then
    ok "read $entries pull_request path entries out of the workflows"
else
    fail "no pull_request path entries were read: the scan is not looking where the paths are"
fi

summary
[ "$failures" -eq 0 ]
