#!/bin/bash
# Prove the verifier decides what it says it decides, on fixture images and a
# machine with no certificate.
#
#   bash tools/packaging_gates_test.sh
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
# the fixture volume is mounted while cases run, so it is detached before the
# directory that holds it is removed — including on an interrupt
_tidy() {
    hdiutil detach "${mnt:-}" -force >/dev/null 2>&1 || true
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
    finish_args=""
    export STUB_SIGNER STUB_TEAM_DEFAULT STUB_IMAGE_TEAM STUB_TEAMS STUB_STATUS STUB_SPCTL
    cases=$((cases + 1))
}

finish() {
    printf '\n== %s\n' "$name"
    # The verifier reads the file after this, so what a case wrote has to be on
    # it: detach -force once dropped the last of two writes on a loaded machine,
    # which read as a fixture the check had not noticed rather than a lost write.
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

# 1. the ordinary image: ad-hoc, every check that can run passes
begin clean-ad-hoc
volume
record "$vol/CHECKS.txt" "ad-hoc: runs on this Mac only" ""
cp "$vol/CHECKS.txt" "$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
finish
expect_rc 0
expect_zero_failures
want "ok    the image carries no bundle but the AU and the VST3"
want "ok    the volume's root holds nothing but the files a reader and the installer expect"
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

# 31. the packaging run asks the image's installer to leave auval to its own
#     step. The installer's check reports and the run's is fatal, so both running
#     means two scans of a cold list and two verdicts in one log; the call is what
#     stops that, and only a real run can reach it. What is pinned is the
#     invocation and the variable on it — not the whole line, so wrapping the call
#     is not a failure while dropping the variable still is.
name=build-dmg-auval-left-to-step
cases=$((cases + 1))
printf '\n== %s\n' "$name"
for skip_call in '"$register_now" dist/plugins' '"$legacy_installer" dist/legacy'; do
    if awk -v call="$skip_call" '
        { line[NR] = $0 }
        END {
            for (i = 1; i <= NR; i++)
                if (index(line[i], call) &&
                    (index(line[i], "VOXATL_SKIP_AUVAL=1") ||
                     (i > 1 && index(line[i - 1], "VOXATL_SKIP_AUVAL=1"))))
                    exit 0
            exit 1
        }' tools/build-dmg.sh; then
        printf '  ok    the run asks the installer to leave auval alone: %s\n' "$skip_call"
    else
        printf 'FAIL  %s: nothing hands %s a VOXATL_SKIP_AUVAL=1\n' "$name" "$skip_call"
        problems=$((problems + 1))
    fi
done

# 32. every launch in the run waits under a ceiling. The auval and host_test calls
#     sit inside a build this test cannot run, and each is a place a cold list or a
#     wedged load can spend the job's whole timeout — so the shapes that were
#     unbounded are what this looks for, and a launch that goes back to standing
#     alone fails here.
name=build-dmg-waits-are-bounded
cases=$((cases + 1))
printf '\n== %s\n' "$name"
# The Intel auval has to be the poll's, under the auval ceiling — not merely not
# the command substitution it used to be. Its own line is the one the poll runs, so
# the line before the launch is where that shows; the ceiling's name in the message
# a stall prints is a second occurrence and says nothing about the call.
if grep -Fq 'legacy_auval="$(arch -x86_64 auval' tools/build-dmg.sh \
    || ! grep -B1 -F 'arch -x86_64 auval -v aufx Vx01 VxAt' tools/build-dmg.sh \
        | grep -Fq 'run_within_ceiling "$AUVAL_CEILING"'; then
    printf "FAIL  %s: the Intel auval is not the poll's, so nothing bounds it\n" "$name"
    problems=$((problems + 1))
else
    printf "  ok    the Intel auval is the poll's, under the auval ceiling\n"
fi
if grep -Eq '^ *("\$host_test"|arch -x86_64 "\$host_test")[^|]* > ' tools/build-dmg.sh; then
    printf 'FAIL  %s: a host_test launch still redirects on its own line, so nothing bounds it\n' "$name"
    problems=$((problems + 1))
else
    printf '  ok    no host_test launch stands alone with its own redirection\n'
fi
if grep -Fq 'host_ceiling="${VOXATL_HOST_CEILING:-600}"' tools/build-dmg.sh \
    && [ "$(grep -Fc 'run_within_ceiling "$host_ceiling"' tools/build-dmg.sh)" -ge 4 ]; then
    printf '  ok    every host_test launch goes through the poll, under its own ceiling\n'
else
    printf 'FAIL  %s: host_test launches are not all under run_within_ceiling\n' "$name"
    problems=$((problems + 1))
fi
if grep -Fq 'run_within_ceiling 30 "$workdir/intel-probe.log" arch -x86_64 /usr/bin/true' tools/build-dmg.sh \
    && ! grep -Fq 'elif ! arch -x86_64 /usr/bin/true' tools/build-dmg.sh; then
    printf '  ok    the Rosetta probe waits at most 30s, and a prompt is a skip not a stall\n'
else
    printf 'FAIL  %s: the Intel-execution probe is not bounded\n' "$name"
    problems=$((problems + 1))
fi

# 36. the range dump's ceiling, executed. Until now the only pin on it was the
#     shape of the call, and a stub that hangs answers what the grep cannot: the
#     sentence a stalled run prints, and that the run stops rather than waiting.
#     The step is extracted from build-dmg.sh and run with its own functions
#     shimmed, as the plist step is, so it is the run's code that is driven.
name=build-dmg-ranges-ceiling
cases=$((cases + 1))
printf '\n== %s\n' "$name"
ranges_tree="$work/ranges"
mkdir -p "$ranges_tree/bin"
# Bounded at the statement after it, not at the sentence it asserts: a run that
# dropped the sentence would otherwise leave the extraction running to the end of
# build-dmg.sh, and the case would execute a build instead of failing.
awk '/^    run_within_ceiling "\$host_ceiling" "\$ranges_dump"/ {on=1}
     on && /^    \[ "\$RUN_STATUS" -eq 0 \]/ {exit}
     on {print}' tools/build-dmg.sh > "$ranges_tree/step.sh"
# Only that something came out: what it says is the assertions below, and a guard
# on the sentence would call a changed message an extraction failure.
if [ -s "$ranges_tree/step.sh" ]; then
    printf '  ok    the range dump step comes out of build-dmg.sh\n'
else
    printf 'FAIL  %s: the range dump step could not be extracted from build-dmg.sh\n' "$name"
    problems=$((problems + 1))
fi
cat > "$ranges_tree/bin/host_test" <<'STUB'
#!/bin/sh
printf '%s\n' "$$" > "$HOST_PID"
exec sleep 20
STUB
chmod +x "$ranges_tree/bin/host_test"
cat > "$ranges_tree/run.sh" <<'RUN'
set -u
root="$1"; tree="$2"
. "$root/tools/auval-ceiling.sh"
host_ceiling="${VOXATL_HOST_CEILING:-600}"
host_test="$tree/bin/host_test"
ranges_dump="$tree/ranges.tsv"
host_bundles=("$tree/VoxAtl.component" "$tree/VoxAtl.vst3")
step() { printf '== %s\n' "$*"; }
say()  { printf '%s\n' "$*"; }
note() { printf 'NOTE %s\n' "$*"; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }
. "$tree/step.sh"
RUN
ranges_status=0
ranges_start=$SECONDS
( cd "$ranges_tree" && HOST_PID="$ranges_tree/pid" VOXATL_HOST_CEILING=1 \
    PATH="$ranges_tree/bin:$PATH" bash "$ranges_tree/run.sh" "$root" "$ranges_tree" ) \
    > "$ranges_tree/out" 2>&1 || ranges_status=$?
ranges_wait=$((SECONDS - ranges_start))
if [ "$ranges_status" -eq 1 ]; then
    printf '  ok    a range dump still running at the ceiling stops the run\n'
else
    printf 'FAIL  %s: the run answered %d instead of stopping\n' "$name" "$ranges_status"
    problems=$((problems + 1))
fi
if grep -Fq "error: host_test was still running after 1s, so the range dump was stopped: $ranges_tree/bin/host_test --ranges (full log: $ranges_tree/ranges.tsv)" "$ranges_tree/out"; then
    printf '  ok    and says what it was waiting on, how long, and which log\n'
else
    printf 'FAIL  %s: the ceiling sentence is not the one the run prints (%s)\n' "$name" "$(tr '\n' '|' < "$ranges_tree/out")"
    problems=$((problems + 1))
fi
ranges_pid="$(cat "$ranges_tree/pid" 2>/dev/null || true)"
if [ -n "$ranges_pid" ] && kill -0 "$ranges_pid" 2>/dev/null; then
    printf 'FAIL  %s: the host_test it started outlived the ceiling (pid %s)\n' "$name" "$ranges_pid"
    problems=$((problems + 1))
else
    printf '  ok    and the host_test it started is gone\n'
fi
if [ "$ranges_wait" -le 6 ]; then
    printf '  ok    it stopped the dump instead of waiting it out (%ss for a 20s stub)\n' "$ranges_wait"
else
    printf 'FAIL  %s: the ceiling did not stop the dump (%ss for a 20s stub)\n' "$name" "$ranges_wait"
    problems=$((problems + 1))
fi

# 37. the Intel 10.11 block, executed. The swap, the installer's own scan, the
#     bounded auval and host test, the restore and the staging are one `if` in
#     build-dmg.sh, and until now only their text was pinned: a run that kept the
#     calls and dropped the restore would have passed. The block is extracted and
#     run with the run's functions shimmed, so the order of the swap, the process
#     each wait starts and the sentence a stalled one dies with are executed.
name=build-dmg-legacy-block
cases=$((cases + 1))
printf '\n== %s\n' "$name"
block_tree="$work/legacy-block"
mkdir -p "$block_tree"
# Bounded at the block's own `fi`, which is at the margin: every `fi` inside it is
# indented, so a rewrite that loses the block leaves an empty extraction rather
# than the rest of the build.
awk '/^step "loading the Intel 10.11 build/ {on=1} on {print} on && /^fi$/ {exit}' \
    tools/build-dmg.sh > "$block_tree/step.sh"
if [ -s "$block_tree/step.sh" ] && [ "$(tail -1 "$block_tree/step.sh")" = "fi" ]; then
    printf '  ok    the 10.11 block comes out of build-dmg.sh, whole\n'
else
    printf 'FAIL  %s: the 10.11 block could not be extracted from build-dmg.sh\n' "$name"
    problems=$((problems + 1))
fi
cat > "$block_tree/run.sh" <<'RUN'
set -u
root="$1"; tree="$2"
. "$root/tools/auval-ceiling.sh"
# the block stages the pair with watch_slow, which reports a slow copy and lets it
# finish; the real supervisor is sourced rather than stubbed, with a limit a local
# copy of two folders never reaches
. "$root/tools/slow-watch.sh"
slow_after=5
checks=1
install=here
workdir="$tree"
host_ceiling="${VOXATL_HOST_CEILING:-600}"
host_test="$tree/bin/host_test"
au_installed="$tree/dist/legacy/VoxAtl.component"
legacy_archs="x86_64"
legacy_min="10.13"
legacy_version="0.9.0"
legacy_built="2026-01-01"
intel_probe="cannot run the Intel build here"
intel_runs() { [ "${INTEL_OK:-1}" = 1 ]; }
step()    { printf 'STEP %s\n' "$*"; }
say()     { printf '%s\n' "$*"; }
note()    { printf 'NOTE %s\n' "$*"; }
skip_note() { printf 'SKIP %s %s\n' "$1" "$2"; }
die()     { printf 'error: %s\n' "$*" >&2; exit 1; }
require_headless_start() { :; }
legacy_swap_arm()     { printf 'arm\n' >> "$CALLS"; }
legacy_swap_restore() { printf 'restore\n' >> "$CALLS"; }
. "$tree/step.sh"
RUN
# make_block <name> [legacy 0|1]: a tree with the block, the installer it calls
# and a host_test that answers. The installer records the variable the run sets,
# so the skip is read from what reached it rather than from the call site.
make_block() {
    local dir="$work/legacy-block-$1"
    rm -rf "$dir"
    mkdir -p "$dir/bin" "$dir/dist/stage" "$dir/dist/plugins" "$dir/home"
    cp "$block_tree/step.sh" "$block_tree/run.sh" "$dir/"
    if [ "${2:-1}" = 1 ]; then
        mkdir -p "$dir/dist/legacy/VoxAtl.component/Contents/MacOS" \
                 "$dir/dist/stage/Plug-Ins-10.11"
        printf 'intel\n' > "$dir/dist/legacy/VoxAtl.component/Contents/MacOS/VoxAtl"
        mkdir -p "$dir/dist/legacy/VoxAtl.vst3"
    fi
    cat > "$dir/dist/stage/Install Plug-Ins.command" <<'STUB'
#!/bin/sh
printf 'install:%s:%s\n' "${VOXATL_SKIP_AUVAL:-unset}" "$1" >> "$CALLS"
STUB
    cat > "$dir/bin/host_test" <<'STUB'
#!/bin/sh
printf 'host\n' >> "$CALLS"
printf 'host_test: the installed 10.11 build loaded\n'
STUB
    cat > "$dir/bin/arch" <<'STUB'
#!/bin/sh
while [ "${1#-}" != "$1" ]; do shift; done
[ "$#" -gt 0 ] || exit 1
exec "$@"
STUB
    chmod +x "$dir/dist/stage/Install Plug-Ins.command" "$dir/bin/host_test" "$dir/bin/arch"
    printf '%s\n' "$dir"
}
ok_auval() { # ok_auval <dir>
    cat > "$1/bin/auval" <<'STUB'
#!/bin/sh
printf 'auval\n' >> "$CALLS"
printf 'AU VALIDATION SUCCEEDED\n'
STUB
    chmod +x "$1/bin/auval"
}
hang_auval() { # hang_auval <dir>
    cat > "$1/bin/auval" <<'STUB'
#!/bin/sh
printf '%s\n' "$$" > "$AUVAL_PID"
exec sleep 20
STUB
    chmod +x "$1/bin/auval"
}
run_block() { # run_block <dir> [intel 0|1] [auval ceiling]
    block_rc=0
    : > "$1/calls"
    rm -f /tmp/voxatl-legacy-host_test.log /tmp/voxatl-legacy-install.log
    ( cd "$1" && CALLS="$1/calls" INTEL_OK="${2:-1}" AUVAL_PID="$1/auval.pid" \
        VOXATL_AUVAL_CEILING="${3:-5}" VOXATL_HOST_CEILING=5 \
        HOME="$1/home" TMPDIR="$1" PATH="$1/bin:$PATH" \
        bash "$1/run.sh" "$root" "$1" ) > "$1/out" 2>&1 || block_rc=$?
}

# a. everything answers: the swap is armed before the Intel copy goes on, the
#    installer is told not to scan, and the shipped plug-ins go back afterwards
block_ok="$(make_block ok)"
ok_auval "$block_ok"
run_block "$block_ok"
if [ "$block_rc" -eq 0 ]; then
    printf '  ok    a 10.11 build that loads leaves the run at 0\n'
else
    printf 'FAIL  %s: the run answered %d (%s)\n' "$name" "$block_rc" "$(tr '\n' '|' < "$block_ok/out")"
    problems=$((problems + 1))
fi
if [ "$(tr '\n' ' ' < "$block_ok/calls")" = "arm install:1:dist/legacy auval host restore " ]; then
    printf '  ok    and the swap, the skip it passes the installer, both waits and the restore happen in that order\n'
else
    printf 'FAIL  %s: the run did this instead: %s\n' "$name" "$(tr '\n' ' ' < "$block_ok/calls")"
    problems=$((problems + 1))
fi
if grep -Fq 'the 10.11 build loaded: host_test: the installed 10.11 build loaded' "$block_ok/out" \
        && grep -Fq 'staged Plug-Ins-10.11 (x86_64, macOS 10.13+, version 0.9.0, built 2026-01-01)' "$block_ok/out"; then
    printf '  ok    and it records the copy it loaded and the pair it staged\n'
else
    printf 'FAIL  %s: the staging lines are not the ones the run prints (%s)\n' "$name" "$(tr '\n' '|' < "$block_ok/out")"
    problems=$((problems + 1))
fi

# b. auval stalls: the ceiling stops the scan, the shipped plug-ins are still put
#    back, and the run dies with the reason and the remedy
block_slow="$(make_block slow)"
hang_auval "$block_slow"
block_start=$SECONDS
run_block "$block_slow" 1 1
block_wait=$((SECONDS - block_start))
if [ "$block_rc" -eq 1 ] && grep -Fq 'error: auval on the 10.11 build was still running after 1s' "$block_slow/out"; then
    printf '  ok    a stalled 10.11 auval stops the run, and the error names the ceiling\n'
else
    printf 'FAIL  %s: a stalled auval answered %d (%s)\n' "$name" "$block_rc" "$(tr '\n' '|' < "$block_slow/out")"
    problems=$((problems + 1))
fi
case "$(tr '\n' ' ' < "$block_slow/calls")" in
    *restore*) printf '  ok    and the shipped plug-ins are put back before it dies\n' ;;
    *) printf 'FAIL  %s: the restore did not run after the stall: %s\n' "$name" "$(tr '\n' ' ' < "$block_slow/calls")"
       problems=$((problems + 1)) ;;
esac
block_pid="$(cat "$block_slow/auval.pid" 2>/dev/null || true)"
if [ -n "$block_pid" ] && kill -0 "$block_pid" 2>/dev/null; then
    printf 'FAIL  %s: the auval it started outlived the ceiling (pid %s)\n' "$name" "$block_pid"
    problems=$((problems + 1))
else
    printf '  ok    and the auval it started is gone\n'
fi
if [ "$block_wait" -le 6 ]; then
    printf '  ok    and it stopped the scan instead of waiting it out (%ss for a 20s stub)\n' "$block_wait"
else
    printf 'FAIL  %s: the ceiling did not stop the scan (%ss for a 20s stub)\n' "$name" "$block_wait"
    problems=$((problems + 1))
fi

# c. Intel builds cannot run here: the payload is dropped from the image and the
#    skip is recorded, without touching anything on this Mac
block_intel="$(make_block intel)"
ok_auval "$block_intel"
run_block "$block_intel" 0
if [ "$block_rc" -eq 0 ] && grep -Fq 'Plug-Ins-10.11 is not staged' "$block_intel/out" \
        && [ ! -d "$block_intel/dist/stage/Plug-Ins-10.11" ] \
        && [ ! -s "$block_intel/calls" ]; then
    printf '  ok    an Intel build that cannot run is a skip, not a load\n'
else
    printf 'FAIL  %s: the Intel-unavailable path did not skip cleanly (%s)\n' "$name" "$(tr '\n' '|' < "$block_intel/out")"
    problems=$((problems + 1))
fi

# d. no Intel build staged at all: the block says so rather than leaving the
#    summary to call it a payload that passed
block_none="$(make_block none 0)"
run_block "$block_none"
if [ "$block_rc" -eq 0 ] && grep -Fq 'no Plug-Ins-10.11: no Intel build staged from dist/legacy' "$block_none/out"; then
    printf '  ok    and no Intel build at all is recorded as a skip in its own words\n'
else
    printf 'FAIL  %s: the no-Intel-build path did not report itself (%s)\n' "$name" "$(tr '\n' '|' < "$block_none/out")"
    problems=$((problems + 1))
fi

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
# Bounded by the second margin `}`: these two functions sit together and neither
# holds a brace of its own, so a rewrite that loses one leaves a short extraction.
awk '/^keep_logs\(\) \{/ {on=1} on {print} on && /^\}$/ {if (++closed == 2) exit}' \
    tools/build-dmg.sh > "$logs_tree/cleanup.sh"
if [ "$(tail -1 "$logs_tree/cleanup.sh")" = '}' ] \
    && grep -q '^keep_logs() {' "$logs_tree/cleanup.sh" \
    && grep -q '^run_cleanup() {' "$logs_tree/cleanup.sh"; then
    printf '  ok    the cleanup and the logs it keeps come out of build-dmg.sh\n'
else
    printf 'FAIL  %s: keep_logs and run_cleanup could not be extracted from build-dmg.sh\n' "$name"
    problems=$((problems + 1))
fi
# The flag is only honest at the very end: set any earlier, a run that died after
# it would keep nothing, which is the failure this case exists for.
last_line="$(awk 'NF { line = $0 } END { print line }' tools/build-dmg.sh)"
if grep -Fq "legacy_swap_traps 'run_cleanup'" tools/build-dmg.sh \
    && [ "$last_line" = 'build_ok=1' ]; then
    printf '  ok    and the exit trap runs it, and only the last line says the run finished\n'
else
    printf 'FAIL  %s: the trap does not run the cleanup, or build_ok=1 is not the last line (%s)\n' \
        "$name" "${last_line:-empty}"
    problems=$((problems + 1))
fi
cat > "$logs_tree/run.sh" <<'RUN'
set -u
root="$1"; tree="$2"; build_ok="$3"
workdir="$tree/workdir"; started="$workdir/started"
. "$tree/cleanup.sh"
run_cleanup
RUN
# d. a run that died before it wrote a log leaves no empty directory to upload.
#    Before the /tmp fixture below exists, so the only logs in sight are older than
#    this run's stamp.
early="$logs_tree/early"
mkdir -p "$early/workdir"
cp "$logs_tree/cleanup.sh" "$early/"
: > "$early/workdir/started"
early_rc=0
bash "$logs_tree/run.sh" "$early/fakeroot" "$early" 0 > "$early/out" 2>&1 || early_rc=$?
if [ "$early_rc" -eq 0 ] && [ ! -e "$early/fakeroot/dist/logs" ] \
    && ! grep -Fq 'logs kept in' "$early/out"; then
    printf '  ok    and a failure with no log at all leaves nothing to upload\n'
else
    printf 'FAIL  %s: a run with no logs made a directory or named one (%s)\n' "$name" "$(tr '\n' '|' < "$early/out")"
    problems=$((problems + 1))
fi
# A /tmp log from a build that has already been read: older than this run's stamp,
# so it is not this run's failure and must not be uploaded as one.
stale_log="/tmp/voxatl-fixture.stale.log"
fresh_log="/tmp/voxatl-fixture.run.log"
printf 'an earlier run\n' > "$stale_log"
touch -t 201901010000 "$stale_log"
make_run() { # make_run <dir>: a work directory holding two of the logs and the record
    rm -rf "$1"
    mkdir -p "$1/workdir"
    cp "$logs_tree/cleanup.sh" "$1/"
    : > "$1/workdir/started"
    # The stamp is the run's own first file and the logs come a second later, as
    # they do in the run; -nt is read at a second's resolution, so the order has
    # to be a second apart to be the order.
    sleep 1
    printf 'auval said no\n'        > "$1/workdir/auval.log"
    printf '10.11 auval said no\n'  > "$1/workdir/legacy-auval.log"
    printf 'the record\n'           > "$1/workdir/record"
}
# a. a run that failed leaves its logs where the workflow uploads them — and
#    only this run's, so a log one from an earlier failure is not handed over as
#    if it were this run's diagnosis.
failed="$logs_tree/failed"
make_run "$failed"
mkdir -p "$failed/fakeroot/dist/logs"
printf 'an earlier failure\n' > "$failed/fakeroot/dist/logs/earlier-failure.log"
printf 'this run\n' > "$fresh_log"
kept_rc=0
VOXATL_LOG_DIR= bash "$logs_tree/run.sh" "$failed/fakeroot" "$failed" 0 \
    > "$failed/out" 2>&1 || kept_rc=$?
kept="$failed/fakeroot/dist/logs"
if [ "$kept_rc" -eq 0 ] && [ ! -e "$failed/workdir" ]; then
    printf '  ok    a failed run cleans up through the trap and stops saying so at 0\n'
else
    printf 'FAIL  %s: the cleanup answered %d or left the work directory (%s)\n' \
        "$name" "$kept_rc" "$(tr '\n' '|' < "$failed/out")"
    problems=$((problems + 1))
fi
if [ -f "$kept/auval.log" ] && [ -f "$kept/legacy-auval.log" ] \
    && grep -Fq 'auval said no' "$kept/auval.log" \
    && [ ! -e "$kept/record" ] && [ -f "$kept/voxatl-fixture.run.log" ] \
    && [ ! -e "$kept/voxatl-fixture.stale.log" ] \
    && [ ! -e "$kept/earlier-failure.log" ]; then
    printf '  ok    and keeps this run\047s logs, dropping the one an earlier failure left\n'
else
    printf 'FAIL  %s: what was kept is not this run\047s logs (%s)\n' "$name" "$(ls "$kept" 2>/dev/null | tr '\n' ' ')"
    problems=$((problems + 1))
fi
if grep -Fq "logs kept in $kept" "$failed/out"; then
    printf '  ok    and says where they are, so a reader of the failure can find them\n'
else
    printf 'FAIL  %s: the run did not name the directory it kept (%s)\n' "$name" "$(tr '\n' '|' < "$failed/out")"
    problems=$((problems + 1))
fi
# b. a run that finished keeps nothing, so a local build grows no directory
clean="$logs_tree/clean"
make_run "$clean"
clean_rc=0
bash "$logs_tree/run.sh" "$clean/fakeroot" "$clean" 1 > "$clean/out" 2>&1 || clean_rc=$?
if [ "$clean_rc" -eq 0 ] && [ ! -e "$clean/workdir" ] \
    && [ ! -e "$clean/fakeroot/dist/logs" ] \
    && ! grep -Fq 'logs kept in' "$clean/out"; then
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
    > "$here/out" 2>&1 || true
if [ -f "$here/kept/auval.log" ] && [ ! -e "$here/fakeroot/dist/logs" ]; then
    printf '  ok    and VOXATL_LOG_DIR puts them where it says instead\n'
else
    printf 'FAIL  %s: VOXATL_LOG_DIR was not honoured (%s)\n' "$name" "$(tr '\n' '|' < "$here/out")"
    problems=$((problems + 1))
fi
rm -f "$stale_log" "$fresh_log"

printf '\npackaging gates test  %d cases, %d problem(s)' "$cases" "$problems"
[ "$skipped" -eq 0 ] || printf ', %d case(s) skipped' "$skipped"
printf '\n'
printf 'stubbed codesign, spctl and xcrun in the image cases; the run cases read\n'
printf 'build-dmg.sh'"'"'s calls, and one runs its plist step out of the file.\n'
printf 'this proves the verifier'"'"'s decisions and the run'"'"'s calls, not Apple'"'"'s tools.\n'
[ "$problems" -eq 0 ]
