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
# never fires when the parser it guards changes. What a suite is about is read
# from its own text — its own file, the files it names under tools/ and under
# .github/ (a workflow whose step it reads, the Dependabot config it parses) —
# and every one of them has to be reached by some entry of a workflow that runs
# it: one reached and two missed leaves two changes nobody answers for. Only a
# job that lists paths can miss one,
# and a job with no pull_request trigger misses every commit: a suite run only
# by one is unwired however its paths read. A suite no runner may execute says
# so with `# MANUAL:` in its own header, which is the only way out.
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
# A job's pull_request trigger has three answers, and the reach question needs
# all three: no trigger, a trigger that names no paths (wakes on every pull
# request), and a trigger that names paths. The first line of each cache file is
# the answer, the rest are the entries.
pr_of() { # pr_of <workflow file> -> none | all | paths, then its entries
    ruby -ryaml -e '
        w = YAML.load_file(ARGV[0])
        on = w["on"] || w[true]
        pr = nil
        if on.is_a?(Hash) && on.key?("pull_request")
            pr = on["pull_request"] || {}
        elsif on.is_a?(Array) && on.include?("pull_request")
            pr = {}
        end
        if pr.nil?
            puts "none"
        else
            entries = Array(pr.is_a?(Hash) ? pr["paths"] : nil)
            puts(entries.empty? ? "all" : "paths")
            entries.each { |e| puts e }
        end
    ' "$1"
}
trigger_of() { # trigger_of <workflow file> -> none | all | paths
    if [ -f "$prs/$(basename "$1")" ]; then
        head -n 1 "$prs/$(basename "$1")"
    else
        pr_of "$1" | head -n 1
    fi
}
prs="$tmp/prs"
runs="$tmp/runs"; mkdir -p "$runs" "$prs"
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
    pr_of "$wf" > "$prs/$(basename "$wf")"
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
# A suite that no runner may execute says so in its own header. This is the only
# way out of the reach check — a list here would be a place to hide — and the
# marker is in the suite, where the reason is.
declares_manual() { # declares_manual <tools/name.sh>
    grep -qE '^# *MANUAL:' "$root/tools/$1"
}
named_in() { # named_in <tools/name.sh>
    grep -qF "tools/$1" "$root/native/README.md"
}
paths_of() { # paths_of <workflow file> -> its pull_request path entries
    if [ -f "$prs/$(basename "$1")" ]; then
        tail -n +2 "$prs/$(basename "$1")"
    else
        pr_of "$1" | tail -n +2
    fi
}

# What a suite is about is the files a change would land in: the suite itself,
# every script it names under tools/, and any workflow it reads a step out of —
# the three pin suites run the body of a step in the file they name. A suite
# that reads one says so, which is why the text is enough — and a sibling test
# it names is not a subject, or every suite would be about every other one.
# Names that are not in the tree are prose, not paths.
about_of() { # about_of <suite> -> one path per line
    { printf 'tools/%s\n' "$1"
      grep -oE 'tools/[A-Za-z0-9_.-]+' "$root/tools/$1"
      grep -oE '\.github/(workflows/)?[A-Za-z0-9_.-]+' "$root/tools/$1"
    } | sort -u | while IFS= read -r path; do
        case "$path" in
            "tools/$1") ;;            # the suite's own file is one of its subjects
            *_test.sh) continue ;;    # a sibling it mentions in passing is not
        esac
        # A file, so a directory it names — `.github/workflows` — is not one.
        [ -f "$root/$path" ] && printf '%s\n' "$path"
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
# A suite about three files is guarded only when a change to any of them fires a
# job that runs it: reaching one says nothing about the other two, and the two
# are exactly the changes that would pass unnoticed. So the answer is the
# list of subjects no job reaches, not whether some job reached something.
unreached() { # unreached <workflow files> <subjects> -> the subjects none reaches
    local wf subject found missing=""
    while IFS= read -r subject; do
        [ -n "$subject" ] || continue
        found=""
        for wf in $1; do
            if wakes_on "$wf" "$subject" > /dev/null; then
                found=1
                break
            fi
        done
        [ -n "$found" ] || missing="$missing${missing:+, }$subject"
    done <<< "$2"
    printf '%s' "$missing"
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
    # paths miss a file it guards never fires on the change to that file. A job
    # that names no paths wakes on every pull request, so one of those is enough;
    # otherwise every job that lists paths is asked, and each of the suite's
    # subjects has to be reached by one of them.
    fires_always=0
    listing=""
    for wf in $(step_in "$name"); do
        case "$(trigger_of "$root/.github/workflows/$wf")" in
            all) fires_always=1 ;;
            paths) listing="$listing $wf" ;;
        esac
    done
    # A job that runs on tags and dispatch only never sees a commit, so a suite
    # wired into nothing else cannot fire on the change it guards — the third way
    # of being unwired, and the one a paths list cannot show.
    wheres="$(step_in "$name" | tr '\n' ' ')"
    pr_triggers=0
    for wf in $wheres; do
        [ "$(trigger_of "$root/.github/workflows/$wf")" = "none" ] \
            || pr_triggers=$((pr_triggers + 1))
    done
    if [ -n "$where" ] && [ "$pr_triggers" -eq 0 ]; then
        if declares_manual "$name"; then
            ok "$name declares itself manual, so no runner can be asked to wake it"
        else
            fail "$name is run only by ${wheres%% }, which has no pull_request trigger: no commit ever runs it"
        fi
    fi
    if [ "$fires_always" -eq 0 ] && [ -n "$listing" ]; then
        about="$(about_of "$name")"
        files=""
        for wf in $listing; do
            files="$files $root/.github/workflows/$wf"
        done
        missing="$(unreached "$files" "$about")"
        if [ -z "$missing" ]; then
            ok "${listing# }'s paths reach all $(printf '%s\n' "$about" \
                | wc -l | tr -d ' ') file(s) $name is about"
        else
            fail "${listing# } runs $name, and no pull_request path reaches $missing: a change there wakes the suite nowhere"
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
# no `permissions:` block a job takes the repository default, and these jobs
# only read what they checked out.
pinned() { # pinned <owner/repo@ref> -> 0 when the ref is a commit
    printf '%s\n' "$1" | grep -qE \
        '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@[0-9a-f]{40}$'
}
action_of() { # action_of <uses line>
    printf '%s\n' "$1" | sed -e 's/^[[:space:]]*//' -e 's/^- //' \
        -e 's/^uses:[[:space:]]*//' -e 's/[[:space:]]*#.*$//'
}
# Dependabot rewrites the version in the same-line comment as it moves a SHA, and
# nothing else: a pin without one is bumped without a reviewer being told which
# release it moved to. The comment is part of the pin for that reason.
version_of() { # version_of <uses line> -> v4.1.2, when the comment names one
    printf '%s\n' "$1" | sed -n 's/^[^#]*#[[:space:]]*\(v[0-9][0-9.]*\).*$/\1/p'
}

# A block that grants `contents: read` and `issues: write` is not a read-only
# token, so both halves are read: the scope that must be there, and every scope
# that hands out a write. `permissions: write-all` is that grant in one line.
scopes_of() { # scopes_of <workflow file> -> READ / WRITE <scope> lines
    awk '
        /^permissions:[[:space:]]*write-all[[:space:]]*$/ { print "WRITE write-all"; next }
        /^permissions:[[:space:]]*$/ { inside = 1; next }
        /^[^[:space:]#]/ { inside = 0 }
        inside && /^[[:space:]]+contents:[[:space:]]*read[[:space:]]*$/ { read = 1 }
        inside && /^[[:space:]]+[a-z-]+:[[:space:]]*(write|write-all)[[:space:]]*$/ {
            scope = $1; sub(/:.*/, "", scope); print "WRITE " scope
        }
        END { if (read) print "READ" }
    ' "$1"
}
for wf in "$root"/.github/workflows/*.yml; do
    w="$(basename "$wf")"
    while IFS= read -r found; do
        [ -n "$found" ] || continue
        text="$(action_of "${found#*:}")"
        if pinned "$text"; then
            ok "$w pins $text by commit"
            ver="$(version_of "${found#*:}")"
            if [ -n "$ver" ]; then
                ok "$w's $text names $ver for Dependabot and the reviewer"
            else
                fail "$w pins $text with no # vN comment, so nothing says which release it is and Dependabot has no version to move"
            fi
        else
            fail "$w takes $text by tag, so what runs can change under this commit"
        fi
    done <<< "$(grep -nE '^[[:space:]]*(-[[:space:]]+)?uses:' "$wf")"
    read_ok=0
    writes=""
    while IFS= read -r scope; do
        case "$scope" in
            READ) read_ok=1 ;;
            WRITE*) writes="$writes ${scope#WRITE }" ;;
        esac
    done <<< "$(scopes_of "$wf")"
    if [ -n "$writes" ]; then
        fail "$w grants a write scope (${writes# }): these jobs only read what they checked out, so writing is not theirs to hand out"
    elif [ "$read_ok" -eq 1 ]; then
        ok "$w declares contents: read and no write scope"
    else
        fail "$w has no top-level permissions: contents: read, so its job takes the default token"
    fi
done

# Controls below, so the lookups above are known to answer "no" as well as "yes"
# and to have looked somewhere.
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
# Something has to move the pins: a SHA nobody bumps is a dependency that silently
# stops receiving fixes, and the config that bumps it is a file like any other.
dep="$root/.github/dependabot.yml"
if [ -f "$dep" ] && ruby -ryaml -e '
    c = YAML.load_file(ARGV[0])
    e = Array(c["updates"]).find { |u| u.is_a?(Hash) && u["package-ecosystem"] == "github-actions" }
    abort("no github-actions entry") if e.nil?
    abort("directory is #{e["directory"].inspect}") unless e["directory"].to_s == "/"
' "$dep" 2> /dev/null; then
    ok "dependabot.yml asks for github-actions at the repository root"
else
    fail "no .github/dependabot.yml asking for github-actions on /, so the pins are never bumped"
fi

# The reach check is only worth its lines if it can say no as well as yes, on
# YAML it has not seen: one entry, asked for a file under it and one beside it,
# and the three trigger shapes that decide whether the question is asked at all.
printf 'on:\n  pull_request:\n    paths: ["native/**"]\n' > "$tmp/one.yml"
printf 'on:\n  pull_request:\n' > "$tmp/every.yml"
if wakes_on "$tmp/one.yml" native/README.md > /dev/null \
   && ! wakes_on "$tmp/one.yml" tools/verify-image.sh > /dev/null; then
    ok "a job listing native/** is reached by native/README.md and not by a tool"
else
    fail "the reach check answers the same for a covered file and an uncovered one"
fi
# A list that reaches one of two files a suite reads leaves the other silent, so
# the answer is which files are missed, not whether one was reached.
half="$(unreached "$tmp/one.yml" 'native/README.md
tools/verify-image.sh')"
if [ "$half" = "tools/verify-image.sh" ] \
   && [ -z "$(unreached "$tmp/one.yml" 'native/README.md')" ]; then
    ok "a paths list holding half a suite's files names the other half"
else
    fail "the reach check cannot say which of two files a paths list misses (got '$half')"
fi
# A write scope is the half that "contents: read is present" cannot see, so it is
# asked of a fixture that grants one beside it.
printf 'name: f\npermissions:\n  contents: read\n  issues: write\n' > "$tmp/write.yml"
printf 'name: f\npermissions:\n  contents: read\n' > "$tmp/read.yml"
if scopes_of "$tmp/write.yml" | grep -qx 'WRITE issues' \
   && scopes_of "$tmp/read.yml" | grep -qx 'READ' \
   && ! scopes_of "$tmp/read.yml" | grep -q '^WRITE'; then
    ok "a write scope beside contents: read is seen, and a read-only block has none"
else
    fail "the scope reader cannot tell a write grant from a read-only block"
fi
kinds="$(trigger_of "$tmp/one.yml") $(trigger_of "$tmp/every.yml") \
$(trigger_of "$root/.github/workflows/headless-proof.yml")"
if [ "$kinds" = "paths all none" ]; then
    ok "a pull_request with paths, with none, and absent are told apart"
else
    fail "the trigger lookup read '$kinds' for paths, all and none"
fi
# The literal below is the negative control, not a usage: it is the string a
# workflow must not carry, so a grep for `@v4` in this tree finds this line and no
# action that rides a tag.
if ! pinned "actions/checkout@v4" \
   && pinned "actions/checkout@11d5960a326750d5838078e36cf38b85af677262"; then
    ok "a tag is not taken for a commit, and a commit is not taken for a tag"
else
    fail "the pin check cannot tell a tag from a commit"
fi

summary
[ "$failures" -eq 0 ]
