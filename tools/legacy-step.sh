#!/bin/bash
# The Intel 10.11 build's step: swap this Mac's plug-ins for it, prove it loads,
# put the shipped ones back, stage the pair — sourced, not run.
#
#   . tools/legacy-step.sh
#   legacy_copy         # stage dist/legacy into the image's Plug-Ins-10.11, and
#                       #     read what it was built for into legacy_min,
#                       #     legacy_archs, legacy_version, legacy_built
#   legacy_stage        # 0 = loaded and staged, or skipped with its reason; dies
#                       #     when the build was loaded and did not work
#
# Here rather than inside tools/build-dmg.sh for the reason tools/auval-step.sh is:
# reaching this branch on a real tree needs CMake, JUCE, an Intel pair built by
# tools/build-legacy.sh and a Mac that can execute x86_64. Its ordering is what
# makes it safe — the restore is armed before the Intel copy goes on, runs whatever
# the scan said, and only then may the run stop — and ordering is exactly what a
# suite of string pins cannot see. tools/legacy_step_test.sh drives every path of
# this with stubs for arch, auval, host_test and the installer.
#
# The caller provides the run's own pieces, so what is exercised here is what the
# run does: `checks`, `install`, `host_test`, `host_ceiling`, `AUVAL_CEILING`,
# `au_installed`, `workdir`, `legacy_archs`, `legacy_min`, `legacy_version`,
# `legacy_built`; and `step`, `say`, `note`, `skip_note`, `die`,
# `require_headless_start`, `legacy_swap_arm`, `legacy_swap_restore`,
# `run_within_ceiling`, and for legacy_copy `editor_sha`, `slow_after` and
# `watch_slow`.

# ---- staging it into the image ---------------------------------------------

# A Mac on 10.11 through 11 cannot load the universal bundles: their floor is 12.0,
# and this pair is what serves those systems. It is copied here so it is signed and
# icon-checked with the rest, but this is not the decision to ship it: the step
# below loads it, and a folder nothing could open is taken back out. The installer
# will copy Plug-Ins-10.11 onto the Mac that needs it, so the folder has to be one a
# gate opened, not one that exists.
#
# Nothing to stage is not a failure — no dist/legacy copy is the ordinary image, and
# the step below says so in the record. What cannot be staged stops the run, because
# each of these is a pair that would otherwise ship with nothing saying what it is.
legacy_copy() {
    local legacy_bundle carried file
    legacy_min=""
    legacy_archs=""
    legacy_version=""
    legacy_built=""
    [ -f dist/legacy/VoxAtl.component/Contents/MacOS/VoxAtl ] || return 0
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
    # A copy that failed leaves half a bundle where the image would sign it, so it
    # stops the run here rather than at the first host that loads the other half.
    watch_slow "$slow_after" "staging the 10.11 AU" \
        ditto dist/legacy/VoxAtl.component dist/stage/Plug-Ins-10.11/VoxAtl.component \
        || die "the 10.11 AU could not be copied into the image (ditto dist/legacy/VoxAtl.component): rebuild it with bash tools/build-legacy.sh"
    watch_slow "$slow_after" "staging the 10.11 VST3" \
        ditto dist/legacy/VoxAtl.vst3 dist/stage/Plug-Ins-10.11/VoxAtl.vst3 \
        || die "the 10.11 VST3 could not be copied into the image (ditto dist/legacy/VoxAtl.vst3), so Plug-Ins-10.11 is not the pair the AU was staged from: rebuild it with bash tools/build-legacy.sh"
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
}

# Whether this Mac can execute the Intel build at all, which is a question macOS
# may answer with a Rosetta dialog and then wait on: bounded, so a run with nobody
# at the keyboard records a skip here rather than stopping on a prompt, and the
# reason it gives is the one that happened. The 30s is the default rather than a
# constant for the same reason the other two ceilings are overridable: a suite can
# drive the bound in a second.
legacy_probe=""
legacy_probe_ceiling="${VOXATL_INTEL_PROBE_CEILING:-30}"
case "$legacy_probe_ceiling" in ''|*[!0-9]*) legacy_probe_ceiling=30 ;; esac

legacy_intel_runs() {
    local rc=0
    run_within_ceiling "$legacy_probe_ceiling" "$workdir/intel-probe.log" \
        arch -x86_64 /usr/bin/true || rc=$?
    if [ "$rc" -eq 2 ]; then
        legacy_probe="did not answer whether it can run the Intel build in ${legacy_probe_ceiling}s (arch -x86_64 /usr/bin/true, which waits on a Rosetta prompt)"
        return 1
    elif [ "$RUN_STATUS" -ne 0 ]; then
        legacy_probe="cannot execute the x86_64 build and has no Rosetta"
        return 1
    fi
    return 0
}

legacy_stage() {
    local legacy_au legacy_vst legacy_installer legacy_status legacy_why
    local legacy_auval_rc legacy_host_rc
    legacy_au=dist/legacy/VoxAtl.component/Contents/MacOS/VoxAtl
    legacy_vst=dist/legacy/VoxAtl.vst3
    host_test="${host_test:-native/build/host_test_artefacts/Release/host_test}"

    step "loading the Intel 10.11 build before it rides in the image"
    if [ -f "$legacy_au" ] && [ -d dist/stage/Plug-Ins-10.11 ]; then
        # `arch -x86_64` is this native arch on an Intel Mac and Rosetta on Apple
        # Silicon, so one form runs the Intel build wherever it can run at all.
        if [ "$checks" -eq 0 ] || [ "$install" != "here" ] || [ ! -x "$host_test" ] \
            || ! command -v auval >/dev/null; then
            rm -rf dist/stage/Plug-Ins-10.11
            say "this run cannot load an installed Audio Unit, so Plug-Ins-10.11 is not staged"
            skip_note "10.11 build" "this run could not load an installed Audio Unit"
        elif ! legacy_intel_runs; then
            rm -rf dist/stage/Plug-Ins-10.11
            say "this $(uname -m) Mac $legacy_probe: Plug-Ins-10.11 is not staged"
            # What macOS answered, which a Rosetta dialog can make a question worth
            # reading: the file is in the work directory, so the cleanup copies it
            # out when the run fails and says where.
            say "  probe log: $workdir/intel-probe.log"
            skip_note "10.11 build" "$legacy_probe"
        else
            legacy_installer="dist/stage/Install Plug-Ins.command"
            # armed before the Intel build goes on: from here until the restore
            # below, any way this run stops leaves it to the exit trap
            legacy_swap_arm "$legacy_installer" dist/plugins
            legacy_status=0
            legacy_why=""
            # One scan, as on an --install-here run: the installer's own is a native
            # one, and the copy it has just installed is Intel, so on Apple Silicon
            # it would spend its ceiling answering about the wrong architecture
            # before the scan below asks in the only way that can be answered. The
            # registrar restart that scan needs still happens.
            VOXATL_SKIP_AUVAL=1 "$legacy_installer" dist/legacy </dev/null \
                >/tmp/voxatl-legacy-install.log 2>&1 || legacy_status=$?
            if [ "$legacy_status" -eq 0 ]; then
                # Bounded like the run's own auval, and for the same reason: this is
                # a scan of an Audio Unit too, of the Intel copy the installer has
                # just swapped in, so a cold list can hold it just as long while
                # this Mac's plug-ins are the 10.11 ones and the exit trap owes them
                # back.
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
                # the installed path, because that is the copy the registrar loads;
                # the installer has just diffed it against dist/legacy and would
                # have failed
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
                die "${legacy_why:+$legacy_why: }the 10.11 build did not load, so it is not staged and no image was written: rebuild it with bash tools/build-legacy.sh, or delete dist/legacy (logs: $workdir/legacy-auval.log, /tmp/voxatl-legacy-host_test.log, /tmp/voxatl-legacy-install.log, all copied out if this run fails)"
            fi
            # after the restore, so a headless mismatch cannot leave the Intel AU on
            # this Mac while it reports why it stopped
            require_headless_start /tmp/voxatl-legacy-host_test.log "the 10.11 build"
            say "the 10.11 build loaded: $(tail -1 /tmp/voxatl-legacy-host_test.log)"
            say "  staged Plug-Ins-10.11 ($legacy_archs, macOS $legacy_min+, version $legacy_version, built $legacy_built)"
            note "10.11 build     auval and host_test loaded the installed copy of dist/legacy: $(tail -1 /tmp/voxatl-legacy-host_test.log)"
            # A claim, not a result: verify-image.sh reads it back out of the
            # folder's Mach-O headers, which is the only place its floor is checked.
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

    # nothing staged is not a failure: the payload folder is absent, and the skip
    # above says why
    return 0
}
