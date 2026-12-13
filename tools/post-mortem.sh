#!/usr/bin/env bash
# Write one account of a finished packaging run: the last step, how long it took,
# and how it stopped. The workflow-run job hands it the run's own metadata; it
# downloads the run's small artifacts — a failure log, a record, diagnostics —
# and falls back to the run log when they do not name a step. The image is
# deliberately not fetched: it is tens of megabytes, and the run log already
# names the step it was built in.
#
#   RUN_ID=... GITHUB_REPOSITORY=owner/repo GITHUB_STEP_SUMMARY=summary \
#       bash tools/post-mortem.sh
#
# Artifacts are data. A pull request can write them, so this script only reads
# names and text files: nothing from an artifact is sourced or executed.
set -u

run_id="${RUN_ID:-}"
repo="${GITHUB_REPOSITORY:-}"
summary="${GITHUB_STEP_SUMMARY:-/dev/stdout}"
run_name="${RUN_NAME:-run $run_id}"
conclusion="${RUN_CONCLUSION:-unknown}"
event="${RUN_EVENT:-unknown}"
attempt="${RUN_ATTEMPT:-1}"
started="${RUN_STARTED:-}"
updated="${RUN_UPDATED:-}"
url="${RUN_URL:-}"

[ -n "$run_id" ] || { printf 'post-mortem: RUN_ID is required\n' >&2; exit 2; }

work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/voxatl-postmortem.XXXXXX")" \
    || { printf 'post-mortem: cannot make a work directory\n' >&2; exit 1; }
trap 'rm -rf "$work"' EXIT

field() { # field <key> <file>
    awk -v key="$1" '$1 == key { $1 = ""; sub(/^[ \t]+/, ""); print; exit }' "$2"
}

epoch() { # epoch <ISO-8601 UTC> -> seconds, or fail
    if date -u -d "$1" +%s >/dev/null 2>&1; then
        date -u -d "$1" +%s
    else
        date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$1" +%s 2>/dev/null
    fi
}

elapsed_text() { # elapsed_text <seconds>
    local seconds="$1"
    if [ "$seconds" -lt 60 ]; then
        printf '%ss' "$seconds"
    elif [ "$seconds" -lt 3600 ]; then
        printf '%dm %02ds' $((seconds / 60)) $((seconds % 60))
    else
        printf '%dh %02dm %02ds' $((seconds / 3600)) \
            $(((seconds % 3600) / 60)) $((seconds % 60))
    fi
}

last_log_step() { # last_log_step <log>
    # `gh run view --log` prefixes every line with job<TAB>step<TAB> and writes
    # `UNKNOWN STEP` for lines it cannot tie to one. Set up, Complete job, the
    # post-action steps and that placeholder are the runner's, not the packaging
    # job's last work.
    awk -F '\t' '
        NF >= 2 {
            step = $2
            sub(/^[[:space:]]+/, "", step)
            sub(/[[:space:]]+$/, "", step)
            if (step != "" && step != "Set up job" && step != "Complete job" \
                    && step != "UNKNOWN STEP" && step !~ /^Post /) last = step
        }
        END { if (last != "") print last }
    ' "$1"
}

markdown() { # markdown <text>
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/|/\\|/g; s/`/\\`/g'
}

# Only the small artifacts are fetched. The verification image is an artifact
# too, and pulling it to learn a step name the run log already has is the one
# download this job must not make — so the artifact's size decides, not a name
# that a rename could change. The API reports size_in_bytes for every artifact
# it still holds; one without a size is left behind rather than downloaded
# blind. What was skipped is named in the summary rather than passed over.
max_artifact_bytes=$((5 * 1024 * 1024))

artifact_rows=""
artifact_error=""
if [ -n "$repo" ]; then
    if ! artifact_rows="$(gh api "repos/$repo/actions/runs/$run_id/artifacts" \
            --paginate --jq '.artifacts[] | [.name, (.size_in_bytes // "")] | @tsv' \
            2>"$work/artifacts.err")"; then
        artifact_error="$(tr '\n' ' ' < "$work/artifacts.err" | sed 's/  */ /g')"
        artifact_rows=""
    fi
fi

# One download for all of them: `--name` is a repeated flag, so they need one
# call and one failure path rather than one of each.
names=()
fetched=""
skipped=""
while IFS=$'\t' read -r name bytes; do
    [ -n "$name" ] || continue
    if [ -n "$bytes" ] && [ "$bytes" -le "$max_artifact_bytes" ] 2>/dev/null; then
        names+=(-n "$name")
        fetched="${fetched:+$fetched, }$name"
    else
        skipped="${skipped:+$skipped; }$name"
    fi
done <<< "$artifact_rows"

failure_file=""
in_flight_file=""
artifact_step=""
artifact_reason=""
artifact_status=""
if [ "${#names[@]}" -gt 0 ]; then
    mkdir -p "$work/artifacts"
    if ! gh run download "$run_id" "${names[@]}" -D "$work/artifacts" \
            >"$work/download.out" 2>"$work/download.err"; then
        artifact_error="${artifact_error:+$artifact_error; }$(tr '\n' ' ' \
            < "$work/download.err" | sed 's/  */ /g')"
        fetched=""
    fi
    # A failure log or an in-flight marker is the run's own account of where it
    # stopped; a record downloaded beside it may carry neither.
    failure_file="$(find "$work/artifacts" -type f -name failure.txt -print -quit 2>/dev/null || true)"
    in_flight_file="$(find "$work/artifacts" -type f -name in-flight -print -quit 2>/dev/null || true)"
    if [ -n "$failure_file" ]; then
        artifact_step="$(field step "$failure_file")"
        artifact_status="$(field status "$failure_file")"
        artifact_reason="$(field reason "$failure_file")"
    fi
    if [ -z "$artifact_step" ] && [ -n "$in_flight_file" ]; then
        artifact_step="$(field step "$in_flight_file")"
    fi
fi

# The log is fetched when no small artifact exists, and also when the ones that
# do carry no step record (a green headless run uploads its image, which is not
# downloaded here, and no failure.txt). It is evidence only: no line from it is
# executed.
log_file="$work/run.log"
log_fetched=0
log_step=""
if [ -z "$artifact_step" ]; then
    if gh run view "$run_id" --log > "$log_file" 2>"$work/log.err"; then
        log_fetched=1
        log_step="$(last_log_step "$log_file")"
    fi
fi

last_step="${artifact_step:-${log_step:-unknown}}"
reason="${artifact_reason:-}"

case "$conclusion" in
    success)          stop_class="success" ;;
    failure)          stop_class="failure" ;;
    cancelled)        stop_class="cancelled" ;;
    timed_out)        stop_class="timeout" ;;
    startup_failure)  stop_class="startup failure" ;;
    *)                stop_class="$conclusion" ;;
esac
# A cancelled packaging run can exit 143, which is a signal rather than a failed
# command. The run's conclusion is normally already cancelled; this keeps the
# artifact's own status from being read as a build failure if it is not.
if [ "$stop_class" = "failure" ] && [ "$artifact_status" = "143" ]; then
    stop_class="cancelled"
fi

elapsed="unknown"
if [ -n "$started" ] && [ -n "$updated" ]; then
    start_epoch="$(epoch "$started" 2>/dev/null || true)"
    end_epoch="$(epoch "$updated" 2>/dev/null || true)"
    if [ -n "$start_epoch" ] && [ -n "$end_epoch" ] && [ "$end_epoch" -ge "$start_epoch" ]; then
        elapsed="$(elapsed_text "$((end_epoch - start_epoch))")"
    fi
fi

if [ -n "$fetched" ]; then
    evidence="artifacts: $fetched"
elif [ "${#names[@]}" -gt 0 ]; then
    evidence="artifacts could not be downloaded"
else
    evidence=""
fi
[ -z "$skipped" ] || evidence="${evidence:+$evidence; }skipped: $skipped"
[ -z "$artifact_error" ] || evidence="${evidence:+$evidence; }artifact error: $artifact_error"
if [ "$log_fetched" -eq 1 ]; then
    evidence="${evidence:+$evidence; }run log"
fi
[ -n "$evidence" ] || evidence="run log unavailable"

reason_short="$(printf '%s' "$reason" | tr '\n' ' ' | cut -c1-300)"

{
    printf '## Packaging post-mortem\n\n'
    printf '**Run:** [%s](%s) · attempt `%s` · event `%s`\n\n' \
        "$(markdown "$run_name")" "$url" "$attempt" "$(markdown "$event")"
    printf '| | |\n|---|---|\n'
    printf '| Last step | `%s` |\n' "$(markdown "$last_step")"
    printf '| Elapsed | %s |\n' "$elapsed"
    printf '| Stop class | `%s` |\n' "$(markdown "$stop_class")"
    [ -z "$reason_short" ] || printf '| Reason | %s |\n' "$(markdown "$reason_short")"
    printf '| Evidence | %s |\n' "$(markdown "$evidence")"
} >> "$summary"

printf 'post-mortem: %s; last step: %s; elapsed: %s; stop: %s\n' \
    "$run_id" "$last_step" "$elapsed" "$stop_class"
