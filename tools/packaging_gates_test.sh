#!/bin/bash
# Prove the packaging gates refuse what they say they refuse, on a machine with no
# certificate.
#
#   bash tools/packaging_gates_test.sh
#
# Each case gets its own copy of a small disk image built from the real bundles
# this tree produced, and a record in the shape the verifier reads, with stubs for
# codesign, spctl and xcrun first on PATH. The stubs answer the questions the
# verifier asks —
# codesign --verify, codesign -dv (the TeamIdentifier and the leaf Authority),
# spctl --status, spctl --assess and xcrun stapler validate — from the case's
# environment, so every branch can be reached deliberately.
#
# What that proves is the script's own reasoning: which team it compares, what it
# does with an image that reports no TeamIdentifier, that Gatekeeper's switch
# changes a verdict into a skip, that a rejection is a failure with its source
# quoted, that a bundle or bundle-named file the checks never saw is caught, and
# that the 10.11 payload is optional only when its line is absent too.
#
# Then the refusals that were only ever shown by hand: an AAX bundle planted in the
# image, an installer whose bytes are not the ones the record fingerprints, a
# packaging/stage that has moved since the record was written (run from a copy of
# the checkout with one file edited), and a machine with no checkout at all — where
# the stage hash and the tool fingerprints have to be skips, not failures. The last
# case runs the real tools/build-dmg.sh with an AAX left in dist/plugins and takes
# its exact refusal, so that gate is exercised by the script that owns it rather
# than by a copy of its rule.
#
# What it does not prove is anything about Apple's tools: no certificate is used,
# no image is notarised, and codesign and spctl never see these files. A run here
# passing means the gates' reasoning is intact, not that a real image would be
# accepted. The packaging run's own verify step is what puts Apple's codesign and
# spctl to a real image.
#
# Needs a tree that has built the AU and VST3 (dist/plugins, or the Release
# artefacts under native/build), and for the build-dmg case a warm native/build:
# that refusal comes after the build, as it does for a person. Nothing is
# installed; the last case plants a bundle in dist/plugins and removes it again.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

bash -n "${BASH_SOURCE[0]}" 2>/dev/null \
    || { printf 'error: %s does not parse\n' "${BASH_SOURCE[0]}" >&2; exit 2; }

for tool in hdiutil lipo vtool shasum ditto awk sed; do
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

work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-vtest.XXXXXX")"
# the fixture volume is mounted while cases run, so it is detached before the
# directory that holds it is removed — including on an interrupt
_tidy() {
    hdiutil detach "${mnt:-}" -force >/dev/null 2>&1 || true
    # a planted AAX belongs to the test, not to the tree
    [ -d "${root:-}/dist/plugins/VoxAtl.aaxplugin" ] && rm -rf "$root/dist/plugins/VoxAtl.aaxplugin"
    rm -rf "$work"
}
trap _tidy EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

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
# stapler validate: the ticket is present, which is what a stapled image says.
if [ "${1:-}" = "stapler" ]; then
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
cp tools/install-plugins.sh "$mnt/Install Plug-Ins.command"
printf '%s\n' "$editor_sha" > "$mnt/VoxAtl.app/Contents/Resources/Editor-SHA.txt"
ditto "$au_src" "$mnt/Plug-Ins/VoxAtl.component"
ditto "$vst_src" "$mnt/Plug-Ins/VoxAtl.vst3"
hdiutil detach "$mnt" -force >/dev/null 2>&1 || true

# record <file> <signature line> <legacy line or empty>
record() {
    local file="$1" signature="$2" legacy="$3"
    {
        printf 'VoxAtl — build record\n\n'
        printf 'signature       %s\n' "$signature"
        printf 'gatekeeper      enabled on this Mac, so a Developer ID image is judged by spctl\n'
        printf 'stage           packaging/stage sha256 %s (%s entries)\n' "$stage_hash" "$stage_entries"
        printf '  plug-ins macOS %s+, %s, both bundles\n' "$minos" "$archs"
        [ -z "$legacy" ] || printf '  plug-ins 10.11 macOS %s+, %s, both bundles\n' "$minos" "$archs"
        printf '  editor hash     the app carries (%s...) in this fixture\n' "$editor_prefix"
        printf '\ntools           every script this build ran, by content hash\n'
        printf '  tools/install-plugins.sh             %s\n' "$installer_hash"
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

# ---- the cases ---------------------------------------------------------------

cases=0
problems=0
skipped=0
begin() {
    name="$1"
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
    export STUB_SIGNER STUB_TEAM_DEFAULT STUB_IMAGE_TEAM STUB_TEAMS STUB_STATUS STUB_SPCTL
    cases=$((cases + 1))
}

finish() {
    printf '\n== %s\n' "$name"
    hdiutil detach "$mnt" -force >/dev/null 2>&1 || true
    rc=0
    PATH="$stub:$PATH" bash "$script" "$img" > "$log" 2>&1 || rc=$?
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
    grep -Eq '^verify  [0-9]+ checks, 0 failures' "$log" \
        || { printf 'FAIL  %s: expected no failures, got %s\n' "$name" "$(grep -E '^verify  ' "$log" | tail -1)"; problems=$((problems + 1)); }
}

# 1. the ordinary image: ad-hoc, every check that can run passes
begin clean-ad-hoc
volume
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 0
expect_zero_failures
want "ok    the image carries no bundle but the AU and the VST3"
want "ok    the record says ad-hoc and the image names no signer"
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
want "FAIL  the run skipped 1 check, more than the 0 this machine explains (skipped: Gatekeeper's verdict on the image and on every bundle): a check that used to run now says skipped"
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

# 9. the optional 10.11 payload, present with its line: it gets its own checks
begin legacy-present
volume --legacy
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" "yes"
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 0
expect_zero_failures
want "ok    the record claims macOS $minos+, $archs for Plug-Ins-10.11"
want "ok    Plug-Ins-10.11/VoxAtl.component carries $archs"

# 10. the payload without its line: an unchecked payload is a failure, not a pass
begin legacy-line-missing
volume --legacy
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  the record states no 'plug-ins 10.11 macOS X+, Y, both bundles' line"

# 11. no payload, no line: nothing about 10.11 is asked or claimed
begin legacy-absent
volume
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 0
want_not "10.11"

# 12. an AAX bundle in the image: nothing signed for Pro Tools rides along
begin aax-in-image
volume
mkdir -p "$vol/Plug-Ins/VoxAtl.aaxplugin/Contents"
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  the image carries Plug-Ins/VoxAtl.aaxplugin, which is not the AU or the VST3"

# 13. an installer changed after the record was written: its bytes are held to the
#     fingerprint the record names
begin tampered-installer
volume
printf '#!/bin/bash\nexit 0\n' > "$vol/Install Plug-Ins.command"
tampered_hash="$(shasum -a 256 "$vol/Install Plug-Ins.command" | cut -c1-12)"
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  the image's installer hashes to $tampered_hash; the record names tools/install-plugins.sh@$installer_hash"

# 14. packaging/stage moved since the record was written: run from a copy of the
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

# 15. no checkout: the verifier can run alone, and the two things it cannot ask
#     without a tree are skips rather than failures
begin no-checkout
volume
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
printf '  tools/tree_hash.sh                   %s\n' \
    "$(shasum -a 256 tools/tree_hash.sh | cut -c1-12)" >> "$vol/CHECKS.txt"
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
mkdir -p "$case_dir/bare/tools"
cp tools/verify-image.sh "$case_dir/bare/tools/"
script="$case_dir/bare/tools/verify-image.sh"
finish
expect_rc 0
expect_zero_failures
want "skip  the record's stage hash (this copy of the script has no tools/tree_hash.sh to recompute it with)"
want "skip  the record's fingerprints for 1 tools (this checkout has no copy of them)"
want "budget  2 skipped, 2 explained by a run with no checkout beside it"

# 16. the same copy on a Mac with Gatekeeper off: two skips are what a downloaded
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
mkdir -p "$case_dir/bare/tools"
cp tools/verify-image.sh "$case_dir/bare/tools/"
script="$case_dir/bare/tools/verify-image.sh"
finish
expect_rc 1
want "FAIL  the run skipped 3 checks, more than the 2 this machine explains (skipped: the record's stage hash, the record's fingerprints for 1 tools, Gatekeeper's verdict on the image and on every bundle): a check that used to run now says skipped"

# 17. build-dmg's own refusal of bundles left in dist/plugins, run through the
#     script rather than through a copy of its rule. Two strays, because the rule
#     has to name everything it found, not the first thing: the AAX bundle a
#     release would otherwise ship, and a CLAP bundle this build never makes.
name=build-dmg-strays
log="$work/build-dmg-strays.log"
cases=$((cases + 1))
printf '\n== %s\n' "$name"
if [ -e dist/plugins/VoxAtl.aaxplugin ] || [ -e dist/plugins/VoxAtl.clap ]; then
    printf 'skip  %s (dist/plugins already carries a planted name this test did not add)\n' "$name"
    skipped=$((skipped + 1))
else
    mkdir -p dist/plugins/VoxAtl.aaxplugin/Contents dist/plugins/VoxAtl.clap/Contents
    rc=0
    bash tools/build-dmg.sh > "$log" 2>&1 || rc=$?
    rm -rf dist/plugins/VoxAtl.aaxplugin dist/plugins/VoxAtl.clap
    printf '  exit %d\n' "$rc"
    expect_rc 1
    want "error: dist/plugins carries a bundle that is not the AU or the VST3: VoxAtl.aaxplugin VoxAtl.clap"
fi

# 18. an AAX in the three places a release could hide one: at the volume root,
#     beside the AU the installer copies, and nested inside the app, which is a
#     directory a person opens and a host never scans. The volume walk is the one
#     rule that has to find all three, whatever folder they sit in.
begin strays-nested-aax
volume
mkdir -p "$vol/VoxAtl.aaxplugin/Contents" \
         "$vol/Plug-Ins/VoxAtl.aaxplugin/Contents" \
         "$vol/VoxAtl.app/Contents/Resources/VoxAtl.aaxplugin/Contents"
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 1
want "FAIL  the image carries VoxAtl.aaxplugin, which is not the AU or the VST3"
want "FAIL  the image carries Plug-Ins/VoxAtl.aaxplugin, which is not the AU or the VST3"
want "FAIL  the image carries VoxAtl.app/Contents/Resources/VoxAtl.aaxplugin, which is not the AU or the VST3"

printf '\npackaging gates test  %d cases, %d problem(s)' "$cases" "$problems"
[ "$skipped" -eq 0 ] || printf ', %d case(s) skipped' "$skipped"
printf '\n'
printf 'stubbed codesign, spctl and xcrun in the image cases; the build-dmg case ran the real script.\n'
printf 'this proves the gates'"'"' refusals, not Apple'"'"'s tools.\n'
[ "$problems" -eq 0 ]
