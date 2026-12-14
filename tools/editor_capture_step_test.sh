#!/usr/bin/env bash
# The capture step's own failure branches, driven without a runner.
#
#     bash tools/editor_capture_step_test.sh        (exit 0 = every check passed)
#
# The step that holds the shipped AU's editor to editor-band1.png once skipped
# itself when there was no display or session, and a skip is a green run with no
# check in it. It now fails instead, naming what was missing. That promise is the
# whole of the step's value, and it lives in a workflow file that a later edit can
# undo without any test noticing: this suite reads the body out of
# clean-package.yml, runs it against stubbed `launchctl`, `pgrep` and `stat` and a
# stub in place of the capture tool, and holds it to the sentence and the status
# each way out must produce.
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
# The last five hold the answer to a quieter failure: an Audio Unit is chosen by
# description, so another registered copy can be the file that opens, and a
# comparison made on it is about a build this run never made while every other
# check — the installed copy's diff, auval — still passes. The tool refuses that
# load (exit 6) and prints the binary dyld mapped, and cases 9 to 11 hold the step
# to both: the refusal has its own sentence, a load line naming another copy fails,
# and a run that prints no load line fails rather than passing on the tool's word.
#
# `uname` decides which shot the window is held to — the root render on x86_64, the
# `editor-arm64/` one on arm64 — so it is stubbed like the session questions, and
# cases 12 and 13 hold the choice: the arm64 run is held to that folder's picture,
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
' "$root/.github/workflows/clean-package.yml" "$work/body.sh" "$work/if.txt" "$work/job.txt" "$work/jobs.txt" \
    "$work/install-body.sh" "$work/install-if.txt" "$work/order.txt" 2> "$work/read.err"; then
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
mkdir -p "$work/bin-dir" "$work/path" "$installed" "$work/editor-arm64"
sed -e "s#^bin=native/build/.*#bin=$work/bin-dir/plugin_editor_capture#" \
    "$work/body.sh" > "$work/step.sh"
if grep -q 'native/build/' "$work/step.sh"; then
    fail "the step still names native/build/ after the rewrite, so the stubs are not what it runs"
else
    ok "the step runs the stub tool and the stub AU"
fi
: > "$work/editor-band1.png"
: > "$work/editor-arm64/editor-band1.png"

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
# The one line the step reads out of a pass: the image this load mapped. A stub
# cannot map a bundle, so it prints the path it was handed — which is what a real
# load of the named bundle prints — unless a case asks for another copy's line or
# for none at all.
cat > "$work/bin-dir/plugin_editor_capture" <<'STUB'
#!/bin/sh
if [ -n "${TOOL_SAY:-}" ]; then
    printf '%s\n' "$TOOL_SAY"
elif [ "${TOOL_QUIET:-0}" != 1 ]; then
    printf 'loaded %s/Contents/MacOS/VoxAtl, the bundle named\n' "$1"
fi
exit "${TOOL_EXIT:-0}"
STUB
chmod +x "$work/path/launchctl" "$work/path/pgrep" "$work/path/stat" "$work/path/uname" \
    "$work/bin-dir/plugin_editor_capture"

run_step() { # run_step <owner> <server> <tool exit> -> step_rc and step_out
    # In $work, as a runner runs a step in the checkout: the shot is named relative
    # to it, and the two empty files above are the root's and the arm64 set's.
    step_out="$(cd "$work" && PATH="$work/path:$PATH" OWNER="$1" SERVER="$2" \
        TOOL_EXIT="$3" ARCH="${ARCH:-x86_64}" \
        TOOL_SAY="${TOOL_SAY:-}" TOOL_QUIET="${TOOL_QUIET:-0}" \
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
has "and the run says which binary the comparison is about" \
    "the capture opened the binary inside $installed" "$step_out"
has "and an x86_64 machine is held to the render at the root" \
    "holding the live capture to editor-band1.png (x86_64)" "$step_out"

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
    "the shipped AU's editor is not the editor editor-band1.png shows (exit 3)" "$step_out"

# 8. Any other failure of the tool is the same sentence, with its own status, so a
#    new exit code cannot be read as a pass.
run_step runner yes 1
expect "the tool's capture failure fails the step" 1 "$step_rc"
has "and carries the tool's status" "(exit 1)" "$step_out"

# 9. The tool's exit 6: the description resolved to another registered copy, so
#    the editor was never looked at and the step says that, not that it differs.
run_step runner yes 6
expect "a load that opened another copy fails the step" 1 "$step_rc"
has "and names the copy the registrar answered with" \
    "::error::the registrar opened another copy of VoxAtl, not $installed" "$step_out"
hasnt "and does not accuse the editor of drawing something else" "is not the editor" "$step_out"

# 10. A pass whose load line names a binary outside the installed bundle: the tool
#     said what it opened, and it is not this run's file. A system-wide copy with
#     the same description is exactly this case.
TOOL_SAY="loaded /Library/Audio/Plug-Ins/Components/VoxAtl.component/Contents/MacOS/VoxAtl, the bundle named"
run_step runner yes 0
expect "a load line naming another copy fails the step" 1 "$step_rc"
has "and says nothing proves the picture is this run's AU" \
    "::error::the capture did not name a binary inside $installed as the one it opened" "$step_out"
TOOL_SAY=""

# 11. No load line at all: the tool's status is the only word there is, and a
#     comparison nobody can tie to a file is not a pass.
TOOL_QUIET=1
run_step runner yes 0
expect "a pass with no load line fails the step" 1 "$step_rc"
has "and asks for the line it reads" \
    "the lines above are what it did print" "$step_out"
TOOL_QUIET=0

# 12. arm64: the live window is held to that architecture's own render, the one the
#     runner's own `--refresh` recorded, so the glyph rounding is the same on both
#     sides of the comparison instead of spending the cell allowance.
ARCH=arm64
run_step runner yes 0
expect "an arm64 machine passes against its own set" 0 "$step_rc"
has "and is held to editor-arm64/ rather than the x86_64 picture" \
    "holding the live capture to editor-arm64/editor-band1.png (arm64)" "$step_out"
hasnt "and the root render is not what it was compared with" \
    "holding the live capture to editor-band1.png " "$step_out"
ARCH=x86_64

# 13. arm64 with no set of its own: the step fails by name, before the window is
#     opened, rather than comparing against the x86_64 renders it is not.
mv "$work/editor-arm64" "$work/editor-arm64-moved"
ARCH=arm64
run_step runner yes 0
expect "an arm64 machine with no set of its own fails" 1 "$step_rc"
has "and names the file it needed" \
    "::error::no editor-arm64/editor-band1.png for this arm64 machine" "$step_out"
has "and says what writes it" "editor_snapshot --refresh writes the running architecture's set" "$step_out"
hasnt "and the tool is not run on a comparison it cannot make" "loaded " "$step_out"
ARCH=x86_64
mv "$work/editor-arm64-moved" "$work/editor-arm64"

# 14. No AU where the install step leaves it: the step says nothing was installed,
#    rather than blaming the display.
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
