#!/usr/bin/env bash
# The screenshot refresh dispatch, driven without a runner.
#
#     bash tools/editor_refresh_test.sh        (exit 0 = every check passed)
#
# refresh-editor-shots.yml is the supported way to refresh both architectures'
# reference screenshots and provenance on real runners. This suite reads its job
# bodies out of the workflow, runs the architecture guard and refresh step
# against a stub snapshot tool on both architectures, and drives the proposing
# step against a local bare remote with valid artifacts and with broken ones.
# The final step's gh command is driven against a stub, so no network, no runner
# and no GitHub write happen here.
set -u

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$root/tools/keep-logs.sh"

checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\neditor refresh  %d checks, %d failures\n' "$checks" "$failures"; }
expect() { # expect <what> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"
    else fail "$1 (expected '$2', got '$3')"; fi
}
has() { # has <what> <needle> <haystack>
    case "$3" in
        *"$2"*) ok "$1" ;;
        *) fail "$1 (no '$2' in: $(printf '%s' "$3" | tr '\n' '|'))" ;;
    esac
}
hasnt() { # hasnt <what> <needle> <haystack>
    case "$3" in
        *"$2"*) fail "$1 ('$2' is in: $(printf '%s' "$3" | tr '\n' '|'))" ;;
        *) ok "$1" ;;
    esac
}

work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-editor-refresh.XXXXXX")" && pwd -P)"
trap 'keep_logs_if_failed "$failures" "$work"; rm -rf "$work"' EXIT

for tool in ruby git; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        fail "$tool is needed for the refresh checks, and is not on PATH"
        summary
        exit 1
    fi
done

mkdir -p "$work/parsed"
if ! ruby -ryaml -e '
    y = YAML.load_file(ARGV[0])
    dir = ARGV[1]
    checkouts = []
    (y["jobs"] || {}).each_value do |spec|
        next unless spec.is_a?(Hash) && spec["steps"].is_a?(Array)
        spec["steps"].each do |s|
            next unless s.is_a?(Hash) && s["uses"].to_s.start_with?("actions/checkout")
            checkouts << (s["with"].is_a?(Hash) ? s["with"]["ref"].to_s : "")
        end
    end
    File.write("#{dir}/checkout-refs.txt", checkouts.join("\n") + "\n")
    job = (y["jobs"] || {})["refresh"]
    abort("no refresh job") unless job.is_a?(Hash)
    strategy = job["strategy"].is_a?(Hash) ? job["strategy"] : {}
    matrix = strategy["matrix"].is_a?(Hash) ? strategy["matrix"] : {}
    entries = matrix["include"].is_a?(Array) ? matrix["include"] : []
    File.write("#{dir}/arches.txt", entries.map { |e| e.is_a?(Hash) ? e["arch"].to_s : "" }.join("\n") + "\n")
    File.write("#{dir}/runners.txt", entries.map { |e| e.is_a?(Hash) ? e["runner"].to_s : "" }.join("\n") + "\n")
    steps = job["steps"].is_a?(Array) ? job["steps"] : []
    arch_step = steps.find { |s| s.is_a?(Hash) && s["name"].to_s =~ /architecture this job expects/ }
    abort("no architecture step") unless arch_step.is_a?(Hash) && arch_step["run"].is_a?(String)
    build = steps.find { |s| s.is_a?(Hash) && s["name"].to_s =~ /build editor_snapshot/ }
    abort("no build step") unless build.is_a?(Hash)
    refresh = steps.find { |s| s.is_a?(Hash) && s["name"].to_s =~ /refresh and verify/ }
    abort("no refresh step") unless refresh.is_a?(Hash) && refresh["run"].is_a?(String)
    upload = steps.find { |s| s.is_a?(Hash) && s["name"].to_s =~ /refreshed set for the proposing job/ }
    abort("no upload step") unless upload.is_a?(Hash)
    with = upload["with"].is_a?(Hash) ? upload["with"] : {}
    File.write("#{dir}/arch-body.sh", arch_step["run"])
    File.write("#{dir}/arch-if.txt", (arch_step["if"] || "").to_s)
    File.write("#{dir}/arch-env.txt", arch_step["env"].is_a?(Hash) ? arch_step["env"]["EXPECTED_ARCH"].to_s : "")
    File.write("#{dir}/arch-order.txt", steps.index(arch_step) < steps.index(build) ? "before" : "after")
    File.write("#{dir}/refresh-body.sh", refresh["run"])
    File.write("#{dir}/refresh-if.txt", (refresh["if"] || "").to_s)
    File.write("#{dir}/refresh-order.txt", steps.index(refresh) < steps.index(upload) ? "before" : "after")
    File.write("#{dir}/artifact-name.txt", with["name"].to_s)
    File.write("#{dir}/artifact-path.txt", with["path"].to_s)
    propose = (y["jobs"] || {})["propose"]
    abort("no propose job") unless propose.is_a?(Hash)
    File.write("#{dir}/needs.txt", Array(propose["needs"]).map(&:to_s).join(","))
    psteps = propose["steps"].is_a?(Array) ? propose["steps"] : []
    downloads = psteps.select { |s| s.is_a?(Hash) && s["uses"].to_s.start_with?("actions/download-artifact") }
    File.write("#{dir}/downloads.txt", downloads.map { |s|
        w = s["with"].is_a?(Hash) ? s["with"] : {}
        "#{w["name"]}\t#{w["path"]}"
    }.join("\n") + "\n")
    apply = psteps.find { |s| s.is_a?(Hash) && s["name"].to_s =~ /check both sets and apply/ }
    abort("no apply step") unless apply.is_a?(Hash) && apply["run"].is_a?(String)
    pr = psteps.find { |s| s.is_a?(Hash) && s["name"].to_s =~ /open a pull request/ }
    abort("no pull-request step") unless pr.is_a?(Hash) && pr["run"].is_a?(String)
    File.write("#{dir}/apply-body.sh", apply["run"])
    File.write("#{dir}/pr-body.sh", pr["run"])
    File.write("#{dir}/pr-if.txt", (pr["if"] || "").to_s)
    penv = pr["env"].is_a?(Hash) ? pr["env"] : {}
    File.write("#{dir}/pr-token.txt", penv["GH_TOKEN"].to_s)
    File.write("#{dir}/pr-branch.txt", penv["BRANCH"].to_s)
' "$root/.github/workflows/refresh-editor-shots.yml" "$work/parsed" 2> "$work/read.err"; then
    fail "the refresh workflow could not be read: $(tr '\n' '|' < "$work/read.err")"
    summary
    exit 1
fi
ok "the refresh workflow is readable and has both jobs"

# The gate-wiring suite already holds every workflow to its trigger and scopes.
# Here the workflow's own wiring and behaviour are checked.
expect "both jobs check out main" $'main\nmain' "$(cat "$work/parsed/checkout-refs.txt")"
expect "the refresh matrix runs once per architecture" $'arm64\nx86_64' \
    "$(cat "$work/parsed/arches.txt")"
expect "on the two real runner labels" $'macos-15\nmacos-15-intel' \
    "$(cat "$work/parsed/runners.txt")"
expect "the proposing job waits for both refresh jobs" "refresh" "$(cat "$work/parsed/needs.txt")"
expect "it downloads the x86_64 and arm64 artifacts into separate folders" \
    $'editor-refresh-x86_64\tartifacts/x86_64\neditor-refresh-arm64\tartifacts/arm64' \
    "$(cat "$work/parsed/downloads.txt")"
expect "the artifact carries the architecture in its name" 'editor-refresh-${{ matrix.arch }}' \
    "$(cat "$work/parsed/artifact-name.txt")"
expect "and uploads the scratch folder the refresh wrote" '${{ runner.temp }}/editor-refresh' \
    "$(cat "$work/parsed/artifact-path.txt")"
expect "the architecture guard takes its expected value from the matrix" \
    '${{ matrix.arch }}' "$(cat "$work/parsed/arch-env.txt")"
expect "the architecture guard runs before the build" "before" "$(cat "$work/parsed/arch-order.txt")"
expect "and it is not conditional" "" "$(cat "$work/parsed/arch-if.txt")"
expect "the refresh step runs before the artifact upload" "before" "$(cat "$work/parsed/refresh-order.txt")"
expect "and is not conditional" "" "$(cat "$work/parsed/refresh-if.txt")"
expect "the pull-request step runs only when the apply step changed files" \
    "steps.apply.outputs.changed == 'true'" "$(cat "$work/parsed/pr-if.txt")"
expect "the pull-request step uses the workflow token" '${{ github.token }}' \
    "$(cat "$work/parsed/pr-token.txt")"
expect "and the branch the apply step pushed" '${{ steps.apply.outputs.branch }}' \
    "$(cat "$work/parsed/pr-branch.txt")"

# ---- the architecture guard --------------------------------------------------
mkdir -p "$work/path"
cat > "$work/path/uname" <<'STUB'
#!/bin/sh
printf '%s\n' "${ARCH:-x86_64}"
STUB
chmod +x "$work/path/uname"
run_arch() { # run_arch <expected> <actual> -> arch_rc and arch_out
    arch_out="$(cd "$work" && PATH="$work/path:$PATH" EXPECTED_ARCH="$1" ARCH="$2" \
        bash "$work/parsed/arch-body.sh" 2>&1)"
    arch_rc=$?
}
run_arch arm64 arm64
expect "the architecture guard passes when uname matches" 0 "$arch_rc"
run_arch arm64 x86_64
expect "an arm64 refresh on an x86_64 runner fails" 1 "$arch_rc"
has "and names both architectures" \
    "::error::this job expects arm64, but this runner is x86_64" "$arch_out"
run_arch x86_64 arm64
expect "an x86_64 refresh on an arm64 runner fails" 1 "$arch_rc"
has "and names both architectures the other way" \
    "::error::this job expects x86_64, but this runner is arm64" "$arch_out"

# ---- the refresh step, driven with a stub snapshot tool ----------------------
refresh_body="$(cat "$work/parsed/refresh-body.sh")"
has "the refresh builds the editor_snapshot binary it runs" \
    "bin=native/build/editor_snapshot_artefacts/Release/editor_snapshot" "$refresh_body"
has "the refresh pins the stand-in screen the shots use" \
    "VOXATL_STANDIN_SCREEN=1440x900" "$refresh_body"
has "the refresh writes the running architecture's set to a scratch folder" \
    '"$bin" --refresh "$stage"' "$refresh_body"
has "and verifies the refreshed set before uploading it" \
    '"$bin" --verify "$stage"' "$refresh_body"
has "and requires 16 of 16 checked-in images to match" \
    "shots: 16 of 16 checked-in image(s) match the editor" "$refresh_body"
hasnt "the refresh step does not swallow a failure" "continue-on-error" "$refresh_body"

mkdir -p "$work/bin"
cat > "$work/bin/editor_snapshot" <<'STUB'
#!/bin/sh
mode="$1"
dir="$2"
printf '%s %s\n' "$mode" "$dir" >> "$STUB_CALLS"
if [ "$mode" = "--refresh" ]; then
    set="$dir"
    [ "$STUB_ARCH" = "x86_64" ] || set="$dir/editor-arm64"
    mkdir -p "$set"
    i=1
    while [ "$i" -le 16 ]; do
        name="$(printf 'editor-shot-%02d.png' "$i")"
        : > "$set/$name"
        i=$((i + 1))
    done
    if [ "$STUB_ARCH" = "x86_64" ]; then
        printf 'macOS version: 15.8.3\nmacOS build: 24H241\nrunner image: macos-15\nrunner image version: 20261215.0925.1\n' \
            > "$set/editor-provenance.txt"
    else
        printf 'macOS version: 15.8.3\nmacOS build: 24H241\nrunner image: macos-15-arm64\nrunner image version: 20261215.0602.1\n' \
            > "$set/provenance.txt"
    fi
    printf 'snapshot refresh: %s\n' "$set"
elif [ "$mode" = "--verify" ]; then
    files="$(find "$dir" -type f | wc -l | tr -d ' ')"
    printf 'verify %s files=%s\n' "$dir" "$files" >> "$STUB_VERIFY"
    printf 'shots: 16 of 16 checked-in image(s) match the editor\n'
else
    exit 2
fi
STUB
chmod +x "$work/bin/editor_snapshot"

run_refresh() { # run_refresh <arch> -> refresh_rc, refresh_tree, refresh_temp
    local arch="$1"
    refresh_tree="$work/refresh-$arch"
    refresh_temp="$work/temp-$arch"
    mkdir -p "$refresh_tree/native/build/editor_snapshot_artefacts/Release" "$refresh_temp"
    cp "$work/bin/editor_snapshot" "$refresh_tree/native/build/editor_snapshot_artefacts/Release/editor_snapshot"
    chmod +x "$refresh_tree/native/build/editor_snapshot_artefacts/Release/editor_snapshot"
    sed "s|\${{ matrix.arch }}|$arch|g" "$work/parsed/refresh-body.sh" > "$refresh_tree/step.sh"
    : > "$refresh_tree/calls.txt"
    : > "$refresh_tree/verify.txt"
    ( cd "$refresh_tree" && STUB_ARCH="$arch" STUB_CALLS="$refresh_tree/calls.txt" \
        STUB_VERIFY="$refresh_tree/verify.txt" RUNNER_TEMP="$refresh_temp" \
        bash "$refresh_tree/step.sh" > "$refresh_tree/run.log" 2>&1 )
    refresh_rc=$?
}

run_refresh x86_64
expect "the x86_64 refresh step passes with a matching snapshot tool" 0 "$refresh_rc"
expect "and writes all 16 PNGs to the root of its scratch set" 16 \
    "$(ls "$refresh_temp/editor-refresh"/editor-*.png 2>/dev/null | wc -l | tr -d ' ')"
if [ -f "$refresh_temp/editor-refresh/editor-provenance.txt" ]; then
    ok "and records provenance beside the root set"
else
    fail "the x86_64 refresh wrote no provenance beside the root set"
fi
has "the x86_64 verify sees its own refreshed set alone" \
    "verify $refresh_temp/editor-refresh files=17" "$(cat "$refresh_tree/verify.txt")"
has "the x86_64 step calls the snapshot tool for a refresh and a verify" \
    "--refresh $refresh_temp/editor-refresh" "$(cat "$refresh_tree/calls.txt")"

run_refresh arm64
expect "the arm64 refresh step passes with a matching snapshot tool" 0 "$refresh_rc"
expect "and writes all 16 PNGs into editor-arm64/ in its scratch set" 16 \
    "$(ls "$refresh_temp/editor-refresh/editor-arm64"/editor-*.png 2>/dev/null | wc -l | tr -d ' ')"
if [ -f "$refresh_temp/editor-refresh/editor-arm64/provenance.txt" ]; then
    ok "and records provenance inside the arm64 set"
else
    fail "the arm64 refresh wrote no provenance inside its set"
fi
has "the arm64 verify also sees its refreshed set alone" \
    "verify $refresh_temp/editor-refresh files=17" "$(cat "$refresh_tree/verify.txt")"

# ---- the proposing job -------------------------------------------------------
has "the pull-request step opens a PR against main" \
    'gh pr create --base main --head "$BRANCH"' "$(cat "$work/parsed/pr-body.sh")"

x86_prov='macOS version: 15.8.3
macOS build: 24H241
runner image: macos-15
runner image version: 20261215.0925.1'
arm_prov='macOS version: 15.8.3
macOS build: 24H241
runner image: macos-15-arm64
runner image version: 20261215.0602.1'

write_set() { # write_set <root> <prefix>
    local root="$1" prefix="$2" i=1 name
    while [ "$i" -le 16 ]; do
        name="$(printf 'editor-shot-%02d.png' "$i")"
        printf '%s x86 %s\n' "$prefix" "$name" > "$root/$name"
        printf '%s arm %s\n' "$prefix" "$name" > "$root/editor-arm64/$name"
        i=$((i + 1))
    done
    printf '%s\n' "$x86_prov" > "$root/editor-provenance.txt"
    printf '%s\n' "$arm_prov" > "$root/editor-arm64/provenance.txt"
}

base="$work/base"
mkdir -p "$base/editor-arm64"
git init -q "$base"
git -C "$base" symbolic-ref HEAD refs/heads/main
write_set "$base" old
git -C "$base" add -A
GIT_AUTHOR_DATE='2026-01-01T00:00:00Z' GIT_COMMITTER_DATE='2026-01-01T00:00:00Z' \
    git -C "$base" -c user.name=test -c user.email=test@example.test commit -q -m "old sets"

write_pair_artifacts() { # write_pair_artifacts <tree> <prefix>
    local tree="$1" prefix="$2" i=1 name
    while [ "$i" -le 16 ]; do
        name="$(printf 'editor-shot-%02d.png' "$i")"
        printf '%s x86 %s\n' "$prefix" "$name" > "$tree/artifacts/x86_64/$name"
        printf '%s arm %s\n' "$prefix" "$name" > "$tree/artifacts/arm64/editor-arm64/$name"
        i=$((i + 1))
    done
    printf '%s\n' "$x86_prov" > "$tree/artifacts/x86_64/editor-provenance.txt"
    printf '%s\n' "$arm_prov" > "$tree/artifacts/arm64/editor-arm64/provenance.txt"
}

make_apply_tree() { # make_apply_tree <label>: clone of base with artifacts and a local origin
    local label="$1"
    apply_tree="$work/apply-$label"
    apply_remote="$work/remote-$label.git"
    git clone -q "$base" "$apply_tree"
    git init --bare -q "$apply_remote"
    git -C "$apply_tree" remote set-url origin "$apply_remote"
    git -C "$apply_tree" push -q origin main
    mkdir -p "$apply_tree/artifacts/x86_64" "$apply_tree/artifacts/arm64/editor-arm64" "$apply_tree/temp"
    write_pair_artifacts "$apply_tree" fresh
}
run_apply() { # run_apply <tree> -> apply_rc, apply_out
    local tree="$1"
    : > "$tree/github-output.txt"
    apply_out="$(cd "$tree" && RUNNER_TEMP="$tree/temp" GITHUB_OUTPUT="$tree/github-output.txt" \
        GITHUB_SERVER_URL='https://github.example' GITHUB_REPOSITORY='kudolla-code/voxatl' \
        GITHUB_RUN_ID='123' GITHUB_RUN_ATTEMPT='1' bash "$work/parsed/apply-body.sh" 2>&1)"
    apply_rc=$?
}

make_apply_tree success
# A stale screenshot in the checked-in trees must not survive the replacement.
printf 'old extra root\n' > "$apply_tree/editor-old.png"
printf 'old extra arm\n' > "$apply_tree/editor-arm64/editor-old.png"
run_apply "$apply_tree"
expect "a valid pair applies on main" 0 "$apply_rc"
expect "and marks the files as changed" "changed=true" "$(grep '^changed=' "$apply_tree/github-output.txt" || true)"
expect "and names the branch it pushed" "branch=refresh-editor-shots-123-1" \
    "$(grep '^branch=' "$apply_tree/github-output.txt" || true)"
if git -C "$apply_tree" log -1 --format=%s refresh-editor-shots-123-1 2>/dev/null \
   | grep -Fq 'Refresh editor screenshots on both architectures'; then
    ok "the proposing job commits a branch from the refreshed artifacts"
else
    fail "the proposing job did not leave the refresh commit on its branch"
fi
if grep -Fq 'fresh x86 editor-shot-01.png' "$apply_tree/editor-shot-01.png" 2>/dev/null \
   && grep -Fq 'fresh arm editor-shot-01.png' "$apply_tree/editor-arm64/editor-shot-01.png" 2>/dev/null; then
    ok "the apply step replaces the root and arm64 pictures with the refreshed sets"
else
    fail "the apply step did not install the refreshed x86_64 and arm64 pictures"
fi
has "and replaces root provenance" \
    "runner image: macos-15" "$(cat "$apply_tree/editor-provenance.txt" 2>/dev/null)"
has "and replaces the arm64 provenance" \
    "runner image: macos-15-arm64" "$(cat "$apply_tree/editor-arm64/provenance.txt" 2>/dev/null)"
if [ ! -e "$apply_tree/editor-old.png" ] && [ ! -e "$apply_tree/editor-arm64/editor-old.png" ]; then
    ok "and removes old screenshots that the refreshed artifacts do not carry"
else
    fail "the apply step left a stale screenshot in the tree"
fi
if git --git-dir="$apply_remote" rev-parse --verify -q refs/heads/refresh-editor-shots-123-1 >/dev/null; then
    ok "the branch is pushed to the repository remote"
else
    fail "the refresh branch was not pushed to origin"
fi
has "the pull-request body names the run" \
    "https://github.example/kudolla-code/voxatl/actions/runs/123" "$(cat "$apply_tree/temp/pr-body.md" 2>/dev/null)"
has "and quotes both provenances" "runner image: macos-15-arm64" "$(cat "$apply_tree/temp/pr-body.md" 2>/dev/null)"

make_apply_tree unchanged
cp "$base"/editor-shot-*.png "$apply_tree/artifacts/x86_64/"
cp "$base/editor-arm64"/editor-shot-*.png "$apply_tree/artifacts/arm64/editor-arm64/"
cp "$base/editor-provenance.txt" "$apply_tree/artifacts/x86_64/"
cp "$base/editor-arm64/provenance.txt" "$apply_tree/artifacts/arm64/editor-arm64/"
run_apply "$apply_tree"
if [ "$apply_rc" -eq 0 ] && grep -qx 'changed=false' "$apply_tree/github-output.txt"; then
    ok "an unchanged pair passes and proposes nothing"
else
    fail "an unchanged pair failed or wanted a pull request (exit $apply_rc)"
fi
if [ -z "$(git -C "$apply_tree" branch --list 'refresh-*')" ] \
   && [ "$(git -C "$apply_tree" rev-list --count HEAD | tr -d ' ')" = 1 ]; then
    ok "and leaves no new branch or commit"
else
    fail "an unchanged run still made a branch or commit"
fi

make_apply_tree missing-arm
rm -rf "$apply_tree/artifacts/arm64/editor-arm64"
run_apply "$apply_tree"
if [ "$apply_rc" -eq 1 ] && printf '%s' "$apply_out" | grep -Fq 'the arm64 artifact is missing its editor-arm64 folder'; then
    ok "a missing arm64 artifact fails by name before anything is staged"
else
    fail "a missing arm64 artifact did not fail as that (exit $apply_rc)"
fi

make_apply_tree short-set
rm -f "$apply_tree/artifacts/arm64/editor-arm64/editor-shot-16.png"
run_apply "$apply_tree"
if [ "$apply_rc" -eq 1 ] && printf '%s' "$apply_out" | grep -Fq 'holds 15 screenshot(s), not 16'; then
    ok "a set with fewer than 16 screenshots fails by its count"
else
    fail "a 15-shot set was not refused by its count (exit $apply_rc: $(printf '%s' "$apply_out" | tr '\n' '|'))"
fi

make_apply_tree name-mismatch
mv "$apply_tree/artifacts/arm64/editor-arm64/editor-shot-16.png" \
    "$apply_tree/artifacts/arm64/editor-arm64/editor-other.png"
run_apply "$apply_tree"
if [ "$apply_rc" -eq 1 ] && printf '%s' "$apply_out" | grep -Fq 'hold different screenshot names'; then
    ok "two sets with different screenshot names fail as one broken pair"
else
    fail "a name mismatch between the two artifacts was not refused (exit $apply_rc)"
fi

make_apply_tree provenance-short
sed '/^runner image version: /d' "$apply_tree/artifacts/x86_64/editor-provenance.txt" \
    > "$work/provenance-short.txt" \
    && mv "$work/provenance-short.txt" "$apply_tree/artifacts/x86_64/editor-provenance.txt"
run_apply "$apply_tree"
if [ "$apply_rc" -eq 1 ] && printf '%s' "$apply_out" | grep -Fq "does not record 'runner image version'"; then
    ok "provenance missing a field fails before anything is committed"
else
    fail "incomplete provenance was not refused (exit $apply_rc)"
fi

# ---- the pull-request step, driven with a stub gh ----------------------------
mkdir -p "$work/bin-gh"
cat > "$work/bin-gh/gh" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$GH_CALLS"
printf 'https://github.example/pull/1\n'
STUB
chmod +x "$work/bin-gh/gh"
pr_log="$work/pr.log"
( cd "$work" && PATH="$work/bin-gh:$PATH" GH_TOKEN='test-token' \
    BRANCH='refresh-editor-shots-123-1' RUNNER_TEMP="$work/apply-success/temp" \
    GH_CALLS="$work/gh-calls" bash "$work/parsed/pr-body.sh" > "$pr_log" 2>&1 )
pr_rc=$?
pr_calls="$(cat "$work/gh-calls" 2>/dev/null)"
expect "the pull-request step succeeds when gh creates the PR" 0 "$pr_rc"
has "it opens a PR from the refreshed branch into main" \
    "pr create --base main --head refresh-editor-shots-123-1" "$pr_calls"
has "with the refresh title" "Refresh editor screenshots on both architectures" "$pr_calls"
has "and sends the body file the apply step wrote" "--body-file $work/apply-success/temp/pr-body.md" "$pr_calls"

summary
[ "$failures" -eq 0 ]
