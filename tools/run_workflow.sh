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
# `--stub-uses` stands in for `actions/checkout` alone: the tree being here is
# what a later step gets to read, and that is enough to walk the gate-wiring job
# — whose steps need no other action — end to end offline. Nothing else is
# stubbed, because nothing else could be stubbed honestly: the cache step is
# never reached with a key this walk could resolve, and an action it does not
# model is a skip that says so rather than a green.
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
  --stub-uses           run the checkout as a stub instead of skipping it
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

# Each step becomes one record: job, step name, kind, condition, the file a
# `run:` body was written to, the working directory and the action. Only a
# `run:` body is written out, so a multi-line one survives as YAML held it; a
# `uses:` step's `with:` map is never read, because the walker never acts as
# the action.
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
            path = ""
            if kind == "run"
                path = File.join(dir, "#{job}-#{i}.sh")
                File.write(path, step["run"].to_s)
            end
            name = step["name"].to_s
            name = ref if name.empty?
            # A unit separator, not a tab: tab is IFS whitespace, so bash would
            # collapse the empty condition field and shift every later column.
            puts [job, name, kind, step["if"].to_s, path,
                  step["working-directory"].to_s, ref].join("\x1f")
        end
    end
' "$file" "$work/bodies" > "$plan" || refuse "could not read $file"
[ -s "$plan" ] || refuse "$file has no steps this runner can read"

selected() { # selected <step name>
    [ -z "$only" ] && return 0
    printf '%s\n' "$1" | grep -qiF -- "$only"
}

# The one action this tree cannot run for itself. A checkout is the tree being
# here, which is what a later step gets to read — and it is all the gate-wiring
# job's steps ask for. Anything else is still a skip, and says so: a stub
# claiming success for an action it does not model would be the false green this
# walk exists to avoid. Both counts are bumped at the bottom, so a stub becomes
# a stub only once its work is done.
stub_step() { # stub_step <label> <ref> -> 0 done or skipped, 1 failed
    local label="$1"
    case "${2%@*}" in
        actions/checkout)
            [ -d "$root/.github/workflows" ] || {
                printf 'FAIL  %s  the tree to check out is not here\n' "$label"
                return 1
            }
            printf 'stub  %s  (actions/checkout: the tree is already here)\n' "$label" ;;
        *) printf 'skip  %s  (uses: %s — no stub for that action)\n' "$label" "$2"
           return 0 ;;
    esac
    ran=$((ran + 1))
    stubbed=$((stubbed + 1))
}

ran=0
stubbed=0
while IFS="$(printf '\037')" read -r job name kind cond path where ref; do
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
        stub_step "$label" "$ref" || {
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
