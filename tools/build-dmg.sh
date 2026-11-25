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
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

# What this run was asked to do. The arguments select checks and an identity, so
# the record names them with everything else that could have produced the image.
run_arguments="${*:-none}"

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
    printf '\n== %s\n' "$*"
}
say()  { printf '%s\n' "$*"; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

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

if [ "$notarise" -eq 1 ]; then
    [ "$identity" != "-" ] || die "--notarise needs a Developer ID Application certificate: pass --identity \"Developer ID Application: …\" or set SIGN_IDENTITY. An ad-hoc signature cannot be notarised."
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        notary_auth=(--keychain-profile "$NOTARY_PROFILE")
    elif [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ] && [ -n "${APPLE_APP_PASSWORD:-}" ]; then
        notary_auth=(--apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD")
    else
        die "--notarise needs credentials: NOTARY_PROFILE, or APPLE_ID + APPLE_TEAM_ID + APPLE_APP_PASSWORD"
    fi
    command -v xcrun >/dev/null || die "xcrun is needed for notarytool"
fi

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
# neither — the installer it ships runs plain auval — so these bound every wait this
# run makes, and the verdict, its diagnosis and the sentence the run dies with are
# the step's own, so tools/auval_step_test.sh can drive them with a stub auval and
# no build
. "$root/tools/auval-ceiling.sh"
. "$root/tools/auval-step.sh"
printf '%s\n' tools/auval-ceiling.sh tools/auval-step.sh >> "$tools_ran"
# the supervisor for the waits that must not be stopped: copies and Apple's own
# tools, where finishing late is recoverable and half a copy is not
. "$root/tools/slow-watch.sh"
printf '%s\n' tools/slow-watch.sh >> "$tools_ran"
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
# ---- what a failed run leaves behind --------------------------------------
# Every message this run dies with names a log: some in this work directory,
# which the trap below deletes with the record and the tool list, some at
# /tmp/voxatl-*.log, which a hosted runner throws away with the machine. A
# failure nobody can read is a failure nobody can act on, so anything but a
# clean finish copies them out first — to dist/logs unless VOXATL_LOG_DIR names
# another place — and .github/workflows/clean-package.yml uploads that
# directory when the job fails. A green run keeps nothing: its logs are in the
# job log, and a local build does not grow a directory nobody asked for.
build_ok=0
started="$workdir/started"
: > "$started"
keep_logs() {
    local kept="${VOXATL_LOG_DIR:-$root/dist/logs}" log copied=0
    for log in "$workdir"/*.log /tmp/voxatl-*.log; do
        [ -f "$log" ] || continue
        # Only this run's: a /tmp log older than the stamp belongs to a build
        # whose failure has already been read, and uploading it says nothing
        # true about this one.
        [ "$log" -nt "$started" ] || continue
        # The directory is made only once there is something in it, so a run
        # that died before it wrote a log leaves no empty one behind — and it is
        # emptied first, so what a reader is handed is this run's logs rather
        # than one from a failure that was already diagnosed.
        if [ "$copied" -eq 0 ]; then
            rm -rf "$kept"
            mkdir -p "$kept" || return 0
            copied=1
        fi
        cp "$log" "$kept/" 2>/dev/null || true
    done
    if [ "$copied" -eq 1 ]; then
        printf 'logs kept in %s\n' "$kept"
    fi
    return 0
}
run_cleanup() { # the exit trap: a failed run's logs, then the work directory
    [ "$build_ok" -eq 1 ] || keep_logs
    rm -rf "$workdir"
}
legacy_swap_traps 'run_cleanup'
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
    host_test preset_test chain_test editor_snapshot rt_safety_test \
    golden_audio_test render_compare -j "$jobs"

# the minimum the bundles must report, kept here so the check above is a check
# and not a restatement of whatever the compiler happened to emit
plugs_min="12.0"
au="native/build/VoxAtl_artefacts/Release/AU/VoxAtl.component"
vst="native/build/VoxAtl_artefacts/Release/VST3/VoxAtl.vst3"
for bundle in "$au" "$vst"; do
    [ -d "$bundle" ] || die "the build produced no $bundle"
done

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
# open is taken back out. The installer will copy Plug-Ins-10.11 onto the Mac that
# needs it, so the folder has to be one a gate opened, not one that exists.
if [ -f dist/legacy/VoxAtl.component/Contents/MacOS/VoxAtl ]; then
    # What the record claims is what build-legacy.sh read out of these bundles:
    # a number kept here could outlive the build it describes.
    legacy_min="$(sed -n 's/^deployment  *//p' dist/legacy/BUILD.txt 2>/dev/null || true)"
    legacy_archs="$(sed -n 's/^arches  *//p' dist/legacy/BUILD.txt 2>/dev/null || true)"
    legacy_version="$(sed -n 's/^version  *//p' dist/legacy/BUILD.txt 2>/dev/null || true)"
    legacy_built="$(sed -n 's/^built  *//p' dist/legacy/BUILD.txt 2>/dev/null || true)"
    # The floor and the architecture are what the bundles answer for themselves;
    # the version and the date are what ties this pair to the build it came from.
    # Without them the record would describe a pair that could be any age, and an
    # Intel build from a year ago would sit beside this run's universal one with
    # nothing saying so.
    [ -n "$legacy_min" ] && [ -n "$legacy_archs" ] \
        && [ -n "$legacy_version" ] && [ -n "$legacy_built" ] \
        || die "dist/legacy carries no BUILD.txt saying what it was built for, with which version or when, so the record cannot claim anything about it: rebuild it with bash tools/build-legacy.sh"
    mkdir -p dist/stage/Plug-Ins-10.11
    watch_slow "$slow_after" "staging the 10.11 AU" \
        ditto dist/legacy/VoxAtl.component dist/stage/Plug-Ins-10.11/VoxAtl.component
    watch_slow "$slow_after" "staging the 10.11 VST3" \
        ditto dist/legacy/VoxAtl.vst3 dist/stage/Plug-Ins-10.11/VoxAtl.vst3
    # The panel's notice compares an installed bundle against the editor hash this
    # app carries, and a Mac on 10.11 through 11 is now the one that installs this
    # pair: an Intel build from older editor sources would show "not the ones this
    # build was made with" on every one of them, for plug-ins that are the image's
    # own. The same bytes test the app's stamp makes for the shipped pair is made
    # here, so a stale dist/legacy stops the run instead of the panel.
    for legacy_bundle in dist/stage/Plug-Ins-10.11/*; do
        [ -d "$legacy_bundle" ] || continue
        carried=0
        for file in "$legacy_bundle/Contents/MacOS"/*; do
            if [ -f "$file" ] && grep -qF -- "$editor_sha" "$file"; then
                carried=1
            fi
        done
        [ "$carried" = "1" ] \
            || die "$(basename "$legacy_bundle") does not carry the editor hash this app carries, so the panel would report the 10.11 Mac's own plug-ins as another build's: rebuild it with bash tools/build-legacy.sh"
    done
fi
# The double-clickable installer in the image is this repository's installer,
# byte for byte. It is also what the packaging run executes below, so the route a
# user takes is the one that runs on every build and cannot drift from it.
cp tools/install-plugins.sh "dist/stage/Install Plug-Ins.command"
chmod +x "dist/stage/Install Plug-Ins.command"
diff tools/install-plugins.sh "dist/stage/Install Plug-Ins.command" >/dev/null \
    || die "the image's installer is not tools/install-plugins.sh"
# The ceiling is the run's own (sourced at the top) and is not shipped: the image
# carries this one script, and the installer's check reports a plain wait. A tree
# staged before that was so may still hold the copy this run used to make beside
# the installer, and the stage is not wiped wholesale — remove it, or the image
# keeps a file nothing reads.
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
            VOXATL_SKIP_AUVAL=1 "$register_now" dist/plugins </dev/null \
                || die "the installer could not install the bundles in dist/plugins"
            say "the built AU and VST3 are installed for this user"
        else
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
    if [ "$install" != "here" ]; then
        say "auval skipped: it validates the Audio Unit installed for this Mac, and this run installed none"
        au_skip "auval" "no Audio Unit was installed for this Mac (--install-here installs one)"
    elif command -v auval >/dev/null; then
        # Bounded, and fatal when it runs out. Unlike the installer, which has the
        # copied bytes and the signature to stand on, this step is the only place
        # the run asks whether macOS can load the AU: a scan that never answers is
        # a check that did not run, and with --install-here the skip budget fails
        # the run over one anyway. Saying so in seconds beats holding the run.
        if auval_step "$workdir/auval.log"; then
            note "auval           AU VALIDATION SUCCEEDED"
        else
            die "$AUVAL_STEP_PROBLEM"
        fi
    else
        say "auval is not installed; skipped"
        au_skip "auval" "auval is not installed"
    fi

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
    # The whole dump, not a window: a refused run prints its refusals before a
    # single row, so on failure this file is only those lines — and the one naming
    # the bundle is what tells an unreadable bundle from one built elsewhere.
    run_within_ceiling "$host_ceiling" "$ranges_dump" \
        "$host_test" --ranges "${host_bundles[@]}" \
        || die "host_test was still running after ${host_ceiling}s, so the range dump was stopped: ${host_test} --ranges (full log: $ranges_dump)"
    [ "$RUN_STATUS" -eq 0 ] \
        || { cat "$ranges_dump"
             die "host_test refused the bundles: their ranges cannot be read, or they were not built from these sources (full log: $ranges_dump)"; }
    # the bundles themselves are passed too: a dist/plugins left over from an
    # earlier build cannot certify the ranges of a tree that has since moved
    ranges_out="$(python3 native/Tools/param_ranges.py native/Tests/param_ids.txt "$ranges_dump" \
        dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3)" \
        || die "the plug-ins in dist/ disagree with Tests/param_ids.txt, or were not built from this tree"
    printf '%s\n' "$ranges_out"
    note "parameter ranges $(printf '%s' "$ranges_out" | sed 's/^ranges //' | paste -sd'; ' -)"
    if [ ${#host_bundles[@]} -eq 1 ]; then
        say "  the AU's ranges were not read: $(au_not_opened)"
        au_skip "AU ranges" "$(au_not_opened)"
    fi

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
        grep FAIL /tmp/voxatl-golden_audio.log | head -10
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
    # An Audio Unit is reached through the Audio Component registrar, which answers
    # only inside a login session and only for an id some installed copy registered.
    # A VST3 is loaded from its own bundle and needs neither — see host_bundles.
    if [ -x "$host_test" ]; then
        run_within_ceiling "$host_ceiling" /tmp/voxatl-host_test.log \
            "$host_test" "${host_bundles[@]}" \
            || die "the host test was still running after ${host_ceiling}s, so it was stopped: ${host_test} (log: /tmp/voxatl-host_test.log)"
        [ "$RUN_STATUS" -eq 0 ] \
            || { tail -20 /tmp/voxatl-host_test.log; die "the host test failed (full log: /tmp/voxatl-host_test.log)"; }
        require_headless_start /tmp/voxatl-host_test.log "the host test"
        say "host test: $(tail -1 /tmp/voxatl-host_test.log)"
        note "host test       $(tail -1 /tmp/voxatl-host_test.log)"
        if [ ${#host_bundles[@]} -eq 1 ]; then
            say "  the AU was not opened: $(au_not_opened)"
            au_skip "AU host test" "$(au_not_opened)"
        fi
    else
        say "host_test is not built; skipped"
        skip_note "host test" "host_test is not built"
        # The counts step below holds the README to the logs this run wrote, and a
        # log left by an earlier run would certify a figure this one never measured.
        rm -f /tmp/voxatl-host_test.log
    fi

    # What a session saves and reloads is not the panel's preset JSON: it is what
    # the wrapper hands out of getStateInformation and puts back through
    # setStateInformation. Nothing else in this build calls either one, so a
    # restore that dropped a parameter, or a non-parameter field that never came
    # back, could ship with every other gate green.
    step "saving and restoring state through the wrappers"
    if [ -x "$host_test" ]; then
        run_within_ceiling "$host_ceiling" /tmp/voxatl-host_state.log \
            "$host_test" --state "${host_bundles[@]}" \
            || die "the state round trip was still running after ${host_ceiling}s, so it was stopped: ${host_test} --state (log: /tmp/voxatl-host_state.log)"
        [ "$RUN_STATUS" -eq 0 ] \
            || { tail -20 /tmp/voxatl-host_state.log; die "the state round trip failed (full log: /tmp/voxatl-host_state.log)"; }
        require_headless_start /tmp/voxatl-host_state.log "the state round trip"
        say "state round trip: $(tail -1 /tmp/voxatl-host_state.log)"
        note "state round trip $(tail -1 /tmp/voxatl-host_state.log)"
    else
        say "host_test is not built; the state round trip is skipped"
        skip_note "state round trip" "host_test is not built"
        rm -f /tmp/voxatl-host_state.log
    fi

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
# Whether this Mac can execute the Intel build at all, which is a question macOS
# may answer with a Rosetta dialog and then wait on: bounded, so a run with nobody
# at the keyboard records a skip here rather than stopping on a prompt, and the
# reason it gives is the one that happened.
intel_probe=""
intel_runs() {
    local rc=0
    run_within_ceiling 30 "$workdir/intel-probe.log" arch -x86_64 /usr/bin/true || rc=$?
    if [ "$rc" -eq 2 ]; then
        intel_probe="did not answer whether it can run the Intel build in 30s (arch -x86_64 /usr/bin/true, which waits on a Rosetta prompt)"
        return 1
    elif [ "$RUN_STATUS" -ne 0 ]; then
        intel_probe="cannot execute the x86_64 build and has no Rosetta"
        return 1
    fi
    return 0
}

step "loading the Intel 10.11 build before it rides in the image"
legacy_au=dist/legacy/VoxAtl.component/Contents/MacOS/VoxAtl
legacy_vst=dist/legacy/VoxAtl.vst3
host_test="${host_test:-native/build/host_test_artefacts/Release/host_test}"
if [ -f "$legacy_au" ] && [ -d dist/stage/Plug-Ins-10.11 ]; then
    # `arch -x86_64` is this native arch on an Intel Mac and Rosetta on Apple
    # Silicon, so one form runs the Intel build wherever it can run at all.
    if [ "$checks" -eq 0 ] || [ "$install" != "here" ] || [ ! -x "$host_test" ] \
        || ! command -v auval >/dev/null; then
        rm -rf dist/stage/Plug-Ins-10.11
        say "this run cannot load an installed Audio Unit, so Plug-Ins-10.11 is not staged"
        skip_note "10.11 build" "this run could not load an installed Audio Unit"
    elif ! intel_runs; then
        rm -rf dist/stage/Plug-Ins-10.11
        say "this $(uname -m) Mac $intel_probe: Plug-Ins-10.11 is not staged"
        skip_note "10.11 build" "$intel_probe"
    else
        legacy_installer="dist/stage/Install Plug-Ins.command"
        # armed before the Intel build goes on: from here until the restore below,
        # any way this run stops leaves it to the exit trap
        legacy_swap_arm "$legacy_installer" dist/plugins
        legacy_status=0
        legacy_why=""
        # One scan, as on an --install-here run: the installer's own is a native
        # one, and the copy it has just installed is Intel, so on Apple Silicon it
        # would spend its ceiling answering about the wrong architecture before the
        # scan below asks in the only way that can be answered. The registrar
        # restart that scan needs still happens.
        VOXATL_SKIP_AUVAL=1 "$legacy_installer" dist/legacy </dev/null \
            >/tmp/voxatl-legacy-install.log 2>&1 || legacy_status=$?
        if [ "$legacy_status" -eq 0 ]; then
            # Bounded like the run's own auval, and for the same reason: this is a
            # scan of an Audio Unit too, of the Intel copy the installer has just
            # swapped in, so a cold list can hold it just as long while this Mac's
            # plug-ins are the 10.11 ones and the exit trap owes them back.
            legacy_auval_rc=0
            run_within_ceiling "$AUVAL_CEILING" "$workdir/legacy-auval.log" \
                arch -x86_64 auval -v aufx Vx01 VxAt || legacy_auval_rc=$?
            if [ "$legacy_auval_rc" -eq 2 ]; then
                legacy_status=1
                legacy_why="auval on the 10.11 build was still running after ${AUVAL_CEILING}s (arch -x86_64 auval -v aufx Vx01 VxAt, on the Intel copy the registrar had just been told about), so it was stopped"
                say "auval on the 10.11 build: still running after ${AUVAL_CEILING}s, stopped"
            elif grep -q "AU VALIDATION SUCCEEDED" "$workdir/legacy-auval.log"; then
                say "auval on the 10.11 build: AU VALIDATION SUCCEEDED"
            else
                legacy_status=1
                tail -15 "$workdir/legacy-auval.log"
            fi
        fi
        if [ "$legacy_status" -eq 0 ]; then
            # the installed path, because that is the copy the registrar loads; the
            # installer has just diffed it against dist/legacy and would have failed
            legacy_host_rc=0
            run_within_ceiling "$host_ceiling" /tmp/voxatl-legacy-host_test.log \
                arch -x86_64 "$host_test" "$au_installed" "$legacy_vst" || legacy_host_rc=$?
            if [ "$legacy_host_rc" -eq 2 ]; then
                legacy_status=1
                legacy_why="the host test on the 10.11 build was still running after ${host_ceiling}s (arch -x86_64 host_test on the installed Intel copy), so it was stopped"
            else
                legacy_status=$RUN_STATUS
            fi
            tail -1 /tmp/voxatl-legacy-host_test.log
        fi

        # the shipped bundles go back on, whatever the Intel build did
        legacy_swap_restore \
            || die "the 10.11 build was loaded but the shipped plug-ins could not be put back"

        if [ "$legacy_status" -ne 0 ]; then
            die "${legacy_why:+$legacy_why: }the 10.11 build did not load, so it is not staged and no image was written: rebuild it with bash tools/build-legacy.sh, or delete dist/legacy (logs: /tmp/voxatl-legacy-host_test.log, /tmp/voxatl-legacy-install.log)"
        fi
        # after the restore, so a headless mismatch cannot leave the Intel AU on
        # this Mac while it reports why it stopped
        require_headless_start /tmp/voxatl-legacy-host_test.log "the 10.11 build"
        say "the 10.11 build loaded: $(tail -1 /tmp/voxatl-legacy-host_test.log)"
        say "  staged Plug-Ins-10.11 ($legacy_archs, macOS $legacy_min+, version $legacy_version, built $legacy_built)"
        note "10.11 build     auval and host_test loaded the installed copy of dist/legacy: $(tail -1 /tmp/voxatl-legacy-host_test.log)"
        # A claim, not a result: verify-image.sh reads it back out of the folder's
        # Mach-O headers, which is the only place its floor is checked.
        note "plug-ins 10.11 macOS $legacy_min+, $legacy_archs, both bundles"
        note "plug-ins 10.11 built  $legacy_built, version $legacy_version"
    fi
else
    # Nothing to load: record that as a skip, or the summary below claims
    # "none skipped" and reads as a payload that was staged and passed.
    legacy_why="no Intel build staged from dist/legacy"
    say "no Plug-Ins-10.11: $legacy_why"
    skip_note "10.11 build" "$legacy_why, so the image carries no Plug-Ins-10.11"
fi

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
    watch_slow_quiet "$slow_after" "hdiutil detach the stale mount" \
        hdiutil detach /Volumes/VoxAtl -force || true
fi
# The image has to say what it met, not just this run's scrollback: the filename
# answers "were the checks run?" before anything is opened, the body says what
# each one found. Only one of the two names ever exists — the previous run's
# pair was removed at the top of this script — so a stale stamp cannot sit
# beside this run's.
if [ "$checks" -eq 1 ]; then
    stamp_name=CHECKS.txt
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
    stamp_name=CHECKS-NOT-RUN.txt
    stamp_note="the checks were NOT run; $stamp_name says so"
    stamp_body="checks          NOT RUN: built with --no-checks --allow-unchecked
  the literal guards, the decoder crosscheck, the parameter ranges, the typed-text
  test, the panel layout check, the DSP chain test, the real-time safety test, the
  README's test counts, auval and the host test were all skipped. Nothing in this
  image is known to be what it claims to be; rebuild without those flags before
  trusting it."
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
{
    printf 'VoxAtl — build record\n\n'
    printf 'built           %s\n' "$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
    printf 'version         %s\n' "$tree_version"
    printf 'signature       %s\n' "$signature"
    printf 'gatekeeper      %s\n' "$record_gatekeeper"
    printf 'builder         tools/build-dmg.sh %s\n' "$(fingerprint tools/build-dmg.sh)"
    printf '%s\n' "$record_state"
    printf 'juce            %s\n' "$record_juce"
    printf 'stage           packaging/stage sha256 %s (%s entries)\n' "$record_stage" "$stage_files"
    printf 'icon            dist/icon/VoxAtl.icns sha256 %s\n' "$record_icon"
    printf 'xcode           %s\n' "$record_xcode"
    printf 'clang           %s\n' "$record_clang"
    printf 'cmake           %s\n' "$record_cmake"
    printf 'archs           %s\n' "$archs"
    printf 'deployment      macOS %s\n' "$minos"
    printf 'flags           %s\n' "$record_flags"
    printf 'arguments       %s\n' "$run_arguments"
    printf 'python          %s\n' "$(command python3 --version 2>&1)"
    printf 'system          macOS %s (%s) — codesign, auval, iconutil and lipo are this build of it\n' \
        "$(sw_vers -productVersion)" "$(sw_vers -buildVersion)"
    printf '%s\n' "$stamp_body"
    if [ -s "$tools_ran" ]; then
        printf '\ntools           every script this build ran, by content hash\n'
        while IFS= read -r tool; do
            [ -n "$tool" ] || continue
            printf '  %-36s %s\n' "$tool" "$(fingerprint "$tool")"
        done < <(sort -u "$tools_ran")
    fi
} > "$record_file"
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
    xcrun notarytool submit "$dmg" "${notary_auth[@]}" --wait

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
# Mac's Audio Unit list and validates it, because only then is that list about the
# bundles just installed.
HOME="$install_home" VOXATL_INSTALL_SANDBOX="$sandbox_install" \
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
