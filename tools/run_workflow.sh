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
# given, because their condition is a runner's judgement, not a shell's.
#
# `--stub-uses` stands in for the two actions this tree cannot run itself:
# `actions/checkout` is the tree already being here, and `actions/cache` is its
# key, resolved from what earlier steps wrote to `$GITHUB_OUTPUT` and printed
# rather than restored. That is the whole gate-wiring job offline, and it is the
# one place the walk reads a `with:` value at all — a key naming an output no
# step wrote fails here instead of restoring the wrong tree on a runner.
#
# What it does not do: no matrix, no service containers, no secrets, no
# `github.*` context. A body that reads one of those fails here the way it would
# fail on a runner with the value missing — which is the point.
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
  --stub-uses           run checkout and cache as stubs instead of skipping them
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

# Each step becomes one record: job, step name, kind, condition, and the file
# its body was written to. Bodies are written out rather than echoed so a
# multi-line run survives exactly as YAML held it.
plan="$work/plan"
mkdir -p "$work/bodies"
ruby -ryaml -e '
    w = YAML.load_file(ARGV[0])
    dir = ARGV[1]
    (w["jobs"] || {}).each do |job, body|
        next unless body.is_a?(Hash)
        Array(body["steps"]).each_with_index do |step, i|
            next unless step.is_a?(Hash)
            kind = step["run"] ? "run" : "uses"
            cond = step["if"].to_s
            path = ""
            ref = ""
            inputs = ""
            if kind == "run"
                path = File.join(dir, "#{job}-#{i}.sh")
                File.write(path, step["run"].to_s)
            else
                ref = step["uses"].to_s
                inputs = File.join(dir, "#{job}-#{i}.with")
                given = step["with"].is_a?(Hash) ? step["with"] : {}
                File.write(inputs, given.map { |k, v| "#{k}\x1f#{v}" }.join("\n"))
            end
            name = step["name"].to_s
            name = step["uses"].to_s if name.empty?
            # A unit separator, not a tab: tab is IFS whitespace, so bash would
            # collapse the empty condition field and shift every later column.
            puts [job, name, kind, cond, path,
                  step["working-directory"].to_s, ref, step["id"].to_s,
                  inputs].join("\x1f")
        end
    end
' "$file" "$work/bodies" > "$plan" || refuse "could not read $file"
[ -s "$plan" ] || refuse "$file has no steps this runner can read"

selected() {
    [ -z "$only" ] && return 0
    printf '%s\n' "$2" | grep -qiF -- "$only"
}

# What a step writes to `$GITHUB_OUTPUT` is kept per step id, so a `with:` value
# that names `steps.<id>.outputs.<name>` can be resolved by the next one.
record_outputs() { # record_outputs <id> <GITHUB_OUTPUT file>
    local id="$1" line key
    [ -s "$2" ] || return 0
    mkdir -p "$work/outputs/$id"
    while IFS= read -r line; do
        case "$line" in
            *'<<'*) printf 'run_workflow: %s writes a multi-line output, which this walker cannot carry\n' "$id" >&2
                    continue ;;
            *'='*) key="${line%%=*}"
                   printf '%s' "${line#*=}" > "$work/outputs/$id/$key" ;;
        esac
    done < "$2"
}
resolve() { # resolve <text> -> text; 1, naming them, when a reference has no value
    ruby -e '
        dir, text = ARGV[0], ARGV[1]
        missing = []
        filled = text.gsub(/\$\{\{[^}]*steps\.([A-Za-z0-9_.-]+)\.outputs\.([A-Za-z0-9_-]+)[^}]*\}\}/) do
            path = File.join(dir, $1, $2)
            File.file?(path) ? File.read(path).strip : (missing << "steps.#{$1}.outputs.#{$2}"; "")
        end
        unless missing.empty?
            warn missing.uniq.join(", ")
            exit 3
        end
        print filled
    ' "$work/outputs" "$1"
}
with_value() { # with_value <name> <with file> -> its value, empty when absent
    [ -f "$2" ] || return 0
    sed -n "s/^$1$(printf '\037')//p" "$2"
}
# The two actions this tree cannot run for itself. A checkout is the tree being
# here, which is the only thing a step after it can want; a cache is its key,
# resolved and printed rather than restored. Anything else is still a skip, and
# says so: a stub that claimed success for an action it does not model would be
# the false green this walk exists to avoid.
stub_step() { # stub_step <label> <ref> <with file> -> 0 stubbed, 2 no stub, 1 failed
    local label="$1" action="${2%@*}" key
    case "$action" in
        actions/checkout)
            [ -d "$root/.github/workflows" ] || {
                printf 'FAIL  %s  the tree to check out is not here\n' "$label"
                return 1
            }
            printf 'stub  %s  (actions/checkout: the tree is already here)\n' "$label"
            return 0 ;;
        actions/cache)
            key="$(with_value key "$3")"
            if [ -z "$key" ]; then
                printf 'FAIL  %s  the cache step names no key\n' "$label"
                return 1
            fi
            if ! key="$(resolve "$key")"; then
                printf 'FAIL  %s  the key names an output no step wrote: every pin would share the entry\n' "$label"
                return 1
            fi
            printf 'stub  %s  (actions/cache: key %s)\n' "$label" "$key"
            printf '%s\n' "$key" >> "$work/cache-keys"
            return 0 ;;
        *) return 2 ;;
    esac
}

ran=0
stubbed=0
while IFS="$(printf '\037')" read -r job name kind cond path where ref id inputs; do
    label="$job / $name"
    if [ "$kind" != "run" ]; then
        if [ "$stub_uses" -eq 0 ]; then
            printf 'skip  %s  (uses: %s — needs a runner; --stub-uses stands in)\n' "$label" "$name"
            continue
        fi
        if [ -n "$cond" ] && [ "$conditional" -eq 0 ]; then
            printf 'skip  %s  (if: %s)\n' "$label" "$cond"
            continue
        fi
        if ! selected "$name" "$name"; then
            continue
        fi
        if [ "$list" -eq 1 ]; then
            printf 'plan  %s  (stub: %s)\n' "$label" "$ref"
            continue
        fi
        stub_rc=0
        stub_step "$label" "$ref" "$inputs" || stub_rc=$?
        case "$stub_rc" in
            0) ran=$((ran + 1)); stubbed=$((stubbed + 1)) ;;
            2) printf 'skip  %s  (uses: %s — no stub for that action)\n' "$label" "$ref" ;;
            *) printf 'FAIL  %s — the walk stops here, as a runner would\n' "$label"
               exit 1 ;;
        esac
        continue
    fi
    if [ -n "$cond" ] && [ "$conditional" -eq 0 ]; then
        printf 'skip  %s  (if: %s)\n' "$label" "$cond"
        continue
    fi
    if ! selected "$name" "$name"; then
        continue
    fi
    if [ "$list" -eq 1 ]; then
        printf 'plan  %s\n' "$label"
        continue
    fi
    printf 'run   %s\n' "$label"
    mkdir -p "$work/tmp" "$work/gho"
    : > "$work/gho/out"
    rc=0
    (
        cd "${where:-$root}" 2> /dev/null || cd "$root"
        RUNNER_TEMP="$work/tmp" GITHUB_WORKSPACE="$root" \
            GITHUB_OUTPUT="$work/gho/out" \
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
    if [ -n "$id" ]; then
        record_outputs "$id" "$work/gho/out"
    fi
done < "$plan"

if [ "$list" -eq 1 ]; then
    printf 'plan only: nothing ran\n'
    exit 0
fi
if [ "$ran" -eq 0 ]; then
    printf 'nothing to run: no step matched\n' >&2
    exit 2
fi
if [ "$stubbed" -gt 0 ]; then
    printf 'ok    %d step(s) ran in order, none failed (%d of them stubs)\n' \
        "$ran" "$stubbed"
else
    printf 'ok    %d step(s) ran in order, none failed\n' "$ran"
fi
