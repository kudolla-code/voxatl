#!/usr/bin/env bash
# Verify a finished image against the record it carries.
#
#   bash tools/verify-image.sh dist/VoxAtl.dmg
#
# Mounts the image read-only and checks what a person opening it relies on: the
# app, both plug-in folders, the installer and the record are there and readable,
# and no bundle but the AU and the VST3 is in the volume at all;
# the app and every bundle verify; the architecture and minimum-version claims in
# the record match the Mach-O headers, for both universal bundles and for the
# Intel 10.11 payload when the image carries it; each plist reports the version
# and the floor the record states; Editor-SHA.txt is the hash the record names;
# the volume's CHECKS.txt is the app's own sealed BUILD-RECORD.txt;
# and the image is signed by the identity the record's signature line names. The
# app and every bundle must carry the team that line names, or none when it says
# ad-hoc: a bundle signed by a different Developer ID still verifies on its own, so
# the team is what holds them together as one product. When the record claims a
# Developer ID, Gatekeeper is asked about the image and each bundle as well, since
# an intact seal is not the same as a file this Mac would open — and the verdict is
# only counted when assessments are enabled, because a Mac with Gatekeeper off
# accepts what it never judged.
#
# Those verdicts are why a Developer ID image has to be notarised and the ticket
# stapled to it before it verifies here: an intact seal by itself is refused, and
# Gatekeeper says why —
#
#     VoxAtl.dmg: rejected
#     source=Unnotarized Developer ID
#
# which this script reports as
#
#     FAIL  Gatekeeper rejects the image as a downloaded disk image
#           (source=Unnotarized Developer ID origin=Developer ID Application: …)
#
# An image that has been notarised but not stapled can pass while Gatekeeper can
# reach Apple's service and fails when it cannot, so the ticket is asked about
# directly: `xcrun stapler validate` runs on the image file, and a Developer ID
# image that carries none fails here rather than on a downloader's offline Mac —
#
#     FAIL  the image carries no notarisation ticket
#           (VoxAtl.dmg does not have a ticket stapled to it)
#
# That question does not depend on this Mac's Gatekeeper switch, because the
# ticket is a property of the file and not of the machine reading it. A Mac with
# no developer tools cannot be asked, and says so as a skip instead of answering.
# Every expectation is read from the record — nothing here names an architecture,
# a macOS version or a project version — and the record's own hashes are among
# them: the file the packaging run puts in the volume's root is held to the
# fingerprint the record gives tools/install-plugins.sh, and the stage and the other
# tools are held to this checkout when it is here.
# Nothing is written to the image or to this Mac's plug-in folders.
#
# Usage: bash tools/verify-image.sh [--release] <image.dmg>   (exit 0 = every
#        check passed). Without the flag an ad-hoc image is a pass, because a
#        build for this Mac is one. With it the record has to name a Developer ID
#        and the file has to carry Apple's stapled ticket, so an ad-hoc image
#        cannot pass as a release one. It is for judging a downloaded image: a
#        --notarise run cannot reach either refusal, since it has already refused
#        an ad-hoc identity and stapled the ticket before it verifies.
set -euo pipefail

# This file's own syntax, before anything is trusted to it. An unbalanced quote
# leaves every line above the break to run, prints a parse error at the end and
# still exits 0 — this script lost its tail that way and reported a pass — so the
# file is parsed once before it is allowed to judge anything.
bash -n "${BASH_SOURCE[0]}" 2>/dev/null \
    || { printf 'error: %s does not parse\n' "${BASH_SOURCE[0]}" >&2; exit 2; }

release=0
if [ "${1:-}" = "--release" ]; then
    release=1
    shift
fi
# A flag written after the image would otherwise be dropped and the run would
# report the plain check's pass — the one verdict this flag exists to prevent.
if [ "$#" -gt 1 ]; then
    printf 'usage: verify-image.sh [--release] <image.dmg>\n' >&2
    exit 2
fi
image="${1:-}"
if [ -z "$image" ]; then
    printf 'usage: verify-image.sh [--release] <image.dmg>\n' >&2
    exit 2
fi
if [ ! -f "$image" ]; then
    printf 'error: %s is not a file\n' "$image" >&2
    exit 1
fi

for tool in hdiutil codesign lipo vtool cmp spctl shasum plutil; do
    command -v "$tool" >/dev/null 2>&1 \
        || { printf 'error: %s is needed but is not on PATH\n' "$tool" >&2; exit 1; }
done

# The tree this script came from, for the parts of the record that name it: the
# stage the image was built from, and the tools that made it. A downloaded image
# can be checked on a Mac with no checkout at all, and then those two fields are
# the skips the run may explain; a run from the checkout may skip nothing, so a
# gate that stopped being asked fails the run instead of reading as one that
# passed. The checkout is the tools directory the script sits in, not one file in
# it: a tree that has lost tools/tree_hash.sh still owes the stage gate, so
# deleting a helper does not buy the allowance.
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
have_checkout=0
[ -d "$root/tools" ] && have_checkout=1
have_tree_hash=0
if [ -f "$root/tools/tree_hash.sh" ]; then
    . "$root/tools/tree_hash.sh"
    have_tree_hash=1
fi
# The supervisor for the mount: a stuck attach is worth saying out loud, and it is
# not worth stopping — the image under it is being read, and half a mount is worse
# than a slow one. A copy of this checker beside an older tools directory has no
# supervisor, and a missing one must not turn a mount into an error, so the plain
# call stands in for it.
watch_slow() { shift 2; "$@"; }
watch_slow_quiet() { shift 2; "$@" >/dev/null 2>&1; }
if [ -f "$root/tools/slow-watch.sh" ]; then
    . "$root/tools/slow-watch.sh"
fi
slow_after="${VOXATL_SLOW_AFTER:-120}"
case "$slow_after" in ''|*[!0-9]*) slow_after=120 ;; esac

# Gatekeeper's own switch, asked once. A Mac with assessments off still answers
# spctl --assess — usually with "accepted" — so a verdict by itself says nothing
# about the image, and the Developer ID branch below reports it as skipped rather
# than counting it.
gatekeeper_status="$(spctl --status 2>&1 || true)"
gatekeeper=0
case "$gatekeeper_status" in
    *enabled*) gatekeeper=1 ;;
esac

checks=0
failures=0
skipped=0
skip_names=""    # the same names as one line: "a, b"
skip_asked=""    # one per line, for the comparison at the end
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
skip() {
    skipped=$((skipped + 1))
    skip_names="${skip_names}${skip_names:+, }$1"
    skip_asked="${skip_asked}$1"$'\n'
    printf 'skip  %s (%s)\n' "$1" "$2"
}

# The skips this run can explain, named. Two gates have to read the tree the image
# was built from — the stage hash and the tool fingerprints — so a copy with no
# checkout beside it may skip those and nothing else. A run from the checkout
# itself can read both, and everything else it needs is on any Mac checking an
# image, so it may skip nothing: a check that quietly turned into a skip is a
# failure here rather than a pass, which is what the check at the end asks.
#
# Named rather than counted, for the reason build-dmg.sh gives for its AU skips:
# two skips where there were two before can be a different two, and a run that
# stopped asking for the stage hash while another gate began skipping would keep
# the total and leave every line reading exactly as it always did.
explained=""
explained_count=0
explained_text="none"
if [ "$have_checkout" -eq 0 ]; then
    explained="|the record's stage hash|the record's fingerprints|"
    explained_count="$(printf '%s' "$explained" | awk -F'|' '{print NF - 2}')"
    explained_text="the record's stage hash and the record's fingerprints"
fi

# The mount is disposable, so the trap detaches whatever happened — including a
# refused attach — rather than tracking whether it succeeded. A signal does not
# run the EXIT trap by itself, so INT and TERM are turned into an exit.
vol="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-verify.XXXXXX")"
trap 'watch_slow_quiet "$slow_after" "hdiutil detach $vol" hdiutil detach "$vol" -force || true; rmdir "$vol" 2>/dev/null || true' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

watch_slow_quiet "$slow_after" "hdiutil attach $image" \
    hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$vol" "$image" \
    || { printf 'error: could not mount %s\n' "$image" >&2; exit 1; }

present() { # present <path> <what>
    if [ -e "$1" ] && [ -r "$1" ]; then
        ok "$2 is present and readable"
    else
        fail "$2 is missing or unreadable ($1)"
    fi
}

verifies() { # verifies <bundle> <what>
    if codesign --verify --deep --strict "$1" >/dev/null 2>&1; then
        ok "$2 verifies"
    else
        fail "$2 does not verify"
    fi
}

# gate <path> <what> [spctl arguments]
# Gatekeeper's verdict, which is not the same question as codesign --verify: a
# seal can be intact while the certificate behind it is revoked, or the bundle is
# one this Mac would refuse to open. Only the record's Developer ID claim can
# justify asking, so this is called from there and nowhere else.
gate() {
    local path="$1" what="$2" verdict detail
    shift 2
    # source= and origin= are the whole diagnosis, and are printed either way:
    # "Unnotarized Developer ID" on the rejection is what names the cause.
    if verdict="$(spctl --assess --verbose "$@" "$path" 2>&1)"; then
        detail="$(printf '%s\n' "$verdict" | grep -E '^(source|origin)=' | paste -sd' ' - || true)"
        ok "Gatekeeper accepts $what${detail:+ ($detail)}"
    else
        detail="$(printf '%s\n' "$verdict" | grep -E '^(source|origin)=' | paste -sd' ' - || true)"
        fail "Gatekeeper rejects $what${detail:+ ($detail)}"
    fi
}

# ticket <image>: whether Apple's notarisation ticket is stapled to the file.
# The ticket is what a Mac with no network falls back on, so an image that was
# notarised but never stapled can pass every seal and Gatekeeper check made by a
# machine that can reach Apple and still refuse to open on a downloader's Mac.
# stapler ships with the developer tools, which a machine checking a download need
# not have: then the question was not asked, and that is what is reported.
# ticket_unchecked <why>: the question stapler would answer could not be asked.
# A skip is the honest answer for a build checked on a Mac without the developer
# tools. A release image has to prove the ticket, so there the absence of an
# answer is the failure — and the sentence is written once, because both ways of
# not asking mean the same thing to whoever has to fix it.
ticket_unchecked() {
    if [ "$release" -eq 1 ]; then
        fail "the image's notarisation ticket is unchecked, and a release image has to prove it ($1)"
    else
        skip "the image's notarisation ticket" "$1"
    fi
}
ticket() {
    local out status=0 reason
    if ! command -v xcrun >/dev/null 2>&1; then
        ticket_unchecked "this Mac has no xcrun to ask stapler with"
        return 0
    fi
    out="$(xcrun stapler validate "$1" 2>&1)" || status=$?
    # the answer is the last line that is not stapler's "Processing:" banner, with
    # its full stop removed so the reported line does not end in ".)"
    reason="$(printf '%s\n' "$out" | sed '/^Processing:/d; /^$/d' | tail -1 | sed 's/\.$//' || true)"
    if [ "$status" -eq 0 ]; then
        ok "the image carries its notarisation ticket"
    elif printf '%s' "$out" | grep -q 'unable to find utility'; then
        ticket_unchecked "stapler is not installed here: ${reason:-xcrun stapler failed}"
    else
        fail "the image carries no notarisation ticket (${reason:-xcrun stapler validate failed})"
    fi
}

# team <path>: the TeamIdentifier codesign reports, without a trailing newline or
# the words "not set". An ad-hoc signature has no team, and neither has an
# unsigned file, so both come back empty.
team() {
    local line
    # An unsigned image makes codesign -dv fail, and pipefail would take that as
    # this function's answer; the failure is the answer the callers want (no team).
    line="$(codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p' || true)"
    [ "$line" = "not set" ] && line=""
    printf '%s' "$line"
}

# ---- what the image carries -------------------------------------------------

# missing_in <root> <expected path, relative to root>...
# The expected paths that are not there, in the order given, comma-separated.
# The packaging run asks its stage this before it writes an image, and the image is
# asked it here: a payload that is empty or half-staged has nothing for the checks
# below to verify, and verifying what is left of one is not a pass. The same rule as
# tools/build-dmg.sh, kept here rather than shared, because an image can be checked
# on a Mac with no checkout at all; tools/bundle_rule_test.sh holds the two copies
# to the same answer on the same trees.
missing_in() {
    local root="$1" expected missing=""
    shift
    for expected in "$@"; do
        [ -e "$root/$expected" ] || missing="${missing}${missing:+, }$expected"
    done
    printf '%s' "$missing"
}

# The app, the AU and the VST3, plus the Intel pair in Plug-Ins-10.11 when that
# payload is there: one list, walked by the presence, signature, team and
# Gatekeeper checks alike, so a bundle cannot be verified by one and forgotten by
# another.
record="$vol/CHECKS.txt"
# Every expectation below is read out of the record, so an image without one has
# nothing to be held to and is said once rather than checked field by field:
# reading a record that is not there turned one answer — this image was never
# checked — into a FAIL for a missing CHECKS.txt, a sed error, and a failure for
# every field of the file. An image built with --no-checks carries
# CHECKS-NOT-RUN.txt in place of a record, and one built by an older run carries
# neither, so both shapes are named for what they are.
if [ ! -e "$record" ]; then
    if [ -e "$vol/CHECKS-NOT-RUN.txt" ]; then
        printf 'error: the image carries CHECKS-NOT-RUN.txt, not CHECKS.txt: it was built with --no-checks, so there is nothing to verify it against\n' >&2
    else
        printf 'error: the image carries no CHECKS.txt: nothing recorded what it should pass, so there is nothing to verify it against\n' >&2
    fi
    exit 1
fi
signed_paths=("$vol/VoxAtl.app" "$vol/Plug-Ins/VoxAtl.component" "$vol/Plug-Ins/VoxAtl.vst3")
if [ -d "$vol/Plug-Ins-10.11" ]; then
    # the pair by name rather than whatever the folder holds, so an empty folder is
    # a missing path below rather than a silently shorter list
    signed_paths+=("$vol/Plug-Ins-10.11/VoxAtl.component" "$vol/Plug-Ins-10.11/VoxAtl.vst3")
fi

present "$record" "CHECKS.txt"
present "$vol/Install Plug-Ins.command" "Install Plug-Ins.command"
# The app is one path, and everything behind it reads it: a signature, a team and
# a header check for an app that is not there would each fail on the same absence,
# and so would the BUILD-RECORD.txt it carries. One line and a stop, as the
# payload answers below. It is not `present` followed by an exit, because that
# line is also what a missing installer answers, and there the payload is still
# worth checking.
if [ ! -e "$vol/VoxAtl.app" ] || [ ! -r "$vol/VoxAtl.app" ]; then
    fail "VoxAtl.app is missing or unreadable ($vol/VoxAtl.app)"
    exit 1
fi
ok "VoxAtl.app is present and readable"
# The payload is the bundles, and it gets the packaging run's
# own rule rather than a per-bundle copy of it: one line and a stop, so an image
# missing a bundle does not also fail a signature and a header check on a bundle
# that is not there, and the line names what is missing the way the run that wrote
# the image would have.
payload_allowed=()
for path in "${signed_paths[@]:1}"; do payload_allowed+=("${path#"$vol"/}"); done
payload_missing="$(missing_in "$vol" "${payload_allowed[@]}")"
if [ -z "$payload_missing" ]; then
    ok "the image payload carries every bundle it names"
else
    fail "the image payload is missing $payload_missing: nothing was there to check, so nothing was checked"
    exit 1
fi

# ---- signatures -------------------------------------------------------------

for path in "${signed_paths[@]}"; do
    verifies "$path" "${path#"$vol"/}"
done

# ---- nothing in the image but the AU and the VST3 ---------------------------

# Every folder in the image is something a person can double-click, and the
# installer there would copy whatever bundle it found into ~/Library. So the volume
# may hold no bundle but the ones just verified, under the same names: one list, so
# a bundle those checks never saw cannot ride along. The names are this script's,
# not the record's — the record describes the build that made the image, and this
# is the contract an image has to meet whoever made it: an AAX here is a bundle
# nothing signed for Pro Tools.
# The same rule as tools/build-dmg.sh, kept here rather than shared, because an
# image can be checked on a Mac with no checkout at all.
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

allowed=()
for path in "${signed_paths[@]}"; do allowed+=("${path#"$vol"/}"); done
strays="$(strays_in "$vol" "${allowed[@]}")"
if [ -z "$strays" ]; then
    ok "the image carries no bundle but the AU and the VST3"
else
    while IFS= read -r stray; do
        fail "the image carries $stray, which is not the AU or the VST3"
    done <<< "$strays"
fi

# ---- nothing at the root that nothing reads --------------------------------

# The rule above looks for bundles, and an image is more than bundles: a .DS_Store
# from a Finder visit, a forgotten .command, an old helper left behind by a run —
# each would ride in the image and no check below would open it, because none of
# them expects it. So the root is held to exactly what the image ships: the
# entries build-dmg.sh stages there, and Plug-Ins-10.11 for a run that staged it.
#
# Nothing is allowed for macOS to have written by itself. .fseventsd,
# .Spotlight-V100, .Trashes, .TemporaryItems and .apdisk were on the list so that
# a writable mount could not fail an image nobody had touched — but the build
# copies files in, no Finder is involved, and this script mounts read-only, so
# none of them can appear in an image nobody has browsed. Listed, each was an
# entry a planted directory could use, which is the practice this refuses.
# CHECKS-NOT-RUN.txt is out for the same reason: a --no-checks image is refused
# before the mount, so a root carrying that stamp never reaches here, and while it
# was listed a run that stopped refusing could still pass this check.
root_expected=("VoxAtl.app" "Plug-Ins" "Install Plug-Ins.command"
               "CHECKS.txt" "READ ME FIRST.txt" "Applications")
[ -d "$vol/Plug-Ins-10.11" ] && root_expected+=("Plug-Ins-10.11")
# One comparison, both sides sorted by the same tool with the same collation, so
# the order ls happens to give is not part of the question, and both directions of
# it. comm -13 prints the lines only the volume has — the entries nothing stages
# there — and comm -23 the lines only the list has, a staged name the volume does
# not carry. Both empty is the pass. With only the first direction a volume short
# of a staged entry passed here: READ ME FIRST.txt could go missing and nothing
# below opened it, while a name that is not there cannot appear in what nothing
# reads. The checks above refuse an absent record, app, plug-ins or installer one
# at a time; this refuses any other name the run stages and the image lacks, in the
# words of the list that starts it.
root_found="$(ls -A "$vol" 2>/dev/null | LC_ALL=C sort | sed '/^$/d')"
root_want="$(printf '%s\n' "${root_expected[@]}" | LC_ALL=C sort)"
root_extra="$(comm -13 <(printf '%s\n' "$root_want") <(printf '%s\n' "$root_found") \
    | paste -sd, - | sed 's/,/, /g')"
root_missing="$(comm -23 <(printf '%s\n' "$root_want") <(printf '%s\n' "$root_found") \
    | paste -sd, - | sed 's/,/, /g')"
if [ -z "$root_extra" ] && [ -z "$root_missing" ]; then
    ok "the volume's root holds nothing but the files a reader and the installer expect"
else
    if [ -n "$root_extra" ]; then
        fail "the volume's root holds $root_extra, which nothing in the image reads: a release image carries no .DS_Store, no leftover script and no old helper"
    fi
    if [ -n "$root_missing" ]; then
        fail "the volume's root is missing $root_missing, which the run stages there: an image short of an entry a reader or the installer expects is not the one the build made"
    fi
fi

# ---- one identity across the image -----------------------------------------

# The app and every plug-in have to carry one team: each passes codesign --verify on
# its own even when it was signed with a different Developer ID, so without this an
# image can vouch for two identities at once and a host would load a bundle from a
# team nothing else in the image belongs to.
#
# They are held to the team the record's signature line names, not to the disk
# image's own: codesign does not report a TeamIdentifier for every signed image — a
# Developer ID image can answer "not set" — and comparing each bundle with that
# empty answer failed a correct image. The image's team is compared when it is
# reported, and the image itself is held to the record in the last section.
record_sig="$(sed -n 's/^signature  *//p' "$record" 2>/dev/null | head -1 || true)"
# The team the bundles have to carry, read off the end of that same line. The image
# is not asked for a TeamIdentifier: the line names the identity, and the identity
# is what the image is compared with below.
record_team="$(printf '%s' "$record_sig" | sed -n 's/.*(\([A-Z0-9]\{10\}\)) *$/\1/p')"
# What the record asks of a bundle, in the words its `ok` line uses: a team when
# the signature line names one, and no team when it is ad-hoc. The test itself is
# one string comparison - empty equals empty is the ad-hoc case.
if [ -n "$record_team" ]; then
    wanted_team="the team the record names ($record_team)"
else
    wanted_team="no team, as the record's ad-hoc signature has none"
fi
for path in "${signed_paths[@]}"; do
    what="${path#"$vol"/}"
    path_team="$(team "$path")"
    if [ "$path_team" = "$record_team" ]; then
        ok "$what carries $wanted_team"
    else
        fail "$what is signed by team '${path_team:-none}', the record names ${record_team:-none}"
    fi
done

# ---- what the record claims about the machines it opens on ------------------

# floors_in <binary>: the minimum macOS the Mach-O headers claim, trimmed and
# deduplicated into the one line the record's payload lines are written in.
# vtool names the floor "minos" under LC_BUILD_VERSION and "version" under the
# older LC_VERSION_MIN_MACOSX, which a 10.11 deployment target still writes.
# That command is printed as `cmd LC_VERSION_MIN_MACOSX`, its name on the next
# line, so the marker is the line of its own and the `version` after it is the
# floor rather than the tool that linked the slice. tools/floor_rule_test.sh
# holds this and tools/aax_validate.py's block parser to one answer on the same
# binaries, since the two read these headers with different code.
floors_in() {
    vtool -show-build "$1" 2>/dev/null \
        | awk '$1 == "minos" { print $2 } /LC_VERSION_MIN_MACOSX/ { legacy = 1; next } legacy && $1 == "version" { print $2; legacy = 0 }' \
        | sed -E 's/(\.0)+$//' | LC_ALL=C sort -u | paste -sd' ' -
}

# headers <bundle> <archs the record claims> <minimum it claims>
# Only the Mach-O headers are read, and what they must say comes from the record;
# what they are reported against is the bundle's path in the image.
headers() {
    local bundle="$1" want_archs="$2" want_min="$3"
    local what="${bundle#"$vol"/}" binary="$bundle/Contents/MacOS/VoxAtl" archs mins want_rule
    # 12.0.0 and 12.0 are the same claim, and 12 is what the headers print.
    want_rule="$(printf '%s' "$want_min" | sed -E 's/(\.0)+$//')"
    if [ ! -f "$binary" ]; then
        fail "$what carries no binary to read its headers"
        return 0
    fi
    archs="$(lipo -archs "$binary" 2>/dev/null || true)"
    if [ "$archs" = "$want_archs" ]; then
        ok "$what carries $archs"
    else
        fail "$what carries '${archs}', the record says '$want_archs'"
    fi
    mins="$(floors_in "$binary" || true)"
    if [ "$mins" = "$want_rule" ]; then
        ok "$what needs macOS $want_min on every slice"
    else
        fail "$what needs macOS ${mins:-nothing}, the record says $want_min"
    fi
}

# Each folder is held to the line the record writes for it and to nothing else,
# since that line is the only place a floor or an architecture is named: a payload
# with no line is an unchecked payload, not one that passes quietly.
payload() { # payload <folder> <how the record's line starts>
    local folder="$1" start="$2" line minos archs name pattern
    # The dot is made literal, so 10.11 selects its own line and not 10x11.
    pattern="${start//\./\\.}"
    line="$(sed -n "s/^  $pattern macOS \([0-9.]*\)+, \(.*\), both bundles$/\1 \2/p" \
            "$record" 2>/dev/null | head -1)"
    if [ -z "$line" ]; then
        fail "the record states no '$start macOS X+, Y, both bundles' line"
        return 0
    fi
    minos="${line%% *}"
    archs="${line#* }"
    ok "the record claims macOS $minos+, $archs for $folder"
    for name in VoxAtl.component VoxAtl.vst3; do
        headers "$vol/$folder/$name" "$archs" "$minos"
    done
}

payload Plug-Ins "plug-ins"
# The Intel payload is optional: its folder is there only on a run that built
# dist/legacy, and then its own line has to be too.
if [ -d "$vol/Plug-Ins-10.11" ]; then
    payload Plug-Ins-10.11 "plug-ins 10.11"
fi

# ---- the version and the floor the plists claim ----------------------------

# The headers say which Macs the binaries open on; the plists say it in the form a
# Finder and a host read, and they are written by different things — the app's by
# the stage, the plug-ins' by juceaide — so a configure can leave one naming a
# version or a floor this tree does not build while every header check above
# passes. Both are held to what the record states: `version`, which the packaging
# run reads out of native/CMakeLists.txt's project(), and `deployment`, which the
# run read back out of the headers. It is the same question tools/aax_validate.py
# asks its bundle, with the same two answers: both version keys, and the floor only
# when a plist states one, because JUCE writes none for the AU and the VST3.
version_line="$(sed -n 's/^version  *//p' "$record" 2>/dev/null | head -1 || true)"
floor_line="$(sed -n 's/^deployment  *macOS  *//p' "$record" 2>/dev/null | head -1 || true)"
if [ -z "$version_line" ]; then
    fail "the record states no version this script can read, so no plist's version is checked"
fi
if [ -z "$floor_line" ]; then
    fail "the record states no 'deployment macOS X' floor, so no plist's floor is checked"
fi
version_rule="$(printf '%s' "$version_line" | sed -E 's/(\.0)+$//')"

# claim_of <plist> <key>: the value the plist states, or empty when it states none.
# plutil writes its "Could not extract value" answer to stdout and exits non-zero,
# so the status is what says there is a value: read as text, a missing key would be
# compared as though the plist had claimed it.
claim_of() {
    local value
    if value="$(plutil -extract "$2" raw "$1" 2>/dev/null)"; then
        printf '%s' "$value"
    fi
}

# claims <bundle> <what> [the floor to hold it to]: each plist held to the
# record's two answers. A value the record does not state is a failure said once
# above, so it is not asked again here and reported as one per bundle. The floor
# is the caller's when it names one — the Intel pair is built for an older macOS
# than the image's own `deployment` line says — and that line otherwise.
claims() {
    local bundle="$1" what="$2" floor="${3-$floor_line}" plist claimed stated
    plist="$bundle/Contents/Info.plist"
    if [ ! -f "$plist" ] || [ ! -r "$plist" ]; then
        fail "$what carries no readable Contents/Info.plist"
        return 0
    fi
    if [ -n "$version_line" ]; then
        for key in CFBundleShortVersionString CFBundleVersion; do
            claimed="$(claim_of "$plist" "$key")"
            rule="$(printf '%s' "$claimed" | sed -E 's/(\.0)+$//')"
            if [ -n "$claimed" ] && [ "$rule" = "$version_rule" ]; then
                ok "$what reports $key $claimed, the version the record names"
            else
                fail "$what reports $key ${claimed:-nothing}, the record names $version_line"
            fi
        done
    fi
    stated="$(claim_of "$plist" LSMinimumSystemVersion)"
    if [ -z "$stated" ]; then
        ok "$what states no LSMinimumSystemVersion, so the floor it claims is its headers' alone"
    elif [ -z "$floor" ]; then
        : # the record's missing line is the failure; a second one per bundle is noise
    elif [ "$(printf '%s' "$stated" | sed -E 's/(\.0)+$//')" \
             = "$(printf '%s' "$floor" | sed -E 's/(\.0)+$//')" ]; then
        ok "$what needs macOS $stated, the floor the record names"
    else
        fail "$what needs macOS $stated, the record names macOS $floor"
    fi
}

# Every plist the image carries: the three its About page and the hosts'
# registrars read, and the Intel pair when the run staged one. The pair's floor
# is the floor its own line states, because that payload is built for 10.11
# while the rest is not; its version is the record's like the others', since the
# packaging run writes one version into every plist it stages.
legacy_floor=""
if [ -d "$vol/Plug-Ins-10.11" ]; then
    legacy_floor="$(sed -n 's/^  plug-ins 10\.11 macOS \([0-9.]*\)+, .*/\1/p' \
        "$record" 2>/dev/null | head -1)"
fi
plist_bundles=(VoxAtl.app Plug-Ins/VoxAtl.component Plug-Ins/VoxAtl.vst3)
[ ! -d "$vol/Plug-Ins-10.11" ] \
    || plist_bundles+=(Plug-Ins-10.11/VoxAtl.component Plug-Ins-10.11/VoxAtl.vst3)
held=" "
for plist_bundle in "${plist_bundles[@]}"; do
    plist_floor="$floor_line"
    case "$plist_bundle" in Plug-Ins-10.11/*) plist_floor="$legacy_floor" ;; esac
    held="$held$plist_bundle/Contents/Info.plist "
    claims "$vol/$plist_bundle" "$plist_bundle" "$plist_floor"
done

# A plist this script did not read is one nothing holds to the record, and the
# claim above is about every plist in the image rather than about the list: a
# helper's, a framework's or a resource bundle's plist would otherwise arrive
# unread while every line before this still passed.
while IFS= read -r found; do
    case "$held" in
        *" $found "*) ;;
        *) fail "$found is a plist in the image that this script does not read, so nothing holds its version and floor to the record" ;;
    esac
done < <(cd "$vol" && find . -name '*.plist' -type f | sed 's|^\./||' | LC_ALL=C sort)

# ---- the editor hash the app and its plug-ins share ------------------------

editor="$vol/VoxAtl.app/Contents/Resources/Editor-SHA.txt"
if [ -f "$editor" ] && [ -r "$editor" ]; then
    sha="$(head -1 "$editor" | tr -d '[:space:]')"
    if [ "${#sha}" -eq 64 ] && [ -z "${sha//[0-9a-f]/}" ]; then
        ok "Editor-SHA.txt is a 64-character hash"
    else
        fail "Editor-SHA.txt is not a 64-character hex hash (${#sha} characters)"
    fi
    prefix="$(sed -n 's/.*(\([0-9a-f]\{12\}\)\.\.\.).*/\1/p' "$record" 2>/dev/null | head -1)"
    if [ -z "$prefix" ]; then
        fail "the record names no editor hash to compare with"
    else
        case "$sha" in
            "$prefix"*) ok "Editor-SHA.txt starts with the record's $prefix" ;;
            *) fail "Editor-SHA.txt is $sha, the record names $prefix..." ;;
        esac
    fi
else
    fail "the app carries no readable Editor-SHA.txt"
fi

# ---- the record in the volume is the one sealed inside the app -------------

app_record="$vol/VoxAtl.app/Contents/Resources/app/BUILD-RECORD.txt"
if [ -f "$app_record" ]; then
    if cmp -s "$record" "$app_record"; then
        ok "CHECKS.txt is byte-identical to the app's BUILD-RECORD.txt"
    else
        fail "CHECKS.txt and the app's BUILD-RECORD.txt differ"
    fi
else
    fail "the app carries no BUILD-RECORD.txt to compare with"
fi

# ---- the hashes of what made the image -------------------------------------
# The record names the stage it was built from and every tool it ran, by content
# hash. A hash nobody reads back is decoration, so the one fingerprint that has to
# come from the image is read here: tools/install-plugins.sh, which the packaging
# run copies into the volume's root as "Install Plug-Ins.command", and which the
# root list above has already said is there. The stage and the other tools — the
# ceiling the run's own step reads among them — are held to this checkout, when it
# is here.

tools_seen=0
tree_ok=0
tree_missing=0
installer_checked=0

stage_line="$(sed -n 's/^stage  *//p' "$record" 2>/dev/null | head -1 || true)"
stage_want=""
case "$stage_line" in
    packaging/stage\ sha256\ *\(*entries\))
        stage_want="${stage_line#packaging/stage sha256 }"
        stage_entries="${stage_want##*\(}"; stage_entries="${stage_entries%% *}"
        stage_want="${stage_want%% *}" ;;
esac
if [ -z "$stage_want" ]; then
    fail "the record states no stage hash this script can read: '${stage_line:-nothing}'"
elif [ "$have_tree_hash" -eq 0 ]; then
    skip "the record's stage hash" \
        "there is no tools/tree_hash.sh here to recompute it from"
elif [ ! -d "$root/packaging/stage" ]; then
    skip "the record's stage hash" \
        "there is no packaging/stage here to recompute it from"
else
    stage_got="$(tree_hash "$root/packaging/stage")"
    stage_got_entries="$(find "$root/packaging/stage" \( -type f -o -type l \) | wc -l | tr -d ' ')"
    if [ "$stage_got" = "$stage_want" ] && [ "$stage_got_entries" = "$stage_entries" ]; then
        ok "the record's stage hash is this checkout's packaging/stage ($stage_entries entries)"
    else
        fail "the record's stage hash is $stage_want ($stage_entries entries); this checkout's packaging/stage hashes to $stage_got ($stage_got_entries entries)"
    fi
fi

# Each tool line is "  <path>  <12-hex>", the shape the record writes. A suite's
# note or a range line carries no trailing hash and is not a tool.
while IFS=' ' read -r tool want; do
    [ -n "$tool" ] || continue
    tools_seen=$((tools_seen + 1))
    case "$tool" in
        tools/install-plugins.sh)
            # The one script the packaging run puts in the volume's root, under
            # the name it gives it there; the root's other entries are the app,
            # the two payload folders, the record and the read-me. Presence is
            # the root list's answer, so this says what its bytes are and leaves
            # an absent one to that line: one absence, one failure. Every other
            # tool the record names is a file of this checkout.
            in_image="$vol/Install Plug-Ins.command"
            installer_checked=1
            if [ -f "$in_image" ]; then
                got="$(shasum -a 256 "$in_image" | cut -c1-12)"
                if [ "$got" = "$want" ]; then
                    ok "the image's Install Plug-Ins.command is $tool@$want"
                else
                    fail "the image's Install Plug-Ins.command hashes to $got; the record names $tool@$want"
                fi
            fi ;;
        *)
            if [ -f "$root/$tool" ]; then
                got="$(shasum -a 256 "$root/$tool" | cut -c1-12)"
                if [ "$got" = "$want" ]; then
                    tree_ok=$((tree_ok + 1))
                else
                    fail "the record's fingerprint for $tool is $want; this checkout's copy hashes to $got"
                fi
            else
                tree_missing=$((tree_missing + 1))
            fi ;;
    esac
done <<< "$(sed -n 's/^  \([^ ]*\) \{1,\}\([0-9a-f]\{12\}\)$/\1 \2/p' "$record" 2>/dev/null || true)"

if [ "$tools_seen" -eq 0 ]; then
    fail "the record lists no tool fingerprints"
else
    if [ "$installer_checked" -eq 0 ]; then
        fail "the record names no fingerprint for tools/install-plugins.sh, so the image's Install Plug-Ins.command is unchecked"
    fi
    if [ "$tree_ok" -gt 0 ]; then
        ok "the record's fingerprints are this checkout's for $tree_ok tools"
    fi
    if [ "$tree_missing" -gt 0 ]; then
        # One name however many tools are absent: the budget above compares
        # names, and a count in the name would make every different checkout a
        # different skip to compare.
        skip "the record's fingerprints" \
            "there is no copy of them here"
    fi
fi

# ---- the image's signature is the one the record names ---------------------

# record_sig was read with the identity check above: the same line names both the
# team every bundle has to carry and the identity this image has to be signed by.
image_sig="$(codesign -dv "$image" 2>&1 || true)"
# The certificate the image names, which is the leaf Authority codesign prints: an
# ad-hoc image prints none, and a Developer ID one prints the string the record
# holds whole — so the claim is one comparison, not a search of the output.
signer="$(printf '%s\n' "$image_sig" | sed -n 's/^Authority=//p' | head -1)"
case "$record_sig" in
    ad-hoc*)
        if [ -z "$signer" ]; then
            ok "the record says ad-hoc and the image names no signer"
            # The image agrees with its record and is still not releasable: this is
            # the one thing a downloader's Mac will refuse, so the mode that asks
            # for a release refuses it here rather than after it ships.
            if [ "$release" -eq 1 ]; then
                fail "the record says ad-hoc, so this image runs only on the Mac that built it: a release image is signed by a Developer ID and carries Apple's stapled ticket (build one with tools/build-dmg.sh --notarise)"
            fi
        else
            fail "the record says ad-hoc but the image is signed by $signer"
        fi ;;
    "Developer ID Application: "*)
        if [ "$signer" = "$record_sig" ]; then
            ok "the image is signed by $signer"
        else
            fail "the image is signed by '${signer:-nothing}', the record names $record_sig"
        fi
        # The ticket first: it is a property of the file, so it is asked about
        # whatever this Mac's Gatekeeper switch says, and it is what the verdicts
        # below rest on where Apple cannot be reached.
        ticket "$image"
        # A Developer ID is a claim about Gatekeeper, and the seal checks above do
        # not ask it: a certificate that has been revoked, or a bundle this Mac
        # would refuse to open, still verifies. So the claim is put to Gatekeeper
        # itself — the image as a downloaded disk image, each bundle as a host
        # would see it — and a rejection is a failure here like any other. Only
        # when assessments are on, though: with Gatekeeper off, spctl answers
        # "accepted" for what it never judged, and a green line from that would be
        # this check saying nothing.
        if [ "$gatekeeper" -eq 1 ]; then
            ok "Gatekeeper is enabled, so the verdicts below are the ones a download gets"
            gate "$image" "the image as a downloaded disk image" \
                --type open --context context:primary-signature
            for path in "${signed_paths[@]}"; do
                gate "$path" "${path#"$vol"/}"
            done
        else
            skip "Gatekeeper's verdict on the image and on every bundle" \
                "this Mac reports '${gatekeeper_status:-no answer}', so spctl would accept what it did not judge"
        fi ;;
    "")
        fail "the record states no signature" ;;
    *)
        fail "the record's signature line is not one this script knows: $record_sig" ;;
esac

# ---- the skip budget ------------------------------------------------------
# Last, because every skip is on record by the time this runs. The summary could
# read "checks, 0 failures" with a gate that never ran behind it, which is the
# shape clean_install_test.sh holds its AU skips to as well. The names recorded by
# skip() are compared against the list set at the top, so the failure names the
# skip this machine does not explain — a substitution, not a surplus.
unexplained=""
while IFS= read -r asked; do
    [ -n "$asked" ] || continue
    case "$explained" in
        *"|$asked|"*) ;;
        *) unexplained="${unexplained}${unexplained:+, }$asked" ;;
    esac
done <<< "$skip_asked"
if [ -n "$unexplained" ]; then
    fail "the run skipped $unexplained, which this machine does not explain (it explains $explained_text; skipped: $skip_names): a check that used to run now says skipped"
elif [ "$skipped" -gt "$explained_count" ]; then
    # Only reachable with every name explained and one of them recorded twice —
    # the backstop the count was, kept behind the check that names the skip.
    fail "the run skipped $skipped check$([ "$skipped" -eq 1 ] || printf 's'), more than the $explained_count this machine explains (skipped: $skip_names): a check that used to run now says skipped"
fi
budget_where="this checkout"
[ "$explained_count" -eq 0 ] || budget_where="a run with no checkout beside it"
printf 'budget  %d skipped, %d explained by %s\n' "$skipped" "$explained_count" "$budget_where"

# The image is named in the summary, not only in the usage line at the top: a
# job that reads this line to decide a packaging run passed can then hold the
# verdict to the file it means rather than to whichever image the run opened.
# It is the path this script was given, so it is the caller's name for the file.
printf '\nverify  %s  %d checks, %d failures' "$image" "$checks" "$failures"
[ "$skipped" -eq 0 ] || printf ', %d skipped' "$skipped"
printf '\n'
[ "$failures" -eq 0 ]
