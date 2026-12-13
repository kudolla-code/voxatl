#!/usr/bin/env bash
# The installer's auval branch and every refusal it has.
#
#     bash tools/install_auval_test.sh        (exit 0 = every check passed)
#
# tools/install-plugins.sh is the only script a user runs. Its auval branch has
# three answers — validated, refused, and a scan still running at its ceiling —
# which no other suite reaches: install_choice_test sets VOXATL_INSTALL_SANDBOX=1,
# which leaves the branch alone by design, and legacy_swap_test only ever sees a
# stub that succeeds. A refusal and a ceiling keep the report and print the path
# to it, because a person who closes that window has nothing else to send. The
# other half is where it stops before "Done": one case per die site, so the
# sentence a person meets is pinned rather than remembered — and the last case
# reads the sites back out of the installer, so a new refusal, or a message that
# grew a second half, fails here instead of waiting for a person to meet it. Both
# halves run on one image, one set of stubs and a throwaway HOME per case.
#
# The Mac's own audio is not part of this: `killall` and `codesign` are stubs too,
# so the registrar this script restarts is a file of recorded calls, HOME is a
# throwaway per case, and TMPDIR is per case so the report's temp file is visible.
# It needs macOS — the installer refuses anywhere else — and nothing else.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"

checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
expect() { # expect <what> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"
    else fail "$1 (expected '$2', got '$3')"; fi
}
has() { # has <what> <text> <line it must hold>
    if printf '%s\n' "$2" | grep -Fq -- "$3"; then ok "$1"
    else fail "$1 (no '$3' in: $(printf '%s' "$2" | tr '\n' '|'))"; fi
}
has_not() { # has_not <what> <text> <line it must not hold>
    if printf '%s\n' "$2" | grep -Fq -- "$3"; then
        fail "$1 (found '$3' in: $(printf '%s' "$2" | tr '\n' '|'))"
    else ok "$1"; fi
}

work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-install-auval.XXXXXX")"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

# The image's root: the installer and a payload shaped like the real one. The
# bundles are folders with one marker file each — enough for the copy, the
# byte-for-byte diff and the destination test, with codesign stubbed. The root
# holds nothing else, because that is the whole image: one script.
image="$work/image"
mkdir -p "$image/Plug-Ins"
cp "$root/tools/install-plugins.sh" "$image/Install Plug-Ins.command"
chmod +x "$image/Install Plug-Ins.command"
bundle() { # bundle <name>
    mkdir -p "$image/Plug-Ins/$1/Contents/MacOS"
    printf '%s\n' "$1" > "$image/Plug-Ins/$1/Contents/MacOS/shape"
}
bundle VoxAtl.component
bundle VoxAtl.vst3

# Everything the installer would ask this Mac: its version, a signature verdict,
# the registrar restart, and auval itself. Each stub writes what it was asked into
# $CALLS, so the order those two happen in is checkable.
stubs="$work/stubs"
mkdir -p "$stubs" "$work/auval-ok" "$work/auval-bad" "$work/auval-liar"
cat > "$stubs/sw_vers" <<'STUB'
#!/bin/sh
[ "${1:-}" = "-productVersion" ] && printf '14.0\n'
STUB
cat > "$stubs/codesign" <<'STUB'
#!/bin/sh
exit 0
STUB
cat > "$stubs/killall" <<'STUB'
#!/bin/sh
printf 'killall\n' >> "$CALLS"
STUB
cat > "$work/auval-ok/auval" <<'STUB'
#!/bin/sh
printf 'auval\n' >> "$CALLS"
printf 'AU VALIDATION SUCCEEDED\n'
STUB
cat > "$work/auval-bad/auval" <<'STUB'
#!/bin/sh
printf 'auval\n' >> "$CALLS"
printf 'FATAL ERROR: did not find the component\n'
exit 1
STUB
# Exits 0 and reports a failure: the status and the banner have not always agreed.
cat > "$work/auval-liar/auval" <<'STUB'
#!/bin/sh
printf 'auval\n' >> "$CALLS"
printf 'FATAL ERROR: did not find the component\n'
exit 0
STUB
chmod +x "$stubs/sw_vers" "$stubs/codesign" "$stubs/killall" \
         "$work/auval-ok/auval" "$work/auval-bad/auval" "$work/auval-liar/auval"

# A fresh HOME and TMPDIR per case, so one case's plug-ins and one case's report
# are not the next case's. Everything the installer would run is stubbed above.
out=""
rc=0
home=""
calls=""
case_dir=""
install() { # install <case> <auval stub dir> <sandbox 0|1> [skip auval 0|1] [ceiling]
    local dir="$work/$1" ceiling_env=""
    rm -rf "$dir"
    mkdir -p "$dir/home" "$dir/tmp"
    : > "$dir/calls"
    # An empty ceiling is the script's own default; `env` drops an empty word, so
    # the value word-splits away rather than reaching the installer as VOXATL_AUVAL_CEILING=.
    [ -n "${5:-}" ] && ceiling_env="VOXATL_AUVAL_CEILING=$5"
    out=""; rc=0
    out="$(env $ceiling_env CALLS="$dir/calls" TMPDIR="$dir/tmp" \
        VOXATL_INSTALL_SANDBOX="$3" VOXATL_SKIP_AUVAL="${4:-0}" HOME="$dir/home" \
        PATH="$work/$2:$stubs:$PATH" \
        bash "$image/Install Plug-Ins.command" "$image/Plug-Ins" 2>&1)" || rc=$?
    home="$dir/home"
    calls="$dir/calls"
    case_dir="$dir"
}

# The report the installer says it kept, read from its own sentence: BSD mktemp -t
# writes into the user's temp directory whatever TMPDIR says, so a case cannot look
# for it in a directory of its own — the path has to come out of the output, which
# is the same rule a person reading that line follows.
kept_report() {
    # Two -e's, not one alternation: BSD sed has no \|, and a pattern that never
    # matches here would read as "no report was kept" rather than as a broken read.
    printf '%s\n' "$out" \
        | sed -n -e 's/^  the whole report is kept at //p' \
                 -e 's/^  the report is kept at //p' \
        | tail -1
}

# ---- it validates ---------------------------------------------------------
install ok auval-ok 0
expect "a validation leaves the installer at exit 0" 0 "$rc"
has "it says what auval said" "$out" "auval: AU VALIDATION SUCCEEDED"
has_not "and keeps no report of a pass" "$out" "is kept at"
expect "the AU is where a host looks for it" yes \
    "$([ -f "$home/Library/Audio/Plug-Ins/Components/VoxAtl.component/Contents/MacOS/shape" ] && echo yes || echo no)"
expect "the registrar was restarted before auval ran, and not the other way" \
    "killall auval" "$(paste -sd' ' "$calls")"

# ---- the same bundles a second time restart nothing ----------------------
# A --install-here packaging run installs once for its checks — auval, the AU's
# ranges, the AU half of the host test — and again at the end to leave the build
# behind. The second copy is the same bytes, so the registrar is not restarted
# for it: the list it would rebuild is the one the first copy already refreshed.
dir="$work/again"
rm -rf "$dir"
mkdir -p "$dir/tmp"
: > "$dir/calls"
out=""; rc=0
out="$(CALLS="$dir/calls" TMPDIR="$dir/tmp" HOME="$work/ok/home" \
    PATH="$work/auval-ok:$stubs:$PATH" \
    bash "$image/Install Plug-Ins.command" "$image/Plug-Ins" 2>&1)" || rc=$?
expect "installing the same bundles again succeeds" 0 "$rc"
has "and says they were already there" "$out" "already installed"
expect "and restarts no registrar for a copy it did not make" 0 \
    "$(grep -c '^killall$' "$dir/calls" || true)"

# ---- it refuses -----------------------------------------------------------
install bad auval-bad 0
expect "a refusal is not a failed install" 0 "$rc"
has "the failure is named" "$out" "auval: failed — last lines:"
has "and the report's last lines are printed under it" "$out" \
    "FATAL ERROR: did not find the component"
# Kept, not dropped: the ~1200-line report is the only evidence a person can send,
# and this window is one they may close on the way past it. The path is read out of
# the sentence and the file behind it is opened, so the line is not the only claim.
report="$(kept_report)"
if [ -n "$report" ] && grep -qF 'FATAL ERROR: did not find the component' "$report" 2>/dev/null; then
    ok "the report is kept, and holds what the scan said"
else
    fail "the refusal names no report that holds its scan (path: '${report:-none}')"
fi
rm -f "$report"
expect "the VST3 landed too, so the refusal is about the check and not the copy" yes \
    "$([ -f "$home/Library/Audio/Plug-Ins/VST3/VoxAtl.vst3/Contents/MacOS/shape" ] && echo yes || echo no)"

# ---- it exits 0 without saying it validated --------------------------------
# The status alone is not the pass. A scan that exits 0 and writes a failure is not
# a validation, and saying so is the point: an installer that read the code and not
# the report would have told the person their Audio Unit was fine.
install liar auval-liar 0
expect "a status without the line does not fail the install" 0 "$rc"
has "it says the two disagreed" "$out" \
    "auval: exited 0 without saying AU VALIDATION SUCCEEDED"
has_not "and does not report a pass" "$out" "auval: AU VALIDATION SUCCEEDED"
has "what the report said is printed" "$out" "FATAL ERROR: did not find the component"
report="$(kept_report)"
if [ -n "$report" ] && grep -qF 'FATAL ERROR' "$report" 2>/dev/null; then
    ok "and the report behind the disagreement is kept"
else
    fail "no report was kept for a status without a banner (path: '${report:-none}')"
fi
rm -f "$report"

# ---- it is stopped at the ceiling, and keeps the report -------------------
# The one scan nobody else will stop: a packaging run skips it, and the run's own
# step has its own ceiling. A stub that prints a line and then sleeps is what a
# cold Audio Unit list looks like from here, and the ceiling is three seconds of
# its own — passed as the case's last argument — so this case is not a wait of its
# own however long the default above becomes. Three rather than one: a loaded
# machine can spend a second starting the stub, and the whole packaging pass then
# came back red on an empty report, which said nothing about the installer.
mkdir -p "$work/auval-slow"
cat > "$work/auval-slow/auval" <<'STUB'
#!/bin/sh
printf 'auval\n' >> "$CALLS"
printf 'scanning the Audio Unit list\n'
printf '%s\n' "$$" > "$CALLS.pid"
exec sleep 20
STUB
chmod +x "$work/auval-slow/auval"

start=$SECONDS
install slow auval-slow 0 0 3
elapsed=$((SECONDS - start))
expect "a scan still running at the ceiling does not fail the install" 0 "$rc"
has "it says it gave up rather than waiting" "$out" \
    "auval: did not answer in 3s, so it was stopped."
has "and that the check is unchecked rather than failed" "$out" \
    "whether macOS can load the Audio Unit is unchecked"
# The way to wait longer has to be something a double-click cannot be: a line to
# paste, carrying this image's own script path — quoted, because the name has a
# space in it — so the person reruns the copy they just ran. The path is the one
# the script resolves for itself (`cd … && pwd`), which is the physical path: the
# fixture is under a TMPDIR that ends in a slash, so the invoked path would have
# a double slash where the resolved one does not.
image_real="$(cd "$image" && pwd)"
has "and a line they can paste, with the script's path quoted" "$out" \
    "VOXATL_AUVAL_CEILING=1800 bash \"$image_real/Install Plug-Ins.command\""
has "and what the scan had written is printed" "$out" "scanning the Audio Unit list"
report="$(kept_report)"
if [ -n "$report" ] && grep -qF 'scanning the Audio Unit list' "$report" 2>/dev/null; then
    ok "the report so far is kept, and holds what the scan had written"
else
    fail "the ceiling names no report that holds the stopped scan (path: '${report:-none}')"
fi
rm -f "$report"
has "and the install still reaches its end" "$out" "Done."
if [ "$elapsed" -le 6 ]; then
    ok "it stopped the scan instead of waiting it out (${elapsed}s for a 20s auval)"
else
    fail "it stopped the scan instead of waiting it out (took ${elapsed}s for a 20s auval)"
fi
slow_pid="$(cat "$case_dir/calls.pid" 2>/dev/null || true)"
if [ -n "$slow_pid" ] && kill -0 "$slow_pid" 2>/dev/null; then
    fail "the auval it started is gone (pid $slow_pid outlived the ceiling)"
else
    ok "the auval it started is gone"
fi

# The default is the installer's own, not the run's: this scan is a report the
# person who just installed is watching, so it waits a quarter of an hour where the
# run's step waits two minutes. Pinned from the script rather than measured — a case
# that ran it would sit out the wait it exists to allow — and pinned together with
# the longer one the stopped message suggests, so the three numbers in this file,
# the script and the README move as one.
installer="$root/tools/install-plugins.sh"
if grep -qF 'VOXATL_AUVAL_CEILING:-900' "$installer" \
    && grep -qF "''|*[!0-9]*) auval_ceiling=900 ;;" "$installer" \
    && ! grep -qF 'VOXATL_AUVAL_CEILING:-120' "$installer"; then
    ok "the installer's own fallback is 900s, not the run's 120s"
else
    fail "the installer does not keep its own longer default, or still carries the run's"
fi

# ---- a ceiling that is not a number --------------------------------------
# Both files fall back to their own number rather than turning the comparison into
# an error once a second. The stub answers at once, so the fallback costs nothing
# here; a broken parse would show as a scan stopped immediately or never finishing.
install junk-ceiling auval-ok 0 0 abc
expect "a ceiling that is not a number still installs" 0 "$rc"
has "and its scan is reported as validated" "$out" "auval: AU VALIDATION SUCCEEDED"

# ---- a throwaway HOME asks for none of it ---------------------------------
install sandbox auval-ok 1
expect "a sandbox install still exits 0" 0 "$rc"
has "and says the list and auval were left alone" "$out" \
    "installing into a throwaway HOME: this Mac's Audio Unit list and auval are left alone"
has_not "and never asks whether macOS can load it" "$out" \
    "checking that macOS can load the Audio Unit"
# ---- a packaging run leaves the scan to its own fatal step ---------------
# build-dmg.sh sets this where its own auval step is the one that can fail the
# build: a second scan would be another verdict in the same log.
install skip auval-ok 0 1
expect "the installer still succeeds when the scan is left to the run" 0 "$rc"
has "and says where it went" "$out" "auval left to the packaging run's own step"
has_not "it does not scan" "$out" "AU VALIDATION SUCCEEDED"
expect "the registrar is still restarted: the run's step needs the new list" \
    "killall" "$(paste -sd' ' "$calls")"
expect "and no auval was started at all" 0 "$(grep -c '^auval$' "$calls" || true)"
has_not "and it mentions no report, because it scanned nothing" "$out" "is kept at"


# ---- what --help prints ---------------------------------------------------
# The help is the script's own opening comment, so the block above its maintainer
# marker is the whole of what a person installing is told — and it is the one part
# of this file that is edited every time the install changes and read by nobody who
# sees the source. Nothing else ran it, so it is run here.
help_rc=0
help_out="$(bash "$image/Install Plug-Ins.command" --help 2>&1)" || help_rc=$?
expect "doing --help exits 0" 0 "$help_rc"
has "it names the command the image carries" "$help_out" "Install Plug-Ins.command"
has "and what the folder argument defaults to" "$help_out" \
    "SOURCE defaults to the Plug-Ins folder"
has "and that no administrator password is needed" "$help_out" \
    "Nothing here needs an administrator password"
has "and what the scan's wait is called" "$help_out" "VOXATL_AUVAL_CEILING"
# The notes are for whoever edits this file: a reader of `--help` cannot have the
# rest of the source, so a cross-reference there is a dead end and a test suite's
# name is a leak of how the checks are built.
has_not "without the maintainer notes" "$help_out" "notes for whoever maintains"
has_not "and stops where they begin" "$help_out" \
    "It is the same code the packaging step runs"
has_not "and with no cross-reference to the suites" "$help_out" "_test.sh"

# ---- the installer's refusals -----------------------------------------------
# Every way the installer stops before "Done": one case per die site, on the
# same image and the same stubs, each reading the exit status, the installer's
# own sentence, and that "Done" never appears. HOME and TMPDIR are throwaway
# per case, so an install that failed halfway leaves nothing behind.
cat > "$stubs/auval" <<'STUB'
#!/bin/sh
printf 'AU VALIDATION SUCCEEDED\n'
STUB
chmod +x "$stubs/auval"

# A copy that does not come out byte for byte: the branch under test is the diff
# that compares what landed with what was in the image, so the copy is the stub.
bad_copy="$work/bad-copy"
mkdir -p "$bad_copy"
cat > "$bad_copy/cp" <<'STUB'
#!/bin/sh
[ "${1:-}" = "-R" ] && shift
/bin/cp -R "$1" "$2" || exit 1
printf 'not what was in the image\n' > "$2/EXTRA"
STUB
chmod +x "$bad_copy/cp"

# A signature that does not match: only this case wants it, so it is a stub dir
# of its own rather than a variable every case has to reset.
bad_sign="$work/bad-sign"
mkdir -p "$bad_sign"
cat > "$bad_sign/codesign" <<'STUB'
#!/bin/sh
exit 1
STUB
chmod +x "$bad_sign/codesign"

out=""
rc=0
home=""
install_from() { # install_from <case> <source> [extra PATH dir]
    local dir="$work/$1"
    rm -rf "$dir"
    mkdir -p "$dir/home" "$dir/tmp"
    home="$dir/home"
    out=""; rc=0
    out="$(HOME="$home" TMPDIR="$dir/tmp" PATH="${3:+$3:}$stubs:$PATH" \
        bash "$image/Install Plug-Ins.command" "$2" 2>&1)" || rc=$?
}

# ---- a folder that is not one ---------------------------------------------
install_from bad-source "$work/no-such-folder"
expect "a missing source folder stops the install" 1 "$rc"
has "and says which folder it was" "$out" "error: $work/no-such-folder is not a folder"
has_not "with nothing written" "$out" "Done."

# ---- a destination it cannot create ---------------------------------------
# The parent of the AU's folder is made read-only, so mkdir -p stops there. The
# mode is put back before the trap runs, which is the only way to empty the tree.
dir="$work/read-only-dest"
rm -rf "$dir"
mkdir -p "$dir/home/Library/Audio/Plug-Ins" "$dir/tmp"
chmod 500 "$dir/home/Library/Audio/Plug-Ins"
home="$dir/home"
out=""; rc=0
out="$(HOME="$home" TMPDIR="$dir/tmp" PATH="$stubs:$PATH" \
    bash "$image/Install Plug-Ins.command" "$image/Plug-Ins" 2>&1)" || rc=$?
chmod 700 "$dir/home/Library/Audio/Plug-Ins"
expect "a destination that cannot be created stops the install" 1 "$rc"
has "and names the folder it could not make" "$out" \
    "error: cannot create $home/Library/Audio/Plug-Ins/Components"
has_not "with nothing written" "$out" "Done."

# ---- a copy whose bytes are not the source's ------------------------------
install_from copied-wrong "$image/Plug-Ins" "$bad_copy"
expect "a copy that does not match the image stops the install" 1 "$rc"
has "and names the bundle" "$out" \
    "error: the installed VoxAtl.component is not the one in $image/Plug-Ins"
has_not "with nothing written" "$out" "Done."

# ---- a bundle that does not verify ----------------------------------------
install_from unsigned "$image/Plug-Ins" "$bad_sign"
expect "a copy that does not verify stops the install" 1 "$rc"
has "and says the image's copy is damaged, and what to do about it" "$out" \
    "error: the installed VoxAtl.component does not verify, so the copy in $image/Plug-Ins is damaged — get the image again"
has_not "with nothing written" "$out" "Done."

# ---- a folder holding neither bundle --------------------------------------
mkdir -p "$work/empty-plugins"
install_from nothing-to-install "$work/empty-plugins"
expect "a folder with neither bundle stops the install" 1 "$rc"
has "and says what it looked for" "$out" \
    "error: $work/empty-plugins holds neither VoxAtl.component nor VoxAtl.vst3"
has_not "with nothing written" "$out" "Done."

# ---- one script, and no module to read ------------------------------------
# The image's root holds its one script and no tools for it to source, so the
# script is copied into a folder of its own with nothing to read, and has to
# install from the image's Plug-Ins just the same.
mkdir -p "$work/alone"
cp "$root/tools/install-plugins.sh" "$work/alone/Install Plug-Ins.command"
chmod +x "$work/alone/Install Plug-Ins.command"
dir="$work/on-its-own"
rm -rf "$dir"
mkdir -p "$dir/home" "$dir/tmp"
home="$dir/home"
out=""; rc=0
out="$(HOME="$home" TMPDIR="$dir/tmp" PATH="$stubs:$PATH" \
    bash "$work/alone/Install Plug-Ins.command" "$image/Plug-Ins" 2>&1)" || rc=$?
expect "the script installs from a folder holding nothing else" 0 "$rc"
has "it puts both bundles where a host looks" "$out" \
    "installed $home/Library/Audio/Plug-Ins/Components/VoxAtl.component"
has "and says it is done" "$out" "Done."
has_not "and asks nothing of a file beside it" "$out" "error:"

# ---- no folder to install from, and nothing beside the script --------------
# With no argument the installer looks beside itself: a person who unzipped only
# the script has to be told what to pass, in the script's words, not bash's.
mkdir -p "$work/no-argument"
cp "$root/tools/install-plugins.sh" "$work/no-argument/Install Plug-Ins.command"
chmod +x "$work/no-argument/Install Plug-Ins.command"
dir="$work/no-plugins"
rm -rf "$dir"
mkdir -p "$dir/home" "$dir/tmp"
out=""; rc=0
out="$(HOME="$dir/home" TMPDIR="$dir/tmp" PATH="$stubs:$PATH" \
    bash "$work/no-argument/Install Plug-Ins.command" 2>&1)" || rc=$?
expect "a run with no folder to install from stops" 1 "$rc"
has "and says what to pass instead" "$out" \
    "error: no Plug-Ins folder found: pass the folder that holds VoxAtl.component and VoxAtl.vst3"
has_not "with nothing written" "$out" "Done."

# ---- no HOME to install into ----------------------------------------------
# The installer's destinations are built from HOME, so the check has to come
# before them: under set -u a reference to an unset HOME ended the script with
# bash's own message instead of this sentence.
dir="$work/no-home"
rm -rf "$dir"
mkdir -p "$dir/tmp"
out=""; rc=0
out="$(env -u HOME TMPDIR="$dir/tmp" PATH="$stubs:$PATH" \
    bash "$image/Install Plug-Ins.command" "$image/Plug-Ins" 2>&1)" || rc=$?
expect "no HOME stops the install" 1 "$rc"
has "and says there is nowhere to install to" "$out" \
    "error: HOME is not set, so there is nowhere to install to"
has_not "with nothing written" "$out" "Done."

# ---- a Mac that is not one ------------------------------------------------
# The installer is macOS-only, and says so rather than failing somewhere later on
# a tool that is not there.
# Not $work/not-darwin: that is the case's own directory, and install_from empties
# it before running, which would take the stub with it.
not_darwin="$work/linux-uname"
mkdir -p "$not_darwin"
cat > "$not_darwin/uname" <<'STUB'
#!/bin/sh
[ "${1:-}" = "-s" ] && { printf 'Linux\n'; exit 0; }
exec /usr/bin/uname "$@"
STUB
chmod +x "$not_darwin/uname"
install_from not-darwin "$image/Plug-Ins" "$not_darwin"
expect "a system that is not macOS stops the install" 1 "$rc"
has "and says what these plug-ins are" "$out" "error: these are macOS plug-ins"
has_not "with nothing written" "$out" "Done."

# ---- a copy already there that cannot be replaced -------------------------
# The destination can be entered but not written to, and it holds a bundle from an
# earlier install, so the removal is the step that fails and the copy never runs.
dir="$work/cannot-replace"
rm -rf "$dir"
mkdir -p "$dir/home/Library/Audio/Plug-Ins/Components/VoxAtl.component" "$dir/tmp"
chmod 500 "$dir/home/Library/Audio/Plug-Ins/Components"
out=""; rc=0
out="$(HOME="$dir/home" TMPDIR="$dir/tmp" PATH="$stubs:$PATH" \
    bash "$image/Install Plug-Ins.command" "$image/Plug-Ins" 2>&1)" || rc=$?
chmod 700 "$dir/home/Library/Audio/Plug-Ins/Components"
expect "a copy that cannot be replaced stops the install" 1 "$rc"
has "and names the copy it could not remove" "$out" \
    "error: cannot replace $dir/home/Library/Audio/Plug-Ins/Components/VoxAtl.component"
has_not "with nothing written" "$out" "Done."

# ---- a destination that can be entered but not written to ------------------
# Nothing of the AU's is there to remove, so the removal succeeds and the copy is
# the step that fails: the two branches are told apart by what the folder holds.
dir="$work/cannot-copy"
rm -rf "$dir"
mkdir -p "$dir/home/Library/Audio/Plug-Ins/Components" "$dir/tmp"
chmod 500 "$dir/home/Library/Audio/Plug-Ins/Components"
out=""; rc=0
out="$(HOME="$dir/home" TMPDIR="$dir/tmp" PATH="$stubs:$PATH" \
    bash "$image/Install Plug-Ins.command" "$image/Plug-Ins" 2>&1)" || rc=$?
chmod 700 "$dir/home/Library/Audio/Plug-Ins/Components"
expect "a copy that cannot be written stops the install" 1 "$rc"
has "and names the bundle and the folder" "$out" \
    "error: cannot copy VoxAtl.component into $dir/home/Library/Audio/Plug-Ins/Components"
has_not "with nothing written" "$out" "Done."

# ---- every refusal is a case here ----------------------------------------
# "One case per die site" is a claim about a file that other hands will edit: a
# new refusal, or a message that grew a tail, would otherwise be pinned by nothing
# and the first person to meet it would be the one the install stopped. So the
# sites are read out of the installer and each message becomes a pattern with its
# variables as wildcards — the case holds the sentence with the values it met, and
# the whole of it, so a rewritten ending fails too. Comments are skipped: only a
# line that is not prose can be an expectation.
self="$root/tools/install_auval_test.sh"
sites=0
while IFS= read -r refusal; do
    [ -n "$refusal" ] || continue
    sites=$((sites + 1))
    pattern="$(printf '%s' "$refusal" | awk '{
        # variables first, so their $ is not escaped as a literal one
        gsub(/\$[{]?[A-Za-z_][A-Za-z0-9_]*[}]?/, "\001")
        gsub(/[][(){}*+?.^$|\\]/, "\\\\&")
        gsub(/\001/, ".*")
        print "error: " $0
    }')"
    if grep -Ev '^[[:space:]]*#' "$self" | grep -Eq -- "$pattern"; then
        ok "the installer's refusal '$refusal' is expected by a case"
    else
        fail "no case expects the installer's refusal '$refusal': nothing ran it"
    fi
done <<< "$(sed -n 's/.*die "\([^"]*\)".*/\1/p' "$root/tools/install-plugins.sh")"
expect "the installer's refusals were found, so the cases above are held to them" yes \
    "$([ "$sites" -ge 10 ] && echo yes || echo no)"

printf '\ninstaller  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
