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
# What it does not do: no matrix, no service containers, no secrets, no
# `github.*` context. A body that reads one of those fails here the way it would
# fail on a runner with the value missing — which is the point.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-workflow.XXXXXX")" && pwd -P)"
keep=0
trap '[ "$keep" -eq 1 ] || rm -rf "$work"' EXIT

usage() {
    cat >&2 <<'EOF'
usage: bash tools/run_workflow.sh [options] <workflow name or path>
       bash tools/run_workflow.sh [options] --file <path.yml>
  --list                print the plan and run nothing
  --only <pattern>      run only steps whose name matches, case-insensitively
  --allow-conditional   run steps carrying an `if:`, instead of skipping them
  --keep                leave the per-step temp directory in place
EOF
    exit 2
}
refuse() { printf 'run_workflow: %s\n' "$1" >&2; exit 2; }

list=0 only="" conditional=0 file=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --list) list=1 ;;
        --only) [ "$#" -ge 2 ] || usage; only="$2"; shift ;;
        --allow-conditional) conditional=1 ;;
        --keep) keep=1 ;;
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
            path = File.join(dir, "#{job}-#{i}.sh")
            File.write(path, step["run"].to_s) if kind == "run"
            name = step["name"].to_s
            name = step["uses"].to_s if name.empty?
            # A unit separator, not a tab: tab is IFS whitespace, so bash would
            # collapse the empty condition field and shift every later column.
            puts [job, name, kind, cond, path,
                  step["working-directory"].to_s].join("\x1f")
        end
    end
' "$file" "$work/bodies" > "$plan" || refuse "could not read $file"
[ -s "$plan" ] || refuse "$file has no steps this runner can read"

selected() {
    [ -z "$only" ] && return 0
    printf '%s\n' "$2" | grep -qiF -- "$only"
}

ran=0
while IFS="$(printf '\x1f')" read -r job name kind cond path where; do
    label="$job / $name"
    if [ "$kind" != "run" ]; then
        printf 'skip  %s  (uses: %s — needs a runner)\n' "$label" "$name"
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
    mkdir -p "$work/tmp"
    rc=0
    (
        cd "${where:-$root}" 2> /dev/null || cd "$root"
        RUNNER_TEMP="$work/tmp" GITHUB_WORKSPACE="$root" \
            bash -e "$path"
    ) || rc=$?
    ran=$((ran + 1))
    if [ "$rc" -ne 0 ]; then
        printf 'FAIL  %s exited %d — the walk stops here, as a runner would\n' \
            "$label" "$rc"
        [ "$keep" -eq 1 ] || printf '      (step bodies kept with --keep; run: %s)\n' \
            "$(printf 'bash -e %s' "$path")"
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
printf 'ok    %d step(s) ran in order, none failed\n' "$ran"
