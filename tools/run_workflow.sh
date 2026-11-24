#!/usr/bin/env bash
# Run a workflow's steps here, in the order a runner would.
#
#     bash tools/run_workflow.sh --list clean-package
#     bash tools/run_workflow.sh clean-package
#     bash tools/run_workflow.sh --only 'verifier said' clean-package
#     bash tools/run_workflow.sh --file /tmp/fixture.yml
#
# This repository has no remote, so none of its workflows has ever executed. The
# `uses:` steps need a runner (checkout, artifact upload) and are reported and
# skipped; a `run:` body is the same shell a runner would hand to bash, so those
# run here, in file order, and the first failure stops the walk with the job
# and step named. Steps with an `if:` are skipped unless --allow-conditional is
# given, because their condition is a runner's judgement, not a shell's — and
# that is said first, before what the step would otherwise need: a conditional
# `uses:` step is skipped by its condition, not for wanting a runner.
#
# `--stub-uses` stands in for the three actions this tree cannot run itself:
# `actions/checkout` is the tree already being here, `actions/cache` is its key,
# resolved from what earlier steps wrote to `$GITHUB_OUTPUT` and printed rather
# than restored, and `actions/upload-artifact` is its name and the paths it
# would keep, recorded and copied nowhere — the whole gate-wiring job offline,
# and the aax and headless jobs a step further than a skipped upload allowed. A
# cache key naming an output no step wrote fails here instead of restoring one
# entry for every pin on a runner, and an upload naming no path fails too: an
# artifact with nothing to upload is a failed run under
# `if-no-files-found: error`, not a step for a stub to wave through.
#
# What it does not do: no matrix, no service containers, no secrets, no
# `github.*` context. A body that reads one of those fails here the way it would
# fail on a runner with the value missing — which is the point. A download is
# still a skip: nothing here was uploaded for it to find.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-workflow.XXXXXX")" && pwd -P)"
trap 'rm -rf "$work"' EXIT

usage() {
    cat >&2 <<'EOF'
usage: bash tools/run_workflow.sh [options] <workflow name or path>
       bash tools/run_workflow.sh [options] --file <path.yml>
  --list                print the plan and run nothing
  --only <pattern>      run only steps whose name matches, case-insensitively
  --allow-conditional   run steps carrying an `if:`, instead of skipping them
  --stub-uses           run checkout, cache and upload-artifact as stubs
EOF
    exit 2
}
refuse() { printf 'run_workflow: %s\n' "$1" >&2; exit 2; }

list=0 only="" conditional=0 stub_uses=0 file=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --list) list=1 ;;
        --only) [ "$#" -ge 2 ] || usage; only="$2"; shift ;;
        --allow-conditional) conditional=1 ;;
        --stub-uses) stub_uses=1 ;;
        --file) [ "$#" -ge 2 ] || usage; file="$2"; shift ;;
        -h|--help) usage ;;
        -*) usage ;;
        *) [ -z "$file" ] || usage; file="$1" ;;
    esac
    shift
done
[ -n "$file" ] || usage
case "$file" in
    /*) ;;
    */*) file="$root/$file" ;;
    *.yml|*.yaml) [ -f "$root/.github/workflows/$file" ] \
        && file="$root/.github/workflows/$file" \
        || refuse "no workflow $file in .github/workflows" ;;
    *) [ -f "$root/.github/workflows/$file.yml" ] \
        && file="$root/.github/workflows/$file.yml" \
        || refuse "no workflow $file in .github/workflows" ;;
esac
[ -f "$file" ] || refuse "no such workflow file: $file"
command -v ruby > /dev/null 2>&1 || refuse "ruby is needed to read the workflow, and is not on PATH"

# Each step becomes one record: job, step name, kind, condition, the file the
# step carries — a `run:` body, or a `uses:` step's `with:` map as `name=value`
# lines — then the working directory, the action and the step id. Bodies are
# written out rather than echoed so a multi-line run survives as YAML held it.
plan="$work/plan"
mkdir -p "$work/bodies" "$work/tmp"
ruby -ryaml -e '
    w = YAML.load_file(ARGV[0])
    dir = ARGV[1]
    (w["jobs"] || {}).each do |job, body|
        next unless body.is_a?(Hash)
        Array(body["steps"]).each_with_index do |step, i|
            next unless step.is_a?(Hash)
            kind = step["run"] ? "run" : "uses"
            ref = step["uses"].to_s
            path = File.join(dir, "#{job}-#{i}.#{kind == "run" ? "sh" : "with"}")
            given = step["with"].is_a?(Hash) ? step["with"] : {}
            File.write(path, kind == "run" ? step["run"].to_s
                         : given.map { |k, v| "#{k}=#{v}" }.join("\n"))
            name = step["name"].to_s
            name = ref if name.empty?
            # A unit separator, not a tab: tab is IFS whitespace, so bash would
            # collapse the empty condition field and shift every later column.
            puts [job, name, kind, step["if"].to_s, path,
                  step["working-directory"].to_s, ref, step["id"].to_s].join("\x1f")
        end
    end
' "$file" "$work/bodies" > "$plan" || refuse "could not read $file"
[ -s "$plan" ] || refuse "$file has no steps this runner can read"

selected() { # selected <step name>
    [ -z "$only" ] && return 0
    printf '%s\n' "$1" | grep -qiF -- "$only"
}

# What a step writes to `$GITHUB_OUTPUT`, kept per step id so that a `with:`
# value naming `steps.<id>.outputs.<name>` resolves against it. One output per
# line is what this walker carries; a heredoc-delimited one is left out rather
# than read as something it is not.
record_outputs() { # record_outputs <id> <GITHUB_OUTPUT file>
    local line key
    [ -s "$2" ] || return 0
    mkdir -p "$work/outputs/$1"
    while IFS= read -r line; do
        case "$line" in
            *'<<'*) ;;
            *=*) key="${line%%=*}"
                 [ -z "$key" ] || printf '%s' "${line#*=}" > "$work/outputs/$1/$key" ;;
        esac
    done < "$2"
}
# A `with:` value, which for a block scalar is several lines: the first carries
# `<key>=`, and the lines after it belong to it until another key starts. Read
# any other way an artifact's path list collapses to its last line. A value line
# that itself looks like `<key>=` would start a new key; the keys and paths here
# have none.
with_value() { # with_value <with file> <key> -> value
    awk -v want="$2" '
        /^[A-Za-z0-9_.-]+=/ {
            key = $0
            sub(/=.*/, "", key)
            if (key == want) {
                keep = 1; found = 1; sub(/^[^=]*=/, ""); value = $0; next
            }
            keep = 0
            next
        }
        keep { value = value "\n" $0 }
        END { if (found) printf "%s", value }
    ' "$1"
}
resolve() { # resolve <text> -> text; non-zero when a reference has no recorded output
    ruby -e '
        dir, text = ARGV[0], ARGV[1]
        print text.gsub(/\$\{\{[^}]*steps\.([A-Za-z0-9_.-]+)\.outputs\.([A-Za-z0-9_-]+)[^}]*\}\}/) {
            path = File.join(dir, $1, $2)
            File.file?(path) ? File.read(path).strip : (exit 3)
        }
    ' "$work/outputs" "$1"
}
# The three actions this tree cannot run for itself. A checkout is the tree
# being here, which is what a later step gets to read; a cache is its key,
# resolved and printed rather than restored; an upload is its name and paths,
# recorded and copied nowhere. Anything else is still a skip, and says so: a
# stub claiming success for an action it does not model would be the false green
# this walk exists to avoid. Both counts are bumped at the bottom, so a stub
# becomes a stub only once its work is done.
stub_step() { # stub_step <label> <ref> <with file> -> 0 done or skipped, 1 failed
    local label="$1" action="${2%@*}" key resolved name paths
    case "$action" in
        actions/checkout)
            [ -d "$root/.github/workflows" ] || {
                printf 'FAIL  %s  the tree to check out is not here\n' "$label"
                return 1
            }
            printf 'stub  %s  (actions/checkout: the tree is already here)\n' "$label" ;;
        actions/cache)
            key="$(with_value "$3" key)"
            [ -n "${key// /}" ] || {
                printf 'FAIL  %s  the cache step names no key\n' "$label"
                return 1
            }
            # An unresolved reference would restore juce- for every pin, so it
            # fails here instead of passing as a key nobody wrote.
            resolved="$(resolve "$key")" || {
                printf 'FAIL  %s  the key %s names an output no step wrote\n' \
                    "$label" "$key"
                return 1
            }
            printf 'stub  %s  (actions/cache: key %s)\n' "$label" "$resolved" ;;
        actions/upload-artifact)
            # A no-op: nothing is copied. The name and the paths a download
            # would ask for are recorded in the walk's `artifacts` table rather
            # than the step passed over. A step naming no path has nothing to
            # upload, which `if-no-files-found: error` makes a failed run.
            name="$(with_value "$3" name)"
            paths="$(with_value "$3" path | tr '\n' ' ')"
            paths="${paths%"${paths##*[! ]}"}"   # tr left a trailing space
            [ -n "$paths" ] || {
                printf 'FAIL  %s  the upload names no path\n' "$label"
                return 1
            }
            name="${name:-artifact}"
            printf '%s\t%s\n' "$name" "$paths" >> "$work/artifacts"
            printf 'stub  %s  (actions/upload-artifact: %s <- %s)\n' \
                "$label" "$name" "$paths" ;;
        *) printf 'skip  %s  (uses: %s — no stub for that action)\n' "$label" "$2"
           return 0 ;;
    esac
    ran=$((ran + 1))
    stubbed=$((stubbed + 1))
}

ran=0
stubbed=0
while IFS="$(printf '\037')" read -r job name kind cond path where ref id; do
    label="$job / $name"
    # The condition first: a runner weighs it before it would need the action
    # or the shell at all, so a conditional `uses:` step is skipped by its `if:`
    # rather than reported as wanting a runner, and is not stubbed either.
    if [ -n "$cond" ] && [ "$conditional" -eq 0 ]; then
        printf 'skip  %s  (if: %s)\n' "$label" "$cond"
        continue
    fi
    if [ "$kind" != "run" ] && [ "$stub_uses" -eq 0 ]; then
        printf 'skip  %s  (uses: %s — needs a runner; --stub-uses stands in)\n' \
            "$label" "$ref"
        continue
    fi
    if ! selected "$name"; then
        continue
    fi
    # One place decides the plan row, so `--list` cannot run a stub by mistake.
    if [ "$list" -eq 1 ]; then
        if [ "$kind" = "run" ]; then printf 'plan  %s\n' "$label"
        else printf 'plan  %s  (stub: %s)\n' "$label" "$ref"; fi
        continue
    fi
    if [ "$kind" != "run" ]; then
        stub_step "$label" "$ref" "$path" || {
            printf 'FAIL  %s — the walk stops here, as a runner would\n' "$label"
            exit 1
        }
        continue
    fi
    printf 'run   %s\n' "$label"
    rc=0
    (
        # No fallback to the root: a working-directory that is not there fails
        # the step, as a runner would, rather than borrowing another directory.
        cd "${where:-$root}" || exit 1
        RUNNER_TEMP="$work/tmp" GITHUB_WORKSPACE="$root" GITHUB_OUTPUT="$path.out" \
            bash -e "$path"
    ) || rc=$?
    ran=$((ran + 1))
    if [ "$rc" -ne 0 ]; then
        # The body is the step's `run:` text, so nothing is lost with it: the
        # name above says which block in which workflow to read.
        printf 'FAIL  %s exited %d — the walk stops here, as a runner would\n' \
            "$label" "$rc"
        exit "$rc"
    fi
    [ -z "$id" ] || record_outputs "$id" "$path.out"
done < "$plan"

if [ "$list" -eq 1 ]; then
    printf 'plan only: nothing ran\n'
    exit 0
fi
if [ "$ran" -eq 0 ]; then
    printf 'nothing to run: no step matched\n' >&2
    exit 2
fi
note=""
[ "$stubbed" -eq 0 ] || note=" ($stubbed of them stubs)"
printf 'ok    %d step(s) ran in order, none failed%s\n' "$ran" "$note"
