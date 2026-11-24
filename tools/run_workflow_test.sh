#!/usr/bin/env bash
# tools/run_workflow.sh against fixtures: order, skips, and where it stops.
#
#     bash tools/run_workflow_test.sh        (exit 0 = every check passed)
#
# The runner exists because no workflow here has ever executed: this repository has
# no remote, so a broken step would be found on a runner that does not exist yet.
# What can go wrong with a tool like that is quiet — running `uses:` steps as if
# they were shell, running a step out of order, continuing past a failure, or
# "listing" a plan by executing it. Each is a case here.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\nrun_workflow  %d checks, %d failures\n' "$checks" "$failures"; }

work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-run-workflow.XXXXXX")" && pwd -P)"
trap 'rm -rf "$work"' EXIT
runner="$root/tools/run_workflow.sh"

cat > "$work/fixture.yml" <<YAML
name: fixture
on: [push]
jobs:
  walk:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262
      - name: first
        run: echo one >> "$work/order"
      - name: second
        run: echo two >> "$work/order"
      - name: third
        run: echo three >> "$work/order"
      - name: only when told
        if: always()
        run: echo conditional >> "$work/order"
      - name: stops the walk
        run: exit 7
      - name: never reached
        run: echo after >> "$work/order"
YAML
# The fixture's bodies are literal shell: $work has to arrive as a value, not a
# name, so the path is written into a copy of the file instead of exported.
sed -i '' "s|\$work|$work|g" "$work/fixture.yml" 2>/dev/null \
    || sed -i "s|\$work|$work|g" "$work/fixture.yml"

run() { # run <label> <exit> <words it must say> [runner args...]
    local label="$1" want="$2" needle="$3" rc=0
    shift 3
    bash "$runner" "$@" > "$work/out" 2>&1 || rc=$?
    if [ "$rc" = "$want" ]; then ok "$label exits $want"
    else fail "$label exits $want (got $rc)"; fi
    if grep -qiF -- "$needle" "$work/out"; then ok "$label says why"
    else fail "$label says why (no \"$needle\" in its output)"; fi
}

# ---- the plan is a plan -----------------------------------------------------
rm -f "$work/order"
run "--list" 0 "plan only: nothing ran" --list --file "$work/fixture.yml"
if [ ! -e "$work/order" ]; then ok "--list executed nothing"
else fail "--list executed a step (order file exists)"; fi

# ---- order, skips and the stop ---------------------------------------------
run "the walk" 7 "stops here, as a runner would" --file "$work/fixture.yml"
got="$(cat "$work/order" 2>/dev/null | tr '\n' ' ')"
if [ "$got" = "one two three " ]; then
    ok "steps ran in file order, the conditional one skipped"
else
    fail "steps ran in file order, the conditional one skipped (got '$got')"
fi
if grep -qF "uses: actions/checkout" "$work/out"; then
    ok "a uses: step is reported and skipped, not run as shell"
else
    fail "the runner did not say why it skipped the checkout step"
fi
if [ ! -e "$work/order.after" ] && ! grep -qx 'after' "$work/order" 2>/dev/null; then
    ok "the step after the failure was not run"
else
    fail "the walk continued past a failing step"
fi

# ---- the two options that change the walk ----------------------------------
rm -f "$work/order"
run "--allow-conditional" 7 "stops here" --file "$work/fixture.yml" --allow-conditional
if grep -qx 'conditional' "$work/order" 2>/dev/null; then
    ok "--allow-conditional runs a step carrying an if:"
else
    fail "--allow-conditional did not run the step with an if:"
fi
rm -f "$work/order"
run "--only" 0 "1 step(s) ran" --file "$work/fixture.yml" --only third
got="$(cat "$work/order" 2>/dev/null | tr '\n' ' ')"
if [ "$got" = "three " ]; then ok "--only runs just the step it names"
else fail "--only runs just the step it names (got '$got')"; fi

# ---- the stubs -------------------------------------------------------------
# checkout, cache and upload-artifact are the three `uses:` steps a job can be
# walked without a runner. The cache key comes from what an earlier step wrote
# to $GITHUB_OUTPUT, so a key naming an output nothing wrote is caught here
# rather than restoring one entry for every pin; the upload is a no-op whose
# name and path list are recorded, and a download is left as the control for an
# action with no stub at all. Its ref is a placeholder: nothing resolves it.
cat > "$work/stub.yml" <<'YAML'
name: stub fixture
on: [push]
jobs:
  walk:
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262
      - name: the pin
        id: pin
        run: |
          echo "commit=abc123" >> "$GITHUB_OUTPUT"
      - name: the cache
        uses: actions/cache@5a3ec84eff668545956fd18022155c47e93e2684
        with:
          key: juce-${{ steps.pin.outputs.commit }}
      - name: the artifact
        uses: actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02
        with:
          name: records
          path: |
            dist/one.txt
            dist/two.txt
          if-no-files-found: error
      - name: an action with no stub
        uses: actions/download-artifact@0000000000000000000000000000000000000000
YAML
run "--stub-uses" 0 "actions/cache: key juce-abc123" --stub-uses --file "$work/stub.yml"
if grep -qF "no stub for that action" "$work/out"; then
    ok "an action with no stub is still skipped, and says so rather than pretending"
else
    fail "an action with no stub was not reported as such"
fi
# A path block scalar is several lines in the YAML; a stub that read the last
# `with:` line would name one path here and lose the rest.
if grep -qF "actions/upload-artifact: records <- dist/one.txt dist/two.txt" \
    "$work/out"; then
    ok "an artifact is recorded by name and every path, not skipped"
else
    fail "the artifact stub did not record the name and both paths"
fi
if grep -qF "4 step(s) ran in order, none failed (3 of them stubs)" "$work/out"; then
    ok "the walk counts the stubs it ran, so a stub cannot pass for a step"
else
    fail "the walk did not count its stubs"
fi
run "the checkout stub" 0 "the tree is already here" \
    --stub-uses --only checkout --file "$work/stub.yml"

# An upload with no path would keep nothing, which `if-no-files-found: error`
# turns into a failed run, so the stub fails too instead of passing for it.
cat > "$work/no-path.yml" <<'YAML'
name: no path fixture
on: [push]
jobs:
  walk:
    steps:
      - name: the artifact
        uses: actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02
        with:
          name: records
YAML
run "an artifact naming no path" 1 "the upload names no path" \
    --stub-uses --file "$work/no-path.yml"

cat > "$work/empty-key.yml" <<'YAML'
name: empty key fixture
on: [push]
jobs:
  walk:
    steps:
      - name: writes nothing
        id: pin
        run: echo nothing
      - name: the cache
        uses: actions/cache@5a3ec84eff668545956fd18022155c47e93e2684
        with:
          key: juce-${{ steps.pin.outputs.commit }}
YAML
run "a cache key naming an output no step wrote" 1 "an output no step wrote" \
    --stub-uses --file "$work/empty-key.yml"

# ---- a condition is reported before what the step needs --------------------
# A runner weighs a step's `if:` before it would need the action or the shell,
# so a conditional `uses:` step is skipped by its condition rather than reported
# as wanting a runner — and with --stub-uses it is skipped, not stubbed for one.
cat > "$work/conditional-uses.yml" <<'YAML'
name: conditional uses fixture
on: [push]
jobs:
  walk:
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262
      - name: downloads only for a tag
        if: startsWith(github.ref, 'refs/tags/')
        uses: actions/download-artifact@0000000000000000000000000000000000000000
      - name: runs regardless
        run: echo walked
YAML
run "a conditional uses: step" 0 \
    "downloads only for a tag  (if: startsWith(github.ref, 'refs/tags/'))" \
    --file "$work/conditional-uses.yml"
run "a conditional uses: step, --allow-conditional" 0 "no stub for that action" \
    --allow-conditional --stub-uses --file "$work/conditional-uses.yml"

# ---- what it refuses -------------------------------------------------------
run "no arguments" 2 "usage:" 
run "an unknown workflow" 2 "no workflow no_such_workflow" --list no_such_workflow
run "a step pattern that matches nothing" 2 "no step matched" \
    --file "$work/fixture.yml" --only no_such_step

summary
[ "$failures" -eq 0 ]
