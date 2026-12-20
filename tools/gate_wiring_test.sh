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
# that runs `step_bodies_test.sh` and lists every suite but not `aax_validate.py`
# never fires when the parser it guards changes. What a suite is about is read
# from its own text — its own file, the files it names under tools/, under .github/
# (a workflow whose step it reads, the Dependabot config it parses) and anywhere
# else the tree has committed a file it names, which is why the one suite holding
# the validator's constants to the CMake file is about that file — and every job
# with a `pull_request.paths` list that runs it has to reach every one of them:
# one reached and two missed leaves two changes nobody answers for, and a suite
# two jobs run is only as covered as the job whose list is narrower. A job with
# no `pull_request` trigger misses every commit, so a suite run only by one is
# unwired however its paths read. A suite no runner may execute says so with
# `# MANUAL:` in its own header, which is the only way out.
#
# The reach check answers one direction of the path question. The other is the
# entry that reaches nothing: a `pull_request.paths` line no change needs, left
# behind by a renamed suite or a tree that moved, fails nothing by itself, since
# a path that wakes no gate looks exactly like one that does. So every entry has
# to reach a file the job reads, and what a job reads is wider than what its
# suites are about: a step runs `tools/build-dmg.sh`, which reads the panel's
# `index.html` and, through the counts script it runs, the root `README.md`.
# The read set therefore follows the scripts a step runs to the end of the chain,
# each visited once. `.gitignore` is the one read with no text behind it: a `git
# status` assertion consults the ignore rules without naming the file, so the
# step that makes one reads them.
#
# None of these mistakes is visible from any one workflow, which is why this
# reads all of them. Each step's `run:` text is read out of the YAML and grepped
# for `bash tools/<name>`: a step is what executes a suite, and a paths entry or
# a comment in the file is not one. One name that is not in the tree has to come
# back uncovered, or a grep that matched everything would pass this file too.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
. "$root/tools/keep-logs.sh"   # a failure keeps its logs where a runner can read them
checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\ngate_wiring  %d checks, %d failures\n' "$checks" "$failures"; }

# Ruby is what reads the steps and the paths out of the YAML. Without it every
# workflow parses as empty and the suite fails twenty-five times — every suite
# "run by no step", every paths list "not looking where the paths are" — naming
# the workflows rather than the missing interpreter. It is the suite that would
# report "nothing is wired" for a reason nobody expected, so it refuses first,
# with the message the other YAML-reading suites give.
# A workflow that does not parse is the same failure one layer down: it has no
# steps and no paths to read either, so every last suite reports as unwired and
# no message names the file that broke. It is refused once, by name and with the
# parser's own line, before any of the scans run.
if ! command -v ruby >/dev/null 2>&1; then
    fail "ruby is needed to read the workflows' steps and paths, and is not on PATH"
    summary
    exit 1
fi

# One parse per workflow answers both questions: what its pull_request trigger
# says, and what each step runs. A workflow named in a comment is not a step,
# and the YAML is the only place that knows which strings the job executes.
# A trigger has four answers — none, no paths (wakes on every pull request),
# paths, or a shape this test cannot model — so the first line of the prs file is
# the answer and the rest are the entries; the runs file holds each step's `run:`
# text unstripped, since a multi-line body's lines are commands at the column a
# runner would give them. `paths-ignore:` excludes a set rather than naming one,
# and `branches:` says which base branch the run fires for: read as "no paths",
# either would credit the job with a reach no run gives it, so both are reported
# as unmodelled and a workflow carrying one is refused by the check below rather
# than asked the reach question. `types:` is modelled where it keeps the events a
# push fires — `opened`, `synchronize`, `reopened` — because a list without
# `synchronize` never runs on a push to an open pull request, and `[closed]`
# alone runs after the merge, which is the post-merge gate this test already
# refuses for a job woken only by a push to main.
tmp="$(mktemp -d)"; trap 'keep_logs_if_failed "$failures" "$tmp"; rm -rf "$tmp"' EXIT
prs="$tmp/prs"; runs="$tmp/runs"; mkdir -p "$prs" "$runs"
cache() { # cache <workflow file> -> $prs/<name> and $runs/<name>, 1 when it will not parse
    ruby -ryaml -e '
        # One line on stderr, no backtrace, exit 2: the loader and the shape
        # checks below share it, so a file that is not a workflow reads the same
        # way whichever way it is not one.
        def refuse(message)
            warn message
            exit 2
        end
        w = begin
              YAML.load_file(ARGV[0])
            rescue StandardError => e
              # Without the (path): prefix the parser puts on it — bash names
              # the workflow already.
              refuse e.message.to_s.split("\n").first.sub(/\A\([^)]*\): /, "")
            end
        # A file that parses into something else is the same wall by another
        # door: a list, a job that is not a mapping or a steps block that is not
        # a list reads as "no steps", and every suite is then reported as run by
        # nothing.
        refuse "the file holds #{w.class}, not a workflow mapping" unless w.is_a?(Hash)
        on = w["on"] || w[true]
        pr = nil
        if on.is_a?(Hash) && on.key?("pull_request")
            pr = on["pull_request"] || {}
        elsif on.is_a?(Array) && on.include?("pull_request")
            pr = {}
        end
        entries = Array(pr.is_a?(Hash) ? pr["paths"] : nil)
        # Keys that limit the trigger in a way this test does not read: naming
        # them is the whole answer, so the first line carries them out.
        foreign = pr.is_a?(Hash) ? pr.keys.map(&:to_s) &
            ["paths-ignore", "branches", "branches-ignore"] : []
        # `types:` is read only for the events a push needs: with any of the
        # three gone, a change can reach the base branch without this job ever
        # having run on it, and the activity the list names instead is not one.
        types = pr.is_a?(Hash) ? Array(pr["types"]).map(&:to_s) : []
        dropped = types.empty? ? [] : ["opened", "synchronize", "reopened"] - types
        foreign += ["types without #{dropped.join(", ")}"] unless dropped.empty?
        meta = [if pr.nil? then "none"
                elsif foreign.any? then "unmodelled:#{foreign.join("; ")}"
                elsif entries.empty? then "all"
                else "paths" end] + entries
        jobs = w["jobs"]
        refuse "the file holds #{jobs.class} where the jobs mapping belongs" \
            unless jobs.nil? || jobs.is_a?(Hash)
        (jobs || {}).each do |who, job|
            refuse "job \"#{who}\" is not a mapping" unless job.is_a?(Hash)
            steps = job["steps"]
            refuse "job \"#{who}\" has steps that are not a list" \
                unless steps.nil? || steps.is_a?(Array)
        end
        runs = []
        (jobs || {}).each_value do |job|
            Array(job["steps"]).each do |step|
                runs << step["run"] if step.is_a?(Hash) && step["run"]
            end
        end
        File.write(ARGV[1], meta.join("\n") + "\n")
        File.write(ARGV[2], runs.join("\n") + "\n")
    ' "$1" "$prs/$(basename "$1")" "$runs/$(basename "$1")" \
        2> "$tmp/parse.$(basename "$1").log" || return 1
}
# One refusal for the whole scan, so the failure is the file and not twenty
# reports about a tree this suite could not read. A function rather than a loop,
# so the refusal itself can be tried on files that are meant to fail.
unparsable_in() { # unparsable_in <workflow dir> -> "name (reason);" per unreadable file
    local bad="" wf
    for wf in "$1"/*.yml; do
        [ -e "$wf" ] || continue
        cache "$wf" \
            || bad="$bad $(basename "$wf") ($(head -1 "$tmp/parse.$(basename "$wf").log"));"
    done
    printf '%s' "$bad"
}
unparsed="$(unparsable_in "$root/.github/workflows")"
if [ -n "$unparsed" ]; then
    fail "a workflow this test cannot read:$unparsed no suite is run by a file it cannot read, so every check below would blame the wiring for the file"
    summary
    exit 1
fi

# The end-to-end check near the bottom runs a copy of this file in a scratch
# tree. That copy has to stop at its unreadable workflow long before it reaches
# this point again — if it does not, the refusal that should have stopped it is
# gone, and recursing would hang a runner where a failure was wanted.
if [ -n "${GATE_WIRING_SELF_RUN:-}" ]; then
    fail "a copy of this suite ran inside itself: the unreadable workflow did not stop the run that started it"
    summary
    exit 1
fi

# ---- every tool script parses ------------------------------------------------
# A tools/*.sh cut short — by a merge, a bad edit, a write that stopped — parses
# as far as it goes and fails only when something runs it, and most of these are
# run by a Mac, a runner or a person rather than by this job: the suites that grep
# them for call sites read them as text and pass whatever the syntax. bash -n
# reads a file and executes none of it, so every one is swept here, and a scratch
# tree holding one script cut in half proves the sweep names it — a sweep that
# stopped calling bash -n, or one that named every file it saw, fails that case.
unparsed() { # unparsed <dir>: the .sh files there bash -n refuses, comma-joined
    local file out=""
    for file in "$1"/*.sh; do
        [ -f "$file" ] || continue
        bash -n "$file" 2>/dev/null || out="${out}${out:+, }$(basename "$file")"
    done
    printf '%s\n' "$out"
}
scripts=$(set -- "$root"/tools/*.sh; printf '%s\n' "$#")
bad="$(unparsed "$root/tools")"
if [ -z "$bad" ]; then
    ok "all $scripts tools/*.sh scripts parse"
else
    fail "$bad does not parse: a script cut short would pass every gate that only reads it as text"
fi
parsed_tree="$tmp/parse-tree"
mkdir -p "$parsed_tree"
cp "$root/tools/keep-logs.sh" "$parsed_tree/whole.sh"
printf '#!/usr/bin/env bash\nif [ -n "x" ]; then\n' > "$parsed_tree/truncated.sh"
planted="$(unparsed "$parsed_tree")"
if [ "$planted" = truncated.sh ]; then
    ok "and a script cut short is named by it, beside one that parses"
else
    fail "the sweep does not name the one truncated script it was given (it said '${planted:-nothing}' of whole.sh and truncated.sh)"
fi

trigger_of() { head -n 1 "$prs/$(basename "$1")"; }
paths_of() { tail -n +2 "$prs/$(basename "$1")"; }

# The command has to start the line, after indentation: a comment that mentions
# it, or an `echo` of it, is not a step that runs it. Asked of the step text once,
# so the two directions — which workflow runs this suite, which suites this
# workflow runs — read the rule from one place and cannot disagree about it.
suite_names_in() { # suite_names_in <runs file> -> tools/*_test.sh names
    awk '
        { sub(/^[[:space:]]+/, "")
          if (index($0, "bash tools/") != 1) next
          name = substr($0, 12)
          sub(/[ \t|].*$/, "", name)
          if (name ~ /^[A-Za-z0-9_.-]+_test\.sh$/) print name }
    ' "$1" | sort -u
}
step_in() { # step_in <tools/name.sh> -> each workflow whose step runs it
    for f in "$runs"/*; do
        suite_names_in "$f" | grep -qxF "$1" && basename "$f"
    done
    true
}
# A suite that no runner may execute says so in its own header. This is the only
# way out of the reach check — a list here would be a place to hide — and the
# marker is in the suite, where the reason is.
declares_manual() { # declares_manual <tools/name.sh>
    grep -qE '^# *MANUAL:' "$root/tools/$1"
}
# The tree's own files, listed once: a path a suite names is an input of its gate
# only if a commit can change it, and this is the list that says which paths those
# are. Outside a checkout the list is empty, and the subject set falls back to
# tools/ and .github/ rather than inventing subjects from build output.
git -C "$root" ls-files > "$tmp/tracked" 2> /dev/null || : > "$tmp/tracked"
tracked() { # tracked <path>
    grep -qxF -- "$1" "$tmp/tracked"
}
named_in() { # named_in <tools/name.sh>
    grep -qF "tools/$1" "$root/native/README.md"
}
# A script the README sends a reader to has to be there. Both prefixes a tool
# lives under are read, and only the two extensions this repository runs: a
# `tools/*.sh` glob is not a name, and a path with another extension is not one
# this test can be wrong about. One pattern, so the count and the scan cannot
# come to disagree about what a name is.
tool_names='(tools|native/Tools)/[A-Za-z0-9_.-]+\.(sh|py)'
stale_names() { # stale_names <tree> <readme> -> the names that tree lacks
    grep -oE "$tool_names" "$2" | sort -u | while IFS= read -r name; do
        [ -f "$1/$name" ] || printf '%s\n' "$name"
    done
}


# A built path is not one of the files a change lands in. `dist/icon/VoxAtl.icns`
# and the host test binary under native/build sit in a checkout that has been
# built and in none that has not, no commit can change them, and demanding a
# paths entry for one would fail a fresh clone for a file it does not even have.
# So a path outside tools/ and .github/ counts only when git tracks it, which is
# what tells the two kinds apart. Bare names are read only where the reader is a
# build script that names its own inputs — `index.html` in tools/build-dmg.sh —
# since a suite's prose is full of words that look like file names.
named_paths() { # named_paths <file> [names] -> one path per line
    local cand="$tmp/named"
    { grep -oE 'tools/[A-Za-z0-9_.-]+' "$1"
      grep -oE '\.github/(workflows/)?[A-Za-z0-9_.-]+' "$1"
      grep -oE '[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)+' "$1"
      # png is in the list because a suite that compares the checked-in
      # screenshots names them: without it the one entry that wakes a job on a
      # refreshed picture would read as reaching nothing
      [ "${2:-}" = names ] \
          && grep -oE '[A-Za-z0-9_.-]+\.(md|html|ya?ml|json|txt|plist|png)' "$1"
      true
    } | sed 's/[.,;:)]*$//' | grep -v '://' | sort -u > "$cand"
    # The tree's own files, in one comparison rather than one per name: the two
    # trees are taken as they come, and anything else has to be a commit's file.
    { grep -E '^(tools|\.github)/' "$cand"
      grep -vE '^(tools|\.github)/' "$cand" | comm -12 - "$tmp/tracked"
      true
    } | sort -u | while IFS= read -r path; do
        # A file, so a directory it names — `.github/workflows` — is not one.
        [ -f "$root/$path" ] && printf '%s\n' "$path"
    done
}

# What a suite is about is the files a change would land in: the suite itself,
# every script it names under tools/, any workflow it reads a step out of — the
# three pin suites run the body of a step in the file they name — and any other
# path it names that the tree has committed, the CMake file aax_validate_test.sh
# holds the validator's constants to being the one that matters: a job running
# that suite without native/ in its paths never fires when the constants change.
# A sibling test it names is not a subject, or every suite would be about every
# other one; its own file is one.
about_of() { # about_of <suite> -> one path per line
    local cached="$tmp/about.$1"
    if [ ! -f "$cached" ]; then
        { printf 'tools/%s\n' "$1"
          named_paths "$root/tools/$1"
        } | sort -u | while IFS= read -r path; do
            case "$path" in
                "tools/$1") printf '%s\n' "$path" ;;  # its own file is one of its subjects
                *_test.sh) ;;                          # a sibling it mentions passing is not
                *) printf '%s\n' "$path" ;;
            esac
        done > "$cached"
    fi
    cat "$cached"
}

# The suites a job runs, asked the other way round: step_in names the workflows
# for a suite, and this names the suites for a workflow.
suites_of() { # suites_of <workflow file> -> tools/*_test.sh its steps run
    suite_names_in "$runs/$(basename "$1")"
}

# The scripts a text runs: a .sh or .py under the trees that hold them, in this
# checkout, so a name nothing has any more and a URL both fall out.
scripts_in() { # scripts_in <file> -> one path per line
    grep -oE '(tools|native|packaging)/[A-Za-z0-9_./-]+\.(sh|py)' "$1" \
        | sed 's/[.,;:)]*$//' | sort -u | while IFS= read -r script; do
        tracked "$script" && [ -f "$root/$script" ] && printf '%s\n' "$script"
    done
    true
}

# What a job's steps read: the subjects of the suites those steps run, the paths
# the step bodies themselves name, and the paths named by each script a step
# runs, followed to the end of the chain — build-dmg.sh names readme_counts.py,
# and that names the README the figures live in. Every script is walked once,
# which is what stops a cycle rather than a bound on the depth.
reads_of() { # reads_of <workflow file> -> one path per line
    local name next reads found walked
    name="$(basename "$1")"
    reads="$tmp/reads.$name"; found="$tmp/found.$name"; walked="$tmp/walked.$name"
    : > "$walked"
    { for suite in $(suites_of "$1"); do about_of "$suite"; done
      named_paths "$runs/$name" names
      # A workflow is read by the runner that executes it, and nothing in the
      # job's own text says so: its file is the read behind the entry that wakes
      # the job when one of its steps is edited — the only job that runs them —
      # so it counts here the way `git status` reads `.gitignore` below.
      printf '.github/workflows/%s\n' "$name"
      grep -q 'git status' "$runs/$name" && printf '.gitignore\n'
      true
    } > "$reads"
    scripts_in "$runs/$name" > "$found"
    while :; do
        if [ -s "$walked" ]; then
            next="$(grep -vxF -f "$walked" "$found" | head -1)"
        else
            next="$(head -1 "$found")"
        fi
        [ -n "$next" ] || break
        printf '%s\n' "$next" >> "$walked"
        named_paths "$root/$next" names >> "$reads"
        scripts_in "$root/$next" >> "$found"
    done
    sort -u "$reads"
}

# Whether an entry reaches one of the paths a job reads, asked once here so the
# fixtures below and the scan above ask it the same way.
reaches_read() { # reaches_read <entry> <paths> -> 0 when it matches one
    local path
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        covers "$1" "$path" && return 0
    done <<< "$2"
    return 1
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

# Every step that runs one phase of the packaging gates: the file it is in, its
# job, the phase it asks for, and the minutes it has — its own timeout-minutes, or
# its job's when the step names none, or `-` when neither does. `-` is a refusal
# rather than a skip: a step with no bound at all is not a step a budget was
# compared against, and a phase that outgrew it would be killed by nothing while
# the comparison passed by absence. One pass over the workflows, parsed rather than
# grepped, so a phase spelled in a comment reaches nothing.
phase_steps() { # phase_steps <workflow files> -> "<file> <job> <phase> <minutes|->"
    ruby -ryaml -e '
        ARGV.each do |path|
            doc = (YAML.load_file(path) rescue nil)
            next unless doc.is_a?(Hash) && doc["jobs"].is_a?(Hash)
            doc["jobs"].each do |job, spec|
                next unless spec.is_a?(Hash) && spec["steps"].is_a?(Array)
                spec["steps"].each do |step|
                    next unless step.is_a?(Hash)
                    run = step["run"].to_s
                    next unless run.include?("packaging_gates_test.sh")
                    phase = run[/--phase[ =](\w+)/, 1]
                    next unless phase
                    minutes = step["timeout-minutes"] || spec["timeout-minutes"]
                    puts "#{File.basename(path)} #{job} #{phase} #{minutes || "-"}"
                end
            end
        end
    ' "$@" 2>/dev/null
}

# The packaging gates run in two phases, and a workflow step asks for one at a
# time: the mounted image cases are most of the wall clock, the run cases take
# seconds. Both have to be reached by a step — a workflow that kept the fast phase
# and dropped the slow one would leave half the gates green by absence while the
# README still says they run, which is the same failure this file exists for, one
# level down — and the step that runs one has to be given longer than the budget
# that phase states, or the budget's SLOW note is printed to a process already
# killed. The budgets come from the suite's `--budgets`, the answer the note itself
# uses, and the steps are parsed once rather than grepped per phase.
if ! budgets="$(bash "$root/tools/packaging_gates_test.sh" --budgets)"; then
    fail "packaging_gates_test.sh would not answer --budgets: no step's minutes have a budget to be held under"
    budgets=""
fi
steps="$(phase_steps "$root"/.github/workflows/*.yml)"
while read -r phase budget; do
    [ -n "$phase" ] || continue
    if [ -z "$budget" ]; then
        fail "packaging_gates_test.sh answers no budget for $phase: the note compares against nothing"
        continue
    fi
    reached=""
    while read -r file sjob sphase smins; do
        [ "$sphase" = "$phase" ] || continue
        reached=1
        # No minutes anywhere on the way down from the job to the step: the phase
        # runs with nothing bounding it, so the budget is compared against nothing
        # and any overrun is a job killed with no words. Named by workflow and job
        # because that is where the omission is.
        if [ "$smins" = - ]; then
            fail "the $phase step in $sjob ($file) carries no timeout-minutes, on the step or on its job: the ${budget}s budget is compared against nothing, and a run that outgrows it is killed with nothing said"
            continue
        fi
        if [ "$((smins * 60))" -gt "$budget" ]; then
            ok "the $phase budget fits $sjob's ${smins}m step ($file)"
        else
            fail "the $phase budget of ${budget}s is not under $sjob's ${smins}m step in $file: the SLOW note could never print"
        fi
    done <<< "$steps"
    if [ -z "$reached" ]; then
        fail "no workflow step runs 'bash tools/packaging_gates_test.sh --phase $phase': the $phase half of the packaging gates would stop running"
    fi
done <<< "$budgets"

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
        count="$(printf '%s\n' "$about" | wc -l | tr -d ' ')"
        # Each job's own list, not the union of every job that runs the suite: a
        # suite two jobs run is only as covered as the job whose list is narrower,
        # and a job that cannot see a subject never gates the change to it.
        for wf in $listing; do
            missing="$(unreached "$root/.github/workflows/$wf" "$about")"
            if [ -z "$missing" ]; then
                ok "$wf's paths reach all $count file(s) $name is about"
            else
                fail "$wf runs $name, and its own pull_request paths reach none of $missing: a change there wakes the suite nowhere"
            fi
        done
    fi
done

# A pull_request block this test cannot model is not one with no paths. Read as
# "wakes on every pull request" it would credit the job with a reach no run gives
# it, and every reach check above would pass on it — the one shape that makes
# this file's answer wrong in the safe-looking direction. Refused once for the
# tree: a line per key per workflow would say the same thing twice.
foreign=""
for wf in "$root"/.github/workflows/*.yml; do
    read_trigger="$(trigger_of "$wf")"
    case "$read_trigger" in
        unmodelled:*)
            foreign="$foreign $(basename "$wf") (${read_trigger#unmodelled:});" ;;
    esac
done
if [ -n "$foreign" ]; then
    fail "a pull_request trigger this test cannot model:$foreign read as waking on every pull request, which credits a reach the run does not have; change the trigger to what the run needs, or teach cache() the key"
else
    ok "no pull_request trigger uses a key this test cannot model, and no types list drops an event a push fires"
fi

# A path names a file that has to exist. Globs are skipped — `tools/**` cannot be
# checked for existence and does not need to be — and so is everything outside
# tools/, which this test has nothing to say about. One check for the whole
# scan: a line per entry said "in the tree" twenty times over and would have
# said nothing more about the one entry that was not.
entries=0
stale=""
for wf in "$root"/.github/workflows/*.yml; do
    while IFS= read -r entry; do
        [ -n "$entry" ] || continue
        entries=$((entries + 1))
        case "$entry" in *[\*\?\[]*) continue ;; esac
        case "$entry" in tools/*) ;; *) continue ;; esac
        [ -e "$root/$entry" ] || stale="$stale $(basename "$wf") lists $entry;"
    done <<< "$(paths_of "$wf")"
done
if [ "$entries" -eq 0 ]; then
    fail "no pull_request path entries were read: the scan is not looking where the paths are"
elif [ -n "$stale" ]; then
    fail "the tree has no such file for:$stale a paths entry that wakes nothing stays green"
else
    ok "read $entries pull_request path entries, every tools/ one a file in the tree"
fi

# A path in a workflow is not the only name that can outlive its file. The
# README is where a reader is sent to a tool, and a suite deleted from tools/
# leaves the bullet pointing at nothing — the four this file absorbed did. One
# line for the scan, as above: a line per name would say "in the tree" thirty
# times over and nothing about the one that is not.
named="$(grep -oE "$tool_names" "$root/native/README.md" | sort -u | wc -l | tr -d ' ')"
ghosts="$(stale_names "$root" "$root/native/README.md" | tr '\n' ' ')"
if [ "$named" -eq 0 ]; then
    fail "native/README.md names no script: the scan is not looking where the names are"
elif [ -n "$ghosts" ]; then
    fail "native/README.md names a script the tree does not have: ${ghosts% } — a reader is sent to a tool that is gone"
else
    ok "read $named script names in native/README.md, every one a file in the tree"
fi

# And the scan itself, on a tree too small to be this one: a name it has under
# each prefix and extension, and a missing one of each. Without that, a pattern
# that quietly stopped reading tools/ or .py would still call the README above
# green, since every name in it happens to exist today.
fx="$tmp/names"
mkdir -p "$fx/tools" "$fx/native/Tools"
: > "$fx/tools/here.sh"
: > "$fx/native/Tools/here.py"
printf '%s\n' 'tools/here.sh native/Tools/here.py tools/gone.sh native/Tools/gone.py' > "$fx/README.md"
answer="$(stale_names "$fx" "$fx/README.md")"
if [ "$answer" = "$(printf '%s\n' native/Tools/gone.py tools/gone.sh)" ]; then
    ok "the name scan misses only the two files the fixture tree lacks, one per prefix and extension"
else
    fail "the name scan answered '$(printf '%s ' $answer)': it does not read the prefixes and extensions it says it does"
fi

# The README is not the only file naming a script that has to exist. A step runs
# one with bash, and a path left behind by a deleted or renamed tool is a job
# that fails at its first command — on the runner, one change later, where the
# cause is a stranger. Read out of the run: bodies this file already cached, so
# a comment inside one that mentions a script is not a step that runs it.
runs_scripts() { # runs_scripts <workflow file> -> tools/ paths its steps run with bash
    grep -v '^[[:space:]]*#' "$runs/$(basename "$1")" \
        | grep -oE 'bash[[:space:]]+tools/[A-Za-z0-9_.-]+' \
        | sed -e 's/^bash[[:space:]]*//' | sort -u
}
gone_in() { # gone_in <workflow file> -> the paths it runs and the tree lacks
    local script
    runs_scripts "$1" | while IFS= read -r script; do
        [ -f "$root/$script" ] || printf '%s\n' "$script"
    done
}
scripts=0
gone=""
for wf in "$root"/.github/workflows/*.yml; do
    scripts=$((scripts + $(runs_scripts "$wf" | wc -l | tr -d ' ')))
    for script in $(gone_in "$wf"); do
        gone="$gone $script ($(basename "$wf"));"
    done
done
if [ "$scripts" -eq 0 ]; then
    fail "no step runs a tools/ script with bash: the scan is not looking where the steps run them"
elif [ -n "$gone" ]; then
    fail "of the $scripts tools/ scripts the workflows run with bash, the tree lacks:$gone a step whose first command is missing fails the runner, not this gate"
else
    ok "read $scripts tools/ script runs in the workflows, every one a file in the tree"
fi

# The scan held on a workflow meant to fail, since every name in the tree exists
# today: one step running a script it has, one running a script it does not, and
# one whose body only mentions a script in a comment.
cat > "$tmp/runner.yml" <<'YML'
jobs:
  a:
    steps:
      - name: a script the tree has
        run: bash tools/gate_wiring_test.sh --list tools
      - name: a script it does not
        run: bash tools/absent_script.sh
      - name: a body that only mentions one
        run: |
          # bash tools/mentioned_only.sh is named here and not run
          echo nothing
YML
if cache "$tmp/runner.yml"; then
    answer="$(gone_in "$tmp/runner.yml")"
    if [ "$answer" = "tools/absent_script.sh" ]; then
        ok "the step scan names the one script the fixture lacks, and neither the one it has nor the one a comment mentions"
    else
        fail "the step scan answered '$(printf '%s ' $answer)' where only tools/absent_script.sh is missing"
    fi
else
    fail "the fixture workflow did not parse: $(tail -1 "$tmp/parse.runner.yml.log")"
fi

# The other direction, per job: an entry that reaches nothing the job reads is a
# line no change needs. It is not the mirror of the reach check, because an entry
# need not be a subject — `README.md` is no suite's subject and every figure
# check reads it — only a file something the job runs reads.
for wf in "$root"/.github/workflows/*.yml; do
    [ "$(trigger_of "$wf")" = paths ] || continue
    w="$(basename "$wf")"
    listed=0
    dead=""
    reads="$(reads_of "$wf")"
    while IFS= read -r entry; do
        [ -n "$entry" ] || continue
        listed=$((listed + 1))
        reaches_read "$entry" "$reads" || dead="$dead $entry"
    done <<< "$(paths_of "$wf")"
    if [ -n "$dead" ]; then
        fail "$w wakes on$dead, and no step, suite or script of that job reads anything under it: the entry is decorative"
    else
        ok "$w's $listed paths each reach a file its steps read"
    fi
done

# An action named by a tag can change under a commit that was reviewed, so every
# `uses:` names a commit. The token is the other half of the same question: with
# no `permissions:` block a job takes the repository default, and all jobs read
# what they checked out but one. The screenshot refresh workflow is the single
# writer: it runs only on workflow_dispatch, pushes a branch with both refreshed
# sets and opens a pull request, so nobody copies artifacts by hand. Its trigger
# and exact scopes are checked here, and every other workflow stays read-only.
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
# The one workflow allowed to write is the screenshot refresh dispatch. It can
# push a branch and open a pull request only because no push or pull_request can
# trigger it and it takes exactly the scopes that asks for; a write token on a
# PR-triggered workflow would let a commit hand it out.
writer="refresh-editor-shots.yml"
dispatch_writer_ok() { # dispatch_writer_ok <workflow file>
    ruby -ryaml -e '
        w = YAML.load_file(ARGV[0])
        on = w["on"] || w[true]
        triggers = on.is_a?(Hash) ? on.keys.map(&:to_s).sort : Array(on).map(&:to_s).sort
        perms = w["permissions"].is_a?(Hash) ? w["permissions"].transform_keys(&:to_s) : {}
        ok = triggers == ["workflow_dispatch"] &&
             perms == {"actions" => "read", "contents" => "write", "pull-requests" => "write"}
        puts(ok ? "yes" : "no: triggers=#{triggers.inspect} permissions=#{perms.inspect}")
        exit(ok ? 0 : 1)
    ' "$1" 2>&1
}
fx_writer="$tmp/writer"
mkdir -p "$fx_writer"
cat > "$fx_writer/ok.yml" <<'YAML'
name: writer
permissions:
  actions: read
  contents: write
  pull-requests: write
on:
  workflow_dispatch:
YAML
cat > "$fx_writer/push.yml" <<'YAML'
name: writer
permissions:
  actions: read
  contents: write
  pull-requests: write
on:
  workflow_dispatch:
  push:
    branches: [main]
YAML
cat > "$fx_writer/read.yml" <<'YAML'
name: writer
permissions:
  contents: read
on:
  workflow_dispatch:
YAML
if dispatch_writer_ok "$fx_writer/ok.yml" >/dev/null \
   && ! dispatch_writer_ok "$fx_writer/push.yml" >/dev/null \
   && ! dispatch_writer_ok "$fx_writer/read.yml" >/dev/null; then
    ok "the one writer rule accepts only workflow_dispatch with actions: read, contents: write and pull-requests: write"
else
    fail "the one writer rule cannot tell a dispatch-only writer from one a push can trigger or one with other scopes"
fi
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
    if [ "$w" = "$writer" ]; then
        if answer="$(dispatch_writer_ok "$wf")"; then
            ok "$w is the one writer: workflow_dispatch only, with actions: read, contents: write and pull-requests: write"
        else
            fail "$w is the one allowed writer, but its trigger or permissions are not the dispatch-only writer rule ($answer)"
        fi
        continue
    fi
    read_ok=0
    writes=""
    while IFS= read -r scope; do
        case "$scope" in
            READ) read_ok=1 ;;
            WRITE*) writes="$writes ${scope#WRITE }" ;;
        esac
    done <<< "$(scopes_of "$wf")"
    if [ -n "$writes" ]; then
        fail "$w grants a write scope (${writes# }): only the screenshot refresh dispatch may write, so writing is not theirs to hand out"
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

# The subject set has to reach past tools/, or the suite that guards a file there
# is reached by nothing and a job without that tree in its paths passes here. A
# build's own output stays out for the opposite reason: no commit can change it,
# and a fresh clone does not carry it.
# The file asked for here is named, not merely "somewhere outside tools/". A
# subject is read from a suite's own text and kept only while the file exists, so
# a deleted file stops being a subject and the requirement shrinks to whatever is
# left: nothing fails, the paths that answered for the CMake constants are no
# longer demanded, and the hole only widens when the suite gains another subject
# outside tools/ for the generic question to rest on.
cmake="$(about_of aax_validate_test.sh | grep -xF 'native/CMakeLists.txt')"
if [ -n "$cmake" ]; then
    ok "aax_validate_test.sh is about $cmake, so deleting it fails here rather than narrowing the list"
else
    fail "native/CMakeLists.txt is no subject of aax_validate_test.sh: the file is gone, or the suite stopped naming the one its constants check reads, and no paths list answers for it"
fi
if tracked tools/gate_wiring_test.sh \
   && ! tracked native/build/host_test_artefacts/Release/host_test; then
    ok "a committed file is a subject, and a path only a built checkout carries is not"
else
    fail "the subject set cannot tell a committed file from a build's output"
fi

# The reach check is only worth its lines if it can say no as well as yes, on
# YAML it has not seen: one entry, asked for a file under it and one beside it,
# and the three trigger shapes that decide whether the question is asked at all.
printf 'on:\n  pull_request:\n    paths: ["native/**"]\n' > "$tmp/one.yml"
printf 'on:\n  pull_request:\n' > "$tmp/every.yml"
# And the decorative half, on a job that runs one script: an entry over the tree
# the script is in is alive, and one over a tree nothing in the job names is not.
printf 'on:\n  pull_request:\n    paths: ["docs/**"]\njobs:\n  j:\n    steps:\n      - run: bash tools/verify-image.sh\n' > "$tmp/inert.yml"
printf 'on:\n  pull_request:\n    paths: ["tools/**"]\njobs:\n  j:\n    steps:\n      - run: bash tools/verify-image.sh\n' > "$tmp/alive.yml"
cache "$tmp/one.yml"; cache "$tmp/every.yml"
cache "$tmp/inert.yml"; cache "$tmp/alive.yml"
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
if ! reaches_read "docs/**" "$(reads_of "$tmp/inert.yml")" \
   && reaches_read "tools/**" "$(reads_of "$tmp/alive.yml")"; then
    ok "an entry over a tree its step reads nothing in is decorative, and one over the script it runs is not"
else
    fail "the decorative check answers the same for an entry nothing reads and one the step runs"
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
# The fourth answer, on the two keys that would otherwise pass as the second:
# an excluded set and a branch filter are named rather than read as "no paths".
printf 'on:\n  pull_request:\n    paths-ignore: ["docs/**"]\n' > "$tmp/ignore.yml"
printf 'on:\n  pull_request:\n    branches: [main]\n' > "$tmp/branch.yml"
printf 'on:\n  pull_request:\n    branches-ignore: [release]\n' > "$tmp/nobranch.yml"
cache "$tmp/ignore.yml"; cache "$tmp/branch.yml"; cache "$tmp/nobranch.yml"
unmodelled="$(trigger_of "$tmp/ignore.yml") $(trigger_of "$tmp/branch.yml") \
$(trigger_of "$tmp/nobranch.yml")"
if [ "$unmodelled" = "unmodelled:paths-ignore unmodelled:branches \
unmodelled:branches-ignore" ]; then
    ok "paths-ignore, branches and branches-ignore are named, not read as no paths"
else
    fail "a trigger this test cannot model read as '$unmodelled': it would credit a reach the run does not have"
fi
# `types:` is read for the events a push fires. A list that drops one leaves a
# change that can reach the base branch with no run on it, and `[closed]` alone
# is a gate after the merge; all three are the default set and are modelled.
printf 'on:\n  pull_request:\n    types: [closed]\n' > "$tmp/closed.yml"
printf 'on:\n  pull_request:\n    types: [opened, synchronize]\n' > "$tmp/noreopen.yml"
printf 'on:\n  pull_request:\n    types: [opened, synchronize, reopened]\n' > "$tmp/trio.yml"
cache "$tmp/closed.yml"; cache "$tmp/noreopen.yml"; cache "$tmp/trio.yml"
shapes="$(trigger_of "$tmp/closed.yml") | $(trigger_of "$tmp/noreopen.yml") | $(trigger_of "$tmp/trio.yml")"
if [ "$shapes" = "unmodelled:types without opened, synchronize, reopened | unmodelled:types without reopened | all" ]; then
    ok "a types list is read for the events a push fires, and the three together are no paths"
else
    fail "the types reader answered '$shapes': a shortened list would credit a reach the run does not have"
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

# The comment beside a pin is a claim about what that commit contains, and the
# map in .github/action-pins.txt is what makes the claim checkable with no
# network. A hand edit that moves one and not the other leaves a comment that
# lies while every check above still passes: the ref is 40 hex and still carries
# a `# vN`.
pins_in() { python3 "$root/tools/action_pins.py" --root "$1" 2>&1; }
pins_out="$(pins_in "$root")"; pins_rc=$?
if [ "$pins_rc" = 0 ]; then
    ok "every pinned action is in .github/action-pins.txt at the release its comment names ($(printf '%s' "$pins_out" | tail -1))"
else
    fail "a pin and its comment disagree with .github/action-pins.txt: $(printf '%s' "$pins_out" | head -1)"
fi

# Held on fixtures, because every pin in this tree happens to agree. A major
# version passes where the map has the full release — `# v4` for v4.2.3, which is
# what every pin here says — and a comment naming another version does not.
cache_pin="$(sed -n 's/^actions\/cache@\([0-9a-f]\{40\}\) \([^ ]*\)$/\1 \2/p' "$root/.github/action-pins.txt")"
if [ -z "$cache_pin" ]; then
    fail "nothing in this tree pins actions/cache: the fixtures below have no release to hold a comment to"
else
    sha="${cache_pin% *}"; release="${cache_pin#* }"; major="${release%%.*}"
    fx="$tmp/pins"
    for case in ok lie unmapped stale; do mkdir -p "$fx/$case/.github/workflows"; done
    printf 'actions/cache@%s %s\n' "$sha" "$release" > "$fx/ok/.github/action-pins.txt"
    printf 'actions/cache@%s %s\n' "$sha" "$release" > "$fx/lie/.github/action-pins.txt"
    printf '# no pins yet\n' > "$fx/unmapped/.github/action-pins.txt"
    printf 'jobs:\n  a:\n    steps:\n      - uses: actions/cache@%s  # %s\n' \
        "$sha" "$major" > "$fx/ok/.github/workflows/one.yml"
    printf 'jobs:\n  a:\n    steps:\n      - uses: actions/cache@%s  # v3\n' \
        "$sha" > "$fx/lie/.github/workflows/one.yml"
    printf 'jobs:\n  a:\n    steps:\n      - uses: actions/setup-node@%s  # v4\n' \
        0123456789abcdef0123456789abcdef01234567 > "$fx/unmapped/.github/workflows/one.yml"
    # A map that carries a pin no workflow uses: the other direction, so a
    # removed pin cannot leave a line behind claiming something about the tree.
    printf 'actions/cache@%s %s\nactions/setup-node@%s v4.0.0\n' \
        "$sha" "$release" 0123456789abcdef0123456789abcdef01234567 \
        > "$fx/stale/.github/action-pins.txt"
    printf 'jobs:\n  a:\n    steps:\n      - uses: actions/cache@%s  # %s\n' \
        "$sha" "$major" > "$fx/stale/.github/workflows/one.yml"
    out_ok="$(pins_in "$fx/ok")"; rc_ok=$?
    out_lie="$(pins_in "$fx/lie")"; rc_lie=$?
    if [ "$rc_ok" = 0 ] && [ "$rc_lie" != 0 ] \
       && printf '%s' "$out_lie" | grep -qF "the comment says v3 and the commit is $release"; then
        ok "a major version passes where the map has the release, and a comment naming another version is refused"
    else
        fail "$release at $major gave exit $rc_ok and v3 gave exit $rc_lie: $(printf '%s' "$out_lie" | head -1)"
    fi
    out_gone="$(pins_in "$fx/unmapped")"; rc_gone=$?
    if [ "$rc_gone" != 0 ] && printf '%s' "$out_gone" | grep -qF 'is pinned and not in'; then
        ok "a pin the map does not carry is refused, not waved through on its format"
    else
        fail "a pin missing from the map gave exit $rc_gone: $(printf '%s' "$out_gone" | head -1)"
    fi
    out_stale="$(pins_in "$fx/stale")"; rc_stale=$?
    if [ "$rc_stale" != 0 ] && printf '%s' "$out_stale" | grep -qF 'and no workflow uses it'; then
        ok "a map entry no workflow uses is refused, so a removed pin cannot leave a line behind"
    else
        fail "a stale map entry gave exit $rc_stale: $(printf '%s' "$out_stale" | head -1)"
    fi
fi

# The refusal, held on files meant to fail: one line per unreadable workflow,
# naming it and why, where the tree used to answer with a report about every
# suite the file it could not read runs. Three shapes, because they arrive
# three ways: YAML that does not parse, a file that parses into a list, and a
# steps block that is not a list — the last reads as "no steps" and blames
# every suite without the check.
mkdir -p "$tmp/refuse"
printf 'name: "unterminated\n' > "$tmp/refuse/broken.yml"
printf -- '- one\n- two\n' > "$tmp/refuse/listed.yml"
printf 'jobs:\n  a:\n    steps: oops\n' > "$tmp/refuse/steps.yml"
refusals="$(unparsable_in "$tmp/refuse")"
entries="$(printf '%s' "$refusals" | tr -cd ';' | wc -c | tr -d ' ')"
lines="$(printf '%s' "$refusals" | wc -l | tr -d ' ')"
# The parser is not quoted: the runner has another psych, and the claim is a
# named file with a reason, not that reason word for word. What is held is the
# shape — one entry per file on one line, with a reason rather than a ruby frame
# — and the two messages this tree writes itself.
if [ "$entries" = 3 ] && [ "$lines" = 0 ] \
   && printf '%s' "$refusals" | grep -qF 'broken.yml (' \
   && ! printf '%s' "$refusals" | grep -qF '()' \
   && ! printf '%s' "$refusals" | grep -qF '(-e:' \
   && printf '%s' "$refusals" | grep -qF 'listed.yml (the file holds Array, not a workflow mapping)' \
   && printf '%s' "$refusals" | grep -qF 'steps.yml (job "a" has steps that are not a list)'; then
    ok "an unreadable workflow is refused once, by name and reason, not as suites no step runs"
else
    fail "the refusal answered '$refusals': an unreadable workflow blames the wiring again"
fi

# The claim the README makes about this workflow: walked with --stub-uses, every
# step of both jobs either runs or is stubbed, none skipped for want of a stub.
# Both counts are read out of the workflow rather than written down here, so a
# step added later that the walker passes over fails this check instead of
# leaving the sentence true only in the README.
if [ -n "${GATE_WIRING_WALKED:-}" ]; then
    # A walk of this workflow is already running above: walking again from in
    # here would recurse until the runner gave up, so this check sits it out.
    printf 'note  gate-wiring.yml is being walked above: this check is one of its steps\n'
else
    gwf="$root/.github/workflows/gate-wiring.yml"
    counts="$(ruby -ryaml -e '
        w = YAML.load_file(ARGV[0])
        steps = uses = conditional = conditional_uses = 0
        (w["jobs"] || {}).each_value do |j|
            next unless j.is_a?(Hash)
            Array(j["steps"]).each do |s|
                next unless s.is_a?(Hash)
                steps += 1
                uses += 1 if s["uses"]
                if s["if"]
                    conditional += 1
                    conditional_uses += 1 if s["uses"]
                end
            end
        end
        puts "#{steps} #{uses} #{conditional} #{conditional_uses}"
    ' "$gwf" 2>&1)"
    if ! printf '%s' "$counts" | grep -qE '^[0-9]+ [0-9]+ [0-9]+ [0-9]+$'; then
        fail "could not count the steps of gate-wiring.yml: $(printf '%s' "$counts" | head -1)"
    else
        steps="${counts%% *}"; rest="${counts#* }"
        uses="${rest%% *}"; rest="${rest#* }"
        conditional="${rest% *}"; conditional_uses="${rest#* }"
        walked="$(GATE_WIRING_WALKED=1 bash "$root/tools/run_workflow.sh" \
            --stub-uses "$gwf" 2>&1)"; rc=$?
        if [ "$rc" = 0 ]; then
            ok "gate-wiring.yml walks with --stub-uses to the end"
        else
            fail "gate-wiring.yml walks with --stub-uses to the end (exit $rc: $(printf '%s\n' "$walked" | tail -1))"
        fi
        # The skips are the steps carrying an `if:`. A runner weighs the condition
        # before it would need the shell or the action, so the walk skips such a
        # step for its condition and never for a missing stub — which is how the
        # upload a failing job needs stays out of the walk without being passed
        # over. Any skip that names something else is a step the walk dropped.
        skips="$(printf '%s\n' "$walked" | grep -c '^skip ' || true)"
        if [ "$skips" = "$conditional" ] \
            && ! printf '%s\n' "$walked" | grep '^skip ' | grep -qv '(if: '; then
            ok "the walk skips only the $conditional step(s) carrying an if:, each for its condition"
        else
            fail "the walk skipped $skips step(s) where $conditional carry an if: ($(printf '%s\n' "$walked" | grep '^skip ' | head -2 | tr '\n' ';'))"
        fi
        stubs="$(printf '%s\n' "$walked" | grep -c '^stub ' || true)"
        if [ "$stubs" = "$((uses - conditional_uses))" ]; then
            ok "all $((uses - conditional_uses)) uses: step(s) the walk reaches are stubbed, so none is passed over"
        else
            fail "$((uses - conditional_uses)) uses: step(s) in gate-wiring.yml the walk reaches but $stubs stubbed: a new action needs a stub here"
        fi
        if printf '%s\n' "$walked" | grep -qF "$((steps - conditional)) step(s) ran in order, none failed"; then
            ok "the walk reports all $((steps - conditional)) steps it could run ran, as the README says"
        else
            fail "the walk reports '$(printf '%s\n' "$walked" | tail -1)', not $((steps - conditional)) steps"
        fi
    fi
fi

# ---- what a failing suite leaves to read ----------------------------------
# The gate jobs run suites whose scans are written into a work directory their own
# exit trap removes, and the sentences a failing case prints name those files. On
# a runner the machine goes with the job, so the only copy is the one taken before
# the trap: tools/keep-logs.sh's, into dist/logs. Three halves are checked here —
# the keeper itself, the suites that call it, and the jobs that upload what it
# kept — because any one of them missing makes a remote failure unreadable while
# the other two are in place.
logs_tree="$tmp/keep"
mkdir -p "$logs_tree/work" "$logs_tree/out/logs"
printf 'the scan said no\n' > "$logs_tree/work/auval.log"
printf 'no answer from Rosetta\n' > "$logs_tree/work/intel-probe.log"
printf 'a note, not a log\n' > "$logs_tree/work/notes.txt"
printf 'an earlier failure\n' > "$logs_tree/out/logs/earlier-failure.log"
kept_out="$(VOXATL_LOG_DIR="$logs_tree/out/logs" keep_logs_now "$logs_tree/work" 2>&1)"
if [ -f "$logs_tree/out/logs/auval.log" ] \
    && [ -f "$logs_tree/out/logs/intel-probe.log" ] \
    && [ ! -e "$logs_tree/out/logs/notes.txt" ] \
    && [ ! -e "$logs_tree/out/logs/earlier-failure.log" ]; then
    ok "a failing suite's work directory keeps its logs and nothing else"
else
    fail "what was kept is not that run's logs ($(ls "$logs_tree/out/logs" 2>/dev/null | tr '\n' ' '))"
fi
if printf '%s\n' "$kept_out" | grep -qF 'logs kept in' \
    && printf '%s\n' "$kept_out" | grep -qF 'auval.log'; then
    ok "and names each file it kept, so a reader knows what to open"
else
    fail "the keeper did not name what it kept ($(printf '%s' "$kept_out" | tr '\n' '|'))"
fi
VOXATL_LOG_DIR="$logs_tree/pass" keep_logs_if_failed 0 "$logs_tree/work" >/dev/null 2>&1
if [ ! -e "$logs_tree/pass" ]; then
    ok "a suite that passed keeps nothing, so a checkout grows no directory"
else
    fail "a passing suite kept logs in $logs_tree/pass"
fi

# Each suite the gate jobs run that writes logs calls the keeper from its trap.
for suite in auval_step_test step_bodies_test release_check_test gate_wiring_test; do
    if grep -qF '. "$root/tools/keep-logs.sh"' "$root/tools/$suite.sh" \
        && grep -qF 'keep_logs_if_failed "$failures"' "$root/tools/$suite.sh"; then
        ok "$suite.sh keeps its logs before its trap removes them"
    else
        fail "$suite.sh does not keep its logs on failure: a remote reader gets nothing"
    fi
done

# And every job that runs them uploads that directory when it failed or was
# cancelled — the gate's two, and the packaging job, whose own keeper runs for its
# own reasons. Cancellation counts: cancelling signals the shell, whose exit trap
# keeps the logs it had, and the job log that would otherwise explain them goes
# with the machine — it is the 143 stop build-dmg.sh's manifest describes, and the
# run nobody can ask afterwards.
logs_if="failure() || cancelled()"
for want in "gate-wiring.yml wiring" "gate-wiring.yml bash32" "clean-package.yml package"; do
    wf="${want% *}"; job="${want#* }"
    got="$(ruby -ryaml -e '
        w = YAML.load_file(ARGV[0])
        job = (w["jobs"] || {})[ARGV[1]]
        found = job.is_a?(Hash) && Array(job["steps"]).any? do |s|
            next false unless s.is_a?(Hash) && s["uses"].to_s.start_with?("actions/upload-artifact")
            next false unless s["if"].to_s.strip == ARGV[2]
            path = s["with"].is_a?(Hash) ? s["with"]["path"].to_s : ""
            path.split("\n").map(&:strip).include?("dist/logs")
        end
        puts(found ? "yes" : "no")
    ' "$root/.github/workflows/$wf" "$job" "$logs_if" 2>&1)"
    if [ "$got" = yes ]; then
        ok "$wf's $job job uploads dist/logs when it fails or is cancelled"
    else
        fail "$wf's $job job does not upload dist/logs on failure and cancellation"
        fail "  so a cancelled run's logs die with the machine ($got)"
    fi
done

# The proof's diagnostics are the same evidence in another shape: the snapshots
# say what a run had already changed on this Mac and the restore script is how it
# is put back, which is what a cancelled proof owes as much as a failed one. Both
# steps are held to the same condition, because the copy is what makes the
# directory the upload names.
hp_got="$(ruby -ryaml -e '
    w = YAML.load_file(ARGV[0])
    job = (w["jobs"] || {})[ARGV[1]]
    steps = job.is_a?(Hash) ? Array(job["steps"]) : []
    cond = ARGV[2]
    copy = steps.any? do |s|
        s.is_a?(Hash) && s["if"].to_s.strip == cond &&
            s["run"].to_s.include?("dist/headless-record")
    end
    up = steps.any? do |s|
        next false unless s.is_a?(Hash) && s["uses"].to_s.start_with?("actions/upload-artifact")
        next false unless s["if"].to_s.strip == cond
        path = s["with"].is_a?(Hash) ? s["with"]["path"].to_s : ""
        path.split("\n").map(&:strip).include?("dist/headless-record")
    end
    puts(copy && up ? "yes" : "no")
' "$root/.github/workflows/headless-proof.yml" proof "$logs_if" 2>&1)"
if [ "$hp_got" = yes ]; then
    ok "the proof's diagnostics upload on failure and cancellation too"
else
    fail "headless-proof.yml drops the proof's diagnostics on cancellation:"
    fail "  a cancelled run's snapshots would die with the machine ($hp_got)"
fi

# The installed Audio Unit's record is that job's whole product — the file that
# says auval, the AU's ranges and the AU half of host_test were taken rather than
# skipped — and the runner is discarded with the job. So its upload is not
# failure-only: the green run is the one whose record a reader wants.
iu_got="$(ruby -ryaml -e '
    w = YAML.load_file(ARGV[0])
    job = (w["jobs"] || {})["installed-au"]
    found = job.is_a?(Hash) && Array(job["steps"]).any? do |s|
        next false unless s.is_a?(Hash) && s["uses"].to_s.start_with?("actions/upload-artifact")
        next false unless s["if"].to_s.strip == "always()"
        path = s["with"].is_a?(Hash) ? s["with"]["path"].to_s : ""
        path.split("\n").map(&:strip).include?("dist/stage/CHECKS.txt")
    end
    puts(found ? "yes" : "no")
' "$root/.github/workflows/installed-au.yml" 2>&1)"
if [ "$iu_got" = yes ]; then
    ok "installed-au.yml uploads CHECKS.txt on a green run as well as a failed one"
else
    fail "installed-au.yml does not upload CHECKS.txt when the job passes, so a"
    fail "  successful run's record of the three AU checks dies with the runner ($iu_got)"
fi

# And the guarantee end to end, not only in the scan it calls: the whole suite run
# against a tree holding one unreadable workflow has to stop at one failure and a
# non-zero exit, where the alternative is a log full of "run by no step". A copy
# of this file in a scratch tree is the cheapest way to run it somewhere else —
# the root is $0, so the copy reads the fixture and not this checkout.
tree="$tmp/tree"
mkdir -p "$tree/tools" "$tree/.github/workflows"
cp "$root/tools/gate_wiring_test.sh" "$tree/tools/gate_wiring_test.sh"
cp "$root/tools/keep-logs.sh" "$tree/tools/keep-logs.sh"
printf 'name: "unterminated\n' > "$tree/.github/workflows/only.yml"
# Its own logs directory: this copy fails on purpose, and a suite that kept its
# logs into the checkout's dist/logs would leave the directory behind here.
out="$(GATE_WIRING_SELF_RUN=1 VOXATL_LOG_DIR="$tree/logs" \
    bash "$tree/tools/gate_wiring_test.sh" 2>&1)"; rc=$?
ones="$(printf '%s' "$out" | grep -c '^FAIL' || true)"
if [ "$rc" != 0 ] && [ "$ones" = 1 ] && printf '%s' "$out" | grep -qF 'only.yml ('; then
    ok "run against a tree with one unreadable workflow, it stops at one failure and exits non-zero"
else
    fail "the whole suite on one unreadable workflow gave exit $rc and $ones failure(s): $(printf '%s' "$out" | head -1)"
fi

summary
[ "$failures" -eq 0 ]
