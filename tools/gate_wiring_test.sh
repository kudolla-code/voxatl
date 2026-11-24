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
# The third question needs both halves at once: a suite wired into a job is a
# gate only on the changes that job's `pull_request.paths` let through, so a job
# that runs `guard_pin_test.sh` and lists every suite but not `aax_validate.py`
# never fires when the parser it guards changes. What a suite is about is
# read from its own text — the files it names under tools/, since a suite that
# reads
# a script says so — and each has to be reached by some entry of the workflow
# that runs it. Only a job that lists paths can miss one.
#
# None of these mistakes is visible from any one workflow, which is why this
# reads all of them. Each step's `run:` text is read out of the YAML and grepped
# for `bash tools/<name>`: a step is what executes a suite, and a paths entry or
# a comment in the file is not one. One name that is not in the tree has to come
# back uncovered, or a grep that matched everything would pass this file too.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\ngate_wiring  %d checks, %d failures\n' "$checks" "$failures"; }

# The run text of every step, one file per workflow, extracted once: a workflow
# named in a comment is not a step, and the YAML is the only place that knows
# which strings the job actually executes.
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
runs="$tmp/runs"; paths="$tmp/paths"; mkdir -p "$runs" "$paths"
for wf in "$root"/.github/workflows/*.yml; do
    ruby -ryaml -e '
        w = YAML.load_file(ARGV[0])
        jobs = w["jobs"]
        Array(jobs.is_a?(Hash) ? jobs.values : nil).each do |job|
            Array(job.is_a?(Hash) ? job["steps"] : nil).each do |step|
                puts step["run"] if step.is_a?(Hash) && step["run"]
            end
        end
    ' "$wf" > "$runs/$(basename "$wf")"
    ruby -ryaml -e '
        w = YAML.load_file(ARGV[0])
        on = w["on"] || w[true]
        pr = on.is_a?(Hash) ? on["pull_request"] : nil
        Array(pr.is_a?(Hash) ? pr["paths"] : nil).each { |p| puts p }
    ' "$wf" > "$paths/$(basename "$wf")"
done

# The command has to start the line, after indentation: a comment that mentions
# it, or an `echo` of it, is not a step that runs it.
step_in() { # step_in <tools/name.sh> -> each workflow whose step runs it
    for f in "$runs"/*; do
        awk -v cmd="bash tools/$1" '
            { sub(/^[[:space:]]+/, "")
              if ($0 == cmd || index($0, cmd " ") == 1 \
                  || index($0, cmd "|") == 1) { found = 1; exit } }
            END { exit !found }
        ' "$f" && basename "$f"
    done
}
named_in() { # named_in <tools/name.sh>
    grep -qF "tools/$1" "$root/native/README.md"
}
paths_of() { # paths_of <workflow file> -> its pull_request path entries
    if [ -f "$paths/$(basename "$1")" ]; then
        cat "$paths/$(basename "$1")"
        return 0
    fi
    ruby -ryaml -e '
        w = YAML.load_file(ARGV[0])
        on = w["on"] || w[true]
        pr = on.is_a?(Hash) ? on["pull_request"] : nil
        Array(pr.is_a?(Hash) ? pr["paths"] : nil).each { |p| puts p }
    ' "$1"
}

# What a suite is about is the files a change would land in: the suite itself,
# and every script it names under tools/. A suite that reads a script says so,
# which is why the text is enough — and a sibling test it names is not a subject,
# or every suite would be about every other one. Names that are not in the tree
# are prose, not paths.
about_of() { # about_of <suite> -> one path per line
    { printf 'tools/%s\n' "$1"
      grep -oE 'tools/[A-Za-z0-9_.-]+' "$root/tools/$1"
    } | sort -u | while IFS= read -r path; do
        case "$path" in *_test.sh) continue ;; esac
        [ -e "$root/$path" ] && printf '%s\n' "$path"
    done
}

# A paths entry is a glob: `tools/**` reaches tools/verify-image.sh and
# `index.html` reaches only itself. case does the matching, which is why this
# needs no translation from the YAML's spelling.
covers() { # covers <entry> <path>
    case "$2" in $1) return 0 ;; esac
    return 1
}
wakes_on() { # wakes_on <workflow file> <path> -> the entry that reaches it
    while IFS= read -r entry; do
        [ -n "$entry" ] || continue
        if covers "$entry" "$2"; then
            printf '%s\n' "$entry"
            return 0
        fi
    done <<< "$(paths_of "$1")"
    return 1
}

for suite in "$root"/tools/*_test.sh; do
    name="$(basename "$suite")"
    where="$(step_in "$name" | head -1)"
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
    # The same question one step further out: a suite wired into a job whose
    # paths miss the files it guards never fires on the change it exists for.
    # Only a job that lists paths can miss one, so a suite run solely by jobs
    # that do not (no pull_request trigger, or no paths) is asked nothing — and
    # every job that runs it is asked, since one of them reaching the file is
    # enough to wake something.
    listing=""
    for wf in $(step_in "$name"); do
        [ -n "$(paths_of "$root/.github/workflows/$wf")" ] \
            && listing="$listing $wf"
    done
    if [ -n "$listing" ]; then
        missing=""
        about="$(about_of "$name")"
        while IFS= read -r subject; do
            [ -n "$subject" ] || continue
            reached=0
            for wf in $listing; do
                if wakes_on "$root/.github/workflows/$wf" "$subject" \
                    > /dev/null
                then
                    reached=1
                    break
                fi
            done
            [ "$reached" -eq 1 ] || missing="$missing${missing:+, }$subject"
        done <<< "$about"
        if [ -z "$missing" ]; then
            ok "${listing# }'s paths reach the $(printf '%s\n' "$about" | wc -l \
                | tr -d ' ') file(s) $name is about"
        else
            fail "${listing# } runs $name, which is about $missing, and none of its pull_request paths reaches that: a change there wakes nothing"
        fi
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

# An action named by a tag can change under a commit that was reviewed, so every
# `uses:` names a commit. The token is the other half of the same question: with
# no `permissions:` block a job takes the repository default, and these jobs only
# read what they checked out.
pinned() { # pinned <owner/repo@ref> -> 0 when the ref is a commit
    printf '%s\n' "$1" | grep -qE \
        '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@[0-9a-f]{40}$'
}
action_of() { # action_of <uses line>
    printf '%s\n' "$1" | sed -e 's/^[[:space:]]*//' -e 's/^- //' \
        -e 's/^uses:[[:space:]]*//' -e 's/[[:space:]]*#.*$//'
}
for wf in "$root"/.github/workflows/*.yml; do
    w="$(basename "$wf")"
    while IFS= read -r found; do
        [ -n "$found" ] || continue
        text="$(action_of "${found#*:}")"
        if pinned "$text"; then
            ok "$w pins $text by commit"
        else
            fail "$w takes $text by tag, so what runs can change under this commit"
        fi
    done <<< "$(grep -nE '^[[:space:]]*(-[[:space:]]+)?uses:' "$wf")"
    if awk '
        /^permissions:[[:space:]]*$/ { inside = 1; next }
        /^[^[:space:]#]/           { inside = 0 }
        inside && /^[[:space:]]+contents:[[:space:]]*read[[:space:]]*$/ { found = 1 }
        END { exit !found }
    ' "$wf"; then
        ok "$w asks for contents: read and no more"
    else
        fail "$w has no top-level permissions: contents: read, so its job takes the default token"
    fi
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
# The reach check is only worth its lines if it can say no as well as yes, on
# YAML it has not seen: one entry, asked for a file under it and one beside it.
printf 'on:\n  pull_request:\n    paths: ["native/**"]\n' > "$tmp/one.yml"
if wakes_on "$tmp/one.yml" native/README.md > /dev/null \
   && ! wakes_on "$tmp/one.yml" tools/verify-image.sh > /dev/null; then
    ok "a job listing native/** is reached by native/README.md and not by a tool"
else
    fail "the reach check answers the same for a covered file and an uncovered one"
fi
if ! pinned "actions/checkout@v4" \
   && pinned "actions/checkout@11d5960a326750d5838078e36cf38b85af677262"; then
    ok "a tag is not taken for a commit, and a commit is not taken for a tag"
else
    fail "the pin check cannot tell a tag from a commit"
fi

summary
[ "$failures" -eq 0 ]
