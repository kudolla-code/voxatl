#!/usr/bin/env bash
# Build the whole VoxAtl distribution in one command:
#
#   tools/build-dmg.sh                 # ad-hoc signed image; installs into a scratch HOME
#   tools/build-dmg.sh --install-here  # …and put the plug-ins and app on this Mac
#   tools/build-dmg.sh --notarise …    # Developer ID signature + Apple notarisation
#   tools/build-dmg.sh --no-install    # package, and install nothing anywhere
#   tools/build-dmg.sh --no-checks --allow-unchecked
#                                      # skip the checks as well; both flags are needed,
#                                      # and neither is accepted with --identity
#
# It builds the AU and VST3, copies them into dist/plugins, refreshes the panel
# copy inside the app bundle, signs the app, stages everything and writes
# dist/VoxAtl.dmg. Then it runs the checks that do not need a DAW (codesign,
# auval, the DSP chain test, the factory programs' golden renders and their
# native-versus-browser comparison, the host test, the editor's offscreen audit, the
# README's test counts against the logs those runs wrote, the literal decoder against the old listing reader —
# that last one only when the tool has changed since a run that passed — and the
# panel's layout at each width it is built for), installs the plug-ins with the
# image's own installer, and prints the image's hash. That install goes into a
# scratch HOME inside this run's work directory, not into this Mac's ~/Library and
# /Applications: a release build must not replace what is installed on the machine
# it was built on. --install-here asks for the real folders, for a machine that
# plays through the plug-ins it builds; --no-install installs nothing at all.
#
# Only the AU and the VST3 reach the image: a bundle of any other kind left in
# dist/plugins stops the run before anything is signed, and one in the staged
# payload stops it before the image is written, so an AAX nothing signed for Pro
# Tools cannot ride along.
#
# The finished image is then opened by tools/verify-image.sh and checked against
# the record it carries; a run whose image does not match fails before any
# plug-in is installed.
#
# Notarisation is opt-in and fails before building anything if it cannot work:
# it needs a "Developer ID Application" certificate (--identity or SIGN_IDENTITY)
# and credentials, either NOTARY_PROFILE (from `xcrun notarytool store-credentials`)
# or APPLE_ID + APPLE_TEAM_ID + APPLE_APP_PASSWORD.
#
# The ticket is stapled to the disk image, not to the app: the app's executable is
# the launcher script, and Gatekeeper checks the ticket on the image the app
# arrived in.
#
# `E` is errtrace, and it is part of the error handling below rather than an extra:
# bash does not pass a trap into a function without it, and every command a step
# takes is inside one.
set -eEuo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

# What this run was asked to do. The arguments select checks and an identity, so
# the record names them with everything else that could have produced the image.
run_arguments="${*:-none}"

# The wall-clock deadline every step's flight line names. The clean-package job
# gives the packaging command 90 minutes; a caller with a different bound passes
# epoch seconds in VOXATL_PACKAGING_DEADLINE. Reporting only: a bad or missing
# value falls back to 90 minutes from this script starting, never fails the run.
packaging_deadline_epoch="${VOXATL_PACKAGING_DEADLINE:-}"
case "$packaging_deadline_epoch" in
    ''|*[!0-9]*) packaging_deadline_epoch=$(( $(date +%s) + 5400 )) ;;
esac

# The user's installed Audio Unit. An AU is reached through the Audio Component
# registrar, which loads the installed copy and not a path a caller names, so this
# is the path every AU check has to be given: host_test compares the image it
# opened against the bundle it was handed and fails when they are not the same
# file. With --install-here, build-dmg.sh installs dist/plugins here before it runs
# those checks.
au_installed="$HOME/Library/Audio/Plug-Ins/Components/VoxAtl.component"

step() {
    # The baseline note() measures this step's tools against. Deliberately not
    # guarded: this file is created a few lines below and only this script
    # removes it (in the trap), so its absence is a broken build, not a case to
    # paper over with 0 — 0 would attribute every earlier step's tools to this
    # one and write a record that looks complete and is wrong.
    [ -f "$tools_ran" ] || die "the tool log is missing ($tools_ran): the record would be wrong"
    tools_base=$(wc -l < "$tools_ran" | tr -d ' ')
    # The logs as this step finds them, with what each one holds. A failure hands
    # over the ones this list no longer describes — a path a previous build left
    # is here too, so the question is what the file holds now, not that it
    # exists. A timestamp could not answer that: a check that passes and one that
    # fails a moment later can share a second.
    cksum "$workdir"/*.log /tmp/voxatl-*.log 2>/dev/null > "$logs_before" || true
    # The step a failure belongs to, for the manifest the trap writes beside the
    # logs: nobody reading a download of dist/logs has the job log that said it.
    current_step="$*"
    # The job log's own account of the step: a group a reader can fold, and a
    # notice that says what is in flight while it runs. The deadline is the one
    # the packaging job allows, so a reader can tell a slow step from a stopped
    # one without opening the marker the job only uploads on failure.
    local started deadline step_text
    started="$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
    deadline="$(date -u -r "${packaging_deadline_epoch:-$(( $(date +%s) + 5400 ))}" \
        '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null)" || deadline="unavailable"
    step_text="$*"
    step_text="${step_text//'%'/%25}"
    step_text="${step_text//$'\r'/%0D}"
    step_text="${step_text//$'\n'/%0A}"
    # And the one stop that leaves no manifest at all: a SIGKILL, or a step
    # timeout that reaches for the process group, ends the shell before any trap
    # runs, so no log is copied and nothing is written up. This marker is then
    # the whole of what the run says — which step was in flight — and it is in the
    # directory the job uploads, because the work directory is not. Every stop
    # that does reach the trap removes it: failure.txt names the step itself.
    mkdir -p "$kept_dir" 2>/dev/null || true
    {
        printf 'voxatl build in flight\n'
        printf 'step       %s\n' "$*"
        printf 'started    %s\n' "$started"
        printf 'pid        %s\n' "$$"
        printf 'arguments  %s\n' "${run_arguments:-none}"
    } > "$kept_dir/in-flight" 2>/dev/null || true
    # Close the previous step's group before opening this one. The trap closes
    # the last group at exit; a killed run has no trap, and its unfinished group
    # is then the visible line the marker is uploaded too.
    if [ "${flight_group_open:-0}" -eq 1 ]; then
        printf '::endgroup::\n'
    fi
    printf '::group::%s\n' "$step_text"
    printf '::notice::step=%s start=%s pid=%s deadline=%s\n' \
        "$step_text" "$started" "$$" "$deadline"
    flight_group_open=1
    printf '\n== %s\n' "$*"
}
say()  { printf '%s\n' "$*"; }
# The sentence goes to the work directory before the exit, so the trap can write
# it into the folder of logs. A die in a subshell ends only that shell, and the
# parent reports the failure in its own words: the file the trap reads is then
# the parent's, which is the sentence the run ended with.
die()  {
    if [ -n "${workdir:-}" ] && [ -d "$workdir" ]; then
        printf '%s\n' "$*" > "$workdir/died-with" || true
    fi
    printf 'error: %s\n' "$*" >&2
    exit 1
}

# Which command stopped the run, written beside die()'s sentence and read by the
# same manifest the exit trap writes: `set -e` ends the shell at the first command
# that fails and says nothing of its own, so without this the one line a reader has
# could only say that a command had.
#
# The line is the shell's own answer, and it is printed only where it is the
# command's line: given a failure inside a function, bash 3.2 — this Mac's
# /bin/bash, and the floor these scripts run on — answers with the line the
# function's body began on, which would send a reader to `host_check() {`. Inside a
# function the function is named in the line's place; the command is printed either
# way.
#
# Only from the run's own shell. A command substitution whose status was read is
# not what stopped anything, and the trap fires in its subshell too; the command
# that does stop the run fails in the shell that exits, and fires it there.
failed_at() { # failed_at <file> <line> <function> <command>
    local file="$1" line="$2" where="$3" command="$4"
    # The exit trap is closing down, so a failure here is the report going
    # unwritten rather than the reason the run stopped.
    [ -z "${shutting_down:-}" ] || return 0
    [ "${BASH_SUBSHELL:-0}" -eq 0 ] || return 0
    [ -n "${workdir:-}" ] && [ -d "$workdir" ] || return 0
    file="${file#"$root"/}"
    # One line per field in the manifest, so a compound's newlines are folded: the
    # shell reports the text it was about to run, which can be several lines long.
    command="${command//$'\n'/ }"
    # `|| true`: a write that fails must not fail a second time through the trap
    # that sent it here.
    if [ -n "$where" ]; then
        printf '%s (in %s): %s\n' "$file" "$where" "$command" \
            > "$workdir/failed-at" || true
    else
        printf '%s:%s: %s\n' "$file" "$line" "$command" \
            > "$workdir/failed-at" || true
    fi
    return 0
}

# The trap itself, installed beside the exit trap below. A function rather than the
# `trap` line in place, so the test that drives failed_at arms the trap the run
# arms instead of one it wrote for the fixture.
watch_failures() {
    # `$BASH_SOURCE`, `$LINENO` and `$FUNCNAME` are element 0 of their arrays, and
    # they are expanded here, in the trap, which is what makes them the failure's:
    # inside failed_at they are that function's own line and file.
    trap 'failed_at "$BASH_SOURCE" "$LINENO" "${FUNCNAME:-}" "$BASH_COMMAND"' ERR
}

# This file's own syntax, before a run is trusted to it: an unbalanced quote leaves
# every line above the break to run, prints a parse error at the end and still exits
# 0, which would make a run that never reached the image look like one that built it.
bash -n "${BASH_SOURCE[0]}" 2>/dev/null \
    || { printf 'error: %s does not parse\n' "${BASH_SOURCE[0]}" >&2; exit 2; }

notarise=0
checks=1
# sandbox | here | none — see "where the install goes" below
install="sandbox"
# --no-checks on its own is refused: writing an image that never met the literal
# guards, the parameter ranges or auval is a deliberate act, not a typo — and not
# a thing a signed image may do at all, where the checks are what it is releasing
unchecked_ok=0
identity="${SIGN_IDENTITY:--}"
jobs="${JOBS:-4}"
dmg="dist/VoxAtl.dmg"
app="dist/stage/VoxAtl.app"

while [ $# -gt 0 ]; do
    case "$1" in
        --notarise)   notarise=1; shift ;;
        --no-checks)  checks=0; shift ;;
        --allow-unchecked) unchecked_ok=1; shift ;;
        --install-here)
            [ "$install" != "none" ] || die "--install-here and --no-install contradict each other"
            install="here"; shift ;;
        --no-install)
            [ "$install" != "here" ] || die "--no-install and --install-here contradict each other"
            install="none"; shift ;;
        --identity)   [ $# -ge 2 ] || die "--identity needs a value"; identity="$2"; shift 2 ;;
        -h|--help)    awk 'NR > 1 { if (/^#/) print; else exit }' "$0"; exit 0 ;;
        *)            die "unknown argument: $1" ;;
    esac
done

# ---- what a failed run leaves behind --------------------------------------
# Where that is: the directory a job uploads, named once so the clear below, the
# marker step() leaves in it and the trap that reads them all mean one place.
kept_dir="${VOXATL_LOG_DIR:-$root/dist/logs}"
# Cleared here, before anything is checked or built, and not when a later run
# fails: the directory is where a failure's logs go, so an older failure's logs
# left in it would be read as this run's, and a directory nobody has opened since
# would outlive the tree that produced it — the marker of a run killed outright
# included. Nothing recreates it unless this run reaches a step or writes a log it
# has to keep, so a run that dies before either — a missing source below, a
# compiler that will not configure — leaves none behind either.
discard_old_logs() {
    rm -rf "$kept_dir"
}
discard_old_logs

# ---- preflight: fail before doing any work --------------------------------
tools_base=0
[ "$(uname -s)" = "Darwin" ] || die "this builds a macOS app and macOS plug-ins"
for tool in python3 hdiutil codesign shasum rsync; do
    command -v "$tool" >/dev/null || die "$tool is needed but not on PATH"
done

# ---- checkout sources ------------------------------------------------------
# dist/ is disposable output: the app skeleton and the icon are materialised
# into it by native/bootstrap.sh from the tracked packaging/, so what this build
# reads directly is the sources below, not a tree someone prepared by hand.
for path in native/CMakeLists.txt native/bootstrap.sh index.html packaging/stage \
            tools/tree_hash.sh tools/verify-image.sh; do
    [ -e "$path" ] || die "expected $path — run this from the repository"
done

# The notary credentials are held in the block below the sourced steps, once a
# ceiling can be asked for: what they are is decided there, before the build.

# A signed image is a release, and the checks are the only thing that made it one:
# a Developer ID says the image is fit to reach other Macs, so the two requests
# contradict each other and the run refuses rather than produce an image that is
# signed for distribution and vouched for by nothing. The identity can arrive
# either way, --identity or SIGN_IDENTITY, so both are named.
if [ "$checks" -eq 0 ] && [ "$identity" != "-" ]; then
    die "--no-checks collided with --identity \"$identity\" (or SIGN_IDENTITY): a signed image that met no gates would be a release nothing checked, so --allow-unchecked cannot talk this run round. Skip the checks on an ad-hoc build, or drop --no-checks to sign one that ran them."
fi

if [ "$checks" -eq 0 ] && [ "$unchecked_ok" -eq 0 ]; then
    die "--no-checks would write an image that never met the literal guards, the parameter ranges, the typed-text test or auval. Pass --allow-unchecked as well if that is really what you want."
fi

# The stamp a previous run left in the stage must not outlive this one. The
# closing steps write the only stamp an image may carry, and a run that stops
# before them — a failed check, a signature that will not verify — would
# otherwise leave the last good build's CHECKS.txt in dist/stage beside a build
# that failed. The filename is the answer to "were the checks run?", so it has
# to be this run's answer or no answer at all.
#
# Removed here, once the invocation has been accepted, rather than at the top:
# a rejected one — --no-checks without --allow-unchecked, an unknown argument,
# --help — builds nothing, and deleting the previous build's answer on the way
# out destroys a record it never replaced. Everything above this line refuses or
# returns without touching dist/stage.
rm -f dist/stage/CHECKS.txt dist/stage/CHECKS-NOT-RUN.txt

# What each check actually did, written into the image beside the app when it is
# built: an image that never met the checks has to be recognisable afterwards,
# from the mounted volume alone and without this terminal's scrollback.
record=""

# Which script ran which check. "The current tools" is not an answer an image can
# give once the shell that built it is gone, and nothing here has a version number
# to quote: a file's content hash is its version. Every `python3 <script>` call is
# remembered against the step it happened in, and the `note` that closes that step
# carries the script's hash; the record also lists every script the whole build ran.
# Files rather than variables, because half these calls capture their output in
# `$( )`, which is a subshell: a variable set in there would never come back.
# Both live in one directory that a single trap deletes however this script
# stops — `die` included — and the closing steps read the tool list up to the
# last one, so it has to survive until the exit trap runs rather than be removed
# by hand at each end. What that trap does on the way out is below: a failed run
# keeps its logs before the directory goes.
workdir="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-build.XXXXXX")"

# Where the install goes. A release build runs on somebody's Mac, and the two
# places this used to write — this user's plug-in folders and the app in
# /Applications — are not a build's to replace. So unless --install-here asks for
# them, the installer and the app copy are pointed at a HOME inside this run's work
# directory, which the exit trap removes with everything else: the same installer,
# the same copies compared and verified, nothing outside touched.
sandbox_install=0
sandbox_home=""
if [ "$install" = "sandbox" ]; then
    sandbox_install=1
    mkdir -p "$workdir/home"
    # the physical path: mktemp's /var/folders is a link, and dyld reports the real
    # one when a bundle it loaded is compared with the path a caller named
    sandbox_home="$(cd "$workdir/home" && pwd -P)"
fi

tools_ran="$workdir/tools-ran"
record_file="$workdir/record"
: > "$tools_ran"
# The one step that puts a different plug-in on this Mac is the Intel build's
# below: it installs dist/legacy, checks it, and puts the shipped bundles back.
# A run cancelled between those two installs would leave the Intel AU in the
# user's folder, so the step arms that restore and this trap runs it however the
# script ends. INT and TERM are trapped into an exit for the same reason: a
# signal does not run an EXIT trap by itself, so without them a Ctrl-C would skip
# the restore entirely. The arming, the restore and the traps live in
# tools/legacy-swap.sh so tools/legacy_swap_test.sh can drive this code with
# both signals rather than a copy of it.
. "$root/tools/legacy-swap.sh"
. "$root/tools/tree_hash.sh"
# the hashing rule is part of what produced the record, so it is named like any
# other script this run used and can be checked back by tools/verify-image.sh
printf '%s\n' tools/tree_hash.sh >> "$tools_ran"
# the ceiling the auval step below waits on, and the step itself: the image carries
# neither — the installer it ships bounds its own scan inline — so these bound every wait this
# run makes, and the verdict, its diagnosis and the sentence the run dies with are
# the step's own, so tools/auval_step_test.sh can drive them with a stub auval and
# no build
. "$root/tools/auval-ceiling.sh"
. "$root/tools/auval-step.sh"
printf '%s\n' tools/auval-ceiling.sh tools/auval-step.sh >> "$tools_ran"
# the three host_test steps, for the same reason and with a call site each below:
# the suite drives the functions, so what a step launches is read off a run
# instead of being cut out of this file between two markers
. "$root/tools/host-step.sh"
printf '%s\n' tools/host-step.sh >> "$tools_ran"
# the image's volume root: the names tools/verify-image.sh allows and the stage
# that has to match them, read out of that file so the list has one home rather
# than a copy here and an edit in two places whenever one moves
. "$root/tools/root-list.sh"
printf '%s\n' tools/root-list.sh >> "$tools_ran"
# the supervisor for the waits that must not be stopped: copies and Apple's own
# tools, where finishing late is recoverable and half a copy is not
. "$root/tools/slow-watch.sh"
printf '%s\n' tools/slow-watch.sh >> "$tools_ran"
# hdiutil's own ceiling: a mount or a detach that stops answering is stopped, and
# a stopped mount takes its half-mount down with it, so a wedged volume cannot
# hold the run open the way one once held a suite open for ten minutes
. "$root/tools/hdiutil-step.sh"
printf '%s\n' tools/hdiutil-step.sh >> "$tools_ran"
. "$root/tools/legacy-step.sh"
printf '%s\n' tools/legacy-step.sh >> "$tools_ran"
# The host test is this tree's own binary, so a hang in it is a hang in the code
# being packaged: a ceiling generous next to auval's, and raisable by the machine
# that needs a longer one. Without it a wedged load spends the job's whole timeout
# and leaves the log as the only clue.
host_ceiling="${VOXATL_HOST_CEILING:-600}"
case "$host_ceiling" in ''|*[!0-9]*) host_ceiling=600 ;; esac
# What counts as slow for the copies and Apple tools watch_slow watches: seconds
# on a healthy machine, and a couple of minutes on a loaded one is still a wait
# worth reporting rather than a failure. The compiler is minutes on a cold tree,
# so it gets a limit of its own instead of one number that is either noise or
# useless to the other.
slow_after="${VOXATL_SLOW_AFTER:-120}"
case "$slow_after" in ''|*[!0-9]*) slow_after=120 ;; esac
build_slow_after="${VOXATL_BUILD_SLOW_AFTER:-900}"
case "$build_slow_after" in ''|*[!0-9]*) build_slow_after=900 ;; esac

# ---- the notary credentials, before the build ------------------------------
# A keychain profile that is not on this Mac, or an Apple ID with a wrong
# password, is answered in seconds. Asking here means a run that cannot notarise
# dies before the build spends an hour on an image nobody can send, and the
# question is the smallest one notarytool answers: a page of history.
notary_ceiling="${VOXATL_NOTARY_CEILING:-1800}"
case "$notary_ceiling" in ''|*[!0-9]*) notary_ceiling=1800 ;; esac
# Apple is given a bound of its own, below the ceiling this run stops at: a submit
# that reaches it answers with a timeout and an id, which is a submission that
# exists and can be asked about, while one that never answers at all is all the
# ceiling above can answer for.
notary_timeout="${VOXATL_NOTARY_TIMEOUT:-1500}"
case "$notary_timeout" in ''|*[!0-9]*) notary_timeout=1500 ;; esac
notary_auth_ceiling="${VOXATL_NOTARY_AUTH_CEILING:-60}"
case "$notary_auth_ceiling" in ''|*[!0-9]*) notary_auth_ceiling=60 ;; esac
if [ "$notarise" -eq 1 ]; then
    [ "$identity" != "-" ] || die "--notarise needs a Developer ID Application certificate: pass --identity \"Developer ID Application: …\" or set SIGN_IDENTITY. An ad-hoc signature cannot be notarised."
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        notary_auth=(--keychain-profile "$NOTARY_PROFILE")
        notary_who="the keychain profile '$NOTARY_PROFILE'"
    elif [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ] && [ -n "${APPLE_APP_PASSWORD:-}" ]; then
        notary_auth=(--apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD")
        notary_who="the Apple ID '$APPLE_ID'"
    else
        die "--notarise needs credentials: NOTARY_PROFILE, or APPLE_ID + APPLE_TEAM_ID + APPLE_APP_PASSWORD"
    fi
    command -v xcrun >/dev/null || die "xcrun is needed for notarytool"
    # The history is not read, only answered: it is the yes or no that these
    # credentials work, and it is bounded for the same reason the submit is —
    # an answer that never comes is a run that cannot notarise, said in a
    # minute rather than at the end of a build.
    history_log="${TMPDIR:-/tmp}/voxatl-notary-history.$$.log"
    run_within_ceiling "$notary_auth_ceiling" "$history_log" \
        xcrun notarytool history "${notary_auth[@]}" || true
    if [ "$RUN_STATUS" -eq 143 ]; then
        die "notarytool history did not answer within ${notary_auth_ceiling}s, so nothing yet says $notary_who can notarise: its words are in $history_log"
    elif [ "$RUN_STATUS" -ne 0 ]; then
        die "notarytool refuses $notary_who: $(tail -3 "$history_log" | tr '\n' ' ')"
    fi
    rm -f "$history_log"
    say "notary credentials: $notary_who answers notarytool history"
fi
# ---- what a failed run leaves behind --------------------------------------
# Every message this run dies with names a log: some in this work directory,
# which the trap below deletes, some at /tmp/voxatl-*.log, which a hosted
# runner throws away with the machine. The record and the tool list go with
# them, so the folder says which sources and scripts produced what it holds. A
# failure nobody can read is a failure nobody can act on, so anything but a
# clean finish copies them out first — to dist/logs unless VOXATL_LOG_DIR names
# another place — and .github/workflows/clean-package.yml uploads that
# directory when the job fails. A green run keeps nothing: its logs are in the
# job log, and a local build does not grow a directory nobody asked for.
#
# The logs of the checks that did not pass, though, not of the run. Every check
# here writes a log whether it passes or not, so a build that stops at the host
# test has written a dozen of them: handing those over beside the one that
# stopped the run is how a reader opens twelve files that all say yes and misses
# the failure. step() records what every log held when it began, and this keeps
# the ones that no longer hold it — what changed, not what is newer: bash 3.2
# reads modification times at a second's resolution, so a check that failed
# inside its step's first second and the check that passed just before it looked
# alike, and a passing dev-parity log rode into dist/logs beside the failure that
# way. A check that passed keeps its log where it wrote it, for the steps that
# read them — the counts step holds the README to those.
build_ok=0
# The status the shell was leaving with, read by the exit trap before the restore
# runs: the restore always answers 0, so $? in the cleanup would call a cancelled
# run 0, and only the trap knows it was a 143.
failure_status=0
logs_before="$workdir/logs-before"
keep_logs() {
    local kept="$kept_dir" log log_line extra copied=0
    # No step was reached, so this run wrote nothing to hand over.
    [ -f "$logs_before" ] || return 0
    for log in "$workdir"/*.log /tmp/voxatl-*.log; do
        [ -f "$log" ] || continue
        # One that still holds what it held when the step began belongs to a
        # check that said something else, or to a build whose failure has already
        # been read; neither is this failure's log. A path a previous build left
        # and this step rewrote is kept: its line is not the one recorded.
        log_line="$(cksum "$log" 2>/dev/null)"
        [ -n "$log_line" ] || continue
        grep -qxF -- "$log_line" "$logs_before" && continue
        # step() made this directory for the marker it leaves there, and the run
        # cleared what an earlier failure left when it started; the mkdir below is
        # only the fallback for a directory that went away under it.
        if [ "$copied" -eq 0 ]; then
            mkdir -p "$kept" || return 0
            copied=1
        fi
        cp "$log" "$kept/" 2>/dev/null || true
    done
            if [ "$copied" -eq 1 ]; then
            # What the image's record is made of, beside the logs: the checks this
            # run had recorded and every script it ran. Neither is a log, so the
            # snapshot above says nothing about them, and both are cumulative on
            # purpose — a reader checking a failure wants the whole list, not this
            # step's. A run that recorded nothing yet keeps no empty file.
            for extra in "${record_file:-}" "${tools_ran:-}"; do
                [ -n "$extra" ] && [ -f "$extra" ] || continue
                cp "$extra" "$kept/" 2>/dev/null || true
            done
            # Each file by name, so the entry for a failure says what it kept
            # rather than only where to look for it: a remote reader has the job
            # log and nothing else.
            printf 'logs kept in %s\n' "$kept"
            for log in "$kept"/*.log "$kept/record" "$kept/tools-ran"; do
                [ -f "$log" ] || continue
                printf '  %s\n' "${log#"$root"/}"
            done
        fi
    return 0
}
run_cleanup() { # the exit trap: a failed run's logs, then the work directory
    # Anything that fails from here is the report being written, not the run, so
    # the ERR trap stops recording: one of those would replace the command that
    # actually stopped it with a copy of the record that could not be written.
    shutting_down=1
    # The last step's group is closed here, on a green run too: the job log folds
    # every step, and a failure's summary is printed outside the group it ends.
    if [ "${flight_group_open:-0}" -eq 1 ]; then
        printf '::endgroup::\n'
        flight_group_open=0
    fi
    # The step in flight is over as soon as a trap runs: what happened is written
    # up below, and the manifest names the step itself. What the marker is for is
    # the stop that never gets here — a kill, a timeout — so it goes first, before
    # the listing that says what this failure kept.
    rm -f "$kept_dir/in-flight"
    if [ "$build_ok" -ne 1 ]; then
        # The record first, so keep_logs has one to copy: a value the run never
        # reached is written as such, and this directory is about to go.
        write_record || true
        keep_logs
        write_failure_manifest "$failure_status"
        # One summary, after the manifest has decided the reason: the job log
        # carries the same step, status and sentence a download of dist/logs has
        # in failure.txt, so a reader does not have to open the artifact to see
        # that the run failed and where. `failure_said` is set by the manifest
        # writer, which is also what folds a signal or a silent command into a
        # sentence; a report that cannot be written must not hide the run.
        local summary_step summary_reason
        summary_step="${current_step:-before the first step}"
        summary_reason="${failure_said:-a command failed without a word}"
        summary_step="${summary_step//'%'/%25}"
        summary_step="${summary_step//$'\r'/%0D}"
        summary_step="${summary_step//$'\n'/%0A}"
        summary_reason="${summary_reason//'%'/%25}"
        summary_reason="${summary_reason//$'\r'/%0D}"
        summary_reason="${summary_reason//$'\n'/%0A}"
        printf '::error::step=%s status=%s reason=%s\n' \
            "$summary_step" "$failure_status" "$summary_reason"
    fi
    # A green run leaves none of it: the directory step() made for its marker goes
    # with the marker, so a checkout that built cleanly grows no dist/logs. A
    # failed one keeps it — its failure.txt is the account of a stop that wrote
    # nothing else — and rmdir refuses, quietly, because it is not empty.
    rmdir "$kept_dir" 2>/dev/null || true
    rm -rf "$workdir"
}
# The record the image carries, written where a failed run can reach it too:
# once at the end for the image, and on the way out beside the logs. What the
# run never got to is named rather than left blank, so a stopped run's record
# cannot be read as a complete one.
write_record() {
    # A run that stopped before it had a place for the record has nothing to
    # write, and the trap calling this must still reach the cleanup after it.
    [ -n "${record_file:-}" ] || return 0
    {
        printf 'VoxAtl — build record\n\n'
        printf 'built           %s\n' "$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
        printf 'version         %s\n' "${tree_version:-not reached}"
        printf 'signature       %s\n' "${signature:-not reached}"
        printf 'gatekeeper      %s\n' "${record_gatekeeper:-not reached}"
        printf 'builder         tools/build-dmg.sh %s\n' "$(fingerprint tools/build-dmg.sh)"
        printf '%s\n' "${record_state:-commit          not reached}"
        printf 'juce            %s\n' "${record_juce:-not reached}"
        printf 'stage           packaging/stage sha256 %s (%s entries)\n' \
            "${record_stage:-not reached}" "${stage_files:-not reached}"
        printf 'icon            dist/icon/VoxAtl.icns sha256 %s\n' "${record_icon:-not reached}"
        printf 'xcode           %s\n' "${record_xcode:-not reached}"
        printf 'clang           %s\n' "${record_clang:-not reached}"
        printf 'cmake           %s\n' "${record_cmake:-not reached}"
        printf 'archs           %s\n' "${archs:-not reached}"
        printf 'deployment      macOS %s\n' "${minos:-not reached}"
        printf 'flags           %s\n' "${record_flags:-not reached}"
        printf 'arguments       %s\n' "${run_arguments:-none}"
        printf 'python          %s\n' "$(command python3 --version 2>&1)"
        printf 'system          macOS %s (%s) — codesign, auval, iconutil and lipo are this build of it\n' \
            "$(sw_vers -productVersion)" "$(sw_vers -buildVersion)"
        printf '%s\n' "${stamp_body:-}"
        if [ -s "${tools_ran:-}" ]; then
            printf '\ntools           every script this build ran, by content hash\n'
            while IFS= read -r tool; do
                [ -n "$tool" ] || continue
                printf '  %-36s %s\n' "$tool" "$(fingerprint "$tool")"
            done < <(sort -u "$tools_ran")
        fi
    } > "$record_file"
}
# What the folder is a record of. The logs say what the checks printed; they do
# not say which step died, what the run said about it, what state the sources
# were in or what the run was asked to do — and the job log that does is not in a
# download of dist/logs. One line each, with the logs beside it as the detail.
write_failure_manifest() { # write_failure_manifest <status>
    local kept="$kept_dir" said commit at
    # The place is step()'s: it made this directory for its marker, so a failed
    # run that kept no log still leaves this one file, and a reader of a download
    # has the step, the reason and the commit even when there is nothing else to
    # read. The redirect answers for the stop that never reached a step — no
    # directory, no step to name, and nothing a manifest could say that the job
    # log does not.
    said="$(sed -n 1p "$workdir/died-with" 2>/dev/null)" || said=""
    # No sentence: the run stopped at a command rather than at a die, and the
    # status says which kind of stop it was. 130 and 143 are the shell's own
    # arithmetic for SIGINT and SIGTERM — a cancellation, with nothing left to
    # print. Anything else is a command that failed, most often under `set -e`,
    # and calling that a signal is false in the one line a reader has.
    if [ -z "$said" ]; then
        case "$1" in
            130|143) said="a signal stopped the run before it said why" ;;
            *)       said="a command failed without a word" ;;
        esac
        # Where that command was, from the ERR trap: only this stop has a command
        # to name — a signal runs no ERR trap, and a die wrote its sentence above.
        at="$(sed -n 1p "$workdir/failed-at" 2>/dev/null)" || at=""
    fi
    # The record's own commit line without its label: the state the sources were
    # in when this run read them, which is what a reader has to check out.
    commit="$(printf '%s' "${record_state:-}" | sed -n 's/^commit[[:space:]]*//p')"
    [ -n "$commit" ] || commit="unknown: the sources had not been read yet"
    # The exit trap prints this same sentence in its GitHub error summary. Set it
    # before the redirect: a report that cannot be written is still the reason.
    failure_said="$said"
    {
        printf 'voxatl failure\n'
        printf 'step       %s\n' "${current_step:-before the first step}"
        printf 'status     %s\n' "$1"
        printf 'reason     %s\n' "$said"
        [ -z "$at" ] || printf 'at         %s\n' "$at"
        printf 'commit     %s\n' "$commit"
        printf 'arguments  %s\n' "${run_arguments:-none}"
    } > "$kept/failure.txt" 2>/dev/null || return 0
    printf '  %s\n' "${kept#"$root"/}/failure.txt"
}
legacy_swap_traps 'run_cleanup' failure_status
# And which command the shell stopped at, for that trap's manifest.
watch_failures
tools_base=0
fingerprint() { shasum -a 256 "$1" | cut -c1-12; }
python3() {  # remember the script a step is running, then run it for real
    case "${1:-}" in
        ""|-m*|-c*) ;;                        # an interpreter flag, not a script
        -) printf '%s\n' "$0" >> "$tools_ran" ;;  # an inline snippet: this script is the tool
        *) [ -f "$1" ] && printf '%s\n' "$1" >> "$tools_ran" ;;
    esac
    command python3 "$@"
}
note() {
    local total marks="" tool
    total=$(wc -l < "$tools_ran" | tr -d ' ')
    while IFS= read -r tool; do
        [ -n "$tool" ] || continue
        marks="$marks $tool@$(fingerprint "$tool")"
    done < <(awk -v from="$tools_base" 'NR > from' "$tools_ran" | sort -u)
    tools_base=$total
    if [ -n "$marks" ]; then
        record="${record}  $1  [${marks# }]"$'\n'
    else
        record="${record}  $1"$'\n'
    fi
}

# A gate that does not run says so through here and nowhere else, from this shell
# (a subshell would count into a copy). The line is what a person reads in
# CHECKS.txt; the counters are what the image's first line counts. Reading the
# record back for the word "skipped" would have to guess both: it misses a skip
# worded another way and counts a pass that merely mentioned one.
skip_count=0
skip_names=""
skip_note() { # skip_note <name> <why>
    note "$(printf '%-15s ' "$1")skipped: $2"
    skip_count=$((skip_count + 1))
    skip_names="${skip_names}${skip_names:+, }$1"
}

# The Audio Unit checks are the skips this run can explain, and only without
# --install-here: the registrar answers with this Mac's installed copy, not a
# bundle in dist/, so auval, the AU's ranges and the AU half of the host test are
# skipped deliberately. With --install-here there are none — an AU check that
# started saying "skipped" must fail the run rather than be counted on the image's
# first line as though it had run.
#
# They are named, not counted. Three skips where there were three before can be a
# different three: a run that stopped opening the AU while some other check began
# skipping would keep the total and leave every line reading exactly as it always
# did. So each skip says its name, and the budget is the list of names this
# invocation explains — compared at the end, so a substitution fails the run.
au_explained="|auval|AU ranges|AU host test|"
au_explained_text="auval, the AU's ranges and the AU half of the host test"
if [ "$install" = "here" ]; then
    au_explained=""
    au_explained_text="none"
fi
au_skipped=0
au_skip_names=""
au_skip() {
    au_skipped=$((au_skipped + 1))
    au_skip_names="${au_skip_names}$1"$'\n'
    skip_note "$@"
}

# The image's bytes, written beside it in the form shasum reads back, and named
# in the disk image's own READ ME FIRST: a hash printed only in this terminal is
# gone by the time the file reaches whoever downloads it, and the question they
# have — is this the image that was packaged? — is answered by the two files
# sitting together in one folder.
publish_hash() {
    ( cd "$(dirname "$dmg")" && shasum -a 256 "$(basename "$dmg")" ) > "$dmg.sha256" \
        || die "$dmg.sha256 could not be written beside the image"
    # Read back in the folder a downloader will have them in: a hash taken
    # before the image's last byte would otherwise ship beside bytes it does not
    # describe, and the first person to notice would be the one who downloaded
    # it. Two files that fail this are not a pair, so the run stops rather than
    # publish them.
    ( cd "$(dirname "$dmg")" && shasum -a 256 -c "$(basename "$dmg").sha256" ) \
        >/dev/null 2>&1 \
        || die "$dmg.sha256 does not check out against $dmg: the two files describe different bytes"
    say "$dmg  $(du -h "$dmg" | cut -f1)  sha256 $(cut -d' ' -f1 "$dmg.sha256")"
    say "  $(basename "$dmg").sha256 checks it with: shasum -a 256 -c $(basename "$dmg").sha256"
    say "  $stamp_note"
}

# The image and the checksum beside it describe each other, so they go together
# before a new image is written. A run that writes the image and then stops — a
# signature that does not verify, an install that fails, an interrupt — would
# otherwise leave the previous hash beside this run's bytes, and
# `shasum -a 256 -c` would call a sound image a mismatch.
discard_image() {
    rm -f "$dmg" "$dmg.sha256"
}

sign() {  # sign <bundle-or-image>
    if [ "$identity" = "-" ]; then
        codesign --force --sign - "$1"
    else
        codesign --force --options runtime --timestamp --sign "$identity" "$1"
    fi
}

# strays_in <root> <allowed bundle path, relative to root>...
# The image carries the AU and the VST3 and nothing else: a bundle of another kind
# is one this build never made, signed or checked, and inside a disk image it is a
# file a user double-clicks. An AAX is the one that tempts, since this tree can
# build one Pro Tools would refuse to load unsigned. Every bundle under <root> that
# is not one of the allowed paths is printed, so a bundle at the volume's root,
# nested inside the app, or in a folder that merely shares a name is caught by the
# same rule as one beside the AU. The formats are the ones a Mac host loads: `.dpm`
# (TDM, PowerPC-era) and `.aax` (not a bundle) are not among them, because no Mac
# that runs this build can load either.
strays_in() {
    local root="$1" args allowed
    shift
    args=()
    for allowed in "$@"; do args+=(-e "$allowed"); done
    [ -d "$root" ] || return 0
    ( cd "$root" && find . \
        \( -name '*.component' -o -name '*.vst3' -o -name '*.vst' \
           -o -name '*.aaxplugin' -o -name '*.clap' \) -print 2>/dev/null \
        | sed 's|^\./||' | grep -vxF "${args[@]}" | LC_ALL=C sort || true )
}

# missing_in <root> <expected path, relative to root>...
# The expected paths that are not there, in the order given, comma-separated.
# strays_in finds what should not be there; it cannot speak for something that
# should be and is not, and a payload that is empty or half-staged would otherwise
# pass as one that carries nothing else. tools/verify-image.sh asks its volume the
# same question, and tools/bundle_rule_test.sh holds the two copies to one answer.
missing_in() {
    local root="$1" expected missing=""
    shift
    for expected in "$@"; do
        [ -e "$root/$expected" ] || missing="${missing}${missing:+, }$expected"
    done
    printf '%s' "$missing"
}

# bundles_only <root> <what it is> <allowed bundle path, relative to root>...
bundles_only() {
    local root="$1" what="$2" strays missing
    shift 2
    # The rule finds bundles that should not be there; it cannot speak for one
    # that should be and is not. Called with the payload's own list, a tree that
    # is empty or half-staged would otherwise pass as a tree that carries nothing
    # else, which is the one shape of tree this gate must not call a pass.
    missing="$(missing_in "$root" "$@")"
    [ -z "$missing" ] \
        || die "$what is missing $missing: nothing was there to check, so nothing was checked"
    strays="$(strays_in "$root" "$@")"
    [ -z "$strays" ] \
        || die "$what carries a bundle that is not the AU or the VST3: $(printf '%s' "$strays" | tr '\n' ' ' | sed 's/ $//')"
}

# ---- prepared inputs -------------------------------------------------------
# JUCE is pinned and fetched by bootstrap.sh, which also materialises the app
# skeleton and the icon into dist/ from the tracked packaging/. Run it every
# time rather than only when something looks missing: it costs a copy, and it
# is what carries an edit to packaging/stage into the image.
step "preparing the checkout inputs (JUCE, app skeleton, icon)"
printf '%s\n' native/bootstrap.sh >> "$tools_ran"
bash native/bootstrap.sh

# ---- plug-ins -------------------------------------------------------------
# The tree as this build finds it, before anything is compiled. The record names
# the sources the image was built from, and a file the build itself writes is not
# one of those: taken at the end, `git status` would report the run's own output
# and the record would say the sources had moved. What is in this line now — an
# edit, a stray file already there — is still said, which is what
# tools/same_source.sh refuses.
record_state="$(source_state "$root")"

step "building the AU and VST3"
if [ ! -f native/build/CMakeCache.txt ]; then
    python3 -m cmake -B native/build -S native -DCMAKE_BUILD_TYPE=Release
fi
# Every format target depends on its own dress step and runs it again after the
# link, so this build — even one that relinks nothing after a configure — leaves
# bundles that name the icon the gate reads.
watch_slow "$build_slow_after" "the cmake build" \
    python3 -m cmake --build native/build --target VoxAtl_All \
    host_test preset_test chain_test editor_snapshot plugin_editor_capture rt_safety_test \
    golden_audio_test render_compare -j "$jobs"

# the minimum the bundles must report, kept here so the check above is a check
# and not a restatement of whatever the compiler happened to emit
plugs_min="12.0"
au="native/build/VoxAtl_artefacts/Release/AU/VoxAtl.component"
vst="native/build/VoxAtl_artefacts/Release/VST3/VoxAtl.vst3"
for bundle in "$au" "$vst"; do
    [ -d "$bundle" ] || die "the build produced no $bundle"
done

# The build can leave one format behind. The icon dressing re-signs a bundle
# before the link is decided, so a bundle linked before the shared code moved can
# look newer than its objects, and CMake then skips that format's link while the
# other relinks — exactly how a VST3 with last week's chain was once installed
# beside a fresh AU. Both bundles now carry the hash of every file under
# native/Source, so they are held to this tree here, before either is copied,
# signed or staged: the image never gets the chance to carry the one that is old.
step "checking both formats carry the hash of this tree's sources"
code_sha="$(python3 native/Tools/code_stamp.py print)" \
    || die "native/Tools/code_stamp.py could not read native/Source"
stamp_out="$(python3 native/Tools/code_stamp.py check "$au" "$vst" 2>&1)" || {
    printf '%s\n' "$stamp_out" | sed 's/^/  /'
    die "a bundle in native/build was linked before this tree's sources changed: rebuild both formats (python3 -m cmake --build native/build --target VoxAtl_All)"
}
printf '%s\n' "$stamp_out" | sed 's/^/  /'
note "code stamp     both bundles carry ${code_sha:0:12}…, the hash of native/Source"

step "copying and signing the plug-ins"
# dist/plugins is where every later step reads the bundles from, and nothing else
# creates it: on a tree whose dist/ has been cleared the cp below died with
# "dist/plugins is not a directory" after the build had already run.
mkdir -p dist/plugins
rm -rf dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3
cp -R "$au" "$vst" dist/plugins/
# Everything below reads dist/plugins: the signing loop right here, the staging
# copy, the installer. A bundle that is not one of the two would be signed with
# them, staged beside them and land in the image, so it is refused before any of
# that rather than after: what is signed is what the image carries.
step "checking dist/plugins holds nothing but the AU and VST3"
bundles_only dist/plugins dist/plugins "VoxAtl.component" "VoxAtl.vst3"
note "dist/plugins    nothing but the AU and the VST3"
for bundle in dist/plugins/*.component dist/plugins/*.vst3; do
    sign "$bundle"
done

# What the bundles claim about the machines they will open on. The deployment
# target spent a while being set after project(), where CMake's own empty cache
# entry wins: every bundle said macOS 14.0 while CMakeLists.txt said 12.0, and
# nothing noticed because a Mac running 14 loads it either way. The minimum and
# the architectures are in the Mach-O header, so read them back.
step "checking which Macs the plug-ins will open on"
for bundle in dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3; do
    binary="$bundle/Contents/MacOS/VoxAtl"
    archs=$(lipo -archs "$binary" 2>/dev/null) || die "cannot read the architecture of $bundle"
    [ "$archs" = "x86_64 arm64" ] \
        || die "$(basename "$bundle") is '$archs': the image should carry both slices"
    minos=$(otool -l "$binary" | awk '/LC_BUILD_VERSION/ { f = 1 } f && /minos/ { print $2; exit }')
    if [ -z "$minos" ]; then
        minos=$(otool -l "$binary" | awk '/LC_VERSION_MIN_MACOSX/ { f = 1 } f && /version/ { print $2; exit }')
    fi
    [ -n "$minos" ] || die "no minimum macOS version in $(basename "$bundle")"
    newer=$(printf '%s\n%s\n' "$minos" "$plugs_min" | sort -V | tail -1)
    [ "$newer" = "$plugs_min" ] \
        || die "$(basename "$bundle") needs macOS $minos, newer than the $plugs_min the build targets"
    say "  $(basename "$bundle")  $archs  macOS $minos+"
done
note "plug-ins macOS $minos+, $archs, both bundles"

# ---- app ------------------------------------------------------------------
step "refreshing the panel inside the app bundle"
[ -d "$app" ] || die "$app is missing: native/bootstrap.sh did not materialise dist/stage"
# The .icns is drawn into dist/icon by native/bootstrap.sh; the app's copy is
# written here so it cannot drift from the one both plug-ins and icon_check
# compare against. This happens before the app is signed below.
mkdir -p "$app/Contents/Resources"
cp dist/icon/VoxAtl.icns "$app/Contents/Resources/VoxAtl.icns"
panel="$app/Contents/Resources/app"
rm -rf "$panel"
mkdir -p "$panel"
# --delete: the panel is generated here, so an asset dropped from the tree has to
# drop out of the copy too rather than ride along in the image for ever
rsync -a --delete --exclude '.DS_Store' index.html about.html favicon.ico icon-192.png src styles assets "$panel/"
# the image must carry the panel that was just built, not a copy from last time
diff -r src "$panel/src" >/dev/null || die "the panel copy in the app does not match src/"
diff -r styles "$panel/styles" >/dev/null || die "the panel copy in the app does not match styles/"
diff -r assets "$panel/assets" >/dev/null || die "the panel copy in the app does not match assets/"

# The panel is served to the browser from inside the bundle, so a stylesheet the
# browser cached on the last launch can outlive the image: the change ships, the
# tab shows the old sheet, and it reads as the edit having done nothing. The
# launcher therefore serves through Contents/Resources/serve.py, which answers
# every request with Cache-Control: no-store — the same three headers
# tools/serve-panel.py sends in development. Check the copy that is about to be
# signed rather than trusting that the launcher still asks for it.
[ -f "$app/Contents/Resources/serve.py" ] \
    || die "Contents/Resources/serve.py is missing: the panel would be served cacheable"
grep -q 'Resources/serve.py' "$app/Contents/MacOS/VoxAtl" \
    || die "the launcher does not serve the panel through Resources/serve.py"
python3 - "$app" <<'PY' || die "the panel in the app is not served with Cache-Control: no-store"
import http.client, pathlib, socket, subprocess, sys, time
app = pathlib.Path(sys.argv[1])
panel = app / "Contents/Resources/app"
with socket.socket() as probe:
    probe.bind(("127.0.0.1", 0))
    port = probe.getsockname()[1]
server = subprocess.Popen([sys.executable, str(app / "Contents/Resources/serve.py"), str(port), str(panel)],
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    for _ in range(100):
        try:
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=1)
            conn.request("GET", "/styles/app.css")
            answer = conn.getresponse()
            body = answer.read()
            break
        except OSError:
            time.sleep(0.05)
    else:
        sys.exit("the packaged server never answered on port %d" % port)
    cache = (answer.getheader("Cache-Control") or "").lower()
    if answer.status != 200 or not body:
        sys.exit("GET /styles/app.css answered %d with %d bytes" % (answer.status, len(body)))
    if "no-store" not in cache:
        sys.exit("Cache-Control on the stylesheet was %r, not no-store" % (answer.getheader("Cache-Control") or ""))
    print("  stylesheet served uncached: Cache-Control: %s" % answer.getheader("Cache-Control"))
finally:
    server.terminate()
    server.wait()
PY
note "panel cache     the app serves the panel's stylesheet with Cache-Control: no-store"

# The version is the plist's claim, not the header's, and a configure rewrites it:
# the app's came from the stage, the plug-ins' from juceaide, and a tree that builds
# 1.0.1 while either still says 1.0.0 ships one version inside and another in the
# Finder. The AAX target's guard holds its bundle to the same value; this is the
# other three, and tools/verify-image.sh asks them again inside the image, because
# what is downloaded is the image and not this tree.
#
# The value is read from the one place that states it, project()'s VERSION, which
# is also what fills the plug-ins' CFBundleShortVersionString. Trailing zeros are
# the same claim: 1.0 and 1.0.0 are one version.
tree_version="$(sed -n 's/^project(VoxAtl VERSION \([^ ]*\) .*/\1/p' native/CMakeLists.txt | head -1)"
[ -n "$tree_version" ] \
    || die "native/CMakeLists.txt states no project() VERSION to hold the plists to"
tree_version_rule="$(printf '%s' "$tree_version" | sed -E 's/(\.0)+$//')"
step "checking the plists report the version this tree builds"
# plutil writes its "Could not extract value" answer to stdout and exits non-zero,
# so the status is what says a key is there: read as text, a plist missing one would
# be compared as though it had claimed the error line.
plist_claim() {
    local value
    if value="$(plutil -extract "$2" raw "$1" 2>/dev/null)"; then
        printf '%s' "$value"
    fi
}
# The Intel pair is copied into the image when dist/legacy exists, so its plists
# are asked the same question here: a legacy build left at another version would
# put panels in the image that report a number the plug-ins beside them do not,
# and nothing else in the run would say so.
plist_bundles=("$app" dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3)
if [ -d dist/legacy ]; then
    for legacy_bundle in dist/legacy/VoxAtl.component dist/legacy/VoxAtl.vst3; do
        [ -d "$legacy_bundle" ] && plist_bundles+=("$legacy_bundle")
    done
fi
for bundle in "${plist_bundles[@]}"; do
    plist="$bundle/Contents/Info.plist"
    for key in CFBundleShortVersionString CFBundleVersion; do
        claimed="$(plist_claim "$plist" "$key")"
        [ -n "$claimed" ] \
            || die "${bundle#dist/} has no $key in its Info.plist, so nothing says which version it reports"
        [ "$(printf '%s' "$claimed" | sed -E 's/(\.0)+$//')" = "$tree_version_rule" ] \
            || die "${bundle#dist/} reports $key $claimed, and this tree builds $tree_version: a configure or the stage left a plist naming another version"
    done
    say "  ${bundle#dist/}  version $tree_version"
done
note "plists version  every plist this run stages names $tree_version, the one native/CMakeLists.txt builds"

# The app checks at launch whether the plug-ins installed on this Mac were built
# from the same editor sources as itself, and says so on the panel when they were
# not — a host loading last week's plug-in beside this week's panel is a
# difference nothing else can show. That needs the app to carry the answer: the
# hash its own plug-ins were built from, written from the bundles about to ship
# and then read back out of them, so the file cannot claim something the bundles
# do not carry.
step "recording the editor hash the app compares its plug-ins against"
editor_sha=$(python3 native/Tools/editor_stamp.py print)
python3 - "$app" "$editor_sha" dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3 <<'STAMP' \
    || die "the app cannot carry an editor hash its own plug-ins do not have"
import pathlib, sys
resources = pathlib.Path(sys.argv[1]) / "Contents/Resources"
sha, bundles = sys.argv[2], [pathlib.Path(p) for p in sys.argv[3:]]
for bundle in bundles:
    folders = [bundle / "Contents/MacOS", bundle / "Contents"]
    files = [p for folder in folders if folder.is_dir() for p in folder.iterdir() if p.is_file()]
    if not any(sha.encode() in p.read_bytes() for p in (files or [bundle])):
        sys.exit("%s does not carry %s" % (bundle.name, sha))
(resources / "Editor-SHA.txt").write_text(sha + "\n")
print("  editor hash %s... written into the app, carried by both plug-ins" % sha[:12])
STAMP
say "editor hash: $(head -c 12 "$app/Contents/Resources/Editor-SHA.txt")..."
note "editor hash     the app carries the hash its own plug-ins were built from ($(head -c 12 "$app/Contents/Resources/Editor-SHA.txt")...); the panel compares the installed ones against it"

    # The notice is only useful if it follows the folder. Installing the plug-ins
    # from the image while the panel is open has to clear it on the next reload;
    # a status computed once at startup would keep the warning after the problem
    # was fixed. Checked against a throwaway HOME, never this Mac's plug-ins.
    step "checking the panel follows a plug-in that was replaced"
    python3 tools/status_check.py "$app" \
        || die "the panel's plug-in status does not follow the installed bundles"
    note "plugin status   the panel reports a replaced bundle as other-sources, then current again, without a restart"

    # The development server runs the app's own serve.py rather than a second copy
    # of it, so the two agree by construction — until one of them is changed on its
    # own. This starts both and compares the status, the stream's frames and a
    # pushed update.
    step "checking the development server answers the plug-in endpoints like the app"
    parity=0
    python3 tools/parity_check.py "$app" > /tmp/voxatl-parity.log 2>&1 || parity=$?
    if [ "$parity" -eq 0 ]; then
        say "  $(tail -1 /tmp/voxatl-parity.log)"
        if [ -d /Applications/VoxAtl.app ]; then
            note "dev parity      the development server, the launcher and the copy in /Applications answer alike"
        else
            note "dev parity      the development server and the app's launcher answer alike; no app in /Applications"
        fi
    elif [ "$parity" -eq 2 ]; then
        say "  skipped: $(tail -1 /tmp/voxatl-parity.log)"
        skip_note "dev parity" "$(tail -1 /tmp/voxatl-parity.log | sed 's/^parity  //')"
    else
        tail -8 /tmp/voxatl-parity.log | sed 's/^/  /'
        die "the development server and the app disagree about the plug-in endpoints"
    fi

step "staging the plug-ins and signing the app"
rm -rf dist/stage/Plug-Ins dist/stage/Plug-Ins-10.11
mkdir -p dist/stage/Plug-Ins
cp -R dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3 dist/stage/Plug-Ins/
# A Mac on 10.11 through 11 cannot load the universal bundles: their floor is 12.0,
# and dist/legacy's Intel build is what serves those systems. It is copied in here
# so it is signed and icon-checked with the rest, but this is not the decision to
# ship it: the step before the image is built loads it, and a folder nothing could
# open is taken back out. legacy_copy reads what the pair's BUILD.txt says it was
# built for, copies both bundles and holds them to this app's editor hash;
# tools/legacy-step.sh says why each of those stops the run, and
# tools/legacy_step_test.sh drives that against a stub ditto.
legacy_copy
# The double-clickable installer in the image is this repository's installer,
# byte for byte. It is also what the packaging run executes below, so the route a
# user takes is the one that runs on every build and cannot drift from it.
cp tools/install-plugins.sh "dist/stage/Install Plug-Ins.command"
chmod +x "dist/stage/Install Plug-Ins.command"
diff tools/install-plugins.sh "dist/stage/Install Plug-Ins.command" >/dev/null \
    || die "the image's installer is not tools/install-plugins.sh"
# A tree staged before the image went back to one file may still hold the ceiling
# copy this run used to make, and the stage is not wiped wholesale: without this
# the image ships a file nothing reads, which the verifier's root rule refuses.
rm -f dist/stage/auval-ceiling.sh
# dist/stage is the volume as it stands: every folder in it is in the disk image
# and every folder is something a person can double-click, whether or not the
# installer knows its name. So the payload is checked rather than the tree it was
# copied from: the two bundles in the folders the installer reads, and no other
# bundle anywhere in it.
# The rule below exists in two copies — this one and tools/verify-image.sh's — so
# an image can be read on a Mac with no checkout. That is only safe while the two
# are the same function, and while the names they call strays are the ones a host
# loads; tools/bundle_rule_test.sh holds both, and this is the point in the run
# where a divergence would otherwise reach an image.
rule_out="$(bash tools/bundle_rule_test.sh 2>&1)" || {
    printf '%s\n' "$rule_out" | tail -8
    die "the bundle rule and its copy in tools/verify-image.sh disagree about what a stray is (bash tools/bundle_rule_test.sh says which)"
}
printf '%s\n' tools/bundle_rule_test.sh >> "$tools_ran"
note "bundle rule     one rule in two copies, and both give the same answer"

# The 10.11 pair is only named when that folder was staged: with --no-install it
# is left out on purpose, and naming a bundle a run deliberately did not stage
# would make the presence check below fail the ordinary run.
payload_allowed=("Plug-Ins/VoxAtl.component" "Plug-Ins/VoxAtl.vst3")
if [ -d dist/stage/Plug-Ins-10.11 ]; then
    payload_allowed+=("Plug-Ins-10.11/VoxAtl.component" "Plug-Ins-10.11/VoxAtl.vst3")
fi
step "checking the image payload carries nothing but the AU and VST3"
bundles_only dist/stage "the image payload" "${payload_allowed[@]}"
note "payload         the image carries the AU and the VST3 and no other bundle"
sign "$app"

# A build machine runs this over ssh with no window server. VOXATL_HEADLESS=1 makes
# the test binaries take the path such a machine takes — no JUCE GUI layer, and the
# editor audit fitted to a stood-in screen — and then insists each log shows it, so
# the path can be exercised on a desk without quietly testing the desk instead.
if [ "${VOXATL_HEADLESS:-0}" = "1" ]; then
    export VOXATL_NO_GUI_INIT=1 VOXATL_STANDIN_SCREEN=1440x815
fi
require_headless_start() {
    [ "${VOXATL_HEADLESS:-0}" = "1" ] || return 0
    # Three ways a check can say it took the display-less path: a JUCE test that
    # found no window server, a test that links no JUCE and so has no GUI layer to
    # start, and a panel check that measures in a headless browser. The first and
    # the third both read as "no window server" here, so one assertion covers them.
    grep -qE 'no window server|no GUI layer, and none to start' "$1" \
        || die "VOXATL_HEADLESS=1, but $2 did not report running without a window server"
}

# ---- checks ---------------------------------------------------------------
if [ "$checks" -eq 1 ]; then
    step "checking the signatures"
    for bundle in "$app" dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3; do
        watch_slow "$slow_after" "codesign --verify $bundle" \
            codesign --verify --strict --verbose=1 "$bundle" || die "$bundle does not verify"
    done
    note "signatures      the app and both plug-ins verify"

    # The plug-in links juce_recommended_lto_flags, so its objects are LLVM
    # bitcode and searching them for editor literals finds nothing at all — that
    # check would pass on a stale build and fail on an innocent one. The hash
    # baked into the editor is what actually proves which sources shipped.
        # What Finder and any host that reads a bundle's icon will show: the key has
    # to name a file and the file has to be the drawing in the tree.
    step "checking the bundles carry their icon"
    for bundle in dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3; do
        icon=$(plutil -extract CFBundleIconFile raw "$bundle/Contents/Info.plist" 2>/dev/null)
        [ "$icon" = "VoxAtl" ] \
            || die "$(basename "$bundle") names no icon (CFBundleIconFile is '$icon'); rebuild it:" \
                   "python3 -m cmake --build native/build --target VoxAtl_All"
        carrier="$bundle/Contents/Resources/$icon.icns"
        [ -s "$carrier" ] || die "$(basename "$bundle") has no $icon.icns"
        cmp -s "$carrier" dist/icon/VoxAtl.icns \
            || die "$(basename "$bundle")'s icon is not dist/icon/VoxAtl.icns"
        say "  $(basename "$bundle"): $icon.icns"
    done
    note "bundle icon     both bundles name VoxAtl.icns and carry the drawing the app uses"

    # The check above asks whether the key names the drawing in the tree. This asks
    # what a Finder reads, because the two can disagree: an empty CFBundleIconFile, a
    # name pointing at nothing, or an .icns with a header and no pictures all satisfy
    # "the key exists" and all leave the generic icon on screen.
    step "checking the icons the Finder would actually read"
    icon_bundles="$app dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3"
    if [ -d dist/stage/Plug-Ins-10.11 ]; then
        for legacy_bundle in dist/stage/Plug-Ins-10.11/*; do
            [ -d "$legacy_bundle" ] && icon_bundles="$icon_bundles $legacy_bundle"
        done
    fi
    icon_status=0
    icon_out="$(python3 tools/icon_check.py $icon_bundles 2>&1)" || icon_status=$?
    printf '%s\n' "$icon_out" | sed 's/^/  /'
    [ "$icon_status" -eq 0 ] || die "a bundle in the image would show the generic icon"
    note "icon read       $(printf '%s\n' "$icon_out" | wc -l | tr -d ' ') bundles expand to 16–1024 px and hold the tree's drawing"

step "checking the plug-ins were built from the editor sources in this tree"
    python3 native/Tools/editor_stamp.py check \
        dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3 \
        || die "the plug-ins in dist/ were not built from this tree's editor sources"
    note "literal sources both plug-ins carry this tree's editor sources"

    step "checking the plug-ins carry the editor's UI text"
    literals_out="$(python3 native/Tools/editor_stamp.py literals \
        dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3)" \
        || die "a plug-in in dist/ is missing editor literals it must contain"
    printf '%s\n' "$literals_out"
    note "editor literals $(printf '%s' "$literals_out" | head -1 | sed 's/^literals //'); both bundles"

    # The literal check decodes __text itself now, and a decoder that drifts is
    # exactly the failure that would show up as a literal silently disappearing.
    # The listing reader is kept for this: both must reach the same verdict for
    # every literal. It compares two readers against the same binaries, so its
    # verdict only moves when one of the readers does — and the stamp it writes is
    # the same three-file key the build guard uses (the reader, the folded record
    # and the editor sources), not a hash of the tool alone, so the guard and the
    # packaging cannot disagree about what "the reader has changed" means.
    step "checking the literal decoder against the listing reader"
    decoder_stamp="dist/.crosscheck"
    decoder_out="$(python3 native/Tools/editor_stamp.py crosscheck --stamp "$decoder_stamp" \
        dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3 2>&1)" \
        || { printf '%s\n' "$decoder_out"; die "the literal decoder disagrees with the otool listing reader"; }
    printf '%s\n' "$decoder_out"
    decoder_key="$(cat "$decoder_stamp" 2>/dev/null || echo none)"
    case "$decoder_out" in
        crosscheck*skipped*)
            skip_note "decoder crosscheck" "the reader, editor_folded.txt and the editor sources are unchanged since a run that passed (${decoder_key:0:12})" ;;
        *)
            note "decoder crosscheck ran: both bundles agree, ${decoder_key:0:12}" ;;
    esac

    # auval, the AU's parameter ranges and the AU half of the host test cannot see
    # a bundle in dist/: an Audio Unit is reached through the system's registrar,
    # which only knows this user's plug-in folders. Without --install-here those
    # checks read whatever was installed last — a pass that could not fail on the
    # bundle in front of it — so they report skipped instead.
    # The installer runs either way, so the route a user takes is the one that runs
    # on every build — but only --install-here puts the bundles where this Mac's
    # Audio Unit registrar looks. A sandbox install proves the copies, the
    # quarantine clear and the signature; the registrar still knows the real folder.
    step "installing the built bundles with the image's installer"
    if [ "$install" != "none" ]; then
        register_now="dist/stage/Install Plug-Ins.command"
        [ -x "$register_now" ] || die "the image carries no Install Plug-Ins.command"
        if [ "$install" = "here" ]; then
            # The run validates with the bounded step below, and that step is the
            # one that can fail the build: the installer's own check only reports,
            # because its copy and signature are what got installed. Asking it to
            # stand down leaves one scan of a cold list instead of two, and one
            # verdict in this log instead of two.
            # A run killed outright — SIGKILL, or a runner that ended with the job
            # — ran no trap, so the Intel 10.11 pair its step installed is what
            # this Mac is holding, with nothing else recording it. The marker that
            # step writes is that record, and this run installs the shipped pair
            # anyway: put it back first, from the same installer and folder, with
            # the scan left to the bounded step below as everywhere else here.
            VOXATL_SKIP_AUVAL=1 legacy_swap_recover "$register_now" dist/plugins \
                || die "a previous run left the Intel 10.11 build installed and the shipped bundles could not be put back"
            VOXATL_SKIP_AUVAL=1 "$register_now" dist/plugins </dev/null \
                || die "the installer could not install the bundles in dist/plugins"
            say "the built AU and VST3 are installed for this user"
        else
            # Nothing in this branch writes to this Mac's folders, so a marker left
            # by a killed run is reported rather than acted on: a sandbox install
            # that repaired the real HOME would be the surprise.
            if [ -f "$(legacy_swap_marker_path)" ]; then
                say "a previous --install-here run was killed while the Intel 10.11 build was installed:"
                say "  run the image's Install Plug-Ins.command, or this build with --install-here, to put the shipped pair back"
                say "  its record is $(legacy_swap_marker_path)"
            fi
            HOME="$sandbox_home" VOXATL_INSTALL_SANDBOX=1 \
                "$register_now" dist/plugins </dev/null \
                || die "the installer could not install the bundles in dist/plugins"
            say "the built AU and VST3 are installed into a throwaway HOME: $sandbox_home"
        fi
    else
        say "--no-install: auval, the AU's ranges and the AU half of the host test cannot see a bundle that is not installed"
    fi

    # The Intel build's step below swaps this user's plug-ins and relies on the
    # exit trap to put the shipped ones back. That path only runs on a tree with
    # dist/legacy, so most runs never exercise it — and a restore that stopped
    # working would first be seen by whoever's Ctrl-C or killed job left the Intel
    # AU on their Mac. tools/legacy_swap_test.sh drives the same
    # tools/legacy-swap.sh in a sandbox HOME with the real installer, sends the
    # run TERM and INT, and requires the shipped AU and VST3 back with 143 and 130.
    step "checking a cancelled run puts the shipped plug-ins back"
    swap_status=0
    swap_out="$(bash tools/legacy_swap_test.sh 2>&1)" || swap_status=$?
    if [ "$swap_status" -ne 0 ]; then
        printf '%s\n' "$swap_out"
        die "the Intel build's restore does not survive a cancelled run"
    fi
    printf '%s\n' tools/legacy_swap_test.sh tools/legacy-swap.sh tools/install-plugins.sh >> "$tools_ran"
    say "  $(printf '%s\n' "$swap_out" | tail -1)"
    note "legacy restore  $(printf '%s\n' "$swap_out" | tail -1 | sed 's/^swap  //')"

    step "running auval"
    # The whole branch is tools/auval-step.sh's auval_check: the verdict, the
    # note the record keeps, the sentence a failed run dies with, and the two
    # skips. Tools/auval_step_test.sh calls that function rather than reading this
    # line out of the run, so the case and the step are the same code.
    auval_check "$workdir" "$install"

    # The AU has auval; the VST3 has nothing on macOS that checks it unless
    # Steinberg's validator from the VST3 SDK is around (this Mac has it at
    # ~/bin/valide). It is not part of the OS, so a machine without one still
    # builds — the record says skipped rather than leaving it looking checked.
    step "validating the VST3 with Steinberg's validator"
    vst3_status=0
    vst3_out="$(python3 tools/vst3_validate.py dist/plugins/VoxAtl.vst3 2>&1)" || vst3_status=$?
    if [ "$vst3_status" -eq 0 ]; then
        say "  $vst3_out"
        note "vst3 validator  ${vst3_out#vst3  }"
    elif [ "$vst3_status" -eq 2 ]; then
        say "  skipped: $vst3_out"
        skip_note "vst3 validator" "no Steinberg validator (tools/vst3_validate.py, see README)"
    else
        printf '%s\n' "$vst3_out" | sed 's/^/  /'
        die "Steinberg's validator rejected the VST3"
    fi

    # The image must carry the parameter contract the manifest records, not just
    # whatever the build tree declares: param_ids guards ChainParams.h, this reads
    # the ranges back out of a bundle a host would load.
    #
    # An Audio Unit is reached through the Audio Component registrar, and that
    # answers only inside a login session: on a machine with nobody at the console
    # no third-party AU is visible at all, and installing the bundle there does not
    # help, because the registrar it would have to appear in is the session's. A
    # bundle that was never installed is invisible to it for the same reason. A
    # VST3 is loaded from its own bundle, so a run with no session, or one told to
    # install nothing, reads the ranges from the VST3 and records the AU's as
    # skipped — the trade the host test makes further down. Either way this gate
    # runs: a run that reaches the image has had its shipped ranges compared.

    # The bundles this run can open, named once for every step that asks a host to
    # load one. The AU is named by its installed path: the registrar answers with
    # the installed copy whatever path a caller asks for, and host_test fails when
    # the code it opened is not the file it was given. The installer above has just
    # copied dist/plugins there and diffed the two, so that copy is this tree's
    # build. The VST3 is loaded straight from the build's own bundle.
    host_bundles=("$au_installed" dist/plugins/VoxAtl.vst3)
    if [ "$install" != "here" ] || [ "${VOXATL_HEADLESS:-0}" = "1" ]; then
        host_bundles=(dist/plugins/VoxAtl.vst3)
    fi
    au_not_opened() {
        if [ "${VOXATL_HEADLESS:-0}" = "1" ]; then
            printf '%s' "no login session, so the registrar cannot answer"
        elif [ "$install" = "sandbox" ]; then
            printf '%s' "the bundles went into a throwaway HOME, so the registrar still knows the installed copy (--install-here installs for this Mac)"
        else
            printf '%s' "--no-install leaves the AU unregistered"
        fi
    }

    step "checking the shipped parameters against the recorded ranges"
    host_test="native/build/host_test_artefacts/Release/host_test"
    ranges_dump=/tmp/voxatl-param_ranges.tsv
    ranges_step

    # The DSP core has no JUCE dependency, so it is a plain console app: the
    # README quotes its check count, and a count in prose is exactly what rots —
    # the host test's sat at 49 for a while after it had become 50.
    step "running the DSP chain test"
    chain_test="native/build/chain_test"
    if [ -x "$chain_test" ]; then
        "$chain_test" > /tmp/voxatl-chain_test.log 2>&1 \
            || { tail -20 /tmp/voxatl-chain_test.log; die "the DSP chain test failed (full log: /tmp/voxatl-chain_test.log)"; }
        require_headless_start /tmp/voxatl-chain_test.log "the DSP chain test"
        say "chain test: $(tail -1 /tmp/voxatl-chain_test.log)"   # DSP only: it links no JUCE
        note "chain test      $(tail -1 /tmp/voxatl-chain_test.log)"
    else
        say "chain_test is not built; skipped"
        # The record is what the image carries, and a check that only printed a line
        # here would be missing from it: the first line counts the notes, so this
        # one has to exist for the skip to be named rather than simply absent.
        skip_note "chain test" "chain_test is not built"
    fi

    # chain_test asks whether the chain behaves — bypass, latency, the tuner, the
    # limiter. It does not notice when a change keeps every level and the pitch
    # and reaches them with a different sound, so the factory programs are
    # rendered at every host rate and oversampling factor and held to the PCM
    # fingerprint in Tests/golden_audio.txt. Both binaries are in the build's
    # target list above: a missing one is a broken build, not a reason to skip.
    step "checking the factory programs' sound"
    golden_test=native/build/golden_audio_test
    [ -x "$golden_test" ] \
        || die "golden_audio_test was not built, and the sound regression is part of this gate"
    if ! "$golden_test" > /tmp/voxatl-golden_audio.log 2>&1; then
        # A machine whose architecture has no reference is a different failure
        # from a moved sound, and its log is the list of lines that would record
        # it, so the whole log is shown rather than a sample of it.
        if grep -q 'holds no reference for arch' /tmp/voxatl-golden_audio.log; then
            cat /tmp/voxatl-golden_audio.log
            die "Tests/golden_audio.txt has no line for this machine's architecture, so the sound regression compared nothing (log: /tmp/voxatl-golden_audio.log); record that architecture's lines with --generate only after reviewing the sound"
        fi
        # Every changed case, not the first ten: the log is where a reader sees
        # which programs and rates moved.
        grep FAIL /tmp/voxatl-golden_audio.log
        tail -5 /tmp/voxatl-golden_audio.log
        die "a factory program no longer renders what Tests/golden_audio.txt records (full log: /tmp/voxatl-golden_audio.log); regenerate that file with --generate only after reviewing the change"
    fi
    require_headless_start /tmp/voxatl-golden_audio.log "the golden audio test"
    say "golden audio: $(tail -1 /tmp/voxatl-golden_audio.log)"
    note "golden audio    $(tail -1 /tmp/voxatl-golden_audio.log)"

    # The browser's worklet is a second implementation of the same chain, and this
    # is the only thing that compares the two: the same factory programs, rendered
    # in JavaScriptCore and diffed against the plug-in's samples. jsc is not part
    # of the build, so a machine without it records the browser half as skipped —
    # and only that reason is excused (the script exits 3 for it). A mismatch, a
    # crash, or a comparator that was not built stops the release.
    step "comparing the plug-in chain with the browser chain"
    parity_out=/tmp/voxatl-render-parity
    parity_log=/tmp/voxatl-render_parity.log
    rm -rf "$parity_out"
    parity_status=0
    RENDER_COMPARE="$root/native/build/render_compare" \
        bash native/Tests/render_compare.sh "$parity_out" > "$parity_log" 2>&1 || parity_status=$?
    case "$parity_status" in
        0)
            say "  $(tail -1 "$parity_log")"
            note "web parity      $(tail -1 "$parity_log")" ;;
        3)
            say "  skipped: $(tail -1 "$parity_log")"
            skip_note "web parity" "$(tail -1 "$parity_log")" ;;
        *)
            tail -20 "$parity_log" | sed 's/^/  /'
            die "the plug-in chain and the browser chain no longer render the same samples (full log: $parity_log)" ;;
    esac

    # The callback is the one part of this plug-in that cannot be checked by
    # listening to it: a block that allocates still renders the right samples and
    # only misbehaves on the machines where the malloc finds a lock held. So the
    # test drives processBlock under interposed new/delete, malloc, pthread locks
    # and file calls, and this step makes it part of the gate: a run cannot ship a
    # callback that allocates or locks. It is in the build's target list above, so
    # a missing binary is a broken build rather than a reason to skip.
    step "running the real-time safety test"
    rt_test="native/build/rt_safety_test_artefacts/Release/rt_safety_test"
    [ -x "$rt_test" ] \
        || die "rt_safety_test was not built, and the real-time safety check is part of this gate"
    # The harness proves itself first. Hooks that stopped firing would count
    # nothing and print the same "no allocation" line a clean callback prints,
    # so --selftest calls every hook from inside a callback and fails unless each
    # one records.
    "$rt_test" --selftest > /tmp/voxatl-rt_selftest.log 2>&1 \
        || { tail -20 /tmp/voxatl-rt_selftest.log
             die "the real-time safety harness did not prove its own hooks (full log: /tmp/voxatl-rt_selftest.log)"; }
    # Its exit code is not enough: a harness that printed FAIL and exited 0 would
    # pass it, and so would one whose hooks recorded nothing — the report of that
    # starts with a zero, and zero events is what measuring nothing looks like.
    # One parse, and the count decides.
    rt_hooks="$(sed -n 's/^ok *every hook records inside a callback (\(.*\)).*/\1/p' /tmp/voxatl-rt_selftest.log | head -1)"
    case "$rt_hooks" in
        [1-9]*) ;;
        *) die "rt_safety_test --selftest reported no hook firing inside a callback, so the run below could pass by measuring nothing (full log: /tmp/voxatl-rt_selftest.log)" ;;
    esac
    say "rt safety: every hook records inside a callback (${rt_hooks})"

    "$rt_test" > /tmp/voxatl-rt_safety.log 2>&1 \
        || { tail -20 /tmp/voxatl-rt_safety.log
             die "the callback is not real-time safe: an allocation, lock or file call came from processBlock (full log: /tmp/voxatl-rt_safety.log)"; }
    require_headless_start /tmp/voxatl-rt_safety.log "the real-time safety test"
    # What it found, and how much it ran: the block count is the part that stops a
    # two-block run from reading like a full one in the image's record. A run that
    # passed always prints it, so a missing or zero count is the harness changing
    # under this step — and a record that looks complete and is wrong is worse than
    # a stop.
    rt_blocks="$(sed -n 's/.*the callback ran (\([1-9][0-9]* blocks\)[,)].*/\1/p' /tmp/voxatl-rt_safety.log | head -1)"
    [ -n "$rt_blocks" ] \
        || die "rt_safety_test passed without printing a non-zero block count, so the record would not say how much was checked (full log: /tmp/voxatl-rt_safety.log)"
    # Every verdict the run printed, not two of the three: the sweep line is what
    # says the cross-thread phase arrived rather than passed quietly.
    sed -n 's/^ok  */rt safety: /p' /tmp/voxatl-rt_safety.log
    note "rt safety       hooks proven in --selftest (${rt_hooks}); no allocation, lock or file call from processBlock in ${rt_blocks}"

    # the documentation quotes the same option lists the contract holds, so a
    # rename cannot leave it pointing at a word the plug-in no longer has
    step "checking the README's option table against the contract"
    readme_out="$(python3 native/Tools/readme_options.py native/README.md native/Tests/param_ids.txt 2>&1)" \
        || { printf '%s\n' "$readme_out"; die "the README's option table disagrees with Tests/param_ids.txt"; }
    say "$readme_out"
    note "readme options  $(printf '%s' "$readme_out" | sed 's/^readme   //')"

    # The panel is a rack that folds down to a phone, and a row wider than the
    # panel it sits in pushes the whole document sideways — 288 px of page in a
    # 240 px window. The app serves the panel, so there is no window edge to show
    # it: the last column of controls is simply off screen. Measured in a real
    # layout engine, at each of the widths the panel is built for.
    #
    # The same run also reports a control cut off by a box of its own: one small
    # enough to fit inside the page, wearing `overflow: hidden`, hides half a
    # button without growing anything, at every width.
    step "checking no control is clipped by its own panel"
    layout_status=0
    layout_log=/tmp/voxatl-layout.log
    python3 tools/layout_check.py >"$layout_log" 2>&1 || layout_status=$?
    layout_out="$(cat "$layout_log")"
    if [ "$layout_status" -eq 1 ]; then
        printf '%s\n' "$layout_out"
        die "the panel scrolls sideways or clips a control at one of its widths"
    elif [ "$layout_status" -ne 0 ]; then
        say "layout check skipped: $(printf '%s' "$layout_out" | tail -1)"
        skip_note "layout" "$(printf '%s' "$layout_out" | tail -1 | sed 's/^layout   //')"
    else
        say "$(printf '%s' "$layout_out" | tail -1)"
        require_headless_start "$layout_log" "the panel layout check"
        note "layout         $(printf '%s' "$layout_out" | tail -1 | sed 's/^layout   //')"
    fi

    # A check that passes says nothing about whether it can fail. This plants the
    # fault the panel is capable of — its own STOP button, made wider than the bar
    # that hides its overflow — in a measured copy, and requires the clipping
    # report to name it while the document stays the width of the window.
    step "checking the layout check still catches a control clipped by its panel"
    probe_status=0
    probe_log=/tmp/voxatl-layout-probe.log
    python3 tools/layout_check.py --selftest >"$probe_log" 2>&1 || probe_status=$?
    probe_out="$(cat "$probe_log")"
    if [ "$probe_status" -eq 0 ]; then
        require_headless_start "$probe_log" "the panel layout self-test"
        say "$probe_out"
        note "layout probe    $(printf '%s' "$probe_out" | tail -1 | sed 's/^layout probe    //; s/ \xe2\x80\x94 .*//')"
    elif [ "$probe_status" -eq 2 ]; then
        say "layout probe skipped: $(printf '%s' "$probe_out" | tail -1)"
        skip_note "layout probe" "$(printf '%s' "$probe_out" | tail -1 | sed 's/^layout probe    //')"
    else
        printf '%s\n' "$probe_out"
        die "the layout check no longer catches a control clipped by its panel"
    fi

    # the plugin's own text, not the bundle's: what a host lets you type into a
    # named parameter has to come back as that note or band
    step "checking typed parameter text round-trips"
    preset_test="native/build/preset_test_artefacts/Release/preset_test"
    "$preset_test" > /tmp/voxatl-preset_test.log 2>&1 \
        || { grep FAIL /tmp/voxatl-preset_test.log | head -5; die "typed parameter text no longer round-trips (full log: /tmp/voxatl-preset_test.log)"; }
    require_headless_start /tmp/voxatl-preset_test.log "the typed-text test"
    say "typed text: $(tail -1 /tmp/voxatl-preset_test.log)"
    note "typed text      $(tail -1 /tmp/voxatl-preset_test.log)"

    # The editor itself, audited offscreen: every control inside its parent, no
    # two overlapping, labels that fit and text clear of the section plates; the
    # zoom chips and 1x against the fitted width; the size log, the closing line
    # and the clipboard report, including a log from another build being called
    # out; and the spectrum's simplification priced against the stroke it feeds,
    # with a tone and with seeded white noise. The snapshots go to /tmp — they are
    # for a person to look at, not an artefact of the release.
    step "auditing the editor offscreen"
    editor_snapshot="native/build/editor_snapshot_artefacts/Release/editor_snapshot"
    # A build machine has no window server. VOXATL_HEADLESS=1 makes this step take
    # the path such a machine takes — the audit starts without JUCE's GUI layer and
    # fits the window to a stood-in screen — and then insists the log shows it, so
    # the build-machine path can be exercised on a desk without quietly testing the
    # desk instead. Nothing else in this script reads either variable.
    if [ -x "$editor_snapshot" ]; then
        rm -rf /tmp/voxatl-snapshot
        "$editor_snapshot" /tmp/voxatl-snapshot > /tmp/voxatl-editor_snapshot.log 2>&1 \
            || { grep 'PROBLEM' /tmp/voxatl-editor_snapshot.log | head -10
                 tail -5 /tmp/voxatl-editor_snapshot.log
                 die "the editor audit failed (full log: /tmp/voxatl-editor_snapshot.log)"; }
        say "editor audit: $(tail -1 /tmp/voxatl-editor_snapshot.log)"
        note "editor audit    $(tail -1 /tmp/voxatl-editor_snapshot.log)"
        grep -E '^(spectrum|session|gui): ' /tmp/voxatl-editor_snapshot.log | sed 's/^/  /' || true
        grep -E '^header: (the ink is|VOCAL SUITE is|the .* badge)' /tmp/voxatl-editor_snapshot.log | sed 's/^/  /' || true
        if [ "${VOXATL_HEADLESS:-0}" = "1" ]; then
            grep -q 'no window server' /tmp/voxatl-editor_snapshot.log \
                || die "VOXATL_HEADLESS=1, but the audit still started JUCE's GUI layer: this run did not test a build machine"
            grep -q 'standing in 1440x815' /tmp/voxatl-editor_snapshot.log \
                || die "VOXATL_HEADLESS=1, but the audit fitted itself to a real screen instead of the stand-in"
            say "the audit took the build-machine path: no GUI layer, a stood-in screen"
        fi
    else
        die "editor_snapshot was not built, and the editor audit is part of this gate"
    fi

    step "running the host test"
    host_test_step

    step "saving and restoring state through the wrappers"
    state_step

    # The README says how many checks the panel's own self-test makes. Counting
    # `add(` calls in src/selftest.js says nothing about whether they pass, and the
    # answer only exists in a browser: runDSPChecks renders through the real
    # worklet in an OfflineAudioContext. So run it headlessly and keep the line it
    # prints — that is the figure the counts step holds the README to.
    step "running the panel's self-test in a headless browser"
    selftest_log=/tmp/voxatl-selftest_panel.log
    selftest_err=/tmp/voxatl-selftest_panel.err
    selftest_status=0
    rm -f "$selftest_log"
    python3 tools/selftest_check.py >"$selftest_log" 2>"$selftest_err" || selftest_status=$?
    if [ "$selftest_status" -eq 0 ]; then
        require_headless_start "$selftest_log" "the panel self-test"
        say "panel self-test: $(tail -1 "$selftest_log")"
        note "panel self-test $(tail -1 "$selftest_log")"
    elif [ "$selftest_status" -eq 2 ]; then
        say "panel self-test skipped: $(tail -1 "$selftest_err")"
        skip_note "panel self-test" "$(tail -1 "$selftest_err" | sed 's/^selftest   //')"
        rm -f "$selftest_log"
    else
        tail -20 "$selftest_err" | sed 's/^/  /'
        die "the panel's self-test reported failures"
    fi

    # The same suite again, against the copy inside the app rather than the tree.
    # The bundle is what a browser loads when someone double-clicks the app, and a
    # copy that fell behind the tree would pass the check above while the app shipped
    # last week's DSP — so its figure has to be the tree's, not merely a passing one.
    step "running the packaged panel's self-test from inside the app"
    bundle_log=/tmp/voxatl-selftest_bundle.log
    bundle_err=/tmp/voxatl-selftest_bundle.err
    bundle_status=0
    rm -f "$bundle_log"
    python3 tools/selftest_check.py --app "$app" >"$bundle_log" 2>"$bundle_err" || bundle_status=$?
    if [ "$bundle_status" -eq 0 ]; then
        require_headless_start "$bundle_log" "the packaged panel's self-test"
        say "packaged panel self-test: $(tail -1 "$bundle_log")"
        if [ -f "$selftest_log" ] && [ "$(tail -1 "$bundle_log")" != "$(tail -1 "$selftest_log")" ]; then
            say "  the tree's panel reports $(tail -1 "$selftest_log")"
            die "the packaged panel does not run the tree's self-test"
        fi
        note "panel in the app $(tail -1 "$bundle_log"), served by the app itself"
    elif [ "$bundle_status" -eq 2 ]; then
        say "packaged panel self-test skipped: $(tail -1 "$bundle_err")"
        skip_note "panel in the app" "$(tail -1 "$bundle_err" | sed 's/^selftest   //')"
    else
        tail -20 "$bundle_err" | sed 's/^/  /'
        die "the packaged panel's self-test failed inside the app bundle"
    fi

    # The README quotes what each suite reported, and a count in prose rots: the
    # host test's sat at 49 after it had become 50 and nothing noticed. Held to
    # the logs this run wrote — no test runs twice, and a log reporting failures
    # cannot certify the "0 failures" the README claims. A run that could not
    # write one of them says so rather than passing quietly.
    step "holding the README's test counts to the logs"
    # The READMEs quote the host test and the state round trip as they run over
    # both formats. A run that opened only the VST3 writes those logs too, but its
    # counts cannot certify the two-format figures; the slots are "-" so the gate
    # says "not run for this number" rather than comparing 49 with 101. Missing
    # logs take the same path instead of being held to an earlier run's file.
    logs="/tmp/voxatl-chain_test.log /tmp/voxatl-preset_test.log"
    if [ ${#host_bundles[@]} -eq 2 ] \
        && [ -f /tmp/voxatl-host_test.log ] && [ -f /tmp/voxatl-host_state.log ]; then
        logs="$logs /tmp/voxatl-host_test.log /tmp/voxatl-host_state.log"
    else
        logs="$logs - -"
    fi
    # the self-test slot is always passed, "-" when it did not run, so the
    # positions stay fixed rather than shifting when the state run is missing
    if [ -f "$selftest_log" ]; then logs="$logs $selftest_log"; else logs="$logs -"; fi
    missing=""
    for log in $logs; do
        case "$log" in -) continue ;; esac
        [ -f "$log" ] || missing="$missing $(basename "$log")"
    done
    if [ -n "$missing" ]; then
        say "README test counts: no log from$missing; skipped"
        skip_note "readme counts" "no log from$missing"
    else
        counts_status=0
        counts_out="$(python3 native/Tools/readme_counts.py $logs 2>&1)" \
            || counts_status=$?
        if [ "$counts_status" -ne 0 ]; then
            printf '%s\n' "$counts_out"
            die "the READMEs' test counts disagree with this run's logs"
        fi
        say "$counts_out"
        note "readme counts   $(printf '%s' "$counts_out" | sed 's/^readme   //; s/ \xe2\x80\x94 .*//')"
    fi

    # The facts a "state at HEAD" note is made of: the commit and whether this
    # tree still matches it, the gates each workflow runs, and the figures the
    # READMEs state — as the check above has just held them to this run's logs.
    # Printed here rather than remembered in a note, so the note is regenerated
    # by a run that checked the numbers it quotes; a print that breaks fails the
    # run instead of leaving the note to be guessed.
    state_out="$(bash tools/state_at_head.sh 2>&1)" || {
        printf '%s\n' "$state_out"
        die "tools/state_at_head.sh could not print the state at HEAD"
    }
    printf '%s\n' "$state_out"
    note "state at HEAD   the gate list, the commit and the READMEs' counts, printed by tools/state_at_head.sh"
fi

# ---- the Intel build, loaded before it ships -------------------------------
# Plug-Ins-10.11 is a second product, built by hand into dist/legacy, and its only
# gate has been `lipo -archs` and a read of `minos`: no check ever opened it, so an
# Intel bundle that had gone stale, or one that could not load at all, would sit in
# the image beside a universal build that passes every test. It is loaded here
# instead — installed the way the older Mac installs it, validated by auval, driven
# through host_test, and the shipped bundles put back afterwards whether that passed
# or not. The build machine has to be able to execute it: an x86_64 Mac, or Rosetta.
# Where it cannot, the folder comes back out and the image carries no Plug-Ins-10.11,
# which is honest; where it can and the build fails, this stops rather than ship it.
#
# The restore has to survive being cancelled, not just being failed: this is the
# only step that replaces a user's plug-ins with a build this Mac is not meant to
# ship, and a Ctrl-C, a CI timeout or a killed job between the two installs would
# leave that Intel AU installed in place of the shipped one, with nothing left to
# put it back. So the restore is armed before dist/legacy goes on and is run from
# the exit trap at the top of this script, which INT and TERM also exit through.
# SIGKILL and a runner that ends with the job run no trap at all, so the arm also
# writes a marker beside the two folders, tools/legacy-swap.sh's
# legacy_swap_marker_path; this run reads it before it installs, the shipped
# installer reads it, and whichever comes first puts the shipped pair back and
# clears it.
# Whether this Mac can execute the Intel build at all, which is a question macOS
# may answer with a Rosetta dialog and then wait on: bounded, so a run with nobody
# at the keyboard records a skip here rather than stopping on a prompt, and the
# reason it gives is the one that happened.
# The step itself is tools/legacy-step.sh's — the swap, the bounded scan, the
# bounded host test, the restore, the staging and the skips for a machine or an
# image that cannot carry the pair — because ordering is what makes it safe and
# ordering is what a string pin cannot see. tools/legacy_step_test.sh drives every
# one of those paths with stubs for arch, auval, host_test and the installer.
legacy_stage

# ---- the skip budget ------------------------------------------------------
# The image's first line counts the skips, so a check that stopped running leaves
# that line reading exactly as it always did. tools/clean_install_test.sh holds
# its AU skips to the number the machine explains; this is the same accounting for
# the run that writes the record, with the names compared against the list set
# above: a skip this invocation does not explain is a failure, because one check
# going quiet while another starts is exactly what a total cannot see. The list is
# the whole rule — each name below comes from one site, so a fourth skip can only
# be one this invocation does not explain.
au_unexplained=""
while IFS= read -r au_name; do
    [ -n "$au_name" ] || continue
    case "$au_explained" in
        *"|$au_name|"*) ;;
        *) au_unexplained="${au_unexplained}${au_unexplained:+, }$au_name" ;;
    esac
done <<< "$au_skip_names"
if [ -n "$au_unexplained" ]; then
    die "the run skipped $au_unexplained, which this invocation does not explain (it explains $au_explained_text; skipped: $skip_names): a check that used to run now says skipped"
fi
if [ "$checks" -eq 1 ]; then
    note "skip budget     $au_skipped Audio Unit checks skipped, each one this invocation explains ($au_explained_text)"
fi

# ---- disk image -----------------------------------------------------------
step "building the disk image"
# a stale mount makes hdiutil fail with a permission error rather than say why
if [ -d /Volumes/VoxAtl ]; then
    # bounded, so a wedged detach cannot hold the run open; if the volume is still
    # there afterwards, hdiutil create below is what says so
    detach_image /Volumes/VoxAtl || true
fi
# The image has to say what it met, not just this run's scrollback: the filename
# answers "were the checks run?" before anything is opened, the body says what
# each one found. Only one of the two names ever exists — the previous run's
# pair was removed at the top of this script — so a stale stamp cannot sit
# beside this run's. The body is built after the volume-root check below, which is
# one more note the record has to count.
if [ "$checks" -eq 1 ]; then
    stamp_name=CHECKS.txt
else
    stamp_name=CHECKS-NOT-RUN.txt
fi
if [ "$identity" = "-" ]; then
    signature="ad-hoc: runs on this Mac only"
else
    # the name as given, which is the Authority codesign prints: the verifier
    # matches this line against that string, so a prefix here would never match
    signature="$identity"
fi

# Gatekeeper's switch, asked here because the record is sealed into the app before
# the verifier runs and cannot be written afterwards. With assessments off spctl
# accepts what it never judged, so the state is what a reader needs, in the
# machine's own words: this is the same question, and the same answer, that
# tools/verify-image.sh turns into its skip line.
record_gatekeeper="$(spctl --status 2>&1 || true)"
[ -n "$record_gatekeeper" ] || record_gatekeeper="spctl --status gave no answer"

# Provenance a person can retrieve. The hashes further down say which tools ran and
# which editor sources were folded in, but a hash names no place to look: the commit
# does, and it carries the diff and the message behind these files. A tree outside a
# repository, or one changed since its last commit, says so rather than quoting a
# hash that does not describe what was built — the record's job is to be checkable,
# not to look complete.
#
# The image is built from more than the commit: a tree with uncommitted changes,
# the JUCE checkout actually compiled, and the stage template and icon that were
# copied in. Those are named here too, so two runs that quote the same lines were
# built from the same sources rather than from the same commit and different
# files. The
# toolchain and the flags are named for the same reason: the compiler, the CMake
# that generated the build, the slices' architecture and deployment target, and
# the options this run passed all move the bytes, and the header only says which
# commit and which files they came from.
# A directory and a dirty tree are described the same way, and tools/tree_hash.sh
# holds that rule: one "<hash or link target>  <path>" line per entry, sorted, then
# hashed. It is a file rather than two functions here because
# tools/verify-image.sh reads these hashes back and has to recompute them the same
# way.

record_juce="native/third_party/JUCE is not a git checkout"
if git -C "$root/native/third_party/JUCE" rev-parse --git-dir >/dev/null 2>&1; then
    record_juce="$(git -C "$root/native/third_party/JUCE" rev-parse HEAD)"
    juce_tag_used="$(git -C "$root/native/third_party/JUCE" describe --tags --exact-match 2>/dev/null || true)"
    if [ -n "$juce_tag_used" ]; then
        record_juce="$juce_tag_used at $record_juce"
    fi
fi
record_stage="$(tree_hash "$root/packaging/stage")"
stage_files="$(find "$root/packaging/stage" \( -type f -o -type l \) | wc -l | tr -d ' ')"
record_icon="$(shasum -a 256 "$root/dist/icon/VoxAtl.icns" | cut -d' ' -f1)"

# The toolchain, read from the tools themselves rather than from a constant. A
# Command Line Tools install has no Xcode, and that is worth saying: the clang,
# codesign and auval that produced and checked this image are that install's.
record_developer="$(xcode-select -p 2>/dev/null || true)"
# `|| true` on each probe: a Command Line Tools install has no xcodebuild, and a
# missing tool must be recorded, not turn the assignment into the run's exit.
record_xcode="$(xcodebuild -version 2>/dev/null | paste -sd' ' - || true)"
if [ -n "$record_xcode" ]; then
    record_xcode="$record_xcode ($record_developer)"
else
    record_xcode="no Xcode: $record_developer"
fi
record_clang="$("$record_developer/usr/bin/clang" --version 2>/dev/null | head -1 || true)"
[ -n "$record_clang" ] || record_clang="no clang at $record_developer"
record_cmake="$(command python3 -m cmake --version 2>/dev/null | head -1 | sed 's/^cmake version //' || true)"
[ -n "$record_cmake" ] || record_cmake="no CMake behind python3 -m cmake"
# The flags that are not in the build type, read from the cache this build used.
# An option with spaces is quoted whole, so a reader can copy the line back.
record_flags=""
for option in CMAKE_BUILD_TYPE CMAKE_CXX_FLAGS CMAKE_CXX_FLAGS_RELEASE \
              CMAKE_C_FLAGS_RELEASE CMAKE_OSX_ARCHITECTURES CMAKE_OSX_DEPLOYMENT_TARGET; do
    value="$(grep -m1 "^$option:" "$root/native/build/CMakeCache.txt" 2>/dev/null | cut -d= -f2- || true)"
    [ -n "$value" ] || continue
    case "$value" in *" "*) value="'$value'" ;; esac
    record_flags="${record_flags}${record_flags:+ }$option=$value"
done
[ -n "$record_flags" ] || record_flags="the build was configured outside native/build"
# The fixed rules CMakeLists.txt adds to every compile and archive, named here
# because they are as much part of what produced the bytes as the cache values.
record_flags="$record_flags; -ffile-prefix-map on both roots, ZERO_AR_DATE=1"

# The verifier's root rule and the tree this run stages are one list, and the
# list lives in tools/verify-image.sh: it refuses an entry it does not hold and
# can only refuse what it holds, so a name added here would be an image refused at
# this run's own verification, and a name dropped here would leave an entry the
# verifier still allows and nothing stages. It is asked before the record is
# written, so the answer is one of the checks the image carries rather than a line
# only this terminal saw, and the same function is what tools/root_list_test.sh
# drives on fixture stages. The record is named pending because this is the step
# before write_record: the stage is complete but for the file this run is about to
# write, and asking for it here would name the one entry no stage can hold yet.
step "checking the volume root against the verifier's list"
if ! root_out="$(stage_root_check dist/stage "$stamp_name" tools/verify-image.sh pending)"; then
    printf '%s\n' "$root_out" | sed 's/^/  /'
    die "dist/stage and tools/verify-image.sh's root_expected disagree: a name in one and not the other is an image the verifier refuses, or an entry nothing stages (bash tools/root_list_test.sh says which)"
fi
note "volume root     dist/stage holds exactly what tools/verify-image.sh allows"
# The record's first lines, built here rather than before the volume-root check:
# that check's note is a check like every other, and the count this states has to
# include it.
if [ "$checks" -eq 1 ]; then
    # The first line has to say what this image actually met. A run that installs
    # nothing for this Mac — --no-install, or the sandbox HOME this defaults to —
    # skips auval, the AU's ranges and the AU half of the host test;
    # the record said "skipped" for each of them, but the line a person reads
    # first said "ran", which is the image over-claiming in the one place it is
    # quoted from. Count the notes, and name the ones that say they were skipped —
    # the record below carries each reason. One note is one line is one check: the
    # count needs no parse.
    stamp_total=$(printf '%s' "$record" | grep -c . || true)
    if [ "$skip_count" -gt 0 ]; then
        stamp_note="$skip_count of $stamp_total checks skipped ($skip_names); $stamp_name says what each found"
        stamp_body="checks          ran, on this tree, for this image: $((stamp_total - skip_count)) checks, $skip_count skipped
                  $skip_names
${record}"
    else
        stamp_note="every check ran; $stamp_name says which and what each found"
        stamp_body="checks          ran, on this tree, for this image: ${stamp_total} checks, none skipped
${record}"
    fi
else
    stamp_note="the checks were NOT run; $stamp_name says so"
    stamp_body="checks          NOT RUN: built with --no-checks --allow-unchecked
  the literal guards, the decoder crosscheck, the parameter ranges, the typed-text
  test, the panel layout check, the DSP chain test, the real-time safety test, the
  README's test counts, auval and the host test were all skipped. Nothing in this
  image is known to be what it claims to be; rebuild without those flags before
  trusting it."
fi
write_record
cp "$record_file" "dist/stage/$stamp_name"

# The same record inside the app, so it is readable without the image: the panel
# folder is served by the launcher, so an About page there is one fetch away, and
# --record reads the file directly. Writing it changes the app's seal, so the app
# is signed again and the new signature is verified rather than assumed.
step "writing the build record into the app"
app_panel="$app/Contents/Resources/app"
[ -f "$app_panel/about.html" ] || die "$app_panel/about.html is missing: the About page did not reach the app"
cp "$record_file" "$app_panel/BUILD-RECORD.txt"
sign "$app"
watch_slow "$slow_after" "codesign --verify $app" \
    codesign --verify --deep --strict --verbose=1 "$app" \
    || die "the app does not verify after its build record was written"
say "the app now carries BUILD-RECORD.txt (About page: about.html)"

discard_image
watch_slow_quiet "$slow_after" "hdiutil create $dmg" \
    hdiutil create -volname VoxAtl -srcfolder dist/stage -ov -format UDZO "$dmg"

if [ "$identity" != "-" ]; then
    sign "$dmg"
fi

# ---- notarisation ---------------------------------------------------------
if [ "$notarise" -eq 1 ]; then
    step "submitting for notarisation (this waits for Apple)"
    kept="${VOXATL_LOG_DIR:-$root/dist/logs}"
    submit_out="$kept/notarisation-submit.txt"
    mkdir -p "$kept"
    # Apple's answer is a status; the reason is a log behind the id it prints.
    # Both are kept, because this run is about to die and the first attempt is
    # the one somebody will want to read. Two bounds, because they answer two
    # questions: notarytool is given a --timeout so a submission that stalls is
    # answered by the service that is processing it, and the ceiling here is the
    # backstop for a client that never answers at all — that one has not been
    # made, and saying so in half an hour beats a job timeout with nothing said.
    submit_rc=0
    run_within_ceiling "$notary_ceiling" "$submit_out" \
        xcrun notarytool submit "$dmg" "${notary_auth[@]}" --wait \
        --timeout "$notary_timeout" || submit_rc=$?
    cat "$submit_out"
    submit_id="$(sed -n 's/^ *id: *//p' "$submit_out" | head -1)"
    if [ "$submit_rc" -eq 2 ]; then
        die "Apple's notary service did not answer within ${notary_ceiling}s (submission ${submit_id:-not printed}): the submit's words are in $submit_out"
    fi
    # A submission that reached Apple's timeout exists: it has an id, and its
    # status is unanswered rather than refused. The image is not notarised, so it
    # stops carrying the name a release is published under — a later step, an
    # upload or a person looking for dist/VoxAtl.dmg must not find one nobody
    # signed for — and the id is printed, since asking Apple about it is the way
    # to find out what became of it.
    # The status is RUN_STATUS, not the call's: run_within_ceiling answers 0 for a
    # command that answered however it answered, and 2 only at the ceiling, which
    # has already stopped the run above.
    if grep -qiE 'timed out|timeout' "$submit_out"; then
        mv "$dmg" "$dmg.timed-out"
        die "Apple's notary service did not finish within ${notary_timeout}s (submission ${submit_id:-not printed}): $dmg is now $dmg.timed-out, out of the name a release is published under, and an image nobody notarised must not ship as one — the submit's words are in $submit_out"
    fi
    if [ "$RUN_STATUS" -ne 0 ]; then
        [ -n "$submit_id" ] \
            || die "Apple did not accept the image, and the submit printed no submission id to ask for its log: $submit_out"
        notary_log="$kept/notarytool-log.json"
        if ! xcrun notarytool log "$submit_id" "$notary_log" "${notary_auth[@]}" \
                > "$kept/notarytool-log.txt" 2>&1; then
            die "Apple rejected the image (submission $submit_id) and its log could not be fetched — notarytool's words are in $kept/notarytool-log.txt, the submit's in $submit_out"
        fi
        die "Apple rejected the image (submission $submit_id): Apple's log is $notary_log"
    fi

    step "stapling the ticket to the image"
    watch_slow "$slow_after" "xcrun stapler staple" xcrun stapler staple "$dmg"
    watch_slow "$slow_after" "xcrun stapler validate" xcrun stapler validate "$dmg"
    spctl --assess --type open --context context:primary-signature --verbose "$dmg" \
        || die "Gatekeeper still rejects the image after stapling"
    say "the image is notarised and the ticket is stapled"
else
    say ""
    say "not notarised: signed '$identity'. A Developer ID and credentials turn the"
    say "notarisation step on — see READ ME FIRST for what a plain user then sees."
fi

# ---- the image against the record it carries ------------------------------
# Everything so far wrote the image and its record from the same run, so only a
# reader that opens the finished file can catch a record that does not describe
# what is inside it. It runs before the plug-ins reach a host: an image that fails
# here is never installed. An unchecked image is skipped, not excused: its record
# deliberately says nothing to check against.
if [ "$checks" -eq 1 ]; then
    step "verifying the image against its record"
    # Not --release: a --notarise run has already refused an ad-hoc identity,
    # stapled the ticket and had Gatekeeper assess the file, and this verifier
    # refuses a Developer ID record whose image carries no ticket, so the flag
    # could not refuse anything here that these lines have not. It is for judging
    # a downloaded image before it ships.
    bash tools/verify-image.sh "$dmg" || die "$dmg does not match the record it carries (the FAIL lines above say where)"
else
    step "not verifying the image against its record"
    say "--no-checks wrote a record with nothing to verify; $dmg is unverified."
fi

# ---- this user's plug-in folders ------------------------------------------
# Last, so only a package that passed every check reaches a host. The old bundle
# is removed rather than copied over: a DAW caches the bundle it validated, and
# files left behind by a previous build can keep it loading a mixture of the two.
if [ "$install" = "none" ]; then
    step "leaving this Mac's plug-ins alone"
    say "--no-install: the bundles in dist/ are ready; nothing was copied anywhere."
    step "done"
    publish_hash
    exit 0
fi
if [ "$install" = "here" ]; then
    install_home="${HOME:-}"
    step "installing the plug-ins for this Mac"
else
    install_home="$sandbox_home"
    step "installing the plug-ins into a throwaway HOME"
fi
[ -n "$install_home" ] || die "there is no HOME to install into"
installer="dist/stage/Install Plug-Ins.command"
[ -x "$installer" ] || die "the image carries no Install Plug-Ins.command"
# The image's own installer, with the bundles that just passed every check: one
# implementation, so what this run gets is what a user dragging the app across
# folders gets, including the quarantine clear. Only --install-here refreshes this
# Mac's Audio Unit list, because only then is that list about the bundles just
# installed.
#
# The installer's own scan is stood down here too. Its auval has a ceiling of its
# own, but sized for the person watching it rather than for a job, and on a cold
# list it can still hold a run past the job's timeout with nothing to read. This call copies the same bytes into the same
# folders that the bounded step above has already scanned in this run, so the
# second scan would buy no verdict and cost the ceiling. The install here, the
# 10.11 restore and this call are the three places the run asks for the skip; a
# person running Install Plug-Ins.command still gets that scan.
VOXATL_SKIP_AUVAL=1 HOME="$install_home" VOXATL_INSTALL_SANDBOX="$sandbox_install" \
    "$installer" dist/plugins </dev/null \
    || die "the installer could not install the bundles in dist/plugins"
authority="$(codesign -dv "$install_home/Library/Audio/Plug-Ins/Components/VoxAtl.component" 2>&1 \
    | sed -n 's/^Authority=//p' | head -1)"
say "authority: ${authority:-(ad-hoc signature)}"

# The app is replaced by the one in this image too, in Applications for
# --install-here and in the throwaway HOME otherwise. Left alone it keeps serving
# the panel it was built with, next to plug-ins from a later build: the panel's own
# notice ("these plug-ins are not the ones this build was made with") then fires
# against the app rather than against the plug-ins, which is the one way that
# notice misleads. A running copy is not stopped — it keeps its old files until it
# is quit and opened again.
if [ "$install" = "here" ]; then
    target="/Applications/VoxAtl.app"
else
    # the same copy, the same comparison, into the throwaway HOME
    target="$install_home/Applications/VoxAtl.app"
fi
if mkdir -p "$(dirname "$target")" 2>/dev/null && [ -w "$(dirname "$target")" ] \
    && { [ ! -e "$target" ] || [ -w "$target" ]; }; then
    step "replacing $target with this image's app"
    rm -rf "$target" || die "could not remove the old $target"
    watch_slow "$slow_after" "copying the app to $target" \
        ditto dist/stage/VoxAtl.app "$target" || die "could not copy the app to $target"
    diff -r dist/stage/VoxAtl.app "$target" >/dev/null \
        || die "the app installed at $target is not the one in this image"
    watch_slow "$slow_after" "codesign --verify $target" \
        codesign --verify --deep --strict "$target" \
        || die "the app at $target does not verify after installation"
    if [ "$install" = "here" ]; then
        say "installed $target (quit and reopen it to pick up this build)"
    else
        say "installed $target"
    fi
else
    step "$(dirname "$target") is not writable for this user"
    say "the app was not copied; drag dist/stage/VoxAtl.app there yourself"
fi

step "done"
publish_hash
# The one line a successful run ends on: until it is here, the cleanup keeps the
# logs, so a failure between any two steps above still leaves them to read.
build_ok=1
