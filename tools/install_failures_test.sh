#!/usr/bin/env bash
# The installer's refusals: every way it stops before "Done".
#
#     bash tools/install_failures_test.sh        (exit 0 = every check passed)
#
# tools/install-plugins.sh is the only script a user runs. Its happy paths belong
# to install_auval_test.sh and install_choice_test.sh; what nothing drove is what it
# does when it cannot go on. Every refusal in the script is a case here, one each:
# no folder to install from, a folder that is not one, no HOME, a Mac that is not
# one, a destination it cannot create, a copy it cannot replace, a copy it cannot
# write, a copy whose bytes are not the source's, a bundle that does not verify,
# and a Plug-Ins folder holding neither bundle. Each is checked for its exit status
# and for the sentence a person would read, and "Done" must not appear: a run that
# carried on past one of these is the failure this suite is for.
#
# The missing `auval-ceiling.sh` refusal this suite was first asked for no longer
# exists — the image carries one file and the installer reads nothing beside it —
# so the last case is the positive form of that: it installs from a folder holding
# the script and nothing else.
#
# It needs macOS, because the installer refuses anywhere else, and nothing more:
# HOME and TMPDIR are throwaway per case, and sw_vers, killall, codesign, auval and
# uname are stubs, so this Mac's Audio Unit list, its plug-in folders and its system
# are never read. The one case that needs HOME absent runs under `env -u`, and the
# only one that makes a folder unreadable puts the mode back before the trap runs.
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

work="$(mktemp -d "${TMPDIR:-/tmp}/voxatl-install-failures.XXXXXX")"
# the read-only case leaves a directory without its write bit; the trap must be
# able to empty it
cleanup() { chmod -R u+rwX "$work" 2>/dev/null || true; rm -rf "$work"; }
trap cleanup EXIT

# ---- the image, and the tools it would ask this Mac ------------------------
# The root holds the installer and the two bundles, and nothing else: that is the
# whole image, and the last case proves it is enough.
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

stubs="$work/stubs"
mkdir -p "$stubs"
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
printf 'killall\n' >> "${CALLS:-/dev/null}"
STUB
cat > "$stubs/auval" <<'STUB'
#!/bin/sh
printf 'AU VALIDATION SUCCEEDED\n'
STUB
chmod +x "$stubs/sw_vers" "$stubs/codesign" "$stubs/killall" "$stubs/auval"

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
has "and says the image's copy is damaged" "$out" \
    "error: the installed VoxAtl.component does not verify, so the copy in $image/Plug-Ins is damaged"
has_not "with nothing written" "$out" "Done."

# ---- a folder holding neither bundle --------------------------------------
mkdir -p "$work/empty-plugins"
install_from nothing-to-install "$work/empty-plugins"
expect "a folder with neither bundle stops the install" 1 "$rc"
has "and says what it looked for" "$out" \
    "error: $work/empty-plugins holds neither VoxAtl.component nor VoxAtl.vst3"
has_not "with nothing written" "$out" "Done."

# ---- one file, and nothing beside it --------------------------------------
# What replaced the missing-ceiling refusal: the script is copied into a folder of
# its own, with no helper to read, and has to install from the image's Plug-Ins
# just the same.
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

printf '\ninstall failures  %d checks, %d failures\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
