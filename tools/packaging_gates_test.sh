#!/bin/bash
# Prove the verifier decides what it says it decides, on fixture images and a
# machine with no certificate.
#
#   bash tools/packaging_gates_test.sh              # both phases
#   bash tools/packaging_gates_test.sh --phase run   # the script cases only
#   bash tools/packaging_gates_test.sh --phase images
#   bash tools/packaging_gates_test.sh --budgets   # what each phase warns past
#
# The two phases exist so a workflow can give each its own step and minutes: the
# mounted image cases are most of the wall clock, the run cases take seconds, and
# the summary prints which phase took how long against a budget it warns past
# rather than fails on. The budgets are 1200s for images, 300s for run and 1500s
# for both, each overridable by its own VOXATL_GATES_*_BUDGET: they sit well under
# the 30m and 10m the two phases are given by the steps that run them, so a slow
# runner reads as SLOW and names its half instead of dying at the step's kill.
# The numbers live in phase_budget, which the note prints and --budgets answers,
# and tools/gate_wiring_test.sh holds each one under every step that runs that
# phase — asking rather than reading the number out of this file's text.
#
# Each image case gets its own copy of a small disk image built from the real bundles
# this tree produced, and a record in the shape the verifier reads, with stubs for
# codesign, spctl and xcrun first on PATH. The stubs answer the questions the
# verifier asks — codesign --verify, codesign -dv (the TeamIdentifier and the leaf
# Authority), spctl --status, spctl --assess and xcrun stapler validate — from the
# case's environment, so every branch can be reached deliberately.
#
# What that proves is the script's own reasoning: which team it compares, what it
# does with an image that reports no TeamIdentifier, that Gatekeeper's switch
# changes a verdict into a skip, that a rejection is a failure with its source
# quoted, that a bundle or bundle-named file the checks never saw is caught, that a
# payload whose bundles are gone fails instead of passing as one that carries
# nothing extra, that the 10.11 payload is optional only when its line is absent
# too, that each plist is held to the version and floor the record states and that a
# record stating no version fails once rather than passing as a field nothing
# reads, and that a machine with no checkout may skip the stage hash and the tool
# fingerprints and nothing else. A checkout that has lost tools/tree_hash.sh is
# still a checkout: its budget stays zero, so the stage gate fails the run instead
# of passing as a skip. An image built with --no-checks is said once and stops,
# and so is one carrying no record at all: neither is a volume of fields to fail
# one by one.
#
# Two facts belong to the packaging run rather than to the verifier: that
# build-dmg.sh asks dist/plugins the payload rule, and that it calls
# discard_image at all. The rules' decisions are tools/bundle_rule_test.sh's and
# the checksum's behaviour is tools/publish_hash_test.sh's; what neither can see
# is whether the run still calls them.
#
# What it does not prove is anything about Apple's tools: no certificate is used,
# no image is notarised, and codesign and spctl never see these files. A run here
# passing means the gates' reasoning is intact, not that a real image would be
# accepted. The packaging run's own verify step is what puts Apple's codesign and
# spctl to a real image.
#
# Needs a tree that has built the AU and VST3 (dist/plugins, or the Release
# artefacts under native/build). Nothing is installed and nothing outside the
# work directory is written.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

# The gates run in two phases. The image cases each mount a disk image and are
# most of the wall clock; the run cases only read scripts and execute pieces of
# them. A workflow step asks for one phase at a time, so a runner that is slow at
# mounting spends its own step's minutes and the log names which half was slow,
# rather than the whole suite turning red as one number. `all` is the default, so
# a checkout can still run everything in one command.
phase=all
budgets=0
while [ $# -gt 0 ]; do
    case "$1" in
        --phase)
            phase="${2:-}"
            shift 2 || shift ;;
        --phase=*) phase="${1#*=}"; shift ;;
        --budgets) budgets=1; shift ;;
        *)
            printf 'usage: bash tools/packaging_gates_test.sh [--phase images|run|all] [--budgets]\n' >&2
            printf 'budgets: images 1200s, run 300s, all 1500s (VOXATL_GATES_*_BUDGET)\n' >&2
            exit 2 ;;
    esac
done
case "$phase" in
    images|run|all) ;;
    *)
        printf 'error: --phase takes images, run or all, not %s\n' "$phase" >&2
        exit 2 ;;
esac

# The budget each phase warns past: under the step timeouts that run them (30m for
# the images, 10m for the run cases) and well over what a healthy Mac spends, so
# the note comes before the kill rather than after it. One place, because the note
# prints it and --budgets answers it, and a caller holding a step's minutes against
# these numbers should be holding them against the ones the note would print.
phase_budget() { # phase_budget <phase> -> the seconds that phase warns past
    case "$1" in
        images) printf '%s\n' "${VOXATL_GATES_IMAGE_BUDGET:-1200}" ;;
        run)    printf '%s\n' "${VOXATL_GATES_RUN_BUDGET:-300}" ;;
        *)      printf '%s\n' "${VOXATL_GATES_BUDGET:-1500}" ;;
    esac
}

# Answered before anything is read or mounted, and only for the phases a workflow
# step asks for by name: `all` is what a run with no --phase gets.
if [ "$budgets" = 1 ]; then
    for p in images run; do printf '%s %s\n' "$p" "$(phase_budget "$p")"; done
    exit 0
fi

images=0
if [ "$phase" = all ] || [ "$phase" = images ]; then images=1; fi
runs=0
if [ "$phase" = all ] || [ "$phase" = run ]; then runs=1; fi
started=$SECONDS

bash -n "${BASH_SOURCE[0]}" 2>/dev/null \
    || { printf 'error: %s does not parse\n' "${BASH_SOURCE[0]}" >&2; exit 2; }

for tool in hdiutil lipo vtool shasum ditto awk sed plutil; do
    command -v "$tool" >/dev/null 2>&1 \
        || { printf 'error: %s is needed but is not on PATH\n' "$tool" >&2; exit 1; }
done

au_src="dist/plugins/VoxAtl.component"
vst_src="dist/plugins/VoxAtl.vst3"
if [ ! -d "$au_src" ] || [ ! -d "$vst_src" ]; then
    au_src="$(ls -d native/build*/VoxAtl_artefacts/Release/AU/VoxAtl.component 2>/dev/null | head -1 || true)"
    vst_src="$(ls -d native/build*/VoxAtl_artefacts/Release/VST3/VoxAtl.vst3 2>/dev/null | head -1 || true)"
    [ -n "$au_src" ] && [ -d "$au_src" ] && [ -n "$vst_src" ] && [ -d "$vst_src" ] \
        || { printf 'error: no built bundles: run a packaging or native build first (dist/plugins/VoxAtl.component is missing)\n' >&2; exit 1; }
fi

# What the real bundles report, so the fixture record asks for what is there.
au_bin="$au_src/Contents/MacOS/VoxAtl"
[ -f "$au_bin" ] || { printf 'error: %s carries no binary\n' "$au_src" >&2; exit 1; }
archs="$(lipo -archs "$au_bin")"
minos="$(vtool -show-build "$au_bin" | awk '$1 == "minos" { print $2; exit }')"
[ -n "$archs" ] && [ -n "$minos" ] \
    || { printf 'error: could not read the architecture or minimum of %s\n' "$au_bin" >&2; exit 1; }
# the verifier strips trailing .0 components on both sides; match that shape
minos="$(printf '%s' "$minos" | sed -E 's/(\.0)+$//')"
# The version the real bundles report: the verifier holds the plists to the
# record's line, so the fixture record has to state the one these bundles name.
plist_version="$(plutil -extract CFBundleShortVersionString raw \
    "$au_src/Contents/Info.plist" 2>/dev/null || true)"
[ -n "$plist_version" ] \
    || { printf 'error: %s reports no CFBundleShortVersionString\n' "$au_src" >&2; exit 1; }
# The floor the stage's own plist states, which the verifier reports as the plist
# writes it rather than trimmed the way the record's line is.
app_floor="$(plutil -extract LSMinimumSystemVersion raw \
    packaging/stage/VoxAtl.app/Contents/Info.plist 2>/dev/null || true)"
[ -n "$app_floor" ] \
    || { printf 'error: the stage app reports no LSMinimumSystemVersion\n' >&2; exit 1; }
# The app's version as its own plist writes it — 1.0 against the plug-ins' 1.0.0,
# which is the same claim and what the trailing-zero rule in the verifier is for.
app_version="$(plutil -extract CFBundleShortVersionString raw \
    packaging/stage/VoxAtl.app/Contents/Info.plist 2>/dev/null || true)"
[ -n "$app_version" ] \
    || { printf 'error: the stage app reports no CFBundleShortVersionString\n' >&2; exit 1; }

work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-vtest.XXXXXX")"
# This run says it is working: the pid that owns the work directory. A killed run
# leaves the file with a pid that is gone, which is what lets the next run detach
# a fresh mount instead of waiting for the age guard below.
printf '%s\n' "$$" > "$work/.running"

# A kill -9 runs no trap, and a cancelled gate job takes the suite with it: what
# survives is the volume this suite or the verifier had mounted, left at a
# `voxatl-vtest.*` or `voxatl-verify.*` directory in TMPDIR, and that directory
# itself. Neither tool can clean up from inside a process that is gone, so the
# recovery is here, on the mount table, before this run mounts anything. The age
# guard keeps a second run out of it: two jobs can share a self-hosted runner's
# TMPDIR, and neither tool here takes half an hour.
tmp_root="$(cd "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P)" || tmp_root="${TMPDIR:-/tmp}"
owner_of() { # owner_of <fixture tree>: live, dead, or nothing to say
    local file="$1/.running" pid
    [ -f "$file" ] || return 0
    pid="$(cat "$file" 2>/dev/null || true)"
    case "$pid" in ''|*[!0-9]*) printf 'dead'; return ;; esac
    if kill -0 "$pid" 2>/dev/null; then printf 'live'; else printf 'dead'; fi
}
sweep_stale() { # sweep_stale [mount table]: detach and remove what a kill left
    local mp dir tree rel
    while IFS= read -r mp; do
        [ -n "$mp" ] || continue
        case "$mp" in
            "$tmp_root"/voxatl-verify.*|"$tmp_root"/voxatl-vtest.*) ;;
            *) continue ;;
        esac
        # The fixture tree is the voxatl-* directory the mount sits in, and the
        # run that owns it says so by writing its pid there. Three answers, and
        # two of them need no clock: a live owner keeps its mount, a dead one has
        # its mount detached now, and a tree with no owner file is either gone —
        # the case the next run meets as a failed attach — or old enough for the
        # age guard. Waiting for the guard on an interrupted run's leftovers is
        # exactly how one run poisons the next.
        rel="${mp#"$tmp_root"/}"
        tree="$tmp_root/${rel%%/*}"
        case "$(owner_of "$tree")" in
            live) continue ;;
            dead) ;;
            *)
                if [ -d "$tree" ] && [ -d "$mp" ] \
                        && [ -z "$(find "$mp" -maxdepth 0 -mmin +30 2>/dev/null)" ] \
                        && [ -z "$(find "$tree" -maxdepth 0 -mmin +30 2>/dev/null)" ]; then
                    continue
                fi ;;
        esac
        if hdiutil detach "$mp" -force >/dev/null 2>&1; then
            rmdir "$mp" 2>/dev/null || true
            printf 'note: detached %s, which a killed run left mounted\n' "$mp" >&2
        else
            printf 'note: %s is mounted by a killed run and would not detach\n' "$mp" >&2
        fi
    done < <(if [ $# -gt 0 ]; then cat "$1"; else mount; fi \
        | sed -n 's/^[^ ]* on \(.*\) (hfs.*/\1/p')
    for dir in "$tmp_root"/voxatl-vtest.*; do
        [ -d "$dir" ] || continue
        case "$(owner_of "$dir")" in
            live) continue ;;
            dead) ;;
            *)   # no owner file: an older run, so the clock has to decide
                 [ -n "$(find "$dir" -maxdepth 0 -mmin +30 2>/dev/null)" ] \
                     || continue ;;
        esac
        mount | grep -qF " on $dir (" && continue   # detach refused above
        # What the dead run's watcher left: the case it had reached, which is the
        # only thing that says where a kill stopped it.
        if [ -s "$dir/killed-at" ]; then
            printf 'note: %s\n' "$(sed -n 1p "$dir/killed-at" 2>/dev/null)" >&2
        fi
        rm -rf "$dir" 2>/dev/null || true
        printf 'note: removed %s, left by a killed run\n' "$dir" >&2
    done
}
sweep_stale

# A kill -9 runs no trap, and a cancelled job sends its signal to the process
# group; neither reaches a child that is only watching. This one watches the pid
# that owns the work directory and, once that is gone, says where the run had got
# to: on the same stderr the cases log to, and in the directory the next run's
# sweep reads and removes. A run that reaches its summary stops it first, so a
# finished log never carries the line.
supervise() { # supervise <work dir> <pid> <seconds between looks> <start epoch>
    local dir="$1" pid="$2" every="${3:-5}" epoch="${4:-0}" where elapsed
    while kill -0 "$pid" 2>/dev/null; do
        sleep "$every"
    done
    where="$(sed -n 1p "$dir/where" 2>/dev/null || true)"
    where="${where:-its first case}"
    elapsed=$(( $(date +%s) - epoch ))
    printf 'note: the run that owned %s stopped without finishing, at %s, after %ss\n' \
        "$dir" "$where" "$elapsed" >&2
    printf 'stopped without finishing at %s, after %ss\n' "$where" "$elapsed" \
        >> "$dir/killed-at" 2>/dev/null || true
}

# the fixture volume is mounted while cases run, so it is detached before the
# directory that holds it is removed — including on an interrupt
_tidy() {
    local status=$?
    hdiutil detach "${mnt:-}" -force >/dev/null 2>&1 || true
    if [ "$status" -le 1 ]; then
        # 0 and 1 are the two a finished run leaves: green, or with problems. The
        # summary is on the log, so the watcher is stopped rather than left to
        # announce a death that did not happen.
        [ -n "${supervisor_pid:-}" ] && kill "$supervisor_pid" 2>/dev/null || true
        rm -rf "$work"
    else
        # Interrupted before its summary: the directory stays for the watcher to
        # write into and for the next run to report and remove.
        printf 'note: interrupted, leaving %s for the next run to sweep\n' "$work" >&2
    fi
}
trap _tidy EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

supervise "$work" "$$" 5 "$(date +%s)" &
supervisor_pid=$!

cases=0
problems=0
skipped=0

# ---- the image cases' fixtures (not built by --phase run) --------------------
# From here to the first case are the stubs the verifier is answered from and the
# one read-write image every image case copies — hdiutil create alone costs about
# ten seconds and 96 MB — plus the helpers those cases use. The run cases further
# down read build-dmg.sh and execute pieces of it, and need none of this, so a run
# phase starts at the counters above and skips to its own block.
if [ "$images" = 1 ]; then

stub="$work/stub"
mkdir -p "$stub"

cat > "$stub/codesign" <<'STUB'
#!/bin/bash
# codesign, answered from the case environment. --verify always passes: the seal
# is Apple's question, and this test is about what the verifier makes of the
# answers it is given.
case "${1:-}" in
    --verify) exit 0 ;;
    -dv)
        target="${2:-}"
        team="${STUB_TEAM_DEFAULT:-}"
        if [ -n "${STUB_TEAMS:-}" ] && [ -f "$STUB_TEAMS" ]; then
            while IFS='|' read -r pattern want; do
                [ -n "$pattern" ] || continue
                case "$target" in
                    *"$pattern"*) team="$want"; break ;;
                esac
            done < "$STUB_TEAMS"
        fi
        case "$target" in
            *.dmg) [ -n "${STUB_IMAGE_TEAM:-}" ] && team="$STUB_IMAGE_TEAM" ;;
        esac
        [ -n "${STUB_SIGNER:-}" ] && printf 'Authority=%s\n' "$STUB_SIGNER"
        printf 'TeamIdentifier=%s\n' "${team:-not set}"
        exit 0 ;;
esac
exit 0
STUB

cat > "$stub/spctl" <<'STUB'
#!/bin/bash
# spctl, answered from the case environment: --status reports the switch, and
# --assess accepts or rejects the image, the bundles, or both.
if [ "${1:-}" = "--status" ]; then
    printf '%s\n' "${STUB_STATUS:-assessments enabled}"
    exit 0
fi
target="${!#}"
origin="${STUB_SIGNER:-Developer ID Application: Test Person (TEAM123456)}"
reject=0
case "${STUB_SPCTL:-accept}" in
    reject-all)    reject=1 ;;
    reject-image)  case "$target" in *.dmg) reject=1 ;; esac ;;
    reject-bundle) case "$target" in *.dmg) ;; *) reject=1 ;; esac ;;
esac
if [ "$reject" -eq 1 ]; then
    printf '%s: rejected\nsource=Unnotarized Developer ID\norigin=%s\n' "$target" "$origin"
    exit 1
fi
printf '%s: accepted\nsource=Notarized Developer ID\norigin=%s\n' "$target" "$origin"
STUB

cat > "$stub/xcrun" <<'STUB'
#!/bin/bash
# stapler validate: the ticket is present, which is what a stapled image says —
# unless the case is the one a Developer ID record with no ticket leaves, where
# the same utility says it cannot find one.
if [ "${1:-}" = "stapler" ]; then
    if [ "${STUB_TICKET:-present}" = missing ]; then
        printf 'Processing: %s\n\nThe validate action failed!\nVoxAtl.dmg does not have a ticket stapled to it\n' "${3:-}"
        exit 1
    fi
    printf 'Processing: %s\n\nThe validate action worked!\n' "${3:-}"
    exit 0
fi
exit 0
STUB
chmod +x "$stub/codesign" "$stub/spctl" "$stub/xcrun"

# ---- the fixture volume ------------------------------------------------------

record_team="TEAM123456"
dev_id="Developer ID Application: Test Person ($record_team)"
installer_hash="$(shasum -a 256 tools/install-plugins.sh | cut -c1-12)"
ceiling_hash="$(shasum -a 256 tools/auval-ceiling.sh | cut -c1-12)"
editor_prefix="0123456789ab"
editor_sha="${editor_prefix}$(printf '0%.0s' $(seq 1 52))"
. "$root/tools/tree_hash.sh"
stage_hash="$(tree_hash packaging/stage)"
stage_entries="$(find packaging/stage \( -type f -o -type l \) | wc -l | tr -d ' ')"

# One read-write image, copied per case: `hdiutil create` costs about ten seconds on
# an idle Mac whatever it holds, and writing 20 MB of bundles into a volume costs
# as much again, so both happen once. The verifier is still given a disk image and
# mounts it read-only, which is the shape it reads.
mnt="$work/mnt"
mkdir -p "$mnt"
base="$work/base.dmg"
hdiutil create -quiet -size 96m -fs HFS+ -volname VoxAtl -ov "$base" >/dev/null \
    || { printf 'error: could not create the fixture image\n' >&2; exit 1; }
hdiutil attach -noverify -nobrowse -noautoopen -mountpoint "$mnt" "$base" >/dev/null \
    || { printf 'error: could not mount the fixture image\n' >&2; exit 1; }
mkdir -p "$mnt/VoxAtl.app/Contents/Resources/app" "$mnt/Plug-Ins"
# The app's plist as the stage writes it, so the version and floor the verifier
# reads are the ones a real image carries; the cases that break them edit this copy.
cp packaging/stage/VoxAtl.app/Contents/Info.plist "$mnt/VoxAtl.app/Contents/Info.plist"
cp tools/install-plugins.sh "$mnt/Install Plug-Ins.command"
# The two entries a real image also ships at its root. The verifier compares the
# root both ways — an entry nothing stages and a staged entry that is not there —
# so a fixture without them would fail every case for a reason no image has: the
# image carries the stage's READ ME FIRST.txt and the link the reader drags the
# app through.
cp "packaging/stage/READ ME FIRST.txt" "$mnt/READ ME FIRST.txt"
ln -s /Applications "$mnt/Applications"
printf '%s\n' "$editor_sha" > "$mnt/VoxAtl.app/Contents/Resources/Editor-SHA.txt"
ditto "$au_src" "$mnt/Plug-Ins/VoxAtl.component"
ditto "$vst_src" "$mnt/Plug-Ins/VoxAtl.vst3"
# The cases get this image by copying the file, so what was written here has to be
# in it before the detach returns — the same flush finish() makes, for the same
# reason, and it is not optional here: a base image short of its last write would
# be every case's fixture. Whether a forced detach can return before a write lands
# is unproven rather than observed, which is why this is a precaution and not a
# fix; the trap's detach has none because nothing reads that volume afterwards.
sync
hdiutil detach "$mnt" -force >/dev/null 2>&1 || true

# record <file> <signature line> <legacy line or empty>
record() {
    local file="$1" signature="$2" legacy="$3"
    {
        printf 'VoxAtl — build record\n\n'
        printf 'signature       %s\n' "$signature"
        printf 'gatekeeper      %s\n' "${STUB_STATUS:-assessments enabled}"
        printf 'version         %s\n' "$plist_version"
        printf 'deployment      macOS %s\n' "$minos"
        printf 'stage           packaging/stage sha256 %s (%s entries)\n' "$stage_hash" "$stage_entries"
        printf '  plug-ins macOS %s+, %s, both bundles\n' "$minos" "$archs"
        [ -z "$legacy" ] || printf '  plug-ins 10.11 macOS %s+, %s, both bundles\n' "$minos" "$archs"
        printf '  editor hash     the app carries (%s...) in this fixture\n' "$editor_prefix"
        printf '\ntools           every script this build ran, by content hash\n'
        printf '  tools/install-plugins.sh             %s\n' "$installer_hash"
        printf '  tools/auval-ceiling.sh               %s\n' "$ceiling_hash"
    } > "$file"
}

# volume [--legacy]: the optional Intel payload. Everything else in the fixture is
# already in the template image and does not change between cases.
volume() {
    [ "${1:-}" = "--legacy" ] || return 0
    mkdir -p "$vol/Plug-Ins-10.11"
    ditto "$au_src" "$vol/Plug-Ins-10.11/VoxAtl.component"
    ditto "$vst_src" "$vol/Plug-Ins-10.11/VoxAtl.vst3"
}

# ---- the image cases' harness ------------------------------------------------
begin() {
    name="$1"
    # What the watcher reads if this run is killed: the case it had reached.
    printf 'image case %s\n' "$name" > "$work/where"
    case_dir="$work/$name"
    log="$case_dir/verify.log"
    img="$case_dir/volume.dmg"
    # the verifier is the checkout's own unless a case says otherwise (the
    # stage-mutated and no-checkout cases run a copy of it from elsewhere)
    script="$root/tools/verify-image.sh"
    mkdir -p "$case_dir"
    cp "$base" "$img"
    hdiutil attach -noverify -nobrowse -noautoopen -mountpoint "$mnt" "$img" >/dev/null \
        || { printf 'FAIL  %s: could not mount the fixture image\n' "$name"; problems=$((problems + 1)); }
    vol="$mnt"
    STUB_SIGNER=""
    STUB_TEAM_DEFAULT=""
    STUB_IMAGE_TEAM=""
    STUB_TEAMS=""
    STUB_STATUS="assessments enabled"
    STUB_SPCTL=accept
    STUB_TICKET=""
    finish_args=""
    export STUB_SIGNER STUB_TEAM_DEFAULT STUB_IMAGE_TEAM STUB_TEAMS STUB_STATUS STUB_SPCTL \
        STUB_TICKET
    cases=$((cases + 1))
}

finish() {
    printf '\n== %s\n' "$name"
    # The verifier reads the file after this, so what a case wrote has to be on it
    # before the volume goes; a sync is cheap next to a mount. Whether a forced
    # detach could return before the last write lands is unproven — a dozen
    # write-then-detach cycles here kept every one — so this is a precaution, not a
    # fix for a loss anyone has reproduced. The base image's build takes the same
    # precaution because the cases copy that file; the trap's detach does not,
    # because nothing reads the volume after it.
    sync
    hdiutil detach "$mnt" -force >/dev/null 2>&1 || true
    rc=0
    # a case that asks the verifier for something other than an image alone says
    # so in finish_args (--release); it is one flag, so it needs no array.
    PATH="$stub:$PATH" bash "$script" ${finish_args:-} "$img" > "$log" 2>&1 || rc=$?
    printf '  exit %d, %s\n' "$rc" "$(grep -E '^verify  ' "$log" | tail -1)"
}

want() {
    if ! grep -Fq -- "$1" "$log"; then
        printf 'FAIL  %s: no line %s\n' "$name" "$1"
        problems=$((problems + 1))
    fi
}
want_not() {
    if grep -Fq -- "$1" "$log"; then
        printf 'FAIL  %s: unexpected line %s\n' "$name" "$1"
        problems=$((problems + 1))
    fi
}
expect_rc() {
    [ "$rc" -eq "$1" ] || { printf 'FAIL  %s: exit %d, expected %d\n' "$name" "$rc" "$1"; problems=$((problems + 1)); }
}
expect_zero_failures() {
    # The summary names the image it read, so a passing case has to carry this
    # case's own file: a verifier that stopped naming it would let a verdict
    # about another image stand in for this one, which is what
    # clean-package.yml's log step reads the line for.
    grep -Fq -- "verify  $img  " "$log" \
        && grep -Eq '^verify  .*  [0-9]+ checks, 0 failures' "$log" \
        || { printf 'FAIL  %s: expected no failures naming %s, got %s\n' "$name" "$img" "$(grep -E '^verify  ' "$log" | tail -1)"; problems=$((problems + 1)); }
}

fi

# ---- the image cases ---------------------------------------------------------
# The mounted ones: each is a copy of the fixture image with one thing changed,
# and each costs a mount and a verifier run.
if [ "$images" = 1 ]; then

# 1. the ordinary image: ad-hoc, every check that can run passes
begin clean-ad-hoc
volume
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 0
expect_zero_failures
want "ok    the image carries no bundle but the AU and the VST3"
want "ok    the volume's root holds exactly the files a reader and the installer expect"
want "ok    the record says ad-hoc and the image names no signer"
want "ok    Plug-Ins/VoxAtl.component reports CFBundleShortVersionString $plist_version, the version the record names"
want "ok    VoxAtl.app reports CFBundleShortVersionString $app_version, the version the record names"
want "ok    VoxAtl.app needs macOS $app_floor, the floor the record names"
want "ok    Plug-Ins/VoxAtl.vst3 states no LSMinimumSystemVersion, so the floor it claims is its headers' alone"
want_not "Gatekeeper"

# 2. a Developer ID image with its ticket: the signature is named, the ticket is
#    there, and every Gatekeeper verdict is counted
begin clean-dev-id
volume
STUB_SIGNER="$dev_id"
STUB_TEAM_DEFAULT="$record_team"
record "$vol/CHECKS.txt" "$dev_id" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 0
expect_zero_failures
want "ok    the image is signed by $dev_id"
want "ok    the image carries its notarisation ticket"
want "ok    Gatekeeper accepts the image as a downloaded disk image (source=Notarized Developer ID origin=$dev_id)"
want "ok    Gatekeeper accepts Plug-Ins/VoxAtl.component"

# 3. one bundle signed by a second Developer ID: it verifies on its own, and the
#    team comparison is what fails it
begin wrong-team
volume
STUB_SIGNER="$dev_id"
STUB_TEAM_DEFAULT="$record_team"
printf 'Plug-Ins/VoxAtl.vst3|OTHERTEAM9\n' > "$case_dir/teams"
STUB_TEAMS="$case_dir/teams"
record "$vol/CHECKS.txt" "$dev_id" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  Plug-Ins/VoxAtl.vst3 is signed by team 'OTHERTEAM9', the record names $record_team"
want "ok    Plug-Ins/VoxAtl.vst3 verifies"

# 4. a signed image that reports no TeamIdentifier of its own: the team the record
#    names is what the bundles are held to, so this image passes
begin image-no-team
volume
STUB_SIGNER="$dev_id"
STUB_TEAM_DEFAULT="$record_team"
STUB_IMAGE_TEAM="not set"
record "$vol/CHECKS.txt" "$dev_id" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 0
expect_zero_failures
want "ok    the image is signed by $dev_id"

# 5. Gatekeeper off on the machine that built the image: spctl would accept what it
#    never judged, so the verdicts are not counted — and the skip budget, which is
#    none from a checkout, turns that skip into the failure it always was
begin gatekeeper-off
volume
STUB_SIGNER="$dev_id"
STUB_TEAM_DEFAULT="$record_team"
STUB_STATUS="assessments disabled"
record "$vol/CHECKS.txt" "$dev_id" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "skip  Gatekeeper's verdict on the image and on every bundle (this Mac reports 'assessments disabled'"
want "FAIL  the run skipped Gatekeeper's verdict on the image and on every bundle, which this machine does not explain (it explains none; skipped: Gatekeeper's verdict on the image and on every bundle): a check that used to run now says skipped"
want "budget  1 skipped, 0 explained by this checkout"

# 6. a rejected image: the verdict is a failure and the source is what names why
begin gatekeeper-rejected
volume
STUB_SIGNER="$dev_id"
STUB_TEAM_DEFAULT="$record_team"
STUB_SPCTL="reject-image"
record "$vol/CHECKS.txt" "$dev_id" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  Gatekeeper rejects the image as a downloaded disk image (source=Unnotarized Developer ID origin=$dev_id)"

# 7. a bundle the checks never saw, beside the ones they did
begin stray-bundle
volume
mkdir -p "$vol/Plug-Ins/Freebie.component/Contents"
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  the image carries Plug-Ins/Freebie.component, which is not the AU or the VST3"

# 8. the same rule against a file rather than a folder: a name a host would load
begin stray-file
volume
printf 'not a bundle\n' > "$vol/Loose.vst3"
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  the image carries Loose.vst3, which is not the AU or the VST3"

# 9. the payload the image should carry is gone: an empty Plug-Ins holds nothing
#    the stray rule can find, so the presence half is the only thing that can fail
#    it — the shape a check that only looked for strays would call clean. It has to
#    fail the image and name both paths in the order the run would have.
begin payload-gone
volume
rm -rf "$vol/Plug-Ins/VoxAtl.component" "$vol/Plug-Ins/VoxAtl.vst3"
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  the image payload is missing Plug-Ins/VoxAtl.component, Plug-Ins/VoxAtl.vst3: nothing was there to check, so nothing was checked"
want_not "verify  "

# 10. the payload with one bundle gone: the AU is still there, so the stray
#     rule and the AU's own checks pass, and the only thing that can report the
#     missing VST3 is the presence half. That is one line, and no signature or
#     header failure for a bundle that is not there to fail them.
begin payload-half
volume
rm -rf "$vol/Plug-Ins/VoxAtl.vst3"
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  the image payload is missing Plug-Ins/VoxAtl.vst3: nothing was there to check, so nothing was checked"
want_not "FAIL  Plug-Ins/VoxAtl.vst3"
want_not "verify  "

# 11. the app is gone: it is one path, and the signature, the team, the header
#     read and the BUILD-RECORD.txt it carries would each fail on the same
#     absence. One line and a stop, as the payload answers.
begin app-gone
volume
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
rm -rf "$vol/VoxAtl.app"
finish
expect_rc 1
want "FAIL  VoxAtl.app is missing or unreadable ("
want_not "VoxAtl.app does not verify"
want_not "the app carries no BUILD-RECORD.txt"
want_not "verify  "

# 12. the optional 10.11 payload, present with its line: it gets its own checks
begin legacy-present
volume --legacy
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" "yes"
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 0
expect_zero_failures
want "ok    the record claims macOS $minos+, $archs for Plug-Ins-10.11"
want "ok    Plug-Ins-10.11/VoxAtl.component carries $archs"
want "ok    Plug-Ins-10.11/VoxAtl.component reports CFBundleShortVersionString $plist_version, the version the record names"

# 13. the payload without its line: an unchecked payload is a failure, not a pass
begin legacy-line-missing
volume --legacy
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  the record states no 'plug-ins 10.11 macOS X+, Y, both bundles' line"

# 14. no payload, no line: nothing about 10.11 is asked or claimed
begin legacy-absent
volume
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 0
want_not "10.11"

# 15. an installer changed after the record was written: its bytes are held to the
#     fingerprint the record names
begin tampered-installer
volume
printf '#!/bin/bash\nexit 0\n' > "$vol/Install Plug-Ins.command"
tampered_hash="$(shasum -a 256 "$vol/Install Plug-Ins.command" | cut -c1-12)"
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  the image's Install Plug-Ins.command hashes to $tampered_hash; the record names tools/install-plugins.sh@$installer_hash"

# 16. packaging/stage moved since the record was written: run from a copy of the
#     checkout with one file edited, so the real tree is not touched
begin stage-mutated
volume
tree_copy="$case_dir/tree"
mkdir -p "$tree_copy/tools" "$tree_copy/packaging"
cp tools/verify-image.sh tools/tree_hash.sh "$tree_copy/tools/"
ditto packaging/stage "$tree_copy/packaging/stage"
printf '\nmutated after the record was written\n' >> "$tree_copy/packaging/stage/READ ME FIRST.txt"
moved_hash="$(. tools/tree_hash.sh; tree_hash "$tree_copy/packaging/stage")"
moved_entries="$(find "$tree_copy/packaging/stage" \( -type f -o -type l \) | wc -l | tr -d ' ')"
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
script="$tree_copy/tools/verify-image.sh"
finish
expect_rc 1
want "FAIL  the record's stage hash is $stage_hash ($stage_entries entries); this checkout's packaging/stage hashes to $moved_hash ($moved_entries entries)"

# 17. no checkout: the script copied out of its tools directory can still read
#     an image, and the two things it cannot ask without a tree are skips rather
#     than failures
begin no-checkout
volume
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
printf '  tools/tree_hash.sh                   %s\n' \
    "$(shasum -a 256 tools/tree_hash.sh | cut -c1-12)" >> "$vol/CHECKS.txt"
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
mkdir -p "$case_dir/bare"
cp tools/verify-image.sh "$case_dir/bare/"
script="$case_dir/bare/verify-image.sh"
finish
expect_rc 0
expect_zero_failures
want "skip  the record's stage hash (there is no tools/tree_hash.sh here to recompute it from)"
want "skip  the record's fingerprints (there is no copy of them here)"
want "budget  2 skipped, 2 explained by a run with no checkout beside it"

# 18. a checkout that has lost tools/tree_hash.sh: the tools directory is still
#     beside the script, so the stage gate it owes cannot drop to a skip and be
#     explained away with the two a copy outside a checkout is allowed. The
#    names are what say so, and the stage hash is not passed unchecked.
begin checkout-without-tree-hash
volume
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
mkdir -p "$case_dir/tree/tools"
cp tools/verify-image.sh "$case_dir/tree/tools/"
# a real checkout holds the other tool the record names; leaving it out would
# make this case about that absence instead of the stage hash it is here for
cp tools/auval-ceiling.sh "$case_dir/tree/tools/"
script="$case_dir/tree/tools/verify-image.sh"
finish
expect_rc 1
want "skip  the record's stage hash (there is no tools/tree_hash.sh here to recompute it from)"
want "FAIL  the run skipped the record's stage hash, which this machine does not explain (it explains none; skipped: the record's stage hash): a check that used to run now says skipped"

# 19. the same copy on a Mac with Gatekeeper off: two skips are what a downloaded
#     image explains, and the third is a gate this run could not ask
begin downloaded-over-budget
volume
STUB_SIGNER="$dev_id"
STUB_TEAM_DEFAULT="$record_team"
STUB_STATUS="assessments disabled"
record "$vol/CHECKS.txt" "$dev_id" ""
printf '  tools/tree_hash.sh                   %s\n' \
    "$(shasum -a 256 tools/tree_hash.sh | cut -c1-12)" >> "$vol/CHECKS.txt"
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
mkdir -p "$case_dir/bare"
cp tools/verify-image.sh "$case_dir/bare/"
script="$case_dir/bare/verify-image.sh"
finish
expect_rc 1
want "FAIL  the run skipped Gatekeeper's verdict on the image and on every bundle, which this machine does not explain (it explains the record's stage hash and the record's fingerprints; skipped: the record's stage hash, the record's fingerprints, Gatekeeper's verdict on the image and on every bundle): a check that used to run now says skipped"

# 20. the two places case 7's Plug-Ins stray does not reach: the volume root,
#     beside the app, and inside the app, which is a directory a person opens and
#     a host never scans. Same walk, two folders it has to descend into.
begin strays-nested-aax
volume
mkdir -p "$vol/VoxAtl.aaxplugin" \
         "$vol/VoxAtl.app/Contents/Resources/VoxAtl.aaxplugin"
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  the image carries VoxAtl.aaxplugin, which is not the AU or the VST3"
want "FAIL  the image carries VoxAtl.app/Contents/Resources/VoxAtl.aaxplugin, which is not the AU or the VST3"

# 21. an image built with --no-checks: the volume carries CHECKS-NOT-RUN.txt in
#     place of a record, so every expectation this script holds an image to has
#     nothing to be read from. That is one line and a stop — not a FAIL for a
#     missing CHECKS.txt, a sed error from reading fields out of a file that is
#     not there, and a failure for every field after it.
begin unchecked-image
volume
printf 'checks          NOT RUN: built with --no-checks --allow-unchecked\n' \
    > "$vol/CHECKS-NOT-RUN.txt"
finish
expect_rc 1
want "error: the image carries CHECKS-NOT-RUN.txt, not CHECKS.txt: it was built with --no-checks, so there is nothing to verify it against"
want_not "sed:"
want_not "FAIL"
want_not "verify  "
said="$(grep -c 'the image carries CHECKS-NOT-RUN.txt, not CHECKS.txt' "$log" || true)"
if [ "$said" -eq 1 ]; then
    printf '  ok    one line says it, and nothing follows it\n'
else
    printf 'FAIL  %s: %s lines about the missing record, expected 1\n' "$name" "$said"
    problems=$((problems + 1))
fi

# 22. an image carrying no record at all: neither CHECKS.txt nor the --no-checks
#     marker, which is what a volume made before that marker existed looks like.
#     The answer is case 21's — one line and a stop — rather than a FAIL for every
#     field of a file that was never there.
begin no-record
volume
finish
expect_rc 1
want "error: the image carries no CHECKS.txt: nothing recorded what it should pass, so there is nothing to verify it against"
want_not "sed:"
want_not "FAIL"
want_not "verify  "

# 23. the app's plist names a version the record does not: the number a Finder and
#     the About page show is the record's, so a plist left by another stage or
#     configure fails the image rather than shipping inside it
begin app-version-other
volume
plutil -replace CFBundleShortVersionString -string "2.0" \
    "$vol/VoxAtl.app/Contents/Info.plist"
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  VoxAtl.app reports CFBundleShortVersionString 2.0, the record names $plist_version"

# 24. the app's plist claims a floor this tree does not build: a Mac between the
#     two installs and then cannot open it, which is the one thing the image
#     cannot find out about itself
begin app-floor-other
volume
plutil -replace LSMinimumSystemVersion -string "14.0" \
    "$vol/VoxAtl.app/Contents/Info.plist"
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  VoxAtl.app needs macOS 14.0, the record names macOS $minos"

# 25. a record that states no version: the plists have nothing to be held to, and
#     that is said once rather than counted as a field nothing reads
begin record-without-version
volume
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
grep -v '^version  ' "$vol/CHECKS.txt" > "$case_dir/record"
cp "$case_dir/record" "$vol/CHECKS.txt"
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  the record states no version this script can read, so no plist's version is checked"
fi

# ---- the run cases -----------------------------------------------------------
# These read build-dmg.sh's calls and execute pieces of it out of the file, with
# no image and no mount: what a real run would cost in time is replaced by reading
# the call it makes. `--phase run` is this block, `--phase images` is the rest, and
# the default `all` is both.
if [ "$runs" = 1 ]; then
printf 'the run cases\n' > "$work/where"

# 26. the packaging run asks dist/plugins the payload rule. The rule's decisions
#     and its wording are tools/bundle_rule_test.sh's subject; what that test
#     cannot see is whether the run still calls it on the folder that becomes the
#     image. Reaching the refusal in a real run costs the whole build, so the call
#     is read here instead.
name=build-dmg-payload-call
cases=$((cases + 1))
printf '\n== %s\n' "$name"
payload_call='bundles_only dist/plugins dist/plugins "VoxAtl.component" "VoxAtl.vst3"'
if grep -Fxq -- "$payload_call" tools/build-dmg.sh; then
    printf '  ok    build-dmg.sh asks dist/plugins the payload rule\n'
else
    printf 'FAIL  %s: build-dmg.sh does not carry: %s\n' "$name" "$payload_call"
    problems=$((problems + 1))
fi

# 27. the packaging run holds the three plists to the version project() builds,
#     before an image is made of them. The step body is read out of build-dmg.sh
#     rather than copied here, and run in a throwaway tree holding that file and
#     the three real plists: the version it compares against is the one the run
#     reads, and a plist left naming another one stops the run rather than only
#     the verifier afterwards.
name=build-plist-version-step
cases=$((cases + 1))
printf '\n== %s\n' "$name"
step_tree="$work/step-tree"
mkdir -p "$step_tree/native" "$step_tree/dist/stage/VoxAtl.app/Contents" \
         "$step_tree/dist/plugins/VoxAtl.component/Contents" \
         "$step_tree/dist/plugins/VoxAtl.vst3/Contents"
cp native/CMakeLists.txt "$step_tree/native/CMakeLists.txt"
cp packaging/stage/VoxAtl.app/Contents/Info.plist \
    "$step_tree/dist/stage/VoxAtl.app/Contents/Info.plist"
cp "$au_src/Contents/Info.plist" "$step_tree/dist/plugins/VoxAtl.component/Contents/Info.plist"
cp "$vst_src/Contents/Info.plist" "$step_tree/dist/plugins/VoxAtl.vst3/Contents/Info.plist"
sed -n '/^tree_version="/,/^note "plists version/p' tools/build-dmg.sh > "$step_tree/step.sh"
if ! grep -q 'project() VERSION' "$step_tree/step.sh"; then
    printf 'FAIL  %s: the extracted step carries no version of its own\n' "$name"
    problems=$((problems + 1))
fi
cat > "$step_tree/run.sh" <<'RUN'
set -euo pipefail
cd "$1"
app="dist/stage/VoxAtl.app"
step() { printf 'step %s\n' "$1"; }
say()  { printf '%s\n' "$*"; }
note() { printf 'note %s\n' "$*"; }
die()  { printf 'died: %s\n' "$*" >&2; exit 1; }
. ./step.sh
RUN
step_status=0
bash "$step_tree/run.sh" "$step_tree" > "$step_tree/out" 2>&1 || step_status=$?
if [ "$step_status" -ne 0 ]; then
    printf 'FAIL  %s: the step exited %d on a tree that should pass\n' "$name" "$step_status"
    sed 's/^/  /' "$step_tree/out"
    problems=$((problems + 1))
elif [ "$(grep -c "version $plist_version" "$step_tree/out" || true)" -ne 3 ]; then
    printf 'FAIL  %s: the step did not name all three plists at version %s\n' "$name" "$plist_version"
    sed 's/^/  /' "$step_tree/out"
    problems=$((problems + 1))
else
    printf '  ok    the step reports the app and both plug-ins at %s\n' "$plist_version"
fi
plutil -replace CFBundleShortVersionString -string "9.9.9" \
    "$step_tree/dist/plugins/VoxAtl.vst3/Contents/Info.plist"
step_status=0
bash "$step_tree/run.sh" "$step_tree" > "$step_tree/out" 2>&1 || step_status=$?
if [ "$step_status" -eq 1 ] \
    && grep -q "plugins/VoxAtl.vst3 reports CFBundleShortVersionString 9.9.9, and this tree builds $plist_version" \
        "$step_tree/out"; then
    printf '  ok    a plist naming another version stops the run, and says which\n'
else
    printf 'FAIL  %s: a plist naming 9.9.9 did not stop the step (exit %d)\n' "$name" "$step_status"
    sed 's/^/  /' "$step_tree/out"
    problems=$((problems + 1))
fi
# The Intel pair, when dist/legacy is there: the run holds its plists to the
# same version before staging them, so a legacy build left behind is what stops
# it here rather than two versions in one image with nothing saying which is
# which.
plutil -replace CFBundleShortVersionString -string "$plist_version" \
    "$step_tree/dist/plugins/VoxAtl.vst3/Contents/Info.plist"
mkdir -p "$step_tree/dist/legacy/VoxAtl.component/Contents" \
         "$step_tree/dist/legacy/VoxAtl.vst3/Contents"
cp "$au_src/Contents/Info.plist" \
    "$step_tree/dist/legacy/VoxAtl.component/Contents/Info.plist"
cp "$vst_src/Contents/Info.plist" \
    "$step_tree/dist/legacy/VoxAtl.vst3/Contents/Info.plist"
step_status=0
bash "$step_tree/run.sh" "$step_tree" > "$step_tree/out" 2>&1 || step_status=$?
if [ "$step_status" -eq 0 ] \
    && [ "$(grep -c "version $plist_version" "$step_tree/out" || true)" -eq 5 ]; then
    printf '  ok    with dist/legacy present it holds five plists to the version\n'
else
    printf 'FAIL  %s: the step did not hold the Intel pair (exit %d)\n' "$name" "$step_status"
    sed 's/^/  /' "$step_tree/out"
    problems=$((problems + 1))
fi
plutil -replace CFBundleVersion -string "0.9" \
    "$step_tree/dist/legacy/VoxAtl.vst3/Contents/Info.plist"
step_status=0
bash "$step_tree/run.sh" "$step_tree" > "$step_tree/out" 2>&1 || step_status=$?
if [ "$step_status" -eq 1 ] \
    && grep -q "legacy/VoxAtl.vst3 reports CFBundleVersion 0.9, and this tree builds $plist_version" \
        "$step_tree/out"; then
    printf '  ok    a legacy plist naming another version stops the run too\n'
else
    printf 'FAIL  %s: a legacy plist naming 0.9 did not stop the step (exit %d)\n' "$name" "$step_status"
    sed 's/^/  /' "$step_tree/out"
    problems=$((problems + 1))
fi

# 28. the packaging run calls discard_image, so a run that stops early does not
#     leave the previous image's hash beside the new one. What the function
#     removes is tools/publish_hash_test.sh's subject, which runs it; what
#     nothing else can see is whether the run still calls it, and the call is
#     looked for by name rather than by the line beside hdiutil, where a
#     comment inserted between them is a harmless edit.
name=image-discard-call
cases=$((cases + 1))
printf '\n== %s\n' "$name"
if grep -qx -- discard_image tools/build-dmg.sh; then
    printf '  ok    build-dmg.sh calls discard_image\n'
else
    printf 'FAIL  %s: build-dmg.sh does not call discard_image\n' "$name"
    problems=$((problems + 1))
fi

fi

if [ "$images" = 1 ]; then

# 29. the Intel pair's plists are held to the record too: its floor comes from
#     its own line, and a legacy build left at another version stops the image
#     rather than shipping panels that report a number the plug-ins beside them
#     do not
begin legacy-plist-other-version
volume --legacy
plutil -replace CFBundleVersion -string "0.9" \
    "$vol/Plug-Ins-10.11/VoxAtl.vst3/Contents/Info.plist"
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" "yes"
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  Plug-Ins-10.11/VoxAtl.vst3 reports CFBundleVersion 0.9, the record names $plist_version"

# 30. a plist the verifier does not read: "every plist" is a claim about the
#     image, not about the list in the script, so a fourth one arrives as a
#     failure rather than sitting in the image unread
begin plist-not-read
volume
mkdir -p "$vol/VoxAtl.app/Contents/Frameworks/Updater.framework/Resources"
printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict/></plist>\n' \
    > "$vol/VoxAtl.app/Contents/Frameworks/Updater.framework/Resources/Info.plist"
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  VoxAtl.app/Contents/Frameworks/Updater.framework/Resources/Info.plist is a plist in the image that this script does not read, so nothing holds its version and floor to the record"

fi

if [ "$runs" = 1 ]; then

# 31. the packaging run asks the image's installer to leave auval to its own
#     step. The installer's check reports and the run's is fatal, so both running
#     means two scans of a cold list and two verdicts in one log; the call is what
#     stops that, and only a real run can reach it. What is pinned is the
#     invocation and the variable on it — not the whole line, so wrapping the call
#     is not a failure while dropping the variable still is.
name=build-dmg-auval-left-to-step
cases=$((cases + 1))
printf '\n== %s\n' "$name"
# The run's own call is searched here; the 10.11 step's is checked by
# tools/legacy_block_test.sh, which needs no bundles and so runs in the wiring job
# rather than this one. FNR keeps a file's last line from standing in as the next
# file's first.
if awk -v call='"$register_now" dist/plugins' '
    FNR == 1 { prev = "" }
    {
        if (index($0, call) &&
            (index($0, "VOXATL_SKIP_AUVAL=1") || index(prev, "VOXATL_SKIP_AUVAL=1")))
            found = 1
        prev = $0
    }
    END { exit !found }' tools/build-dmg.sh; then
    printf '  ok    the run asks the installer to leave auval alone: %s\n' '"$register_now" dist/plugins'
else
    printf 'FAIL  %s: nothing hands the register-now call a VOXATL_SKIP_AUVAL=1\n' "$name"
    problems=$((problems + 1))
fi

# 31b. the same question asked of the final install, which is the one that reaches
#      this Mac's plug-in folders: its auval has the installer's own ceiling, sized
#      for a person rather than a job, and the run's bounded step has already
#      scanned the pair it copies. A
#      call that stopped asking for the skip would spend a job's timeout on a cold
#      list and print a second verdict over the first, and only a real --install-here
#      run would reach it.
name=build-dmg-final-install-skips-auval
cases=$((cases + 1))
printf '\n== %s\n' "$name"
if awk -v call='"$installer" dist/plugins' '
    FNR == 1 { prev = "" }
    {
        if (index($0, call) &&
            (index($0, "VOXATL_SKIP_AUVAL=1") || index(prev, "VOXATL_SKIP_AUVAL=1")))
            found = 1
        prev = $0
    }
    END { exit !found }' tools/build-dmg.sh; then
    printf '  ok    the final install asks the installer to leave auval to the run\047s step\n'
else
    printf 'FAIL  %s: the final install hands no VOXATL_SKIP_AUVAL=1 to the installer\n' "$name"
    problems=$((problems + 1))
fi

# 32. every launch in the run waits under a ceiling. The auval and host_test calls
#     sit inside a build this test cannot run, and each is a place a cold list or a
#     wedged load can spend the job's whole timeout — so the shapes that were
#     unbounded are what this looks for, and a launch that goes back to standing
#     alone fails here. What the launches then do under a ceiling is executed
#     below, once per host_test wait and once for the range dump.
name=build-dmg-waits-are-bounded
cases=$((cases + 1))
printf '\n== %s\n' "$name"
# The step file's own two launches are tools/legacy_block_test.sh's: they need no
# bundles, so they are driven in the wiring job, where a bare checkout has them.
# What remains here is the run's side of the same question — and since the three
# host_test steps moved into tools/host-step.sh, the run is the file plus that
# module, which is where their launches are now.
host_files="tools/build-dmg.sh tools/host-step.sh"
loose=0
for file in $host_files; do
    grep -Eq '^ *(\"\$host_test\"|arch -x86_64 \"\$host_test\")[^|]* > ' "$file" && loose=1
done
if [ "$loose" -eq 1 ]; then
    printf 'FAIL  %s: a host_test launch still redirects on its own line, so nothing bounds it\n' "$name"
    problems=$((problems + 1))
else
    printf '  ok    no host_test launch stands alone with its own redirection\n'
fi
# Three launches in the run: the range dump, the host test and the state round
# trip. The Intel copy in the step file is counted by tools/legacy_block_test.sh.
host_launches="$( { grep -Fh 'run_within_ceiling "$host_ceiling"' $host_files || true; } | wc -l)"
if grep -Fq 'host_ceiling="${VOXATL_HOST_CEILING:-600}"' tools/build-dmg.sh \
    && [ "$host_launches" -ge 3 ]; then
    printf '  ok    every host_test launch goes through the poll, under its own ceiling\n'
else
    printf 'FAIL  %s: host_test launches are not all under run_within_ceiling (%s)\n' \
        "$name" "$host_launches"
    problems=$((problems + 1))
fi

# 32b. the waits table, held to the launch sites. tools/waits_table_test.sh owns
#      the mapping — a token only each supervised call site carries, and the count
#      — because a second copy of a seventeen-entry map would drift from the first,
#      so this runs that suite rather than restating it. What was missing is where
#      it ran: the wiring job, on a bare checkout, but not the job that runs the
#      packaging run's own gates, so a launch added to build-dmg.sh or
#      legacy-step.sh could reach the release job with no row until somebody read
#      the commit. Its two derived claims are required here, not just its exit
#      code: every launch mapped, and every one of them named by a row.
name=build-dmg-waits-table-complete
cases=$((cases + 1))
printf '\n== %s\n' "$name"
waits_rc=0
bash "$root/tools/waits_table_test.sh" > "$work/waits-table.log" 2>&1 || waits_rc=$?
if [ "$waits_rc" -eq 0 ] \
        && grep -qF 'every supervised launch has an entry' "$work/waits-table.log" \
        && grep -qF 'and a row names every one of them' "$work/waits-table.log"; then
    printf '  ok    every supervised launch in build-dmg.sh and legacy-step.sh has a row\n'
else
    printf 'FAIL  %s: tools/waits_table_test.sh did not pass (exit %d)\n' "$name" "$waits_rc"
    grep -E '^FAIL' "$work/waits-table.log" | head -3 | sed 's/^/        /'
    problems=$((problems + 1))
fi

# 36. the three host_test steps, driven as the run sources them. Each used to be
#     cut out of build-dmg.sh between two markers, so a reworded comment was a
#     change to this suite and the question of what had been launched was left to
#     a grep. tools/host-step.sh holds the three functions now and the run keeps
#     one call site each, pinned below. A hanging stub answers what a grep cannot
#     — the sentence, the stop, the dead process — and an answering stub answers
#     what a grep should not have had to: the argv, the log the stub wrote and the
#     line the run prints back from it.
step_tree="$work/host-steps"
mkdir -p "$step_tree/bin"
cat > "$step_tree/bin/host_test.hang" <<'STUB'
#!/bin/sh
printf '%s\n' "$$" > "$HOST_PID"
exec sleep 20
STUB
cat > "$step_tree/bin/host_test" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" > "$HOST_ARGV"
printf 'host_test: %s\n' "$*"
STUB
chmod +x "$step_tree/bin/host_test" "$step_tree/bin/host_test.hang"
cat > "$step_tree/run.sh" <<'RUN'
set -u
root="$1"; tree="$2"; fn="$3"
. "$root/tools/auval-ceiling.sh"
. "$root/tools/host-step.sh"
host_ceiling="${VOXATL_HOST_CEILING:-600}"
host_test="$tree/bin/host_test"
host_bundles=("$tree/VoxAtl.component" "$tree/VoxAtl.vst3")
ranges_dump="$tree/ranges.tsv"
mkdir -p dist/plugins
step() { printf '== %s\n' "$*"; }
say()  { printf '%s\n' "$*"; }
note() { printf 'NOTE %s\n' "$*"; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }
au_skip() { printf 'SKIP %s: %s\n' "$*"; }
skip_note() { printf 'SKIPNOTE %s: %s\n' "$*"; }
require_headless_start() { :; }
au_not_opened() { printf 'no AU here'; }
"$fn"
RUN

# srun <label> <binary> <function> <ceiling>: the step's own code, run. Leaves its
# status in $src, its output in $tree/out and how long it took in $took.
srun() {
    tree="$work/$1"
    # The stub lands where the step looks for it, which is the run's shape: the
    # binary's path is part of the sentence the step dies with.
    mkdir -p "$tree/bin"
    cp "$step_tree/bin/$2" "$tree/bin/host_test"
    src=0
    local started=$SECONDS
    ( cd "$tree" && HOST_PID="$tree/host.pid" HOST_ARGV="$tree/argv" \
        VOXATL_HOST_CEILING="$4" PATH="$step_tree/bin:$PATH" \
        bash "$step_tree/run.sh" "$root" "$tree" "$3" ) \
        > "$tree/out" 2>&1 || src=$?
    took=$((SECONDS - started))
}

dead() { # dead <pid file>: 0 when nothing from that pid is still running
    local pid; pid="$(cat "$1" 2>/dev/null || true)"
    [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null
}

# The three ceilings: a stub that hangs ends the run, the refusal names the
# command, the ceiling and the log, nothing it started outlives it, and it took
# ceiling-seconds rather than the stub's twenty.
name=host-steps-ranges-ceiling
cases=$((cases + 1))
printf '\n== %s\n' "$name"
srun "$name" host_test.hang ranges_step 1
if [ "$src" -eq 1 ]; then
    printf '  ok    a range dump still running at the ceiling stops the run\n'
else
    printf 'FAIL  %s: the run answered %d instead of stopping (%s)\n' \
        "$name" "$src" "$(tr '\n' '|' < "$tree/out")"
    problems=$((problems + 1))
fi
want="error: host_test was still running after 1s, so the range dump was stopped: $work/$name/bin/host_test --ranges (full log: $work/$name/ranges.tsv)"
if grep -qF "$want" "$tree/out"; then
    printf '  ok    and names what it waited on, how long, which command and its log\n'
else
    printf 'FAIL  %s: the refusal is not "%s" (%s)\n' "$name" "$want" \
        "$(tr '\n' '|' < "$tree/out")"
    problems=$((problems + 1))
fi
if dead "$tree/host.pid"; then
    printf '  ok    and the host_test it started is gone\n'
else
    printf 'FAIL  %s: the host_test it started outlived the ceiling (pid %s)\n' \
        "$name" "$(cat "$tree/host.pid" 2>/dev/null)"
    problems=$((problems + 1))
fi
if [ "$took" -le 6 ]; then
    printf '  ok    and stopped it instead of waiting it out (%ss for a 20s stub)\n' "$took"
else
    printf 'FAIL  %s: the ceiling did not stop it (%ss for a 20s stub)\n' "$name" "$took"
    problems=$((problems + 1))
fi

name=host-steps-host-test-ceiling
cases=$((cases + 1))
printf '\n== %s\n' "$name"
srun "$name" host_test.hang host_test_step 1
if [ "$src" -eq 1 ]; then
    printf '  ok    a host test still running at the ceiling stops the run\n'
else
    printf 'FAIL  %s: the run answered %d instead of stopping (%s)\n' \
        "$name" "$src" "$(tr '\n' '|' < "$tree/out")"
    problems=$((problems + 1))
fi
want="error: the host test was still running after 1s, so it was stopped: $work/$name/bin/host_test (log: /tmp/voxatl-host_test.log)"
if grep -qF "$want" "$tree/out"; then
    printf '  ok    and names what it waited on, how long, which command and its log\n'
else
    printf 'FAIL  %s: the refusal is not "%s" (%s)\n' "$name" "$want" \
        "$(tr '\n' '|' < "$tree/out")"
    problems=$((problems + 1))
fi
if dead "$tree/host.pid"; then
    printf '  ok    and the host_test it started is gone\n'
else
    printf 'FAIL  %s: the host_test it started outlived the ceiling (pid %s)\n' \
        "$name" "$(cat "$tree/host.pid" 2>/dev/null)"
    problems=$((problems + 1))
fi
if [ "$took" -le 6 ]; then
    printf '  ok    and stopped it instead of waiting it out (%ss for a 20s stub)\n' "$took"
else
    printf 'FAIL  %s: the ceiling did not stop it (%ss for a 20s stub)\n' "$name" "$took"
    problems=$((problems + 1))
fi

name=host-steps-state-ceiling
cases=$((cases + 1))
printf '\n== %s\n' "$name"
srun "$name" host_test.hang state_step 1
if [ "$src" -eq 1 ]; then
    printf '  ok    a state round trip still running at the ceiling stops the run\n'
else
    printf 'FAIL  %s: the run answered %d instead of stopping (%s)\n' \
        "$name" "$src" "$(tr '\n' '|' < "$tree/out")"
    problems=$((problems + 1))
fi
want="error: the state round trip was still running after 1s, so it was stopped: $work/$name/bin/host_test --state (log: /tmp/voxatl-host_state.log)"
if grep -qF "$want" "$tree/out"; then
    printf '  ok    and names what it waited on, how long, which command and its log\n'
else
    printf 'FAIL  %s: the refusal is not "%s" (%s)\n' "$name" "$want" \
        "$(tr '\n' '|' < "$tree/out")"
    problems=$((problems + 1))
fi
if dead "$tree/host.pid"; then
    printf '  ok    and the host_test it started is gone\n'
else
    printf 'FAIL  %s: the host_test it started outlived the ceiling (pid %s)\n' \
        "$name" "$(cat "$tree/host.pid" 2>/dev/null)"
    problems=$((problems + 1))
fi
if [ "$took" -le 6 ]; then
    printf '  ok    and stopped it instead of waiting it out (%ss for a 20s stub)\n' "$took"
else
    printf 'FAIL  %s: the ceiling did not stop it (%ss for a 20s stub)\n' "$name" "$took"
    problems=$((problems + 1))
fi

# The two that answer, which is where the command and the log are held: a dropped
# --state, the bundles replaced by one path, or a log moved off /tmp fails here.
name=host-steps-host-test
cases=$((cases + 1))
printf '\n== %s\n' "$name"
srun "$name" host_test host_test_step 10
args="$work/$name/VoxAtl.component $work/$name/VoxAtl.vst3"
if [ "$src" -eq 0 ]; then
    printf '  ok    a host_test that answers passes the step\n'
else
    printf 'FAIL  %s: the step failed a stub that answers (exit %d: %s)\n' \
        "$name" "$src" "$(tr '\n' '|' < "$tree/out")"
    problems=$((problems + 1))
fi
if [ "$(cat "$tree/argv" 2>/dev/null)" = "$args" ]; then
    printf '  ok    and it was launched as: %s\n' "$args"
else
    printf 'FAIL  %s: the step ran "%s", not "%s"\n' "$name" \
        "$(cat "$tree/argv" 2>/dev/null)" "$args"
    problems=$((problems + 1))
fi
if [ -f /tmp/voxatl-host_test.log ] && grep -qxF "host_test: $args" /tmp/voxatl-host_test.log; then
    printf '  ok    and its output is in /tmp/voxatl-host_test.log, the log the run reports\n'
else
    printf 'FAIL  %s: the stub wrote nothing into /tmp/voxatl-host_test.log\n' "$name"
    problems=$((problems + 1))
fi
if grep -qF "host test: host_test: $args" "$tree/out"; then
    printf '  ok    and the run prints that log back under "host test: "\n'
else
    printf 'FAIL  %s: the run did not print the log back (%s)\n' "$name" \
        "$(tr '\n' '|' < "$tree/out")"
    problems=$((problems + 1))
fi

name=host-steps-state
cases=$((cases + 1))
printf '\n== %s\n' "$name"
srun "$name" host_test state_step 10
args="--state $work/$name/VoxAtl.component $work/$name/VoxAtl.vst3"
if [ "$src" -eq 0 ]; then
    printf '  ok    a state round trip that answers passes the step\n'
else
    printf 'FAIL  %s: the step failed a stub that answers (exit %d: %s)\n' \
        "$name" "$src" "$(tr '\n' '|' < "$tree/out")"
    problems=$((problems + 1))
fi
if [ "$(cat "$tree/argv" 2>/dev/null)" = "$args" ]; then
    printf '  ok    and it was launched as: %s\n' "$args"
else
    printf 'FAIL  %s: the step ran "%s", not "%s"\n' "$name" \
        "$(cat "$tree/argv" 2>/dev/null)" "$args"
    problems=$((problems + 1))
fi
if [ -f /tmp/voxatl-host_state.log ] && grep -qxF "host_test: $args" /tmp/voxatl-host_state.log; then
    printf '  ok    and its output is in /tmp/voxatl-host_state.log, the log the run reports\n'
else
    printf 'FAIL  %s: the stub wrote nothing into /tmp/voxatl-host_state.log\n' "$name"
    problems=$((problems + 1))
fi
if grep -qF "state round trip: host_test: $args" "$tree/out"; then
    printf '  ok    and the run prints that log back under "state round trip: "\n'
else
    printf 'FAIL  %s: the run did not print the log back (%s)\n' "$name" \
        "$(tr '\n' '|' < "$tree/out")"
    problems=$((problems + 1))
fi

# And the steps are still the run's: one call site each, and the module sourced.
# This is the shape pin kept as a wiring check now that the code is driven.
name=host-steps-call-sites
cases=$((cases + 1))
printf '\n== %s\n' "$name"
for fn in ranges_step host_test_step state_step; do
    n="$(grep -cE "^[[:space:]]*${fn}[[:space:]]*$" tools/build-dmg.sh || true)"
    if [ "$n" -eq 1 ]; then
        printf '  ok    the run calls %s once\n' "$fn"
    else
        printf 'FAIL  %s: build-dmg.sh calls %s %s time(s), not once\n' "$name" "$fn" "$n"
        problems=$((problems + 1))
    fi
done
if grep -qF '. "$root/tools/host-step.sh"' tools/build-dmg.sh; then
    printf '  ok    and sources the module those calls need\n'
else
    printf 'FAIL  %s: build-dmg.sh does not source tools/host-step.sh\n' "$name"
    problems=$((problems + 1))
fi

# 41. what a kill leaves, recovered at startup. Neither tool can run a trap once
#     it has been killed, so the only place to clean up is the next run's mount
#     table: a volume left at one of this tree's own TMPDIR names is detached and
#     its directory removed when it is older than half an hour, and a fresh one
#     left to the run that owns it, because two jobs can share a runner.
name=stale-mounts-after-a-kill
cases=$((cases + 1))
printf '\n== %s\n' "$name"
stale_tree="$work/stale"
mkdir -p "$stale_tree/bin" "$tmp_root/voxatl-verify.OLDRUN" \
    "$tmp_root/voxatl-verify.NEWRUN" "$tmp_root/voxatl-vtest.OLDDIR" \
    "$tmp_root/voxatl-vtest.DEADRUN/vol" "$tmp_root/voxatl-vtest.LIVERUN/vol"
touch -t 202001010000 "$tmp_root/voxatl-verify.OLDRUN" "$tmp_root/voxatl-vtest.OLDDIR"
# A pid that has been reaped: a live run's file names a live process, a killed
# run's names one that is gone, and that is what makes a fresh mount stale.
( : ) & dead_pid=$!; wait "$dead_pid" 2>/dev/null || true
printf '%s\n' "$dead_pid" > "$tmp_root/voxatl-vtest.DEADRUN/.running"
printf '%s\n' "$$" > "$tmp_root/voxatl-vtest.LIVERUN/.running"
cat > "$stale_tree/bin/hdiutil" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$STALE_CALLS"
exit 0
STUB
chmod +x "$stale_tree/bin/hdiutil"
# One aged and one fresh of this tree's names, one fresh mount whose fixture
# tree is gone — the one the next run meets as a failed attach — and one that
# belongs to somebody else: the sweep is held to its own prefixes as well as to
# the age and to whether there is a tree left to be using the mount.
printf '%s\n' \
    "/dev/disk9s1 on $tmp_root/voxatl-verify.OLDRUN (hfs, local, read-only, nobrowse)" \
    "/dev/disk9s2 on $tmp_root/voxatl-verify.NEWRUN (hfs, local, read-only, nobrowse)" \
    "/dev/disk9s4 on $tmp_root/voxatl-vtest.GONETREE/vol (hfs, local, read-only, nobrowse)" \
    "/dev/disk9s5 on $tmp_root/voxatl-vtest.DEADRUN/vol (hfs, local, read-only, nobrowse)" \
    "/dev/disk9s6 on $tmp_root/voxatl-vtest.LIVERUN/vol (hfs, local, read-only, nobrowse)" \
    "/dev/disk9s3 on /Volumes/Somewhere (hfs, local)" > "$stale_tree/mounts"
: > "$stale_tree/calls"
# What a killed run's watcher leaves in its tree, which is what says where the
# kill stopped it.
printf 'stopped without finishing at image case the one it died in, after 12s\n' \
    > "$tmp_root/voxatl-vtest.DEADRUN/killed-at"
# In a subshell: the stub's hdiutil must not stay on PATH for the image cases.
( STALE_CALLS="$stale_tree/calls" PATH="$stale_tree/bin:$PATH" \
    sweep_stale "$stale_tree/mounts" ) 2> "$stale_tree/notes"
if grep -qxF "detach $tmp_root/voxatl-verify.OLDRUN -force" "$stale_tree/calls"; then
    printf '  ok    a mount left by a killed run is detached\n'
else
    printf 'FAIL  %s: the stale mount was left alone (calls: %s)\n' "$name" \
        "$(tr '\n' ' ' < "$stale_tree/calls")"
    problems=$((problems + 1))
fi
if [ ! -d "$tmp_root/voxatl-verify.OLDRUN" ]; then
    printf '  ok    and its mountpoint removed\n'
else
    printf 'FAIL  %s: the stale mountpoint is still there\n' "$name"
    problems=$((problems + 1))
fi
if [ -d "$tmp_root/voxatl-verify.NEWRUN" ] && ! grep -qF 'NEWRUN' "$stale_tree/calls"; then
    printf '  ok    a fresh mount is left to the run that owns it\n'
else
    printf 'FAIL  %s: a fresh mount was taken for a killed run\n' "$name"
    problems=$((problems + 1))
fi
if grep -qxF "detach $tmp_root/voxatl-vtest.GONETREE/vol -force" "$stale_tree/calls"; then
    printf '  ok    and a fresh mount whose fixture tree is gone is detached\n'
else
    printf 'FAIL  %s: a mount with no fixture tree was left attached (calls: %s)\n' \
        "$name" "$(tr '\n' ' ' < "$stale_tree/calls")"
    problems=$((problems + 1))
fi
if grep -qxF "detach $tmp_root/voxatl-vtest.DEADRUN/vol -force" "$stale_tree/calls" \
        && [ ! -d "$tmp_root/voxatl-vtest.DEADRUN" ]; then
    printf '  ok    a fresh mount whose owning run is dead is detached, and its tree removed\n'
else
    printf 'FAIL  %s: a dead run kept its mount until the age guard (calls: %s)\n' \
        "$name" "$(tr '\n' ' ' < "$stale_tree/calls")"
    problems=$((problems + 1))
fi
if grep -Fq 'stopped without finishing at image case the one it died in' "$stale_tree/notes"; then
    printf '  ok    and says which case the killed run had reached\n'
else
    printf 'FAIL  %s: the tree was removed without saying where the run stopped (%s)\n' \
        "$name" "$(tr '\n' ' ' < "$stale_tree/notes")"
    problems=$((problems + 1))
fi
if [ -d "$tmp_root/voxatl-vtest.LIVERUN" ] \
        && ! grep -qF 'LIVERUN' "$stale_tree/calls"; then
    printf '  ok    and a live run on the same runner keeps its mount and its tree\n'
else
    printf 'FAIL  %s: a live run was detached (calls: %s)\n' "$name" \
        "$(tr '\n' ' ' < "$stale_tree/calls")"
    problems=$((problems + 1))
fi
rm -rf "$tmp_root/voxatl-vtest.LIVERUN"
if [ ! -d "$tmp_root/voxatl-vtest.OLDDIR" ]; then
    printf '  ok    and a work directory a killed run left is removed\n'
else
    printf 'FAIL  %s: the stale work directory is still there\n' "$name"
    problems=$((problems + 1))
fi
if grep -qx 'sweep_stale' tools/packaging_gates_test.sh; then
    printf '  ok    and the sweep runs at startup, before this run mounts anything\n'
else
    printf 'FAIL  %s: nothing calls the sweep, so a killed run is still nobody'\''s\n' "$name"
    problems=$((problems + 1))
fi
if ! grep -qF 'Volumes/Somewhere' "$stale_tree/calls"; then
    printf '  ok    and nothing outside this tree'\''s own names is touched\n'
else
    printf 'FAIL  %s: a mount outside this tree was detached\n' "$name"
    problems=$((problems + 1))
fi
rm -rf "$tmp_root/voxatl-verify.NEWRUN"

# 42. a run that is killed says where it stopped. SIGKILL runs no trap and a
#     cancelled job takes the process group, but the watcher is a child of its
#     own: it watches the pid that owns the work directory and, once that is
#     gone, names the case the run had reached — on the same stderr the cases
#     log to, and in the tree the next run's sweep reports and removes. A run
#     that reaches its summary stops it first, and a stopped watcher is silent.
name=supervised-death
cases=$((cases + 1))
printf '\n== %s\n' "$name"
supdir="$work/supervised"
mkdir -p "$supdir"
printf 'image case the one it died in\n' > "$supdir/where"
sleep 30 & doomed=$!
epoch="$(date +%s)"
( supervise "$supdir" "$doomed" 1 "$epoch" ) 2> "$supdir/notes" &
watcher=$!
# It looks once at a live owner, then the owner goes away: the next look is the
# one that speaks, so the sleep covers one interval on either side.
sleep 2
kill "$doomed" 2>/dev/null || true
wait "$doomed" 2>/dev/null || true
sleep 2
wait "$watcher" 2>/dev/null || true
if grep -Fq 'stopped without finishing, at image case the one it died in' "$supdir/notes" \
    && grep -Fq 'stopped without finishing at image case the one it died in' \
        "$supdir/killed-at"; then
    printf '  ok    a killed run leaves the case it had reached, on the log and in its tree\n'
else
    printf 'FAIL  %s: the watcher recorded no death (%s)\n' "$name" \
        "$(tr '\n' ' ' < "$supdir/notes")"
    problems=$((problems + 1))
fi
( supervise "$supdir" "$$" 1 "$epoch" ) 2> "$supdir/quiet" &
quiet=$!
sleep 1
kill "$quiet" 2>/dev/null || true
wait "$quiet" 2>/dev/null || true
if [ -s "$supdir/quiet" ]; then
    printf 'FAIL  %s: a stopped watcher announced a death it never saw (%s)\n' "$name" \
        "$(tr '\n' ' ' < "$supdir/quiet")"
    problems=$((problems + 1))
else
    printf '  ok    and a watcher stopped at the end of a run says nothing\n'
fi

# 39. the ceiling stops the group, not only the child. host_test opens a host and
#     a plug-in scan can start a second process, so a step that killed just what
#     it launched left the rest running under a run that had already reported it
#     gave up. The poll is run here on a stub that spawns a grandchild and waits —
#     the shape of a range dump — and both pids have to be gone when it returns.
name=ceiling-stops-the-group
cases=$((cases + 1))
printf '\n== %s\n' "$name"
group_tree="$work/ceiling-group"
mkdir -p "$group_tree"
cat > "$group_tree/spawn.sh" <<'STUB'
#!/bin/sh
# Written before the sleep is spawned, so a case that never started one reads an
# empty file rather than the silence of a process that was never there.
printf '%s\n' "$$" > "$CHILD_PID"
sleep 30 &
printf '%s\n' "$!" > "$GRANDCHILD_PID"
wait
STUB
chmod +x "$group_tree/spawn.sh"
cat > "$group_tree/run.sh" <<'RUN'
set -u
root="$1"; tree="$2"; ceiling="$3"
. "$root/tools/auval-ceiling.sh"
run_within_ceiling "$ceiling" "$tree/log" "$tree/spawn.sh"
printf 'ceiling %s\n' "$?"
RUN
# The ceiling's clock starts when the command is forked, so a loaded machine can
# reach it before the stub's first line — five runs in six did at a 1s ceiling,
# with an empty log and no pid files, while the poll still reported a stop. A run
# that stopped a stub which never spoke proves nothing about the group, so the
# launch is repeated with the ceiling doubled until the stub speaks; failing to
# speak at 12s is not a slow machine. The windows are collected as they are
# tried, because a red line saying "never wrote the pid" is only useful with the
# one number that separates a slow machine from a broken fixture.
group_ceiling=3
group_try=1
group_windows=""
while :; do
    group_windows="$group_windows ${group_ceiling}s"
    rm -f "$group_tree/child.pid" "$group_tree/grandchild.pid"
    group_status=0
    group_start=$SECONDS
    ( cd "$group_tree" && CHILD_PID="$group_tree/child.pid" \
        GRANDCHILD_PID="$group_tree/grandchild.pid" \
        bash "$group_tree/run.sh" "$root" "$group_tree" "$group_ceiling" ) \
        > "$group_tree/out" 2>&1 || group_status=$?
    group_wait=$((SECONDS - group_start))
    # Which of the poll's two branches answered, kept for the pids below: a
    # ceiling that fired and a command that finished on its own leave the same
    # empty files and need different sentences.
    if grep -qx 'ceiling 0' "$group_tree/out"; then
        group_mode=finished
    else
        group_mode=stopped
    fi
    if [ -s "$group_tree/child.pid" ] && [ -s "$group_tree/grandchild.pid" ]; then
        break
    fi
    [ "$group_try" -ge 3 ] && break
    printf '  note:  the stub had not spoken at a %ss ceiling; launched again\n' \
        "$group_ceiling"
    group_try=$((group_try + 1))
    group_ceiling=$((group_ceiling * 2))
done
if [ "$group_status" -eq 0 ] && grep -qx 'ceiling 2' "$group_tree/out"; then
    printf '  ok    a command still running at its ceiling is stopped, and says so\n'
else
    # Which branch did not fire, in the poll's own terms: 2 is the ceiling, 0 a
    # command that finished on its own, which this stub cannot do, and no line at
    # all is run.sh dying before it printed one.
    printf 'FAIL  %s: the ceiling branch did not fire: the run answered %d (%s)\n' \
        "$name" "$group_status" "$(tr '\n' '|' < "$group_tree/out")"
    problems=$((problems + 1))
fi
# The grandchild is reparented when its parent is killed, so it is given a moment
# to be reaped and leave the process table rather than read as alive while it is
# a zombie nothing has claimed yet.
gone() { # gone <pid>: up to three seconds for the pid to disappear
    local i=0
    while [ "$i" -lt 30 ] && kill -0 "$1" 2>/dev/null; do
        sleep 0.1
        i=$((i + 1))
    done
    ! kill -0 "$1" 2>/dev/null
}
for role in child grandchild; do
    pid="$(cat "$group_tree/$role.pid" 2>/dev/null || true)"
    if [ -z "$pid" ]; then
        # A pid the stub never wrote is a case that proves nothing, not a process
        # that survived — and the two ways that happens are different repairs, so
        # the poll's branch decides the sentence. A command that finished on its
        # own ran and wrote nothing, which is the fixture being wrong; a ceiling
        # that fired stopped it between the fork and its first line, which is the
        # fixture losing its race with its own clock, named with every window it
        # was given.
        if [ "$group_mode" = finished ]; then
            printf 'FAIL  %s: the stub finished on its own without writing the\n' \
                "$name"
            printf '      %s pid — the fixture started nothing to ask about,\n' \
                "$role"
            printf '      and the ceiling never fired\n'
        else
            printf 'FAIL  %s: the stub never wrote the %s pid, so nothing about\n' \
                "$name" "$role"
            printf '      the group was proved: the ceiling stopped it between\n'
            printf '      the fork and its first line, after %d launch(es) at%s\n' \
                "$group_try" "$group_windows"
        fi
        problems=$((problems + 1))
    elif gone "$pid"; then
        printf '  ok    the %s it started is gone\n' "$role"
    else
        printf 'FAIL  %s: the %s outlived the ceiling (pid %s, window %ss)\n' \
            "$name" "$role" "$pid" "$group_ceiling"
        problems=$((problems + 1))
    fi
done
if [ "$group_wait" -le $((group_ceiling + 3)) ]; then
    printf '  ok    it stopped the pair instead of waiting it out (%ss for a 30s stub)\n' \
        "$group_wait"
else
    printf 'FAIL  %s: the ceiling did not stop the group (%ss for a 30s stub,\n' \
        "$name" "$group_wait"
    printf '      window %ss)\n' "$group_ceiling"
    problems=$((problems + 1))
fi

# 39b. a command that ignores the TERM. The stop is a TERM to the group, and a
#      suite whose trap caught it — or scans that keep coming back — would hold
#      the pass that gave up on it for as long as it chose to run.
#      RUN_KILL_AFTER gives the group that many seconds to leave and then kills
#      it: tools/packaging_check.sh sets five, and the run leaves it at 0 so
#      nothing changes for build-dmg.sh. Two controls: the clock, because a
#      TERM-only poll waits out the stub's own 30s; and the pid, because a
#      ceiling that fires before the stub starts would stop something that never
#      ran — the same race case 39 answers by retrying, and here it is retried
#      rather than noted, since a note left the case passing on nothing.
name=ceiling-kills-a-stubborn-group
cases=$((cases + 1))
printf '\n== %s\n' "$name"
stubborn_tree="$work/ceiling-stubborn"
mkdir -p "$stubborn_tree"
cat > "$stubborn_tree/stubborn.sh" <<'STUB'
#!/bin/sh
trap '' TERM
printf '%s\n' "$$" > "$CHILD_PID"
sleep 30
STUB
chmod +x "$stubborn_tree/stubborn.sh"
cat > "$stubborn_tree/run.sh" <<'RUN'
set -u
root="$1"; tree="$2"; ceiling="$3"
. "$root/tools/auval-ceiling.sh"
RUN_KILL_AFTER=2
run_within_ceiling "$ceiling" "$tree/log" "$tree/stubborn.sh"
printf 'ceiling %s\n' "$?"
RUN
stubborn_ceiling=2
stubborn_try=1
stubborn_windows=""
while :; do
    stubborn_windows="$stubborn_windows ${stubborn_ceiling}s"
    rm -f "$stubborn_tree/child.pid"
    stubborn_status=0
    stubborn_start=$SECONDS
    ( cd "$stubborn_tree" && CHILD_PID="$stubborn_tree/child.pid" \
        bash "$stubborn_tree/run.sh" "$root" "$stubborn_tree" "$stubborn_ceiling" ) \
        > "$stubborn_tree/out" 2>&1 || stubborn_status=$?
    stubborn_wait=$((SECONDS - stubborn_start))
    [ -s "$stubborn_tree/child.pid" ] && break
    [ "$stubborn_try" -ge 3 ] && break
    printf '  note:  the stub had not spoken at a %ss ceiling; launched again\n' \
        "$stubborn_ceiling"
    stubborn_try=$((stubborn_try + 1))
    stubborn_ceiling=$((stubborn_ceiling * 2))
done
if grep -qx 'ceiling 2' "$stubborn_tree/out"; then
    printf '  ok    a command that ignores TERM is still stopped\n'
else
    printf 'FAIL  %s: the ceiling branch did not fire: the run answered %d (%s)\n' \
        "$name" "$stubborn_status" "$(tr '\n' '|' < "$stubborn_tree/out")"
    problems=$((problems + 1))
fi
# The ceiling plus the 2s kill come to two seconds more than the ceiling; the
# bound leaves a further four for the poll's own sleep and a loaded launch, and
# what it separates is that from a TERM-only poll still waiting out the 30s stub.
if [ "$stubborn_wait" -le $((stubborn_ceiling + 6)) ]; then
    printf '  ok    it killed the group rather than waiting it out (%ss for a 30s stub)\n' \
        "$stubborn_wait"
else
    printf 'FAIL  %s: a TERM-ignoring group was waited out (%ss for a 30s stub\n' \
        "$name" "$stubborn_wait"
    printf '      with a %ss ceiling and a 2s kill)\n' "$stubborn_ceiling"
    problems=$((problems + 1))
fi
stubborn_pid="$(cat "$stubborn_tree/child.pid" 2>/dev/null || true)"
if [ -z "$stubborn_pid" ]; then
    # Not a note: without the pid the case never ran the stub, so nothing about
    # ignoring TERM was proved and a green line here would be a lie.
    printf 'FAIL  %s: the stub never spoke, so nothing was killed: after %d\n' \
        "$name" "$stubborn_try"
    printf '      launch(es) at%s\n' "$stubborn_windows"
    problems=$((problems + 1))
elif gone "$stubborn_pid"; then
    printf '  ok    and the process that ignored the signal is gone\n'
else
    printf 'FAIL  %s: the TERM-ignoring pid outlived the kill (%s)\n' \
        "$name" "$stubborn_pid"
    problems=$((problems + 1))
fi

# 32b. a command that finishes while something it started is still running. The
#      ceiling is never reached, so the poll answers 0 — and before this case that
#      pass stood over a grandchild still holding whatever the step had touched.
#      The group is swept on a normal exit too; the survivor is named on stderr and
#      the exit status does not change, because callers read a non-zero answer as
#      the ceiling and a timeout would name the wrong failure. The control at the
#      end is what keeps the notice meaningful: a command that leaves nothing says
#      nothing, or every run would print it.
name=leaves-a-child-behind
cases=$((cases + 1))
printf '\n== %s\n' "$name"
leave_tree="$work/leave-group"
mkdir -p "$leave_tree"
cat > "$leave_tree/exit.sh" <<'STUB'
#!/bin/sh
sleep 30 &
printf '%s\n' "$!" > "$GRANDCHILD_PID"
exit 0
STUB
chmod +x "$leave_tree/exit.sh"
cat > "$leave_tree/run.sh" <<'RUN'
set -u
root="$1"; tree="$2"
. "$root/tools/auval-ceiling.sh"
run_within_ceiling 10 "$tree/log" "$tree/exit.sh"
printf 'ceiling %s\n' "$?"
RUN
leave_status=0
( cd "$leave_tree" && GRANDCHILD_PID="$leave_tree/grandchild.pid" \
    bash "$leave_tree/run.sh" "$root" "$leave_tree" ) > "$leave_tree/out" 2>&1 \
    || leave_status=$?
if [ "$leave_status" -eq 0 ] && grep -qx 'ceiling 0' "$leave_tree/out"; then
    printf '  ok    a command that exits on its own is a pass, not a ceiling stop\n'
else
    printf 'FAIL  %s: the poll answered %d (%s)\n' "$name" "$leave_status" \
        "$(tr '\n' '|' < "$leave_tree/out")"
    problems=$((problems + 1))
fi
pid="$(cat "$leave_tree/grandchild.pid" 2>/dev/null || true)"
if [ -z "$pid" ]; then
    printf 'FAIL  %s: the stub never wrote the grandchild pid, so the case proved nothing\n' "$name"
    problems=$((problems + 1))
elif gone "$pid"; then
    printf '  ok    and the grandchild it left is stopped before the pass is reported\n'
else
    printf 'FAIL  %s: the grandchild outlived a command that had already exited (pid %s)\n' \
        "$name" "$pid"
    problems=$((problems + 1))
fi
if grep -q 'note: the command exited with 1 process(es) still running' "$leave_tree/out"; then
    printf '  ok    and the survivor is named, so a leak is visible rather than swept quietly\n'
else
    printf 'FAIL  %s: the swept survivor is not reported (%s)\n' "$name" \
        "$(tr '\n' '|' < "$leave_tree/out")"
    problems=$((problems + 1))
fi
cat > "$leave_tree/clean.sh" <<'STUB'
#!/bin/sh
exit 0
STUB
chmod +x "$leave_tree/clean.sh"
cat > "$leave_tree/clean-run.sh" <<'RUN'
set -u
root="$1"; tree="$2"
. "$root/tools/auval-ceiling.sh"
run_within_ceiling 10 "$tree/clean.log" "$tree/clean.sh"
printf 'ceiling %s\n' "$?"
RUN
clean_status=0
( cd "$leave_tree" && bash "$leave_tree/clean-run.sh" "$root" "$leave_tree" ) \
    > "$leave_tree/clean.out" 2>&1 || clean_status=$?
if [ "$clean_status" -eq 0 ] && grep -qx 'ceiling 0' "$leave_tree/clean.out" \
        && ! grep -q 'note:' "$leave_tree/clean.out"; then
    printf '  ok    and a command that leaves nothing prints no notice\n'
else
    printf 'FAIL  %s: a clean exit reported a survivor or failed (%s)\n' "$name" \
        "$(tr '\n' '|' < "$leave_tree/clean.out")"
    problems=$((problems + 1))
fi

fi

if [ "$images" = 1 ]; then

# 33. a release image that is ad-hoc. The verifier says what it sees either way;
#     what --release adds is that seeing it is not enough — an ad-hoc image runs on
#     the Mac that built it, and a release is a Developer ID signature with the
#     ticket stapled. build-dmg.sh passes the flag when it is asked to notarise,
#     so this is the difference between an image and a release image.
begin release-refuses-adhoc
volume
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish_args=--release
finish
expect_rc 1
want "ok    the record says ad-hoc and the image names no signer"
want "FAIL  the record says ad-hoc, so this image runs only on the Mac that built it"
# The flag after the image is a typo; dropped, it would report the pass the flag
# exists to prevent, so the call is refused instead.
misuse=0
PATH="$stub:$PATH" bash "$script" "$img" --release > "$case_dir/misuse.log" 2>&1 || misuse=$?
if [ "$misuse" -eq 2 ] && grep -Fq 'usage: verify-image.sh [--release] <image.dmg>' "$case_dir/misuse.log"; then
    printf '  ok    a flag after the image is a usage error, not a plain check\n'
else
    printf 'FAIL  %s: a trailing --release answered %d instead of refusing the call\n' "$name" "$misuse"
    problems=$((problems + 1))
fi

# 34. the same flag on an image that is a release one: a Developer ID the record
#     names, a signature that matches it and the ticket stapled. Without this case
#     a --release that refused everything would read as a working gate.
begin release-accepts-dev-id
volume
STUB_SIGNER="$dev_id"
STUB_TEAM_DEFAULT="$record_team"
record "$vol/CHECKS.txt" "$dev_id" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish_args=--release
finish
expect_rc 0
expect_zero_failures
want "ok    the image is signed by $dev_id"
want "ok    the image carries its notarisation ticket"

# 34b. the case that put the verifier on release-check.yml's dispatch half: a
#      record naming a Developer ID, a signature that matches it, and an image
#      nobody stapled. Every seal and Gatekeeper answer passes — a notarised image
#      that was never stapled opens on a Mac that can reach Apple and fails on a
#      downloader's — so the ticket is the only thing that can refuse it.
begin release-refuses-unstapled
volume
STUB_SIGNER="$dev_id"
STUB_TEAM_DEFAULT="$record_team"
STUB_TICKET=missing
record "$vol/CHECKS.txt" "$dev_id" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish_args=--release
finish
expect_rc 1
want "ok    the image is signed by $dev_id"
want "FAIL  the image carries no notarisation ticket (VoxAtl.dmg does not have a ticket stapled to it)"

# 35. a file at the root that nothing reads. The bundle rule looks for bundles, so
#     a .DS_Store, a forgotten script or an old helper used to ride in the image
#     unread; the root is now held to the list of entries a reader and the installer
#     use, and this is what a stray outside that list answers.
begin root-stray-file
volume
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
# A hidden file and a visible one. .DS_Store is the name this happens with in
# life, but writing it is macOS's business — it has gone missing between the
# write and the mount often enough to make a flaky case — and the rule is about
# names nothing reads, hidden or not, so the fixture uses one of each.
printf 'finder bookkeeping\n' > "$vol/.leftover"
printf '#!/bin/sh\necho leftover\n' > "$vol/old-helper.command"
finish
expect_rc 1
want "ok    the image carries no bundle but the AU and the VST3"
want "FAIL  the volume's root holds .leftover"
want "old-helper.command"

# 36. a name the root list used to allow. .Trashes, .fseventsd, .Spotlight-V100,
#     .TemporaryItems and .apdisk were listed so a writable mount could not fail an
#     image nobody had touched; the image ships what build-dmg.sh stages and
#     nothing else, so a directory with one of those names is planted, and refused
#     like any other stray. The fixture makes it with mkdir, not a Finder visit, so
#     the case cannot depend on a machine's FSEvents daemon.
begin root-planted-system-dir
volume
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
mkdir "$vol/.Trashes"
printf 'junk\n' > "$vol/.Trashes/501"
finish
expect_rc 1
want "ok    the image carries no bundle but the AU and the VST3"
want "FAIL  the volume's root holds .Trashes"

# 37. a root short of an entry the run stages. The comparison used to be
#     one-sided — only names the volume had and nothing staged were refused — so
#     an image whose READ ME FIRST.txt never reached the volume passed this check,
#     and no check below opened the file to notice it was not there. Both
#     directions are read now, and the missing one is named the same way.
begin root-missing-entry
volume
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
rm "$vol/READ ME FIRST.txt"
finish
expect_rc 1
want "ok    the image carries no bundle but the AU and the VST3"
want "FAIL  the volume's root is missing READ ME FIRST.txt"

fi

if [ "$runs" = 1 ]; then

# 38. what a failed run leaves behind. Every message build-dmg.sh dies with names
#     a log, and two of the places those logs live are gone by the time anyone
#     reads it: the work directory its exit trap deletes, and /tmp, which a hosted
#     runner discards with the machine. The cleanup that copies them out is
#     extracted and run at both exits, so a green run keeping nothing and a failed
#     one keeping its own logs are both executed rather than read.
name=build-dmg-keeps-logs
cases=$((cases + 1))
printf '\n== %s\n' "$name"
logs_tree="$work/kept-logs"
mkdir -p "$logs_tree"
# Each bounded by its own margin `}`: discard_old_logs sits with the preflight, the
# other two with the trap, and none holds a brace of its own, so a rewrite that
# loses one leaves a short extraction rather than the rest of the file.
awk '/^discard_old_logs\(\) \{/ {on=1} on {print} on && /^\}$/ {exit}' \
    tools/build-dmg.sh > "$logs_tree/cleanup.sh"
awk '/^keep_logs\(\) \{/ {on=1} on {print} on && /^\}$/ {if (++closed == 2) exit}' \
    tools/build-dmg.sh >> "$logs_tree/cleanup.sh"
# The list keep_logs keeps against is the run's own step()'s, not a fixture's
# idea of one, so the function that writes it is extracted too: a case below
# writes a log, calls this, and writes the log that fails.
awk '/^step\(\) \{/ {on=1} on {print} on && /^\}$/ {exit}' \
    tools/build-dmg.sh >> "$logs_tree/cleanup.sh"
# The trap writes the record and then copies it out, so the writer comes out of
# the run too, and the manifest is built from the sentence die() recorded: all of
# them the run's own code rather than a fixture's idea of it.
awk '/^write_failure_manifest\(\) \{/ {on=1} on {print} on && /^\}$/ {exit}' \
    tools/build-dmg.sh >> "$logs_tree/cleanup.sh"
awk '/^write_record\(\) \{/ {on=1} on {print} on && /^\}$/ {exit}' \
    tools/build-dmg.sh >> "$logs_tree/cleanup.sh"
awk '/^die\(\)/ {on=1} on {print} on && /^\}$/ {exit}' \
    tools/build-dmg.sh >> "$logs_tree/cleanup.sh"
# The ERR trap's pair comes out with them: the trap is what records the command a
# stop happened at, and the manifest reads what it wrote.
awk '/^failed_at\(\) \{/ {on=1} on {print} on && /^\}$/ {exit}' \
    tools/build-dmg.sh >> "$logs_tree/cleanup.sh"
awk '/^watch_failures\(\) \{/ {on=1} on {print} on && /^\}$/ {exit}' \
    tools/build-dmg.sh >> "$logs_tree/cleanup.sh"
if [ "$(tail -1 "$logs_tree/cleanup.sh")" = '}' ] \
    && grep -q '^discard_old_logs() {' "$logs_tree/cleanup.sh" \
    && grep -q '^keep_logs() {' "$logs_tree/cleanup.sh" \
    && grep -q '^run_cleanup() {' "$logs_tree/cleanup.sh" \
    && grep -q '^step() {' "$logs_tree/cleanup.sh" \
    && grep -q '^write_failure_manifest() {' "$logs_tree/cleanup.sh" \
    && grep -q '^write_record() {' "$logs_tree/cleanup.sh" \
    && grep -q '^failed_at() {' "$logs_tree/cleanup.sh" \
    && grep -q '^watch_failures() {' "$logs_tree/cleanup.sh" \
    && grep -q '^die()' "$logs_tree/cleanup.sh"; then
    printf '  ok    the cleanup, its manifest, the step, the die and the trap\n'
    printf '        come out of %s\n' build-dmg.sh
else
    printf 'FAIL  %s: a function the trap runs did not come out of build-dmg.sh\n' "$name"
    problems=$((problems + 1))
fi
# The flag is only honest at the very end: set any earlier, a run that died after
# it would keep nothing, which is the failure this case exists for.
last_line="$(awk 'NF { line = $0 } END { print line }' tools/build-dmg.sh)"
if grep -Fq "legacy_swap_traps 'run_cleanup' failure_status" tools/build-dmg.sh \
    && [ "$last_line" = 'build_ok=1' ]; then
    printf '  ok    and the exit trap runs it, and only the last line says the run finished\n'
else
    printf 'FAIL  %s: the trap does not run the cleanup, or build_ok=1 is not the last line (%s)\n' \
        "$name" "${last_line:-empty}"
    problems=$((problems + 1))
fi
cat > "$logs_tree/run.sh" <<'RUN'
set -u
root="$1"; tree="$2"; build_ok="$3"; between="${4:-}"
step_name="${5:-the check that failed}"; failure_status="${6:-1}"
# The seventh argument is the word errexit: the cases that stop at a command run
# under the run's own `set -e`.
# What the run's own functions expect on the way in: the tool list step() reads,
# the list of logs it begins with, the record line the manifest prints and the
# arguments the run was given. The status is the trap's, which reads it before
# the restore runs; a case that writes no sentence is a run that stopped without
# one, and the status alone says whether a signal or a failed command did it.
workdir="$tree/workdir"; logs_before="$workdir/logs-before"; tools_ran="$tree/tools-ran"
# The directory the run keeps a failure in: step() makes it and leaves the marker
# there, so the fixture hands the functions the same path the run computes.
kept_dir="${VOXATL_LOG_DIR:-$root/dist/logs}"
record_file="$workdir/record"
record_state="commit         0123456789ab"
run_arguments="--install-here --no-checks"
# fingerprint is the run's hasher for the record's builder line; a stub keeps the
# fixture from reading this checkout.
fingerprint() { printf '000000000000'; }
: > "$tools_ran"
. "$tree/cleanup.sh"
discard_old_logs
# The run's own errexit, for the cases that stop at a command: `set -e` is what
# ends the shell there, and the ERR trap the run arms is what records the command
# it ended at. The exit trap hands run_cleanup the status the shell was leaving
# with, the way legacy_swap_traps does for the real run.
if [ "${7:-}" = errexit ]; then
    set -eE
    watch_failures
    trap 'failure_status=$?; run_cleanup' EXIT
fi
# The step begins here, so the logs already there are the ones it may not hand
# over. A case that needs a check to pass before the step that fails — or a step
# boundary of its own — sources a script here and writes the logs itself.
step "$step_name"
[ -z "$between" ] || . "$between"
run_cleanup
RUN
# d. a run that died before it wrote a log. The directory exists anyway — step()
#    made it for the marker — so what this leaves is the manifest alone: the
#    marker goes with the trap that runs, and the file an earlier failure left is
#    gone rather than renamed to this run. Before the /tmp fixture below exists,
#    so this step begins with whatever old logs are there and writes none.
early="$logs_tree/early"
mkdir -p "$early/workdir"
cp "$logs_tree/cleanup.sh" "$early/"
mkdir -p "$early/fakeroot/dist/logs"
printf 'an earlier failure\n' > "$early/fakeroot/dist/logs/earlier-failure.log"
early_rc=0
bash "$logs_tree/run.sh" "$early/fakeroot" "$early" 0 > "$early/out" 2>&1 || early_rc=$?
early_kept=""
if [ -d "$early/fakeroot/dist/logs" ]; then
    early_kept="$(ls "$early/fakeroot/dist/logs" | tr '\n' ' ')"
fi
if [ "$early_rc" -eq 0 ] && [ "$early_kept" = 'failure.txt ' ] \
    && ! grep -Fq 'logs kept in' "$early/out"; then
    printf '  ok    and a failure with no log leaves the manifest, with no marker beside it\n'
else
    printf 'FAIL  %s: a run with no logs kept %s (%s)\n' "$name" \
        "${early_kept:-nothing}" "$(tr '\n' '|' < "$early/out")"
    problems=$((problems + 1))
fi
# Leftovers from an earlier run of this suite go first: each case rewrites its
# logs with the same bytes, and a snapshot of what a file holds cannot tell that
# from a file nothing touched. Case f puts its own leftover back deliberately.
rm -f /tmp/voxatl-fixture.stale.log /tmp/voxatl-fixture.run.log \
      /tmp/voxatl-fixture.parity.log /tmp/voxatl-fixture.host_test.log \
      /tmp/voxatl-fixture.rewritten.log
# A /tmp log from a build that has already been read: the failing step finds it
# exactly as it was, so it is not this one's failure and must not be uploaded as
# one.
stale_log="/tmp/voxatl-fixture.stale.log"
fresh_log="/tmp/voxatl-fixture.run.log"
export fresh_log
printf 'an earlier run\n' > "$stale_log"
touch -t 201901010000 "$stale_log"
# The logs a failing step writes — written after step() has listed what was
# already there, as every check in the run writes its own after the step begins.
cat > "$logs_tree/between-logs.sh" <<'BETWEEN'
printf 'auval said no\n'          > "$workdir/auval.log"
printf '10.11 auval said no\n'    > "$workdir/legacy-auval.log"
printf 'no answer from Rosetta\n' > "$workdir/intel-probe.log"
printf 'this run\n'               > "$fresh_log"
BETWEEN
make_run() { # make_run <dir>: a work directory and the cleanup, no logs yet
    rm -rf "$1"
    mkdir -p "$1/workdir"
    cp "$logs_tree/cleanup.sh" "$1/"
}
# a. a run that failed leaves its logs where the workflow uploads them — and
#    only this run's, so a log one from an earlier failure is not handed over as
#    if it were this run's diagnosis.
failed="$logs_tree/failed"
make_run "$failed"
mkdir -p "$failed/fakeroot/dist/logs"
printf 'an earlier failure\n' > "$failed/fakeroot/dist/logs/earlier-failure.log"
kept_rc=0
VOXATL_LOG_DIR= bash "$logs_tree/run.sh" "$failed/fakeroot" "$failed" 0 \
    "$logs_tree/between-logs.sh" > "$failed/out" 2>&1 || kept_rc=$?
kept="$failed/fakeroot/dist/logs"
if [ "$kept_rc" -eq 0 ] && [ ! -e "$failed/workdir" ]; then
    printf '  ok    a failed run cleans up through the trap and stops saying so at 0\n'
else
    printf 'FAIL  %s: the cleanup answered %d or left the work directory (%s)\n' \
        "$name" "$kept_rc" "$(tr '\n' '|' < "$failed/out")"
    problems=$((problems + 1))
fi
if [ -f "$kept/auval.log" ] && [ -f "$kept/legacy-auval.log" ] \
    && [ -f "$kept/intel-probe.log" ] \
    && grep -Fq 'auval said no' "$kept/auval.log" \
    && [ -f "$kept/voxatl-fixture.run.log" ] \
    && [ ! -e "$kept/voxatl-fixture.stale.log" ] \
    && [ ! -e "$kept/earlier-failure.log" ]; then
    printf '  ok    and keeps this run\047s logs, dropping the one an earlier failure left\n'
else
    printf 'FAIL  %s: what was kept is not this run\047s logs (%s)\n' "$name" "$(ls "$kept" 2>/dev/null | tr '\n' ' ')"
    problems=$((problems + 1))
fi
# What the image's record is made of goes beside the logs: the checks the run had
# recorded and every script it ran. The trap deletes both with the work directory,
# and neither is a log, so the rule that picks the failing step's log says nothing
# about them — a reader with neither cannot say which sources and scripts produced
# what these files describe.
if [ -f "$kept/record" ] && [ -f "$kept/tools-ran" ] \
    && grep -Fxq 'VoxAtl — build record' "$kept/record" \
    && grep -Fxq 'arguments       --install-here --no-checks' "$kept/record"; then
    printf '  ok    and keeps the record and the tool list, which the trap deletes with it\n'
else
    printf 'FAIL  %s: the record or the tool list was not kept (%s)\n' "$name" \
        "$(ls "$kept" 2>/dev/null | tr '\n' ' ')"
    problems=$((problems + 1))
fi
if grep -Fq "logs kept in $kept" "$failed/out" \
    && grep -Fq 'dist/logs/auval.log' "$failed/out" \
    && grep -Fq 'dist/logs/intel-probe.log' "$failed/out"; then
    printf '  ok    and says where they are, by name, so a reader of the failure can find them\n'
else
    printf 'FAIL  %s: the run did not name the directory it kept (%s)\n' "$name" "$(tr '\n' '|' < "$failed/out")"
    problems=$((problems + 1))
fi
# b. a run that finished keeps nothing, so a local build grows no directory —
#    and one left by an earlier failure is cleared at the start, not held until
#    the next run that fails over it
clean="$logs_tree/clean"
make_run "$clean"
mkdir -p "$clean/fakeroot/dist/logs"
printf 'an earlier failure\n' > "$clean/fakeroot/dist/logs/earlier-failure.log"
clean_rc=0
bash "$logs_tree/run.sh" "$clean/fakeroot" "$clean" 1 \
    "$logs_tree/between-logs.sh" > "$clean/out" 2>&1 || clean_rc=$?
if [ "$clean_rc" -eq 0 ] && [ ! -e "$clean/workdir" ] \
    && [ ! -e "$clean/fakeroot/dist/logs" ] \
    && ! grep -Fq 'logs kept in' "$clean/out" \
    && grep -Fq '::group::the check that failed' "$clean/out" \
    && grep -Fq '::notice::step=the check that failed' "$clean/out" \
    && grep -Fq '::endgroup::' "$clean/out" \
    && ! grep -Fq '::error::' "$clean/out"; then
    printf '  ok    a run that finished removes the work directory and keeps no log\n'
else
    printf 'FAIL  %s: a clean finish kept something (%s)\n' "$name" "$(tr '\n' '|' < "$clean/out")"
    problems=$((problems + 1))
fi
# c. VOXATL_LOG_DIR, which is how a person reads them without the directory this
#    case would otherwise write into
here="$logs_tree/here"
make_run "$here"
VOXATL_LOG_DIR="$here/kept" bash "$logs_tree/run.sh" "$here/fakeroot" "$here" 0 \
    "$logs_tree/between-logs.sh" > "$here/out" 2>&1 || true
if [ -f "$here/kept/auval.log" ] && [ ! -e "$here/fakeroot/dist/logs" ]; then
    printf '  ok    and VOXATL_LOG_DIR puts them where it says instead\n'
else
    printf 'FAIL  %s: VOXATL_LOG_DIR was not honoured (%s)\n' "$name" "$(tr '\n' '|' < "$here/out")"
    problems=$((problems + 1))
fi
# e. a failure after a check that passed keeps only the failing check's log. A
#    build that stops at the host test has written a dozen logs by then, every
#    one of them a check that said yes, and handing those over beside the failure
#    is how a reader opens eleven passes and misses it. Here the passing log is
#    left exactly as the failing step found it and is given the step's own
#    timestamp, which is what a timestamp comparison cannot see past; what
#    separates them is the snapshot of their contents, written by the run's own
#    extracted step(). The passing check's log stays where it wrote it, because
#    the counts step reads those afterwards.
after="$logs_tree/after"
mkdir -p "$after/workdir"
cp "$logs_tree/cleanup.sh" "$after/"
parity_log="/tmp/voxatl-fixture.parity.log"
host_log="/tmp/voxatl-fixture.host_test.log"
cat > "$logs_tree/between.sh" <<BETWEEN
set -u
printf 'the launcher and the dev server answer alike\n' > "$parity_log"
step "running the host test"
# The passing check's log and the failing step's start share a second, which is
# what a timestamp comparison cannot see past: by time they are one event.
touch -r "\${workdir}/logs-before" "$parity_log"
printf 'the host refused the bundles\n' > "$host_log"
BETWEEN
after_rc=0
VOXATL_LOG_DIR="$after/kept" bash "$logs_tree/run.sh" "$after/fakeroot" "$after" 0 \
    "$logs_tree/between.sh" "the development parity step" > "$after/out" 2>&1 \
    || after_rc=$?
# if rather than $( … || true): a kept directory that does not exist is the
# failure this case is looking for, and the suite runs under set -e
# -o pipefail, where ls on a missing directory would end the run instead.
after_kept=""
if [ -d "$after/kept" ]; then after_kept="$(ls "$after/kept" | tr '\n' ' ')"; fi
if [ "$after_rc" -eq 0 ] && [ -f "$after/kept/voxatl-fixture.host_test.log" ] \
    && [ ! -e "$after/kept/voxatl-fixture.parity.log" ] \
    && [ -f "$parity_log" ] \
    && [ "$after_kept" = 'failure.txt record tools-ran voxatl-fixture.host_test.log ' ]; then
    printf '  ok    a failure after a check that passed keeps the failing step\047s log alone\n'
else
    printf 'FAIL  %s: what was kept is not the failing step\047s log (%s)\n' \
        "$name" "${after_kept:-nothing}"
    problems=$((problems + 1))
fi
if grep -Fq 'voxatl-fixture.host_test.log' "$after/out" \
    && ! grep -Fq 'voxatl-fixture.parity.log' "$after/out"; then
    printf '  ok    and names that one, not the log of the check that passed\n'
else
    printf 'FAIL  %s: the failure named the wrong logs (%s)\n' "$name" \
        "$(tr '\n' '|' < "$after/out")"
    problems=$((problems + 1))
fi
# f. the failing check's own path held a log from an earlier build. The step
#    began with that file and here it is rewritten by the check that fails: by
#    name it looks like a log the step started with, and what the step started
#    with is the file's contents. So it is kept, and kept as this failure's.
rewritten="/tmp/voxatl-fixture.rewritten.log"
printf 'an earlier build\n' > "$rewritten"
again="$logs_tree/again"
mkdir -p "$again/workdir"
cp "$logs_tree/cleanup.sh" "$again/"
cat > "$logs_tree/between-again.sh" <<AGAIN
printf 'this build failed\n' > "$rewritten"
AGAIN
again_rc=0
VOXATL_LOG_DIR="$again/kept" bash "$logs_tree/run.sh" "$again/fakeroot" "$again" 0 \
    "$logs_tree/between-again.sh" > "$again/out" 2>&1 || again_rc=$?
if [ "$again_rc" -eq 0 ] && [ -f "$again/kept/voxatl-fixture.rewritten.log" ] \
    && grep -Fq 'this build failed' "$again/kept/voxatl-fixture.rewritten.log"; then
    printf '  ok    and a log an earlier build left at the failing check\047s own path is kept, rewritten\n'
else
    printf 'FAIL  %s: a rewritten log the step began with was not kept (%s)\n' \
        "$name" "$(ls "$again/kept" 2>/dev/null | tr '\n' ' ')"
    problems=$((problems + 1))
fi
# g. the folder says what it is logs of. A job uploads dist/logs and not its own
#    log, so the step that died, the sentence it printed, the status the shell
#    left with, the commit the run started from and the arguments it was given
#    are written beside the logs. The sentence is the one the run's own die()
#    recorded, so a reworded die is a changed manifest and not a stale one.
manifests="$logs_tree/manifest"
make_run "$manifests"
cat > "$logs_tree/between-manifest.sh" <<MANIFEST
printf 'the host refused the bundles\n' > "\$workdir/auval.log"
# In a subshell: die() ends the shell it is called in, and what the trap reads is
# the sentence it wrote before that.
( die "auval did not validate the Audio Unit" )
MANIFEST
manifest_rc=0
bash "$logs_tree/run.sh" "$manifests/fakeroot" "$manifests" 0 \
    "$logs_tree/between-manifest.sh" "running auval" 1 > "$manifests/out" 2>&1 \
    || manifest_rc=$?
manifest="$manifests/fakeroot/dist/logs/failure.txt"
if [ "$manifest_rc" -eq 0 ] && [ -f "$manifest" ] \
    && [ -f "$manifests/fakeroot/dist/logs/auval.log" ] \
    && grep -Fxq 'step       running auval' "$manifest" \
    && grep -Fxq 'status     1' "$manifest" \
    && grep -Fxq 'reason     auval did not validate the Audio Unit' "$manifest" \
    && grep -Fxq 'commit     0123456789ab' "$manifest" \
    && grep -Fxq 'arguments  --install-here --no-checks' "$manifest" \
    && grep -Fq 'dist/logs/failure.txt' "$manifests/out" \
    && grep -Fq '::group::running auval' "$manifests/out" \
    && grep -Eq '^::notice::step=running auval start=.+ pid=[0-9]+ deadline=.+ UTC$' "$manifests/out" \
    && grep -Fq '::error::step=running auval status=1 reason=auval did not validate the Audio Unit' "$manifests/out" \
    && [ "$(grep -c '^::error::' "$manifests/out")" -eq 1 ] \
    && grep -Fq '::endgroup::' "$manifests/out"; then
    printf '  ok    a failed run writes what the folder is a record of, beside them\n'
    printf '        and emits one group, flight line and error summary\n'
else
    printf 'FAIL  %s: the manifest is not what the run was (%s)\n' "$name" \
        "$(sed -n '1,6p' "$manifest" 2>/dev/null | tr '\n' '|')"
    problems=$((problems + 1))
fi
# A run that never reaches die() has no sentence to print, and the status the trap
# read says which stop it was: 143 is a cancellation, with nothing left to say,
# while 1 is a command that failed — usually under `set -e`, where an unchecked
# command ends the run with no message of its own. Both are run, because a
# manifest that called the second a signal would be false in the one line a
# reader has.
cat > "$logs_tree/between-stopped.sh" <<STOPPED
printf 'half a line' > "\$workdir/host_test.log"
STOPPED
for stop in 143 1; do
    stopped="$logs_tree/stopped-$stop"
    make_run "$stopped"
    bash "$logs_tree/run.sh" "$stopped/fakeroot" "$stopped" 0 \
        "$logs_tree/between-stopped.sh" "running the host test" "$stop" \
        > "$stopped/out" 2>&1 || true
    stopped_manifest="$stopped/fakeroot/dist/logs/failure.txt"
    case "$stop" in
        143) expected='a signal stopped the run before it said why'
             claim='and a signal-stopped run says its status, not a sentence' ;;
        1)   expected='a command failed without a word'
             claim="and a command's failure is named as one, not as a signal" ;;
    esac
    if grep -Fxq "status     $stop" "$stopped_manifest" 2>/dev/null \
        && grep -Fxq "reason     $expected" "$stopped_manifest" 2>/dev/null; then
        printf '  ok    %s\n' "$claim"
    else
        printf 'FAIL  %s: a run stopped with %s wrote the wrong reason (%s)\n' \
            "$name" "$stop" \
            "$(sed -n '1,6p' "$stopped_manifest" 2>/dev/null | tr '\n' '|')"
        problems=$((problems + 1))
    fi
done
# h. a command that printed nothing. `set -e` ends the run at the first command
#    that fails, and the shell says nothing of its own, so the ERR trap records
#    what it was and where: the manifest prints both beside the reason. The line
#    the case expects is counted out of the shim rather than written here, since
#    the shell's answer is the one that has to be right.
cat > "$logs_tree/between-errtrap.sh" <<ERTRAP
printf 'the host test said nothing\n' > "\$workdir/host_test.log"
false
ERTRAP
errtrap="$(grep -n '^false$' "$logs_tree/between-errtrap.sh" | cut -d: -f1)"
errtrap_run="$logs_tree/errtrap"
make_run "$errtrap_run"
errtrap_rc=0
bash "$logs_tree/run.sh" "$errtrap_run/fakeroot" "$errtrap_run" 0 \
    "$logs_tree/between-errtrap.sh" "running the host test" 1 errexit \
    > "$errtrap_run/out" 2>&1 || errtrap_rc=$?
errtrap_manifest="$errtrap_run/fakeroot/dist/logs/failure.txt"
if [ "$errtrap_rc" -eq 1 ] \
    && grep -Fxq 'reason     a command failed without a word' \
        "$errtrap_manifest" 2>/dev/null \
    && grep -Fxq "at         $logs_tree/between-errtrap.sh:$errtrap: false" \
        "$errtrap_manifest" 2>/dev/null; then
    printf '  ok    and a command that failed without a word is named with its line\n'
else
    printf 'FAIL  %s: a bare false was not named and placed (%s)\n' "$name" \
        "$(sed -n '1,7p' "$errtrap_manifest" 2>/dev/null | tr '\n' '|')"
    problems=$((problems + 1))
fi
# i. the same inside a function. bash 3.2 answers the ERR trap with the line the
#    function's body began on, not the command's, so a line printed there would
#    send a reader to `inner() {` a few lines above the failure. The function is
#    named in its place, and the case holds the line out by matching all of it.
cat > "$logs_tree/between-errtrap-fn.sh" <<ERTRAPFN
inner() {
    printf 'the host test said nothing\n' > "\$workdir/host_test.log"
    false
}
inner
ERTRAPFN
errtrap_fn="$logs_tree/errtrap-fn"
make_run "$errtrap_fn"
errtrap_fn_rc=0
bash "$logs_tree/run.sh" "$errtrap_fn/fakeroot" "$errtrap_fn" 0 \
    "$logs_tree/between-errtrap-fn.sh" "running the host test" 1 errexit \
    > "$errtrap_fn/out" 2>&1 || errtrap_fn_rc=$?
errtrap_fn_manifest="$errtrap_fn/fakeroot/dist/logs/failure.txt"
if [ "$errtrap_fn_rc" -eq 1 ] \
    && grep -Fxq "at         $logs_tree/between-errtrap-fn.sh (in inner): false" \
        "$errtrap_fn_manifest" 2>/dev/null; then
    printf '  ok    and one inside a function names the function, not the line it began on\n'
else
    printf 'FAIL  %s: a false inside a function was given a line it does not own (%s)\n' \
        "$name" "$(sed -n '1,7p' "$errtrap_fn_manifest" 2>/dev/null | tr '\n' '|')"
    problems=$((problems + 1))
fi
# j. a command that failed where its status was read is not what stopped the run.
#    The trap fires in that substitution's subshell too, so the note it wrote must
#    not outlive the handling of it: a run that leaves through an exit of its own —
#    a step that stops itself rather than failing a command — runs no ERR trap at
#    all, and would otherwise inherit that note and print it as where it stopped.
#    A manifest that cannot say where is right; one naming a command the run
#    carried on past is worse than nothing.
cat > "$logs_tree/between-errtrap-stale.sh" <<ERTRAPSTALE
printf 'the host test said nothing\n' > "\$workdir/host_test.log"
x="\$(false)" || true
exit 1
ERTRAPSTALE
errtrap_stale="$logs_tree/errtrap-stale"
make_run "$errtrap_stale"
errtrap_stale_rc=0
bash "$logs_tree/run.sh" "$errtrap_stale/fakeroot" "$errtrap_stale" 0 \
    "$logs_tree/between-errtrap-stale.sh" "running the host test" 1 errexit \
    > "$errtrap_stale/out" 2>&1 || errtrap_stale_rc=$?
stale_manifest="$errtrap_stale/fakeroot/dist/logs/failure.txt"
if [ "$errtrap_stale_rc" -eq 1 ] \
    && grep -Fxq 'reason     a command failed without a word' \
        "$stale_manifest" 2>/dev/null \
    && ! grep -Fq 'at         ' "$stale_manifest" 2>/dev/null; then
    printf '  ok    and a stop with no failed command of its own names no place\n'
else
    printf 'FAIL  %s: a handled failure was reported as the stop (%s)\n' "$name" \
        "$(sed -n '1,7p' "$stale_manifest" 2>/dev/null | tr '\n' '|')"
    problems=$((problems + 1))
fi
# k. a run killed outright. A SIGKILL runs no trap at all: no log is copied, no
#    failure.txt is written and the work directory is left behind on the machine
#    that goes with the job. The marker step() wrote before the step began is the
#    whole of it, which is why it lives in the directory a job uploads rather than
#    in the work directory the trap owns. The kill is the fixture signalling its
#    own shell, because the claim is about what survives a shell that never
#    reaches a trap.
cat > "$logs_tree/between-killed.sh" <<KILLED
printf 'half a line' > "\$workdir/host_test.log"
kill -9 \$\$
KILLED
killed="$logs_tree/killed"
make_run "$killed"
killed_rc=0
bash "$logs_tree/run.sh" "$killed/fakeroot" "$killed" 0 \
    "$logs_tree/between-killed.sh" "running the host test" \
    > "$killed/out" 2>&1 || killed_rc=$?
killed_marker="$killed/fakeroot/dist/logs/in-flight"
if [ "$killed_rc" -eq 137 ] && [ -f "$killed_marker" ] \
    && grep -Fxq 'step       running the host test' "$killed_marker" \
    && [ ! -e "$killed/fakeroot/dist/logs/failure.txt" ] \
    && [ ! -e "$killed/fakeroot/dist/logs/host_test.log" ] \
    && ! grep -Fq '::error::' "$killed/out"; then
    printf '  ok    and a killed run leaves the step it was in, where the job uploads it\n'
else
    printf 'FAIL  %s: a killed run left %s (rc %s)\n' "$name" \
        "$(ls "$killed/fakeroot/dist/logs" 2>/dev/null | tr '\n' ' ')" "$killed_rc"
    problems=$((problems + 1))
fi
rm -f "$stale_log" "$fresh_log" "$parity_log" "$host_log" "$rewritten"

fi

# ---- how long it took --------------------------------------------------------
# The budget is a clock, not a gate. A runner slow at mounting is not a change
# that broke anything, so going past it prints the note and leaves the exit status
# alone — the step's own timeout-minutes is what stops a hang. The number is here
# so a slow run reads as slow, naming its phase, instead of as a red change with
# nothing to point at.
elapsed=$((SECONDS - started))
budget="$(phase_budget "$phase")"

printf 'packaging gates (%s)  %dm %02ds of a %dm %02ds budget\n' "$phase" \
    $((elapsed / 60)) $((elapsed % 60)) $((budget / 60)) $((budget % 60))
if [ "$elapsed" -gt "$budget" ]; then
    printf 'SLOW  the %s phase passed but took %dm %02ds, past its %dm %02ds budget: a slow runner, not a failing change\n' \
        "$phase" $((elapsed / 60)) $((elapsed % 60)) $((budget / 60)) $((budget % 60))
fi
printf 'stubbed codesign, spctl and xcrun in the image cases; the run cases read\n'
printf 'build-dmg.sh'"'"'s calls, and one runs its plist step out of the file.\n'
printf 'this proves the verifier'"'"'s decisions and the run'"'"'s calls, not Apple'"'"'s tools.\n'
# Last, because tools/packaging_check.sh reads a suite'"'"'s last line as its
# summary: the count has to be what a reader of the whole pass sees.
printf '\npackaging gates test  %d cases, %d problem(s)' "$cases" "$problems"
[ "$skipped" -eq 0 ] || printf ', %d case(s) skipped' "$skipped"
printf '\n'
[ "$problems" -eq 0 ]
