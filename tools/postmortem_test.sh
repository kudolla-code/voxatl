#!/usr/bin/env bash
# Drive tools/post-mortem.sh with a stub gh: a failed run whose artifact names
# the step, a run whose only artifact is the image, and a run with a record
# beside that image — the choices the workflow-run job has to make about what to
# fetch, and what to name as skipped. No network, no runner and no GitHub token
# are needed.
set -u

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-postmortem-test.XXXXXX")" \
    || { printf 'error: cannot make a work directory\n' >&2; exit 1; }
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/bin"
cat > "$work/bin/gh" <<'GH'
#!/bin/sh
# The API answers with name and size, as the real one does: the size is what
# decides whether an artifact is fetched, and the image is the one too large.
mode="${POSTMORTEM_MODE:-}"
case "$1" in
    api)
        case "$mode" in
            artifact) printf 'clean-package-logs\t4096\n' ;;
            log)      printf 'voxatl-dmg\t125829120\n' ;;
            mixed)    printf 'clean-package-record\t2048\nvoxatl-dmg\t125829120\n' ;;
            *)        printf 'unknown POSTMORTEM_MODE=%s\n' "$mode" >&2; exit 2 ;;
        esac
        ;;
    run)
        case "$2" in
            download)
                [ "$mode" = log ] && {
                    printf 'post-mortem downloaded when the API named only the image\n' >&2
                    exit 1
                }
                dir="" names=""
                while [ $# -gt 0 ]; do
                    case "$1" in
                        -n) names="$names $2"; shift ;;
                        -D) dir="$2"; shift ;;
                    esac
                    shift
                done
                for name in $names; do
                    case "$name" in
                        clean-package-logs)
                            mkdir -p "$dir/dist/logs"
                            cat > "$dir/dist/logs/failure.txt" <<'FAILURE'
voxatl failure
step       running auval
status     1
reason     auval did not validate the Audio Unit
FAILURE
                            ;;
                        clean-package-record)
                            mkdir -p "$dir/dist/stage"
                            printf 'gate    passed\n' > "$dir/dist/stage/CHECKS.txt"
                            ;;
                        *)
                            printf 'post-mortem downloaded %s\n' "$name" >&2
                            exit 1
                            ;;
                    esac
                done
                ;;
            view)
                [ "$mode" = artifact ] && {
                    printf 'post-mortem called the log after it had an artifact step\n' >&2
                    exit 1
                }
                printf 'package\tSet up job\t2026-01-01T00:00:00Z start\n'
                printf 'package\tthe checkout is bare\t2026-01-01T00:00:01Z\n'
                printf 'package\tthe packaging run\t2026-01-01T00:01:04Z\n'
                printf 'package\tUNKNOWN STEP\t2026-01-01T00:01:04Z trailing line\n'
                printf 'package\tComplete job\t2026-01-01T00:01:05Z\n'
                ;;
        esac
        ;;
    *)
        printf 'unexpected gh call: %s\n' "$*" >&2
        exit 2
        ;;
esac
GH
chmod +x "$work/bin/gh"

failures=0
checks=0
ok() { printf '  ok    %s\n' "$1"; checks=$((checks + 1)); }
fail() { printf 'FAIL  %s\n' "$1"; failures=$((failures + 1)); checks=$((checks + 1)); }

run_case() { # run_case <name> <mode> <conclusion> <started> <updated>
    local name="$1" mode="$2" conclusion="$3" started="$4" updated="$5"
    local summary="$work/$name.summary" out="$work/$name.out" rc=0
    : > "$summary"
    PATH="$work/bin:$PATH" \
    POSTMORTEM_MODE="$mode" \
    GITHUB_REPOSITORY="owner/repo" \
    GITHUB_STEP_SUMMARY="$summary" \
    RUN_ID=12345 \
    RUN_NAME="clean-checkout packaging" \
    RUN_CONCLUSION="$conclusion" \
    RUN_EVENT=pull_request \
    RUN_ATTEMPT=1 \
    RUN_STARTED="$started" \
    RUN_UPDATED="$updated" \
    RUN_URL="https://github.com/owner/repo/actions/runs/12345" \
    bash "$root/tools/post-mortem.sh" > "$out" 2>&1 || rc=$?
    printf '%s\n' "$rc"
}

# 1. Artifacts are present and carry the manifest: the last step and reason come
#    from failure.txt, and the log is never fetched.
rc="$(run_case artifact artifact failure 2026-01-01T00:00:00Z 2026-01-01T00:12:34Z)"
summary="$work/artifact.summary"
if [ "$rc" -eq 0 ] \
    && grep -Fq '| Last step | `running auval` |' "$summary" \
    && grep -Fq '| Elapsed | 12m 34s |' "$summary" \
    && grep -Fq '| Stop class | `failure` |' "$summary" \
    && grep -Fq '| Reason | auval did not validate the Audio Unit |' "$summary" \
    && grep -Fq 'artifacts: clean-package-logs' "$summary"; then
    ok "a failed run's artifacts name the last step, elapsed time and stop class"
else
    fail "artifact case produced the wrong summary ($(tr '\n' '|' < "$summary"))"
fi

# 2. No artifacts: the log is fetched, the runner's synthetic steps are skipped,
#    and the summary says the log was the evidence.
rc="$(run_case log log success 2026-01-01T00:00:00Z 2026-01-01T00:01:05Z)"
summary="$work/log.summary"
if [ "$rc" -eq 0 ] \
    && grep -Fq '| Last step | `the packaging run` |' "$summary" \
    && grep -Fq '| Elapsed | 1m 05s |' "$summary" \
    && grep -Fq '| Stop class | `success` |' "$summary" \
    && grep -Fq '| Evidence | skipped: voxatl-dmg; run log |' "$summary"; then
    ok "a run whose only artifact is the image falls back to the log for its last step"
else
    fail "log case produced the wrong summary ($(tr '\n' '|' < "$summary"))"
fi

# 3. A cancelled run's timeout class is its own, not a build failure.
rc="$(run_case timeout log cancelled 2026-01-01T00:00:00Z 2026-01-01T00:00:42Z)"
summary="$work/timeout.summary"
if [ "$rc" -eq 0 ] \
    && grep -Fq '| Elapsed | 42s |' "$summary" \
    && grep -Fq '| Stop class | `cancelled` |' "$summary"; then
    ok "a cancelled run is named cancelled, with its elapsed time"
else
    fail "cancelled case produced the wrong summary ($(tr '\n' '|' < "$summary"))"
fi

# 4. The image and a record are both artifacts: the record is fetched, the
#    image is named as skipped, and the step comes from the run log because the
#    record alone names none.
rc="$(run_case mixed mixed success 2026-01-01T00:00:00Z 2026-01-01T00:01:05Z)"
summary="$work/mixed.summary"
if [ "$rc" -eq 0 ] \
    && grep -Fq '| Last step | `the packaging run` |' "$summary" \
    && grep -Fq '| Stop class | `success` |' "$summary" \
    && grep -Fq '| Evidence | artifacts: clean-package-record; skipped: voxatl-dmg; run log |' "$summary"; then
    ok "a record is fetched, an image-sized artifact is left behind, and the log answers"
else
    fail "mixed case produced the wrong summary ($(tr '\n' '|' < "$summary"))"
fi

# 5-7. The job is woken by name, and the list has to be the whole set: every
#      producer under `workflow_run.workflows` has to be the `name:` of a
#      workflow in the tree, every workflow whose steps run the image build has
#      to be under it, and the three the list was written against have to still
#      package. A rename on either side otherwise leaves the job subscribed to
#      nothing; a new packaging workflow left out of the list would fail its run
#      unreported, with nothing here to say so.
if ! command -v ruby >/dev/null 2>&1; then
    fail "ruby is needed to read post-mortem.yml's trigger, and is not on PATH"
elif ! trigger="$(ruby -ryaml -e '
        dir = ARGV[0]
        begin
            doc = YAML.load_file(File.join(dir, "post-mortem.yml"))
        rescue SystemCallError, Psych::SyntaxError => e
            abort "post-mortem.yml could not be read: #{e.message.sub(/\A\(.*?\): /, "")}"
        end
        # Psych reads an unquoted `on` as the boolean true.
        on = doc.is_a?(Hash) ? (doc[true] || doc["on"]) : nil
        run = on.is_a?(Hash) ? on["workflow_run"] : nil
        run = {} unless run.is_a?(Hash)
        names = Array(run["workflows"]).map(&:to_s)
        docs = {}
        Dir[File.join(dir, "*.yml")].each do |path|
            other = (YAML.load_file(path) rescue nil)
            docs[path] = other if other.is_a?(Hash)
        end
        known = docs.values.map { |d| d["name"].to_s }.reject(&:empty?)
        # A workflow packages the app when a step runs the image build: build-dmg.sh
        # itself, or the headless proof that drives it. Only a command counts, so a
        # comment, an input or an error message naming the script does not make its
        # workflow look like a packager.
        invocation = %r{(?:^|[\s;&|(!])(?:bash|sh|exec)\s+(?:\./)?tools/(?:build-dmg|headless_proof)\.sh\b|^\s*(?:\./)?tools/(?:build-dmg|headless_proof)\.sh\b}
        packagers = docs.values.map do |d|
            jobs = d["jobs"].is_a?(Hash) ? d["jobs"].values : []
            steps = jobs.flat_map do |job|
                job.is_a?(Hash) && job["steps"].is_a?(Array) ? job["steps"] : []
            end
            runs = steps.map { |step| step.is_a?(Hash) ? step["run"].to_s : "" }
            d["name"].to_s if runs.any? { |text| text =~ invocation }
        end.compact.reject(&:empty?)
        puts names.length
        puts Array(run["types"]).map(&:to_s).join(",")
        puts (names - known).join(", ")
        puts packagers.join(", ")
        puts (packagers - names).join(", ")
    ' "$root/.github/workflows" 2>"$work/trigger.err")"; then
    reason="$(head -n 1 "$work/trigger.err")"
    fail "${reason:-post-mortem.yml could not be read}"
else
    # Five lines, in that order: the producer count, its event types, the
    # producers no workflow in the tree names, the workflows that package the app,
    # and the packagers the trigger does not wait on.
    producers=0
    types=""
    missing=""
    packagers=""
    unlisted=""
    { read -r producers; read -r types; read -r missing
      read -r packagers; read -r unlisted; } <<< "$trigger"

    if [ "$producers" -eq 0 ]; then
        fail "the post-mortem's workflow_run trigger names no producer, so a finished packaging run wakes nothing"
    elif [ -n "$missing" ]; then
        fail "the post-mortem waits on a workflow name nothing carries: $missing"
    else
        ok "every workflow the post-mortem waits on is a workflow that exists"
    fi

    case ",$types," in
        *,completed,*)
            ok "the post-mortem fires when a run completes" ;;
        *)
            fail "the post-mortem's workflow_run types are \"$types\", so a completed run would not wake it" ;;
    esac

    if [ -z "$packagers" ]; then
        fail "no workflow in the tree runs the image build, so nothing here can tell whether the post-mortem's list is complete"
    else
        if [ -n "$unlisted" ]; then
            fail "the post-mortem does not wait on a workflow that packages the app: $unlisted"
        else
            ok "every workflow that packages the app is one the post-mortem waits on"
        fi

        # The three packagers the list was written against, by name. A fourth is
        # caught above; losing one of these must be an edit here and in
        # post-mortem.yml together, not a requirement that shrank with a workflow
        # that stopped packaging.
        lost=""
        for name in "clean-checkout packaging" "headless packaging proof" "installed Audio Unit"; do
            case ", $packagers," in
                *", $name,"*) ;;
                *) lost="$lost${lost:+, }$name" ;;
            esac
        done
        if [ -n "$lost" ]; then
            fail "the packaging set no longer includes $lost: that workflow stopped running the image build, or this check stopped seeing it"
        else
            ok "the three workflows the list was written against still package the app"
        fi
    fi
fi

printf '\npostmortem test  %d check(s), %d failure(s)\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
