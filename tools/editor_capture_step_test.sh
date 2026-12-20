#!/usr/bin/env bash
# The capture step's own failure branches, driven without a runner.
#
#     bash tools/editor_capture_step_test.sh        (exit 0 = every check passed)
#
# The step that holds the shipped AU and VST3 editors to editor-band1.png and
# editor-scaled.png once skipped itself when there was no display or session, and
# a skip is a green run with no check in it. It now fails instead, naming what was
# missing. That promise is the whole of the step's value, and it lives in a
# workflow file that a later edit can undo without any test noticing: this suite
# reads the body out of clean-package.yml, runs it against stubbed `launchctl`,
# `pgrep` and `stat` and a stub in place of the capture tool, and holds it to the
# sentence and the status each way out must produce. It also holds the editor
# job's build step to both VoxAtl_AU and VoxAtl_VST3, and the capture to calling
# the tool for both bundles with their own logs and opening and resized pictures,
# then comparing both opening live captures and both resized live captures across
# formats.
#
# The four branches it was written for — no WindowServer, no login at the console,
# no display for the process (the tool's exit 4) and an unreadable checked-in shot
# (exit 5) — are cases 2 to 6. It also holds the step that installs the AU, and the
# order of the two: the registrar lists installs, not build folders, so a capture
# handed the build path is the run that failed with "no host format claimed". The rest guard the parentheses: the tool's own
# mismatch (3) and failure (1) must not be swallowed, the AU and the tool must be
# named when the build did not leave them, the green path must print the session
# facts first, and the step must stay in the `editor` job, where a red packaging
# run cannot skip it.
#
# Case 9 holds the answer to a quieter failure: an Audio Unit is chosen by
# description, so another registered copy can be the file that opens, and a
# comparison made on it is about a build this run never made while every other
# check — the installed copy's diff, auval — still passes. The tool checks the
# image dyld mapped and refuses that load (exit 6), and the step gives that its
# own sentence rather than calling it a drawing mismatch.
# The capture pins the editor to a stand-in screen so it opens on the 1240x831
# grid with the shots, then resizes the same live editor to 620x415 for the scaled
# shot; the tool refuses another geometry with exit 7, and case 12 holds the step
# to its own sentence for that.
#
# The editor job runs once on each architecture: macos-15 (arm64) keeps the name
# `editor`, and macos-15-intel is the `editor-intel` entry. Both carry the same
# steps, so the checks below drive one body on both `uname` answers, and the
# matrix itself is read too: dropping either runner or giving both runs the same
# failure-picture artifact name would lose one of the architecture checks. Each
# entry also names its expected architecture, and a step before the build fails
# when `uname -m` answers anything else; the checks below hold the matrix pairs
# and drive that step on a match and on both mismatches.
#
# `uname` decides which shot the window is held to — the root render on x86_64, the
# `editor-arm64/` one on arm64 — so it is stubbed like the session questions, and
# cases 10 and 11 hold the choice: the arm64 run is held to that folder's picture,
# and an arm64 machine with no set of its own fails by name instead of comparing
# against the x86_64 pixels.
set -u

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$root/tools/keep-logs.sh"

checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\neditor capture step  %d checks, %d failures\n' "$checks" "$failures"; }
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

work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-editor-capture-step.XXXXXX")" && pwd -P)"
trap 'keep_logs_if_failed "$failures" "$work"; rm -rf "$work"' EXIT

if ! command -v ruby >/dev/null 2>&1; then
    fail "ruby is needed to read the capture step out of clean-package.yml, and is not on PATH"
    summary
    exit 1
fi

# The step, its condition and the jobs that carry it, read the way a runner reads
# the file. The body is the thing under test, not a copy of it.
if ! ruby -ryaml -e '
    y = YAML.load_file(ARGV[0])
    job = nil
    step = nil
    carriers = []
    y["jobs"].each do |name, spec|
        next unless spec.is_a?(Hash) && spec["steps"].is_a?(Array)
        hit = spec["steps"].find { |s| s["name"].to_s =~ /shipped AU/ }
        next unless hit
        carriers << name
        job = name
        step = hit
    end
    abort("no step named for the shipped AU") if step.nil?
    abort("the capture step has no run body") unless step["run"].is_a?(String)
    File.write(ARGV[1], step["run"])
    File.write(ARGV[2], (step["if"] || "").to_s)
    File.write(ARGV[3], job.to_s)
    File.write(ARGV[4], carriers.join(","))
    # The step that installs the AU, and where it sits: the capture loads the copy
    # the registrar knows, so a run that did not install one first would be back
    # to "no host format claimed" with nothing failing before it.
    spec = y["jobs"][job]
    install = spec["steps"].find { |s| s["name"].to_s =~ /AU this run built is the one macOS loads/ }
    abort("no step named for installing the AU") if install.nil?
    File.write(ARGV[5], install["run"].to_s)
    File.write(ARGV[6], (install["if"] || "").to_s)
    before = spec["steps"].index(install) < spec["steps"].index(step)
    File.write(ARGV[7], before ? "before" : "after")
    # Both architectures are one matrix job: the same step body runs on
    # macos-15 (arm64) and macos-15-intel (x86_64), so each checked-in set and
    # each live capture is verified on the machine whose rasteriser made it.
    matrix = spec["strategy"].is_a?(Hash) ? spec["strategy"]["matrix"] : nil
    entries = matrix.is_a?(Hash) && matrix["include"].is_a?(Array) ? matrix["include"] : []
    File.write(ARGV[8], entries.map { |e| e.is_a?(Hash) ? e["runner"].to_s : "" }.join("\n") + "\n")
    File.write(ARGV[9], entries.map { |e| e.is_a?(Hash) ? e["job_name"].to_s : "" }.join("\n") + "\n")
    File.write(ARGV[10], (spec["runs-on"] || "").to_s)
    File.write(ARGV[11], (spec["name"] || "").to_s)
    uploads = spec["steps"].select do |s|
      s.is_a?(Hash) && s["uses"].to_s.start_with?("actions/upload-artifact") &&
        s["if"].to_s.strip == "failure() || cancelled()"
    end
    abort("no failure-picture upload step in the editor job") if uploads.empty?
    File.write(ARGV[12], uploads.map { |s| (s["with"].is_a?(Hash) ? s["with"]["name"] : "").to_s }.join("\n") + "\n")
    File.write(ARGV[13], (uploads.first["with"].is_a?(Hash) ? uploads.first["with"]["path"] : "").to_s)
    build = spec["steps"].find { |s| s["name"].to_s =~ /build the AU/ }
    abort("no editor build step") if build.nil? || !build["run"].is_a?(String)
    File.write(ARGV[14], build["run"])
    # The expected architecture each matrix entry names, and the step that holds
    # the runner to it before the build.
    File.write(ARGV[15], entries.map { |e| e.is_a?(Hash) ? e["arch"].to_s : "" }.join("\n") + "\n")
    arch_step = spec["steps"].find { |s| s.is_a?(Hash) && s["name"].to_s =~ /architecture this job expects/ }
    abort("no step named for the runner architecture") if arch_step.nil? || !arch_step["run"].is_a?(String)
    File.write(ARGV[16], arch_step["run"])
    File.write(ARGV[17], (arch_step["if"] || "").to_s)
    env = arch_step["env"].is_a?(Hash) ? arch_step["env"]["EXPECTED_ARCH"].to_s : ""
    File.write(ARGV[18], env)
    before_build = spec["steps"].index(arch_step) < spec["steps"].index(build)
    File.write(ARGV[19], before_build ? "before" : "after")
' "$root/.github/workflows/clean-package.yml" "$work/body.sh" "$work/if.txt" "$work/job.txt" "$work/jobs.txt" \
    "$work/install-body.sh" "$work/install-if.txt" "$work/order.txt" \
    "$work/runners.txt" "$work/names.txt" "$work/runson.txt" "$work/job-name.txt" \
    "$work/pictures.txt" "$work/upload-paths.txt" "$work/build-body.txt" \
    "$work/arches.txt" "$work/arch-body.sh" "$work/arch-if.txt" "$work/arch-env.txt" \
    "$work/arch-order.txt" 2> "$work/read.err"; then
    fail "the capture step could not be read from clean-package.yml: $(tr '\n' '|' < "$work/read.err")"
    summary
    exit 1
fi

if [ ! -s "$work/body.sh" ]; then
    fail "the capture step body is empty, so there is nothing to hold to a sentence"
    summary
    exit 1
fi
ok "the capture step is in clean-package.yml and has a run body"

# Where the step runs: the `editor` job, which builds nothing the packaging run
# produces, so a failed build or image cannot skip it.
expect "the capture step runs in the editor job" "editor" "$(cat "$work/job.txt")"
case "$(cat "$work/jobs.txt")" in
    editor) ok "no other job carries it, so there is one body to test" ;;
    *) fail "the capture step is carried by jobs '$(cat "$work/jobs.txt")', not by editor alone" ;;
esac
# The editor job's two arms: the arm64 run keeps the plain name and the Intel
# run sits beside it on macos-15-intel, both spawned from the same step body.
expect "the editor job runs once on macos-15 and once on macos-15-intel" \
    $'macos-15\nmacos-15-intel' "$(cat "$work/runners.txt")"
expect "the arm64 entry stays editor and the Intel entry is editor-intel" \
    $'editor\neditor-intel' "$(cat "$work/names.txt")"
expect "each matrix entry names its expected architecture" \
    $'arm64\nx86_64' "$(cat "$work/arches.txt")"
expect "the job name comes from the matrix" '${{ matrix.job_name }}' "$(cat "$work/job-name.txt")"
expect "the runner comes from the matrix" '${{ matrix.runner }}' "$(cat "$work/runson.txt")"
expect "the architecture check takes its expected value from the matrix" \
    '${{ matrix.arch }}' "$(cat "$work/arch-env.txt")"
expect "the architecture check runs before the build" "before" "$(cat "$work/arch-order.txt")"
expect "and it is not conditional" "" "$(cat "$work/arch-if.txt")"
pictures="$(cat "$work/pictures.txt")"
case "$pictures" in
    *'${{ matrix.runner }}'*)
        ok "the failure pictures name the runner, so two failed runs do not collide"
        ;;
    *) fail "the failure pictures do not name the matrix runner (got: $(printf '%s' "$pictures" | tr '\n' '|'))" ;;
esac
# The failure upload is the only evidence left when a runner goes away: it has to
# keep the capture log and the highlighted difference, not just the live picture.
upload_paths="$(cat "$work/upload-paths.txt")"
has "the failure upload keeps the AU capture log" \
    "au-editor-capture.log" "$upload_paths"
has "and the AU highlighted difference image" \
    "au-editor-diff.png" "$upload_paths"
has "and the AU live window" \
    "au-editor-live.png" "$upload_paths"
has "and the AU resized live window" \
    "au-editor-resized.png" "$upload_paths"
has "and the AU resized highlighted difference image" \
    "au-editor-resized-diff.png" "$upload_paths"
has "and the VST3 capture log" \
    "vst3-editor-capture.log" "$upload_paths"
has "and the VST3 highlighted difference image" \
    "vst3-editor-diff.png" "$upload_paths"
has "and the VST3 live window" \
    "vst3-editor-live.png" "$upload_paths"
has "and the VST3 resized live window" \
    "vst3-editor-resized.png" "$upload_paths"
has "and the VST3 resized highlighted difference image" \
    "vst3-editor-resized-diff.png" "$upload_paths"
has "and the AU/VST3 opening comparison log" \
    "au-vst3-opening-compare.log" "$upload_paths"
has "and the AU/VST3 opening highlighted difference image" \
    "au-vst3-opening-diff.png" "$upload_paths"
has "and the AU/VST3 resized comparison log" \
    "au-vst3-resized-compare.log" "$upload_paths"
has "and the AU/VST3 resized highlighted difference image" \
    "au-vst3-resized-diff.png" "$upload_paths"
build_body="$(cat "$work/build-body.txt")"
has "the editor job builds the AU target" "VoxAtl_AU" "$build_body"
has "and the VST3 target the second capture opens" "VoxAtl_VST3" "$build_body"
expect "the step is unconditional apart from always()" "always()" "$(cat "$work/if.txt")"
hasnt "the body has no continue-on-error of its own" "continue-on-error" "$(cat "$work/body.sh")"
hasnt "the body never ends a run as a pass on its own" $'\nexit 0' "$(cat "$work/body.sh")"

# The registrar lists installs, not build folders, so the capture can only load a
# copy that was installed — and that step has to run first.
install_body="$(cat "$work/install-body.sh")"
has "the AU is installed with the tree's own installer" "bash tools/install-plugins.sh" "$install_body"
has "into the folder the registrar reads" \
    'dest="$HOME/Library/Audio/Plug-Ins/Components/VoxAtl.component"' "$install_body"
hasnt "and the build folder is not what the capture is handed" \
    'au=native/build/' "$(cat "$work/body.sh")"
has "the capture loads the installed copy" \
    'au="$HOME/Library/Audio/Plug-Ins/Components/VoxAtl.component"' "$(cat "$work/body.sh")"
expect "the install step runs before the capture" "before" "$(cat "$work/order.txt")"
expect "and it is unconditional too" "always()" "$(cat "$work/install-if.txt")"

# The step names the tool by the path the editor job builds it at; the copy here
# rewrites that path to the stub and leaves every other line exactly as it runs.
# The checked-in shot is named relative to the checkout, which is the working
# directory the runner gives a step, so the step runs in this folder and the two
# shots — the root's and the arm64 set's — are the empty files below.
installed="$work/home/Library/Audio/Plug-Ins/Components/VoxAtl.component"
vst3_fixture="$work/fixture-vst3/VoxAtl.vst3"
mkdir -p "$work/bin-dir" "$work/path" "$installed" "$work/editor-arm64" \
    "$vst3_fixture"
sed -e "s#^bin=native/build/.*#bin=$work/bin-dir/plugin_editor_capture#" \
    -e "s#^vst3=native/build/.*#vst3=$vst3_fixture#" \
    "$work/body.sh" > "$work/step.sh"
has "the capture step loads the VST3 from its build bundle" \
    "vst3=native/build/VoxAtl_artefacts/Release/VST3/VoxAtl.vst3" "$(cat "$work/body.sh")"
if grep -q 'native/build/' "$work/step.sh"; then
    fail "the step still names native/build/ after the rewrite, so the stubs are not what it runs"
else
    ok "the step runs the stub tool and the stub AU"
fi
: > "$work/editor-band1.png"
: > "$work/editor-scaled.png"
: > "$work/editor-arm64/editor-band1.png"
: > "$work/editor-arm64/editor-scaled.png"

# launchctl, pgrep and stat: the three questions the step asks about its session.
cat > "$work/path/launchctl" <<'STUB'
#!/bin/sh
printf '%s\n' "${SESSION:-Aqua}"
STUB
cat > "$work/path/pgrep" <<'STUB'
#!/bin/sh
[ "${SERVER:-yes}" = yes ] && exit 0
exit 1
STUB
cat > "$work/path/stat" <<'STUB'
#!/bin/sh
[ "${OWNER:-runner}" = missing ] && exit 1
printf '%s\n' "${OWNER:-runner}"
STUB
# The fourth question, and the one that picks the picture: which architecture's
# renders this machine's window is held to.
cat > "$work/path/uname" <<'STUB'
#!/bin/sh
printf '%s\n' "${ARCH:-x86_64}"
STUB
cat > "$work/bin-dir/plugin_editor_capture" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "${TOOL_ARGS:-/dev/null}"
if [ "${1:-}" = "--hold" ] && [ -n "${HOLD_EXIT:-}" ]; then
    printf 'tool says %s\n' "$HOLD_EXIT"
    exit "$HOLD_EXIT"
fi
printf 'tool says %s\n' "${TOOL_EXIT:-0}"
exit "${TOOL_EXIT:-0}"
STUB
chmod +x "$work/path/launchctl" "$work/path/pgrep" "$work/path/stat" "$work/path/uname" \
    "$work/bin-dir/plugin_editor_capture"

# The architecture guard, driven with the same stubbed `uname`: a runner that
# answers another architecture fails before anything is built, and a match
# passes.
run_arch() { # run_arch <expected> <actual> -> arch_rc and arch_out
    arch_out="$(cd "$work" && PATH="$work/path:$PATH" EXPECTED_ARCH="$1" ARCH="$2" \
        bash "$work/arch-body.sh" 2>&1)"
    arch_rc=$?
}
run_arch arm64 arm64
expect "the architecture check passes when uname matches the matrix entry" 0 "$arch_rc"
has "and prints the runner and expected architecture" \
    "runner architecture arm64 matches the expected arm64" "$arch_out"
run_arch arm64 x86_64
expect "an arm64 job on an x86_64 runner fails" 1 "$arch_rc"
has "and names the expected arm64 architecture" \
    "::error::this job expects arm64, but this runner is x86_64" "$arch_out"
run_arch x86_64 arm64
expect "an x86_64 job on an arm64 runner fails" 1 "$arch_rc"
has "and names the expected x86_64 architecture" \
    "::error::this job expects x86_64, but this runner is arm64" "$arch_out"

run_step() { # run_step <owner> <server> <tool exit> [hold exit] -> step_rc and step_out
    # In $work, as a runner runs a step in the checkout: the shot is named relative
    # to it, and the two empty files above are the root's and the arm64 set's.
    : > "$work/tool-args.txt"
    step_out="$(cd "$work" && PATH="$work/path:$PATH" OWNER="$1" SERVER="$2" \
        TOOL_EXIT="$3" HOLD_EXIT="${4:-}" TOOL_ARGS="$work/tool-args.txt" ARCH="${ARCH:-x86_64}" \
        HOME="$work/home" RUNNER_TEMP="$work/temp" bash "$work/step.sh" 2>&1)"
    step_rc=$?
}

# 1. A green run: the session facts print first, and the tool's own verdict is
#    what the step reports.
mkdir -p "$work/temp"
run_step runner yes 0
expect "a session with a window server passes when the tool agrees" 0 "$step_rc"
has "and the session is printed before anything else" \
    "session Aqua, /dev/console owned by runner, WindowServer running: yes" "$step_out"
hasnt "and a green run carries no error line" "::error::" "$step_out"
has "and an x86_64 machine is held to the render at the root" \
    "holding the live capture to editor-band1.png at 1240x831 and editor-scaled.png at 620x415 (x86_64)" "$step_out"
has "and the AU capture matched at the root opening and resized size" \
    "the AU capture matched editor-band1.png at the pinned 1240x831 opening and editor-scaled.png at the resized 620x415 editor" "$step_out"
has "and the VST3 capture also matched at both sizes" \
    "the VST3 capture matched editor-band1.png at the pinned 1240x831 opening and editor-scaled.png at the resized 620x415 editor" "$step_out"
has "and the two opening formats matched each other" \
    "the AU and VST3 opening captures matched each other at 1240x831" "$step_out"
has "and the two resized formats matched each other" \
    "the AU and VST3 resized captures matched each other at 620x415" "$step_out"
args="$(cat "$work/tool-args.txt")"
has "the AU call names the installed bundle and its opening and resized outputs" \
    "$installed $work/temp/au-editor-live.png editor-band1.png $work/temp/au-editor-diff.png $work/temp/au-editor-resized.png editor-scaled.png $work/temp/au-editor-resized-diff.png" "$args"
has "and the VST3 call names the build bundle and its opening and resized outputs" \
    "$vst3_fixture $work/temp/vst3-editor-live.png editor-band1.png $work/temp/vst3-editor-diff.png $work/temp/vst3-editor-resized.png editor-scaled.png $work/temp/vst3-editor-resized-diff.png" "$args"
has "and the opening live captures of both formats are compared with each other" \
    "--hold $work/temp/au-editor-live.png $work/temp/vst3-editor-live.png $work/temp/au-vst3-opening-diff.png" "$args"
has "and the resized live captures of both formats are compared with each other" \
    "--hold $work/temp/au-editor-resized.png $work/temp/vst3-editor-resized.png $work/temp/au-vst3-resized-diff.png" "$args"

# 1b. A cross-format comparison mismatch fails the step and names the size.
run_step runner yes 0 3
expect "a cross-format capture mismatch fails the step" 1 "$step_rc"
has "and names the opening comparison mismatch" \
    "::error::the AU and VST3 opening captures do not match at 1240x831 (exit 3)" "$step_out"

# 2. No WindowServer: the runner cannot open a window at all, and the step says
#    what is missing rather than going green with the comparison untaken.
run_step runner no 0
expect "no WindowServer fails the step" 1 "$step_rc"
has "and names the WindowServer as the missing piece" \
    "::error::this runner has no WindowServer" "$step_out"
has "and still prints the facts a reader needs first" "WindowServer running: no" "$step_out"
hasnt "and never claims a comparison it did not make" "held to" "$step_out"

# 3. A console owned by loginwindow: WindowServer is up, but no user is logged in.
run_step loginwindow yes 0
expect "a loginwindow console fails the step" 1 "$step_rc"
has "and names the owner it found" \
    "::error::/dev/console belongs to 'loginwindow'" "$step_out"

# 4. A console nothing can name: same branch, and it must not pass for lack of a
#    name.
run_step missing yes 0
expect "an owner that cannot be read fails the step" 1 "$step_rc"
has "and the owner is reported as unknown" \
    "::error::/dev/console belongs to 'unknown'" "$step_out"

# 5. The tool's exit 4: a session and a server, but no display this process may
#    open a window on.
run_step runner yes 4
expect "the tool's no-display status fails the step" 1 "$step_rc"
has "and the step says nothing could be compared" \
    "::error::no display for this process" "$step_out"

# 6. The tool's exit 5: the checked-in shot cannot be read, so the file failed and
#    not the editor.
run_step runner yes 5
expect "an unreadable checked-in shot fails the step" 1 "$step_rc"
has "and the file is blamed, not the editor" \
    "cannot be read as a picture, so nothing compared the AU this run built with it" "$step_out"
has "and it says the editor is not what failed" "not the editor" "$step_out"

# 7. The tool's exit 3: a real mismatch, named as one with its status.
run_step runner yes 3
expect "a mismatch fails the step" 1 "$step_rc"
has "and names the editor and the status" \
    "the shipped AU's editor is not the editor the checked-in shots show (exit 3)" "$step_out"

# 8. Any other failure of the tool is the same sentence, with its own status, so a
#    new exit code cannot be read as a pass.
run_step runner yes 1
expect "the tool's capture failure fails the step" 1 "$step_rc"
has "and carries the tool's status" "(exit 1)" "$step_out"

# 9. The tool's exit 6: the description resolved to another registered copy, so
#    the editor was never looked at and the step says that, not that it differs.
run_step runner yes 6
expect "a load that opened another copy fails the step" 1 "$step_rc"
has "and names the bundle the copy was not" \
    "::error::the capture opened another copy of VoxAtl, not $installed" "$step_out"
hasnt "and does not accuse the editor of drawing something else" "is not the editor" "$step_out"
if grep -Fq 'tool says 6' "$work/temp/au-editor-capture.log" 2>/dev/null \
   && grep -Fq 'tool says 6' "$work/temp/vst3-editor-capture.log" 2>/dev/null; then
    ok "and both capture logs keep the tool's exit 6 line"
else
    fail "exit 6 did not leave the tool's line in both capture logs"
fi

# 10. arm64: the live window is held to that architecture's own render, the one the
#     runner's own `--refresh` recorded, so the glyph rounding is the same on both
#     sides of the comparison instead of spending the cell allowance.
ARCH=arm64
run_step runner yes 0
expect "an arm64 machine passes against its own set" 0 "$step_rc"
has "and is held to editor-arm64/ rather than the x86_64 picture" \
    "holding the live capture to editor-arm64/editor-band1.png at 1240x831 and editor-arm64/editor-scaled.png at 620x415 (arm64)" "$step_out"
hasnt "and the root render is not what it was compared with" \
    "holding the live capture to editor-band1.png " "$step_out"
args="$(cat "$work/tool-args.txt")"
has "and the arm64 calls compare both sizes against that set" \
    "$installed $work/temp/au-editor-live.png editor-arm64/editor-band1.png $work/temp/au-editor-diff.png $work/temp/au-editor-resized.png editor-arm64/editor-scaled.png $work/temp/au-editor-resized-diff.png" "$args"
ARCH=x86_64

# 11. arm64 with no set of its own: the step fails by name, before the window is
#     opened, rather than comparing against the x86_64 renders it is not.
mv "$work/editor-arm64" "$work/editor-arm64-moved"
ARCH=arm64
run_step runner yes 0
expect "an arm64 machine with no set of its own fails" 1 "$step_rc"
has "and names the file it needed" \
    "::error::no editor-arm64/editor-band1.png for this arm64 machine" "$step_out"
has "and says what writes it" "editor_snapshot --refresh writes the running architecture's set" "$step_out"
ARCH=x86_64
mv "$work/editor-arm64-moved" "$work/editor-arm64"

# 11b. arm64 with its opening shot but no resized shot: the step also fails by
#      name before the tool runs, rather than comparing the resized editor with
#      nothing.
mv "$work/editor-arm64/editor-scaled.png" "$work/editor-arm64/editor-scaled-moved.png"
ARCH=arm64
run_step runner yes 0
expect "an arm64 machine with no resized shot fails" 1 "$step_rc"
has "and names the resized file it needed" \
    "::error::no editor-arm64/editor-scaled.png for this arm64 machine" "$step_out"
has "and says what writes the resized shot" "editor_snapshot --refresh writes the running architecture's set" "$step_out"
ARCH=x86_64
mv "$work/editor-arm64/editor-scaled-moved.png" "$work/editor-arm64/editor-scaled.png"

# 12. The tool's exit 7: the live capture and the shot differ in geometry, so
#     the step says that and does not call it a drawing mismatch.
run_step runner yes 7
expect "a geometry mismatch fails the step" 1 "$step_rc"
has "and says the two pictures differ in geometry" \
    "::error::the live capture and a checked-in shot do not have the same geometry" "$step_out"
has "and says the opening is pinned and the resized editor has its own grid" \
    "pinned to the 1240x831 grid and the resized editor to 620x415" "$step_out"
has "and says neither size is rescaled" "neither is rescaled" "$step_out"
hasnt "and does not accuse the editor of drawing something else" "is not the editor" "$step_out"
if [ ! -e "$work/temp/au-editor-live.png" ] && [ ! -e "$work/temp/au-editor-diff.png" ] \
    && [ ! -e "$work/temp/au-editor-resized.png" ] && [ ! -e "$work/temp/au-editor-resized-diff.png" ] \
    && [ ! -e "$work/temp/vst3-editor-live.png" ] && [ ! -e "$work/temp/vst3-editor-diff.png" ] \
    && [ ! -e "$work/temp/vst3-editor-resized.png" ] && [ ! -e "$work/temp/vst3-editor-resized-diff.png" ]; then
    ok "an exit 7 run wrote no live picture or difference image for either format"
else
    fail "an exit 7 run left a live picture or difference image for the upload"
fi
has "and the capture log keeps the tool's own exit 7 line" \
    "tool says 7" "$(cat "$work/temp/au-editor-capture.log" 2>/dev/null)"

# 13. No VST3 where the build leaves it: the step fails by name before either
#     window opens, so a missing VST3 cannot hide behind a green AU capture.
mv "$work/fixture-vst3" "$work/fixture-vst3-moved"
run_step runner yes 0
expect "a missing VST3 fails the step" 1 "$step_rc"
has "and names the VST3 it did not find" \
    "::error::the run did not build the VST3 at $vst3_fixture" "$step_out"
hasnt "and runs no capture when the VST3 is missing" "tool says" "$step_out"
mv "$work/fixture-vst3-moved" "$work/fixture-vst3"

# 14. No AU where the install step leaves it: the step says nothing was installed,
#     rather than blaming the display.
rmdir "$installed"
run_step runner yes 0
expect "a missing AU fails the step" 1 "$step_rc"
has "and says the AU was not installed" "::error::the run did not install the AU at $installed" "$step_out"

# 15. No tool at the path: the step names the target that was not built.
mv "$work/bin-dir/plugin_editor_capture" "$work/bin-dir/gone"
run_step runner yes 0
expect "a missing capture tool fails the step" 1 "$step_rc"
has "and names the tool it did not find" "::error::the run did not build plugin_editor_capture" "$step_out"

summary
[ "$failures" -eq 0 ]
