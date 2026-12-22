# VoxAtl — native AU / VST3

The browser panel's vocal chain, ported to C++ behind a JUCE plugin. `FORMATS
AU VST3` builds both from these same sources: the AU is what Logic, GarageBand,
Reaper, Live and Studio One load on macOS; the VST3 is what any host on macOS,
Windows or Linux loads. Windows and Linux build from this tree with their own
toolchain — nothing here is macOS-specific except the CMake output location.

The audio is the same chain the panel runs, stage for stage: input trim, dry
delay, NSDF pitch detection, nearest-note tuner (the key breaks exact ties),
granular shifter, split-band de-esser, STFT formant warp, four static bells,
oversampled 4-band compressor with two floating bands, safety reset,
bypass/mix, output trim, limiter, and a K-weighted LUFS readout.

## Build

Prepare what a fresh clone does not have, from `native/`:

```sh
bash bootstrap.sh
```

That puts JUCE 8.0.4 at the pinned commit
`51d11a2be6d5c97ccf12b4e5e827006e19f0555a` in `third_party/JUCE`, copies the app
skeleton from the tracked `packaging/` into `dist/stage/` — writing the parameter
count from `Tests/param_ids.txt` into the `READ ME FIRST.txt` it stages, counted
with `Tools/param_manifest.py`, the row rule the README gates use too, so the
figure inside the image is the contract's — and draws the icon into `dist/icon/`
with `tools/icon.py`. The drawing is deterministic, so every checkout
builds the same icon. `tools/build-dmg.sh` runs this script itself; the rest of
`dist/` is build output.

The three CI jobs restore that clone from an `actions/cache` entry keyed on the
commit above rather than fetching it on every run — a key `tools/juce_pin.sh`
reads out of this file, so a bump moves all three or none. The tree the cache hands back
is verified against the tag and the commit like any other, so a stale or damaged
entry fails the run instead of being built from, and a moved tag misses the
cache rather than restoring a tree `bootstrap.sh` then refuses.

Then, still in `native/`:

```sh
cmake -B build -S . -DCMAKE_BUILD_TYPE=Release
cmake --build build --target VoxAtl_All -j 8
```

Products land in `build/VoxAtl_artefacts/Release/`:

```
AU/VoxAtl.component
VST3/VoxAtl.vst3
```

Each one gets the app's mark and then an ad-hoc signature as it is built:
`Tools/bundle_icon.py` copies `dist/icon/VoxAtl.icns` into `Contents/Resources`
and names it in `CFBundleIconFile`, so Finder and hosts that read a bundle's icon
show the mark rather than a blank page, and the signature comes after — macOS 14
refuses to list an unsigned Audio Unit with its registrar, which is how `auval`
and every host look for it. An AAX bundle joins the two when it is asked for,
below. The dressing step is checked on every build: `Tools/test_bundle_icon.py`
hands it the states a build leaves behind — an empty `CFBundleIconFile`, a bundle
with no `Contents/Resources`, a path that is not a bundle — and reads each bundle
back (`bundle_icon_guard`), before any bundle is dressed, so the step is proven
where it runs rather than by the packaging run's icon gate afterwards.

### Pro Tools (AAX)

Pro Tools loads a format of its own, and its SDK is proprietary — Avid's
licence, commercial or GPLv3. The JUCE checkout `bootstrap.sh` pins carries the
whole SDK, not a stub:
`third_party/JUCE/modules/juce_audio_plugin_client/AAX/SDK` holds Avid's
`Interfaces`, `Libs` and `Utilities` with the licence beside them — the headers
and libraries JUCE's wrapper compiles against — and JUCE's CMake uses that tree
without being pointed at it, so the format needs nothing downloaded. From
`native/`:

```sh
cmake -B build -S . -DCMAKE_BUILD_TYPE=Release -DVOXATL_BUILD_AAX=ON
cmake --build build --target VoxAtl_All -j 8
```

`VoxAtl.aaxplugin` lands in `build/VoxAtl_artefacts/Release/AAX/`, with the same
icon and ad-hoc signature the other two get. `-DAAX_SDK_PATH=<folder>` is an
override only: it points the build at a different SDK tree instead of the one
JUCE carries, and juceaide stops with that path in its message when the folder
is not one. On its own it means nothing — passed without
`-DVOXATL_BUILD_AAX=ON` it is ignored, and the configure step says so in a
warning rather than leave a run that built no AAX bundle looking like one that
did.

Two fields are set for Pro Tools rather than left to JUCE, which would use the
bundle id for the first and no category for the second: the AAX identifier,
`local.voxatl.aax`, which Pro Tools keys a plug-in's saved state to, and the
category, `Effect`, which is the menu it appears under. VoxAtl is a whole vocal
chain, so Effect is the honest place for it rather than the EQ or Dynamics it
contains. Neither value may move once a session has saved the plug-in, which is
why both are written in `CMakeLists.txt` instead of being derived.

Before signing, `tools/aax_validate.py` examines what Pro Tools reads rather than
loads: the `.aaxplugin` name, both slices in the executable, the minimum macOS
their headers need, the version the plist reports, the `CFBundleIconFile` key and
the `.icns` it resolves to, the identifier written into the binary, the category
held against the defines it was compiled with, the ACF entry points the host
resolves at the top of it, and the signature codesign reports. A bundle still
carrying the ad-hoc signature a build makes is a failure here unless
`--allow-adhoc` says a build is what is being checked, which is what stops a
rebuilt-but-unwrapped `.aaxplugin` from passing every gate as though something
had signed it.

```sh
python3 tools/aax_validate.py build/VoxAtl_artefacts/Release/AAX/VoxAtl.aaxplugin
```

It runs with the build, too: the AAX target's post-build step checks the bundle it
just linked, after dressing it, so every command that writes the bundle —
`--target VoxAtl_AAX`, `VoxAtl_All`, or a plain build — ends with one that has
been read, passing `--allow-adhoc` for the signature a build leaves. A bundle
meant for Pro Tools is checked without that flag. The guard also passes
`--record`, which writes the hash it read beside the bundle as
`VoxAtl.aaxplugin.validated.txt` — the line `tools/sign-aax.sh` holds the bundle
it signs to, so a signature cannot land on a bundle nothing read. The record also
carries the source state, the same line the image's record has and what
`tools/same_source.sh` compares, and the AAX job records it before it builds: a
file the build itself writes is not something the bundle was built from, and a
line taken after the link would call the sources changed for it.

It exits 2 rather than 0 when the bundle has been copied away from its build
tree, because the category is a number the wrapper makes at run time and no
bundle records it: with no `JuceLibraryCode/Defs.txt` to read it from, that check
is a skip rather than a pass, and `--defs` names one when it is elsewhere. A
machine without codesign is the same kind of skip, named in the run.

The format is off by default, and the disk image and the 10.11 payload stay AU
and VST3: Pro Tools loads only a PACE-signed AAX, so the bundle this build makes
is not one Pro Tools would open and the image does not pretend to carry it. The
packaging run says so twice rather than trusting the copies it makes: it refuses
any bundle left in `dist/plugins` before signing, and any bundle in the staged
payload before the image is written, so an unwrapped `.aaxplugin` cannot ride
along in a disk image — and `tools/verify-image.sh` reads the mounted volume back
for the same thing, which is the copy that reached a user's disk. Both of those
checks also require the bundles they name to be there, because a rule that only
looks for strays would pass an empty or half-staged tree as one that carries
nothing else.

`tools/sign-aax.sh` is the signing step rather than a paragraph to assemble
commands from. It signs the built bundle in place against the wrap configuration
PACE Central keeps for the plug-in, then has wraptool verify the result, codesign
name the identity it asked for, and `tools/aax_validate.py` — without
`--allow-adhoc` — hold the wrapped bundle to the gate the build runs with that
flag:

```sh
PACE_ACCOUNT=<ilok account> PACE_PASSWORD=<its password> \
PACE_WCGUID=<wrap configuration GUID> \
PACE_SIGNID="Developer ID Application: Name (TEAMID)" \
    bash tools/sign-aax.sh
```

It signs `build/VoxAtl_artefacts/Release/AAX/VoxAtl.aaxplugin` unless another
bundle is named; `WRAPTOOL=<path>` points at a copy of the tool that is not
where PACE's install puts it, and `WRAPTOOL_FLAGS` carries extra arguments for
accounts that need them, such as `--dsig1-compat off`. It signs only a bundle
the guard read: the hash in `VoxAtl.aaxplugin.validated.txt` beside it has to be
the bundle's own, so one rebuilt — or already carrying an older signature —
since the guard ran is refused rather than signed, and one with no record at all
is refused as a bundle no run checked. A copy away from its build tree is
recorded where it sits, with `--record` and the `--defs` its category is read
from. A missing tool, a missing variable, a signature wraptool cannot make, one
codesign does not name, or a wrapped bundle the validator rejects end the run
non-zero with a line saying which of those it was — and the ad-hoc signature the
build leaves is never reported as a signed bundle. A cloud iLok
needs `iloktool cloud --open` around the run; a plugged-in one does not. Pro
Tools reads the bundle from `/Library/Application Support/Avid/Audio/Plug-Ins`,
and the next `VoxAtl_AAX` build replaces the signature with the ad-hoc one.

Because that replacement is silent, a signed bundle leaves its own record
beside it, in `VoxAtl.aaxplugin.signed.txt`: `guard sha256`, the hash the guard
read and the signature was made on, and `sha256`, the bundle's hash as it
stands with the signature in it — then the identity wraptool was given, the
wrap configuration's GUID, the time in UTC, and the script that wrote it. The
keys are named apart because the guard's own record gives `validated` to the
time it ran. Both hashes are there because a signature is part of the bundle:
the second cannot be the first, and a record naming only one would show that a
bundle was signed without showing it was the bundle a guard had passed. The
record sits outside the bundle so it cannot change what was signed, and the
pair is what a release points at — a bundle rebuilt since hashes to something
else, so a record beside it either names the signature it carries or does not
match it.

This is the native AAX target over the same DSP code as the other two formats;
AAX DSP is not built.

It is off unless asked for — `-DVOXATL_BUILD_AAX=ON` at configure, which appends
AAX to the formats the rest of the build already handles — and turning it on
attaches the check to the format's own link: `VoxAtl_AAX` runs
`tools/aax_validate.py --allow-adhoc` on the bundle it just linked, so the command
that means build the AAX plug-in is the command that judges it, and `VoxAtl_All`
reaches the same step through that target. A build that writes a bundle cannot end
with one that names the wrong identifier or category, lacks a slice, needs a newer
macOS than this tree builds for, reports a version it does not build, has no icon,
or carries no signature at all. `.github/workflows/aax.yml` is what configures with
the option in CI, because a guard nothing enables is a paragraph again — it builds
`VoxAtl_AAX` from a clean checkout, so the link is what runs the check there, and
counts the validator's own verdict in the build log: one passing line is the
hook, none means it was lost, two mean a second check joined in. It then asks
the release gate — the same validator without the flag — about that same
bundle and requires it to refuse the ad-hoc signature by name, so the two
gates are compared on every run rather than assumed to differ: the build gate
proves the shape of what was linked, and a bundle still ad-hoc when somebody
calls it a release fails the strict one. It signs that bundle when the
repository says it can — `vars.PACE_SIGNING`, with PACE's four secrets on the
step that runs `tools/sign-aax.sh` — and uploads the records a release compares
as `aax-record`: the guard's `<bundle>.validated.txt`, and the signer's
`<bundle>.signed.txt` when the run signed. A run without them, which is every
pull request, uploads the guard's record alone; the release check says which of
the two it compared rather than letting the weaker one pass as the signature's.

Each bundle carries an x86_64 and an arm64 slice and reports macOS 12.0 as its
minimum. Both are decided before `project()` in `CMakeLists.txt` — the deployment
target after it loses to the cache entry CMake has already made, which is how the
bundles once shipped claiming macOS 14.0 — and `tools/build-dmg.sh` reads them back
out of the Mach-O headers before it makes an image. For Intel Macs on 10.11–11,
`bash tools/build-legacy.sh` builds the same sources for macOS 10.11, the oldest
JUCE 8 will compile for; nothing here can produce a Snow Leopard (10.6) build,
because JUCE 8 refuses it outright and the tree is C++17. It reads the floor and
the architecture back out of both bundles, and the version out of their
Info.plist, and writes those and the time it finished in
`dist/legacy/BUILD.txt`: that file, not a constant in `tools/legacy-step.sh`,
which stages the pair, is what the image's record claims about the payload. A
BUILD.txt that does not say all four stops the packaging run, so an Intel pair
left over from an older build cannot sit beside this run's universal one unnamed.
It also has to carry the editor hash the panel's notice compares against, since a
Mac on 10.11–11 is now the one that installs this pair: an Intel build from older
editor sources would make that notice fire on a correct install.

Install them where the host looks:

```sh
cp -R build/VoxAtl_artefacts/Release/VST3/VoxAtl.vst3 ~/Library/Audio/Plug-Ins/VST3/
cp -R build/VoxAtl_artefacts/Release/AU/VoxAtl.component ~/Library/Audio/Plug-Ins/Components/
killall -9 AudioComponentRegistrar     # makes a host re-scan the AU

# …or let the installer the disk image ships do the same thing, with the checks:
tools/install-plugins.sh dist/plugins
```

That copy is only for the hand-build loop above. `tools/build-dmg.sh` runs the
same installed copies as its last step, but into a throwaway HOME by default — a
package built for other people must not replace the plug-ins on the Mac that built
it. `--install-here` puts them in the two folders above instead, so a packaged
build on the Mac that plays them needs no manual copy — and it is also what puts
`Plug-Ins-10.11` in an image, since that folder is only staged after the Intel
build was loaded from an installed copy. The image's installer picks one of the
two pairs by asking the Mac its version: below macOS 12 it copies
`Plug-Ins-10.11`, since the shipped pair's floor is 12.0, and says so.

The plugin reports its own latency (`shifter grain + 1 + formant stage`), so the
host can compensate. With the default NORMAL latency mode and formant
preservation on, that is 2049 samples at 48 kHz.

### Proving a build came from these sources

The plug-in links `juce_recommended_lto_flags`, so it compiles with `-O3 -flto`:
`CMakeFiles/VoxAtl.dir/Source/PluginEditor.cpp.o` is LLVM bitcode, an object with
no string table to search, while the same file compiled for the preview targets
(no LTO) is a normal Mach-O object full of literals. Comparing the two proves
nothing about whether the plug-in is current.

The build bakes the editor sources' SHA-256 into the editor instead
(`Tools/editor_stamp.py` writes `build/generated/EditorStamp.h`, which the editor
publishes as its component ID), so a bundle can be checked against the sources on
disk — sixty-four hex characters survive the optimiser where short literals may
not:

```sh
python3 native/Tools/editor_stamp.py print     # the hash these sources have
python3 native/Tools/editor_stamp.py check dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3
```

`tools/build-dmg.sh` runs that check on every image it writes and fails the run if
a bundle does not contain the hash the sources have now. It then checks the
editor's UI text for the same reason: `Tests/editor_literals.txt` lists the
strings the editor must ship, so a bundle carrying the right hash but some other
editor fails too.

```sh
python3 native/Tools/editor_stamp.py literals dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3
```

A string can be in a bundle in either of two forms, and the check accepts both.
Long strings stay as data and a byte search finds them. A short literal that is
only copied into a `juce::String` (`"SCALE"`, `"STATE"`) is folded by the optimiser
into instruction immediates — `movl $0x54415453, 0x10(%r15)` spells `STAT` — so
when the data search misses, `literals` reads the disassembly with `otool -tV` and
rebuilds those immediates in address order, then looks for the text there:

```
literals dist/plugins/VoxAtl.component  all 71 present, 9 of them folded into immediates
```

Nine of the editor's strings ship only in that folded form, which is why they are
worth checking rather than excusing: the guard used to record them as
"not verifiable", and a bundle that had lost one of them would have passed. Those
nine are named in the output rather than counted, so the list that no byte search
can confirm is readable without finding it again by hand:

```
literals dist/plugins/VoxAtl.component  all 71 present, 9 of them folded into immediates
folded   dist/plugins/VoxAtl.component  9 of 71 literals have no bytes in the data
         section; they are only provable as instruction immediates:
           *.json
           LISTEN
           OVERSAMPLE
           RANGE
           RETUNE
           SCALE
           STATE
           THRESH
           VOXATL_HEADER
```

That state is recorded in `Tests/editor_folded.txt`, and a bundle that folds a
different set fails rather than quietly changing shape: a tenth string moved into
immediates by a compiler change, or one moved back into the data section, is
reported as `NEWLY FOLDED` or `UNFOLDED` and stops the run until someone looks and
records it with `audit --update <bundles>`. The record is the only place the nine
are written down, so it is also the thing to read when the question is "which of
these can no bytes confirm".

`audit` gives the same list, and is the one to reach for when the question is
specifically which strings are immediates rather than whether the bundle is
intact — it takes the bundles optionally, since its source-to-manifest comparison
needs none of them:

```sh
python3 native/Tools/editor_stamp.py audit dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3
```

The reader does not assume one shape, and it does not read `otool`'s listing
either: `otool -tV` is a text format whose columns and operand syntax have moved
between Xcode releases, and a pattern that quietly stopped matching would turn
every folded literal into a false miss. The section is read out of the Mach-O
file instead — `LC_SEGMENT_64` gives the address and file range of
`__TEXT,__text`, `LC_FUNCTION_STARTS` gives the function boundaries — and the
bytes there are decoded as x86-64, which is also about twice as fast (about 2.6 s
instead of 5.9 s per bundle).

It walks that code as a small machine:
an immediate stored straight into the object joins the stream once, a register is
tracked through moves, shifts, ors and xors so a value built from pieces comes out
intact when it is finally stored, and a RIP-relative operand is resolved through
the Mach-O segments to the constant-pool bytes it points at (pool padding trimmed,
so a string split across two entries still reads as one). The shipping build only
happens to use the first of those, so `selftest` holds a fixture per shape and the
`editor_literal_guard` build target runs it:

```sh
python3 native/Tools/editor_stamp.py selftest
# ok    decoded: bytes assembled with a shift and an or, then moved through SSE
# 12 of 12 checks passed
```

The fixtures come in both forms: the four shapes as a listing, and the same four
as instruction bytes the decoder has to walk. `crosscheck` runs the decoder and
the old listing reader over a built bundle and requires them to reach the same
verdict for every literal, and `tools/build-dmg.sh` runs it on both bundles as
part of packaging, so a decoder that drifts cannot take a literal quietly with it
— byte equality is not the standard, since jump tables inside `__text` are
resynchronised differently, but a literal the listing finds and the decoder does
not would be a bug in the decoder:

```sh
python3 native/Tools/editor_stamp.py crosscheck dist/plugins/VoxAtl.component
# agree    dist/plugins/VoxAtl.component  71 literals, 9 folded, decoder and listing alike
```

Both readers live in that one tool, and the packaging step stamps its verdict in
`dist/.crosscheck` with the same three-file key the folded scan uses — the tool,
`Tests/editor_folded.txt` and the editor sources, through `source_hash()`. Both
readers are also held to the same rule about the bundles themselves: a bundle that
does not carry this tree's `VOXATL_EDITOR_SHA` is reported `STALE` and fails the
run, because it was compiled from other editor sources and cannot speak for the
current one. The build guard skips such a bundle (it reads `dist/` before anything
is packaged); packaging, which is about to ship it, refuses instead. Either way
neither side certifies it — and the skip itself checks the same thing, so an older
`dist/plugins` copied back in while no source moved is examined rather than passed
over by a stamp that only remembers the readers. That is
the point of sharing it: the build guard and the packaging mean the same thing by
"the reader has changed", so neither can skip a crosscheck the other would have
wanted, and the two stamps hold the same bytes. An unchanged key skips the run
(it takes about 20 s on this Mac); `rm dist/.crosscheck` forces it back, while
touching a file does not change its hash and so does not. A regenerated bundle
does not force it either — the two readers are compared against each other on the
same file, so the verdict only moves when one of them changes. If the editor's
code changes shape enough that a decoder bug could hide in new byte patterns,
delete the stamp with the rebuild.

The manifest records the text the editor draws, not the spelling the compiler
sees, so the audit decodes C++ escapes before comparing: the source's
`"\xe2\x80\x94"` is listed as a plain — and searched for as the three raw bytes it
becomes. A length rule about characters would let a one-character literal like
that slip past, so "three characters or more" counts the source spelling.

That leaves the manifest itself free to rot, since `literals` can only check the
lines it is handed. Every string in `PluginEditor.cpp` and `PluginEditor.h` of
three characters or more therefore has to be listed one way or the other, and the
build enforces it:

```sh
python3 native/Tools/editor_stamp.py audit
# audit    PluginEditor.cpp and PluginEditor.h  163 literals, all accounted for
```

`audit` fails on a literal the source has and the manifest lacks (`UNTRACKED`) and
on a line whose string has left the source (`STALE`). The `editor_literal_guard`
CMake target runs it on every plug-in build, so a new string fails the build until
it is recorded and a deleted one cannot linger. That target also points `audit` at
`dist/plugins` with `--if-present`, so once bundles have been packaged the folded
record is checked on an ordinary build as well; before the first packaging run the
guard prints `absent` and carries on.

Folding both bundles costs about 6 s, so the guard does not repeat work it has
already done, by two rules that cover different cases:

- **`--stamp`** (in `build/editor_folded.stamp`) records the sha256 of the four
  things the scan depends on — the tool, `Tests/editor_literals.txt`,
  `Tests/editor_folded.txt` and the editor sources (`source_hash()`, so both
  `PluginEditor.cpp` and `.h` count). When all four are unchanged since a scan
  that passed, the scan is skipped and the guard says so. The manifest is in that
  key because it decides which strings the scan proves: a literal added there
  asks the bundle a question no earlier scan asked, and a key without it would
  let a bundle pass on a proof made before the line existed. An ordinary build
  then costs about 1 s. The stamp is written only after a run that actually
  scanned a bundle and passed, so it can never claim a proof that did not happen.
- **`--skip-stale`** covers the case the stamp cannot: a bundle compiled from
  *other* editor sources was folded from other text, so it is dropped with
  `stale` instead of being scanned. The bundle answers this itself — the build
  bakes `VOXATL_EDITOR_SHA` into the editor, and the guard checks whether the
  bundle carries the hash of the sources in this tree right now — rather than
  comparing timestamps, which said `stale` after a `touch` and could not tell a
  re-copied old bundle from a fresh one. The record is deliberately *not* part of
  this rule: a newer record is an assertion about the bundle, so the bundle is
  exactly what should be checked against it, and skipping there would skip the
  edit itself.

`rm native/build/editor_folded.stamp` forces the scan back, and so does any edit
to either record, the tool or the editor source. Strings shorter than three characters are ignored: `"-"`, `"C"` and `"."`
occur anywhere in a binary, so finding one would prove nothing about the editor.

`-DVOXATL_NO_LTO=ON`, in its own build directory, builds the same Release
plug-in without link-time optimisation. Nothing shipped uses it: it exists so the
strings the shipping build folds into machine-code immediates can be seen as data,
which is how the `!` entries in `Tests/editor_literals.txt` were confirmed to be
folded rather than missing:

```sh
cd native && python3 -m cmake -B build-nolto -S . -DCMAKE_BUILD_TYPE=Release -DVOXATL_NO_LTO=ON
python3 -m cmake --build build-nolto --target VoxAtl_AU VoxAtl_VST3 -j 8
```

Its AU is 8.4 MB against the shipping 4.6 MB, and every literal that the shipping
build lacks is present there.

### Proving both formats were linked from the same sources

The editor stamp covers the editor. Everything else both formats compile — the
chain, the processor, every DSP header — had nothing of the kind, and that is
where an incremental build slipped: it relinked the AU and left the VST3 with the
previous shared code. The icon dressing re-signs a bundle *before* the link is
decided, so the old binary looked newer than the objects it had never been built
from; CMake skipped that format's link, and the bundle kept playing last week's
chain with nothing to say so. Deleting the bundle for ever is not a build rule.

`Tools/code_stamp.py` hashes every file under `Source/` and the build compiles
that hash into both formats (`build/generated/CodeStamp.h`), so a bundle can be
asked which sources it came from:

```sh
python3 native/Tools/code_stamp.py print     # the hash native/Source has
python3 native/Tools/code_stamp.py check dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3
```

The stamp is also a link input for each format (`LINK_DEPENDS`), so a change to
any shared source relinks both, not only the objects that happened to look old.
The second half is the dressing. `Tools/dress_bundle.py --before-build` leaves a
bundle that already names its icon exactly as the link wrote it — no copy, no
`codesign`. When a configure did rewrite the plist and the icon has to go back in,
the step signs as it must but hands the binary back the timestamp its link gave
it: a signature is not a rebuild, and a before-build signing that moved that
timestamp is what made a stale bundle look newer than its objects and skip its
relink. `--after-link` signs every time, because a link replaced the binary that
was signed.

Three things read the answer back. Each format's POST_BUILD runs `code_stamp.py
check` on the bundle it just linked, so a stamp that never reached the binary
fails where it was made. `code_stamp_guard` — in `ALL` and in `VoxAtl_All` —
checks both bundles once the formats are done, which is the case a POST_BUILD
command cannot see: a link that never ran. And `tools/build-dmg.sh` checks both
again before it copies or signs anything, so an image cannot carry the stale one.
`native/Tools/test_code_stamp.py` and `test_dress_bundle.py` hold the reader and
the dressing rule to fixtures, and `bundle_icon_guard` and `code_stamp_guard` run
them on every build.

A build that names only the formats stops short of that guard:
`cmake --build build --target VoxAtl_AU VoxAtl_VST3` runs each target's own
POST_BUILD check when that target links, and nothing when it does not, so a
bundle whose binary is newer than this tree's objects and stamp — one copied in
from another build — is never relinked and that command never reads it.
`code_stamp_guard` is reached by a plain `cmake --build build` and by
`VoxAtl_All`, and `python3 Tools/code_stamp.py check <bundle> …` asks the same
question on its own; the checklist's Step 0 runs that check for exactly this
reason. `editor_literal_guard` rides those same two build commands and no
others, so the literal manifest is not re-audited by a formats-only build
either.

## Tests

The DSP core has no JUCE dependency, so it compiles on its own:

```sh
cmake --build build --target chain_test && ./build/chain_test
cmake --build build --target preset_test && ./build/preset_test_artefacts/Release/preset_test
cmake --build build --target host_test && \
  ./build/host_test_artefacts/Release/host_test \
    "$HOME/Library/Audio/Plug-Ins/Components/VoxAtl.component" ../dist/plugins/VoxAtl.vst3
cmake --build build --target editor_snapshot && \
  ./build/editor_snapshot_artefacts/Release/editor_snapshot /tmp/voxatl-shots
# and the checked-in copies, held to a fresh render
./build/editor_snapshot_artefacts/Release/editor_snapshot --verify .
cmake --build build --target cpu_bench && ./build/cpu_bench
```

The golden audio guard renders every factory program at 44.1, 48 and 96 kHz
through all three oversampling factors, compares the PCM against
`Tests/golden_audio.txt`, then runs the exact native-versus-Web-Audio render
comparison over those same programs, rates and factors. Both halves read that
matrix from `FactoryPresetParams.h` (`kRenderRates`, `kRenderOversampling`,
`kRenderSeconds`), so a rate added for one is rendered by the other. It needs
JavaScriptCore's `jsc` shell for the parity half:

```sh
cmake --build build --target golden_audio_guard
# after a reviewed sound change, regenerate the native references:
./build/golden_audio_test --generate
```

`golden_audio_test` is the sound regression rather than a property test: one
case per factory program, rate and oversampling factor, with a compact
fingerprint of the actual stereo PCM in `Tests/golden_audio.txt`. The reference is
one line per case per machine — `preset|rate|oversampling`, a tab, the
architecture, a tab, and the 16-hex fingerprint — because the fingerprint already
covers every sample: a different length, a different level or one changed LSB
moves it, so nothing else has to be stored or kept in step. A change that keeps
the same levels and pitch but changes the sound fails it; `--generate` is the
deliberate way to accept a reviewed change, and it rewrites only the architecture
it runs on, so recording a new machine cannot delete another one's lines.

The architecture is part of the key because the chain's arithmetic is not
bit-identical between `x86_64` and `arm64`: when the packaging job first ran on a
`macos-15` arm64 runner, all 72 cases moved and every one of them was reported as
a changed sound. Recording per architecture keeps the exact fingerprint and says
which machine a line came from; a machine with no line of its own fails once,
naming its architecture, and prints the 72 lines it would record, which is how an
architecture gets added — run the test there, read the lines, review them, then
add them by hand or with `--generate` on that machine.

The packaging gate runs both halves, so neither can sit in the tree unused:
`tools/build-dmg.sh` builds `golden_audio_test` and `render_compare`, stops on a
moved fingerprint or a parity mismatch, and records the browser half as skipped —
with the reason — only on a machine with no JavaScriptCore `jsc` shell (the
comparison script exits 3 for exactly that case). The image's `CHECKS.txt`
carries the result, and the CI job insists on the golden audio line before it
calls a run green.

`cpu_bench` is the throughput counterpart to `rt_safety_test`: instead of asking
whether the callback may run, it asks whether it finishes in time. One stereo
instance is rendered through the full chain in 512-frame blocks with the
parameters written once per block, and the wall time is compared with the
audio's length. It covers every combination of rate (44.1 to 192 kHz),
oversampling (1x, 2x, 4x) and latency mode (low, normal, high) that
`Tests/cpu_baseline.txt` records, and prints the share of one core and the number
of instances one core could carry:

```sh
cmake --build build --target cpu_bench && ./build/cpu_bench
cmake --build build --target cpu_bench_guard   # the same run as a build target
# after a reviewed change, or on another machine, record a new baseline:
./build/cpu_bench --update
```

A normal run compares each printed figure with `Tests/cpu_baseline.txt` and
fails a configuration more than 25 % below it. The comparison is scaled by a
small fixed arithmetic workload measured before and after the matrix, because
the machine's clock moves by about that much between runs — two back-to-back
runs here differed uniformly by 20 %, which would otherwise read as a
regression. A change in the chain does not move the calibration and still
fails. The baseline is specific to the machine and the build flags.

`host_test` is a small host: it loads both bundles through JUCE's AudioUnit and
VST3 formats (the same path a DAW takes), instantiates them, renders a 440 Hz
tone, checks the latency they report, flips `bypass` by parameter, and prints
every parameter with its host identity, name, current text, normalised value and
step count. The Audio Unit is named by its installed path because that is the
copy the registrar loads: an AU asked for by a build-tree path silently opens
`~/Library` instead. `host_test` therefore snapshots the VoxAtl images dyld has
mapped before and after instantiating, requires the image this load added to be
the named bundle's own binary, and prints that binary's full path — or, on
failure, the path of the copy that was loaded instead. Install the bundles first
(`tools/install-plugins.sh dist/plugins`).

It then compares the two formats' parameter sets. They are not presented in the
same order — the AU gives a parameter the hash of its ID string as its address
(`juce_audio_plugin_client_AU_1.mm`: `AudioUnitParameterID paramHash =
juceParamID.hashCode()`) and lists them in that order, while VST3 keeps the ID
string — so order is not an invariant, but the names and step counts are: both
expose the same 80 and the check fails if one drifts. The test also checks that
every AU address really is the hash of its parameter ID, which is what keeps a
saved automation lane attached to its control: the address follows the ID, not
the position in the list, so adding or reordering parameters cannot renumber the
ones a session already stores. The VST3 wrapper adds a `Bypass` of its own beside
the plug-in's, which is the single entry the two do not share (80 rows against
81).

`editor_snapshot` renders the editor offscreen — no window, no host — writes one
PNG per band face and audits the result mechanically: every child must sit inside
its parent, no two controls may overlap, label and toggle text must fit its box,
a slider needs room for its rotary above its value box, and no control may cross
a section plate. It is the check that keeps the layout honest without a DAW.

The sixteen PNGs it writes are checked in at the repository root, so the same
tool holds them to the editor: `--verify [<image-dir>]` renders afresh into
a scratch folder and compares every shot with its checked-in copy — pixel for
pixel, with two steps per channel allowed for rounding and no allowance beyond
it. The copies are a set per architecture: the x86_64 renders are the pictures
the docs show and sit at the root, and arm64's are in `editor-arm64/` beside
them, because AppKit's text rasteriser rounds glyph edges differently there — the
same editor put down 118 of 1,030,440 pixels of `editor-band1.png` four steps
apart on the arm64 runner, and every one of the sixteen failed against the x86_64
set. A set per architecture keeps the refusal pixel for pixel (an allowance of
four steps would hide a real change of four), the way `golden_audio.txt` keeps an
exact fingerprint per architecture; a machine with no folder of its own fails
once, naming the folder and the command, and `--refresh` writes only the running
architecture's set. `VOXATL_SHOT_ARCH` asks the binary about another
architecture's folder, which is how both branches are checked on one machine.
`VOXATL_SHOT_FRESH` names the folder a verify draws into instead of a random
one under `/tmp`: a runner ends with the machine, so a failed CI comparison that
printed a pixel count would leave nothing to look at, and the editor job points
this at a folder its failure step uploads.

A verify also holds the two sets together: the root's `editor-*.png` and
`editor-arm64/` have to hold the same sixteen names, each at the same size, and
same-size shots have to be the same picture within a tolerant pixel check. A
refresh writes one architecture's folder, so a reviewed change refreshed on one
machine leaves the other set as the old picture, and the machine that reads it
reports sixteen problems with nothing saying they are one change missing on the
other side. The names and sizes catch a changed opening; the tolerant pixel check
catches a same-size change that a refresh left behind. Across this tree's sets
the largest difference between the architectures on those shots is 5 of 255 at
any pixel (glyph rounding), and at most about 1.0% of pixels differ past the
exact verify's 2-step tolerance, so the cross-set check allows up to 8 of 255 at
any pixel and at most 2% of pixels past 2. A visible change above 8 fails
anywhere; a broad small shift below 8 still fails by its share. Each
architecture's own verify stays pixel for pixel with the usual 2-step allowance,
so the tolerant check does not weaken it. The audio shot is the exception: it is
the whole rack at the size the window fits to and shows a live audio state. The
suite pins both sets to the capture's 1440x900 stand-in, so both audio shots are
1240x831, and any size or pixel difference in `editor-audio.png` is reported
rather than counted; each architecture's own exact verify still compares it with
its own copy. A tree
that carries one set prints a line saying there is no second set to compare with;
the machine that needs the other one still fails, naming the folder.
The analyser shot gets no allowance either: its trace is eased per timer
turn, so the tool runs the timer's body a fixed four times rather than however
many turns the thread had delivered by then, which used to draw a slightly
different trace on a loaded machine. `--refresh`
writes the fresh renders over the checked-in ones and says, shot by shot, how
many pixels and what share of the picture it replaced — a render that is
consistently wrong draws the same picture every run, so the write is the last
place it can still be noticed. It is the only way a reviewed
editor change reaches those copies: four shots had drifted — the header, the
pitch panel, the square-window render and the audio one, which still showed a
1145x767 window the editor no longer opens — because nothing compared them with
the code. `tools/editor_shots_test.sh` runs both modes and the per-architecture
rule and is part of the packaging check, so the images cannot drift from the
editor again. The editor job records an arm64 set that is not in the tree yet:
it runs `--refresh` into a scratch folder and uploads `editor-arm64` as an
artifact, so the set comes from the machine that rasterises it rather than from a
second-hand copy.

Each set also carries its provenance: `editor-provenance.txt` at the root for
x86_64 and `provenance.txt` inside `editor-arm64/` for arm64. `--refresh` writes it
with the macOS version and build (from `SystemVersion.plist`) and the GitHub
runner image name and version (from `/Users/runner/imagedata.json` on a hosted
runner, else `local`/`none`). The checked-in root records macOS 15.8.3 (24H241)
on runner image `macos-15` version `20261215.0925.1`, and `editor-arm64/` records
macOS 15.8.3 (24H241) on runner image `macos-15-arm64` version `20261207.0585.1`.
On a GitHub runner, `--verify` checks the recorded macOS version, build, runner
image and runner image version before comparing pixels: a missing or different
value fails once, names the recorded and current macOS and runner images, and
skips the sixteen pixel comparisons, so an OS or runner image update reads as one
stale-provenance message rather than sixteen unexplained pixel failures. On a
local machine it still requires the file and all four fields, but does not hold
the recorded runner's values against a checkout made elsewhere.
`VOXATL_RUNNER_IMAGE_DATA` points the reader at another `imagedata.json` for the
suite. The suite drives a matching provenance, a changed macOS version, a missing
file and a changed runner image on copied arm64 sets, and checks that an x86_64
root copy with another macOS version fails once by naming `editor-provenance.txt`;
an x86_64 refresh writes that file beside the root renders.

When the editor, macOS or a runner image changes, the supported refresh is a
workflow dispatch of `.github/workflows/refresh-editor-shots.yml` on `main`. It
builds and runs `editor_snapshot --refresh` on real `macos-15` (arm64) and
`macos-15-intel` (x86_64) runners, verifies each refreshed set on the runner that
drew it, and uploads the two sets with their provenance. A final job checks that
the artifacts hold the same sixteen names and complete provenance, applies both
to a branch and opens a pull request, so nobody copies artifacts by hand. GitHub
does not start pull-request checks for a PR opened with the workflow token; the
refresh run's own two architecture jobs verify both sets, and closing and
reopening the PR starts the usual checks. It is the only workflow allowed to
write: `tools/gate_wiring_test.sh` holds it to `workflow_dispatch` alone and
`actions: read`, `contents: write` and `pull-requests: write`. The editor job's older fallback still records an arm64
set that is not in the tree yet as an artifact for review.

`plugin_editor_capture` is the one check that looks at the *shipped* editor rather
than at our sources: it loads a built AU or VST3 through JUCE's host formats,
opens the plug-in's own editor in a real window and captures it with AppKit. The
editor does not open at whatever size the host screen allows: the capture sets the
same stand-in screen `editor_snapshot` uses (`VOXATL_STANDIN_SCREEN=1440x900`, a
screen that fits the whole rack) and points the editor's settings at a scratch
file, so the window opens at the checked-in shots' own 1240x831 grid on every
machine and a remembered width cannot move it. AppKit caches the view at the
display's backing scale, so the picture is written at the view's point size; both
the Retina Mac and the 1x runner then compare the same geometry. Given a third
argument — a checked-in shot — the two are compared cell by cell on a
sixteenth-of-a-sixteenth grid of means, with no full-picture rescale: a capture
of another size is refused as a geometry difference (exit 7) rather than rescaled
into a pass. The full invocation also takes the resized output and shot: after the
opening capture is compared, the capture finds the top bar's `-` zoom chip by
its `zoomOut` component ID, clicks the centre of its layout area through the
host window and requires both the editor and window to reach 992x665, so the
user-facing resize path is checked on both formats without a remembered point.
The same live editor
is then asked to resize itself to the rack's 620x415 minimum through
`VOXATL_EDITOR_RESIZE=620x415` and captured again, and that picture is compared
with `editor-scaled.png` by the same rule. The editor moves its own host window
from that hook, because JUCE's AU v2 wrapper does not pass a host-initiated resize
to its editor and a VST3 host rounds the locked minimum to 620x416. At most two cells may differ by a visible step: on this tree's bundle
the right shot leaves none past it (worst 5 of 255 on x86_64), a different window
state at the same size puts 14 there and a picture of something else hundreds,
which is a rule antialiasing does not move and a moved panel does. The editor job
runs it once on each architecture — macos-15 is arm64, macos-15-intel is x86_64 —
against the checked-in render the running machine's own rasteriser made:
`editor-band1.png` at the root on x86_64, `editor-arm64/editor-band1.png` on arm64.
Both entries verify their own checked-in set first, so each architecture has the
comparison between the picture the docs show and the file users open. Each
matrix entry names its expected architecture, and a step before the build fails
when `uname -m` answers anything else, so a runner that moved to another
architecture cannot pass on the wrong renders. On each
architecture it runs the capture on both built formats: the installed AU and the
VST3 at `native/build/VoxAtl_artefacts/Release/VST3/VoxAtl.vst3`, each with its
own log, opening live picture and resized live picture. Both formats are checked
against the opening and resized shots in the same step, and a failure in one does
not skip the other. After both pass, the two opening live captures are compared
with each other, and so are the two resized live captures, so the AU and VST3 must
paint the same editor at both sizes. The architecture matters here for the same reason it does in
`--verify`: AppKit rounds glyph edges differently on arm64, so holding an arm64
window to the x86_64 picture spends the two-cell allowance on that rounding before
the editor is considered at all. A machine with no set of its own fails by name,
and the arm64 runner is the machine that records one.

That bundle has to be installed before it can be opened. macOS reaches an Audio
Unit through `AudioComponentRegistrar`, and the registrar answers with the copy in
`~/Library/Audio/Plug-Ins/Components`: a differently made desc is not found at all,
and a bundle in `native/build` is invisible to it however well it is dressed and
signed. So the editor job installs what it built with the image's own installer
(`tools/install-plugins.sh`), diffs the copy against the build and has `auval`
load it, then hands the capture the installed path. Without that step the capture
fails with `no host format claimed VoxAtl.component` — the message a run gets when
the registrar knows nothing by that description. The VST3 does not go through the
registrar: the capture loads it straight from the built bundle, which is why the
editor job builds `VoxAtl_VST3` beside `VoxAtl_AU`.

Naming that path is not proof that it is the file that opens. An Audio Unit is
chosen by description, so the registrar answers with whichever installed copy
declares the id: a copy under `/Library` or one an earlier install left loads
instead, and the comparison is then about another build while the copy's diff and
`auval` both pass. So the capture snapshots the images dyld has mapped, requires
the image this instantiation added to be the named bundle's own binary, and exits
6 with the path of the copy that loaded instead — the same rule `host_test` makes
on the code it measures. A pass prints `loaded <binary>, the bundle named`, so the
log names the file the picture is of. The VST3 path is explicit, but its loader
can still resolve another registered copy, so the same check runs on both
formats and exit 6 names the format and the bundle it expected.

When either check fails, the job uploads what was drawn and written: both
opening live windows (`au-editor-live.png`, `vst3-editor-live.png`), both resized
live windows (`au-editor-resized.png`, `vst3-editor-resized.png`), both capture
logs (`au-editor-capture.log`, `vst3-editor-capture.log`), the highlighted
opening differences on a mismatch (`au-editor-diff.png`, `vst3-editor-diff.png`),
the resized differences (`au-editor-resized-diff.png`,
`vst3-editor-resized-diff.png`), the AU/VST3 opening and resized comparisons
(`au-vst3-opening-compare.log`, `au-vst3-opening-diff.png`,
`au-vst3-resized-compare.log`, `au-vst3-resized-diff.png`) and the folder the
verify drew into (`editor-fresh`). A red run otherwise leaves a cell count against
`editor-band1.png` or `editor-scaled.png` and a pixel count against the
checked-in copies, and the picture that moved is what someone has to look at. The difference image is the
same size as the two pictures: the live capture dimmed, with every pixel past the
visible step painted bright red. It is written only on exit 3; a geometry refusal
(exit 7) has no overlay to draw, and a load refusal (exit 6) never took a picture.
Each tool run writes its own capture log, so an exit 6 or exit 7 run that wrote
no live picture still leaves the tool's lines in the artifact; the step's error
sentence is in the job log. The upload is `failure() || cancelled()` and ignores
missing files, because a run that failed before a file existed has nothing to
upload. A green run uploads none of it: its lines are in the job log.
The rule can be asked on its own, with no bundle and no window —
`plugin_editor_capture --hold <live.png> <checked-in.png> [<diff.png>]` — and
`tools/editor_hold_test.sh` uses it to hold the tool to both numbers on pictures
it draws itself, including that a picture at another size is refused (exit 7)
rather than rescaled. The same suite runs `plugin_editor_capture --timeout-test
zoom|resize [waiting|success]`, which drives the real wait branch with a plain
component and a probe clock: at 5000 ms both bounded resize waits fail with exit
7 and name the target and actual size; at 4999 ms a wait that is still waiting
names itself and exits 1 instead of hanging, and one already at its target
succeeds with exit 0. It also runs `plugin_editor_capture --zoom-target-test`,
which checks offscreen that the lookup finds a nested `zoomOut` control, maps
its centre through a scaled and translated wrapper, falls back to the hosted
native-view `zoomOut` report when the host tree has none, refuses a missing or
hidden control, and refuses a malformed report. It needs no window, display or
sleep. Both run with the capture in a job of their own in the packaging workflow, once on
each architecture: the `macos-15` entry is arm64 and the `macos-15-intel` entry is
x86_64. It builds only the AU, the VST3 and the two tools they open, installs that
AU so the registrar lists it and `auval` loads it, and a red image or a moved
sound cannot skip them. The capture step fails rather than skips: a hosted `macos-15` or
`macos-15-intel` runner auto-logs `runner` in at the console, keeps a WindowServer
and runs steps in the `gui/<uid>` domain, so the window opens there; a runner
without one names what was missing (`session`, `/dev/console` owner, WindowServer)
and turns the job red instead of leaving the comparison untaken and green.

`Component::createComponentSnapshot` cannot do this — a hosted plug-in draws into
a native view that JUCE does not own, so a snapshot of the JUCE component returns
a flat rectangle — which is why this captures the window's content view instead.

The capture idiom with both sizes is
`plugin_editor_capture <bundle> <opening.png> <editor-band1.png> <opening-diff.png> <resized.png> <editor-scaled.png> <resized-diff.png>`.
Without the resized arguments it still captures and compares only the opening size.

```sh
native/build/plugin_editor_capture_artefacts/Release/plugin_editor_capture.app/Contents/MacOS/plugin_editor_capture \
    ~/Library/Audio/Plug-Ins/Components/VoxAtl.component dist/editor-snapshots/au-editor-live.png \
    editor-band1.png dist/editor-snapshots/au-editor-diff.png \
    dist/editor-snapshots/au-editor-resized.png editor-scaled.png \
    dist/editor-snapshots/au-editor-resized-diff.png
```

The two live captures in `dist/editor-snapshots/` (`au-editor-live.png`,
`vst3-editor-live.png`) came from the installed bundles and are byte-identical to
each other, so the two formats really do paint the same editor. The live capture
step also compares both opening live captures with each other at 1240x831 and both
resized live captures at 620x415.

`chain_test` drives the chain with generated signals and reads its telemetry
back: pitch detection on a 440 Hz tone, a 455 Hz tone pulled onto its nearest
note A#4 by the tuner, bypass equal to the input delayed by the reported
latency (sample for sample), de-esser gain reduction and its sibilance readout,
the limiter ceiling, low-band and top-band compression, all three oversampling
settings, silence, a silent right channel, a swept control's block-rate image,
the alias floor of
each oversampling factor and the formant stage's moved spectral envelope. The
stage checks run at 44.1 through 192 kHz, not only at 48.

`preset_test` is the "presets survive" check: it loads a preset in the browser
panel's saved shape, asserts every host parameter holds that value in the
panel's units, exports it again and loads that too.

## The parameter contract

Host parameter IDs are the panel's own key paths, so one preset format serves
both and nothing is rescaled:

| Host ID | Range | Unit |
|---|---|---|
| `pitchOn`, `formantOn`, `deessOn`, `deessListen`, `mbOn`, `bypass`, `limiter` | 0/1 | — |
| `key` | 0–11 | pitch class, C = 0 |
| `scale` | choice | major, minor, chromatic, dorian, mixolydian, harmonic minor, penta major, penta minor |
| `strength` | 0–1 | 1 = 100 % |
| `retuneMs` | 0.35–200 (log) | ms |
| `formantSemis` | −12–12, 0.1 step | semitones |
| `latencyMode` | choice | low · normal · high |
| `deessFreq` | 2500–12000 (log) | Hz |
| `deessThr` | −60–0 | dB |
| `deessRange` | 0–24 | dB |
| `solo` | −1–3 | −1 = off |
| `xf.0` `xf.1` `xf.2` | 40–16000 (log) | Hz |
| `bands.0…5.{freq,q,gain,thr,ratio,atk,rel,makeup,on}` | 20–20000 Hz (log), Q 0.3–6, ±18 dB, −60–0 dB, 1–20, 0.1–120 ms, 5–1200 ms, −12–18 dB | the six compressor bands, one per split |
| `xf.0…4` | 40–16000 Hz (log) | the five LR4 crossovers that split them |
| `oversample` | choice | 1× · 2× · 4× |
| `inGain`, `outGain` | ±24 | dB |
| `mix` | 0–100 | % |

`mask` is derived from `key` + `scale` and is deliberately not a parameter.
`cueOn`, `cue` and `monitor` belong to the panel's on-screen monitoring aids,
not the audio, and are ignored on import.

### What a host can type into a parameter

Hosts differ in what they let you type into a control — a nice name, a bare
number, a number with its unit — so every parameter reads text and not only a
number. Everywhere: the text is trimmed, names are matched without case, and a
number is clamped to the parameter's range.

The words quoted below are checked, not remembered: `readme_options_guard` reads
this table as well as the one that follows, and holds every example to
`Tests/param_ids.txt` — an option name has to be an entry of the parameters its
row names, a unit one of the contract's units, a switch word one the switch
parameters read. Rename `minor` in the plug-in and the build fails naming this
row, instead of leaving a page that tells a host operator to type a word the
plug-in falls back from.

| Parameter | Typed text it accepts |
|---|---|
| `scale`, `latencyMode`, `oversample` | the option's own name — `minor`, `NORMAL`, `4x`; `latencyMode`'s `high` is what the panel calls SMOOTH — or a plain **zero-based index** (`2`) for a host that shows a number field. The index is clamped, so `99` is the last entry |
| `key` | a note name (`C`, `C#`, `B`), or the number `0`–`11` |
| `solo` | `off`, `B1`, `B2`, `B3`, `B4`, `B5`, `B6`, or the number `-1`–`5` |
| every continuous parameter | the number, and the unit after it if you type one — `-34 dB`, `12 ms`, `0.5` all read as the number in front. A number is recognised by what the text starts with, so `twelve` is not one |
| every on/off parameter | `on`, `off`, `yes`, `no`, `true`, `false` |

### Every option, in order

The exact spelling each option parameter accepts, and the index that spelling
stands for. These lists are the `options` column of `Tests/param_ids.txt` — the
same column `param_id_guard` holds the shipped plug-ins to on every build — and
they are **checked against it on every build** by `Tools/readme_options.py`
(`readme_options_guard`): it fails when a row names a parameter or a word the
contract does not have, when an entry is reordered or dropped, and when an option
parameter in the contract is missing from this table. The examples quoted in
**What a host can type into a parameter** are read the same way — `minor`, `4x`,
`B2`, `-34 dB`, `yes` — so the worked table a reader actually works from cannot
drift from the list either. So a rename reaches the documentation as a failed
build rather than as a page that tells you to type `miner` for `minor`.

| Parameter | Options, in index order |
|---|---|
| `scale` | 0 `major` · 1 `minor` · 2 `chromatic` · 3 `dorian` · 4 `mixolydian` · 5 `harmonic minor` · 6 `penta major` · 7 `penta minor` |
| `latencyMode` | 0 `low` · 1 `normal` · 2 `high` — what the panel calls SMOOTH |
| `oversample` | 0 `1x` · 1 `2x` · 2 `4x` |
| `key` | 0 `C` · 1 `C#` · 2 `D` · 3 `D#` · 4 `E` · 5 `F` · 6 `F#` · 7 `G` · 8 `G#` · 9 `A` · 10 `A#` · 11 `B` |
| `solo` | −1 `off` · 0 `B1` · 1 `B2` · 2 `B3` · 3 `B4` · 4 `B5` · 5 `B6` |
| `pitchOn`, `formantOn`, `deessOn`, `deessListen`, `mbOn`, `bypass`, `limiter`, `bands.0…5.on` | 0 `Off` · 1 `On` — the host's two words; the field also takes `yes`/`no` and `true`/`false` |

Case does not matter (`NORMAL`, `4X`), neither does space around the text, and the
number in front of each option is what a host's number field sends.

An option name that names none of them is **reported, not silently replaced**.
The text still falls to the first entry — that is what a host's own parser does
and changing it would move a value nobody asked to move — but the plugin says so,
once per distinct line so a host polling a parameter cannot fill a log with one
typo:

```
VoxAtl: scale: "miner" is not an option; using "major"
```

The line names the parameter, the text and the entry it used instead. A preset
carrying a mistyped option name loads anyway, and the warning comes back with it:
the editor shows `applied 3 parameter(s); unknown option: scale="miner",
oversample="8x" (kept the first entry)` in its alert, so the typo is visible
where it was written rather than only in the sound.

Text that matches nothing is not rejected and does not leave the parameter where
it was: an option takes its **first entry**, a switch goes **off**, and a number
takes the **bottom of its range** — so a nonsense label on `key` gives C, on
`solo` it gives off, on `formantSemis` −12 st, and on `deessThr` −60 dB rather
than 0 dB, which is that parameter's *loudest* end. The minimum is deliberate: a
typo should land where a fresh parameter starts, never in the middle of a range
where it can sound like a real setting. That said, a host's text field has no way
to report a refused string, so a misspelt name still lands silently — the host's
own read-out is where to check what was actually taken. `Tests/preset_test.cpp` pins each of those rules, including
`2` on `scale`, ` 1 ` on `latencyMode`, `-34 dB` on `deessThr`, and `banana` on
an option, a switch, `key`, `solo`, `formantSemis` and `deessThr`, so the table
above is checked rather than assumed.

LOAD PRESET / SAVE PRESET in the editor read and write exactly the JSON the web
panel stores in `localStorage` under `voxatl.preset.user`, so a preset dialled in
on the web panel opens in the plugin and back.

### The parameters are a contract

`Tests/param_ids.txt` records the whole parameter contract the plug-in ships, one
`id<TAB>host name<TAB>min<TAB>max<TAB>unit<TAB>options` row per parameter (80 rows).
`param_id_guard` checks the table against it on every build, and `VoxAtl_All`
depends on that target, so building the plug-ins fails instead of shipping a
rename, or a range or unit that moves under saved sessions:

```
parameters: 80 shipped, 0 new, none renamed, ranges and units unchanged
```

A missing ID is fatal because AU automation is keyed by a hash of the ID
(`juce_AU_1.mm`), so renaming one moves its address and orphans every saved lane
for it. Adding a parameter is safe — it cannot shift the others — so new IDs are
reported rather than refused.

The row rule — which lines are rows, and what the sixth cell means — is
`Tools/param_manifest.py`'s, the one `bootstrap.sh` stages the image's READ ME
with and the README gates count with. `param_ids` is compiled, so it writes that
rule again in C++ rather than importing it, and `Tools/test_param_rows.py` (run by
`param_id_rows_guard` on every build) hands both the same awkward manifest and
fails if they read it differently. The guard is the stricter of the two on
purpose: a line that is neither a row nor blank or a comment fails the check,
because a file the counters are silently skipping is not one it can certify.

An option list is the third part of the same promise, and it is recorded in the
same manifest column: a choice stores its index, so renaming `chromatic` leaves
every saved setting pointing at a word that now means something else — and the
host shows no warning, because the number did not change.

A range or a unit is a contract for the same reason: hosts store the plain value,
not a normalised one, so narrowing `deessThr` from −60–0 dB would leave saved
sessions asking for a value the parameter no longer has — the host clamps it
without saying anything — and widening rescales what the stored number means.
The browser preset bridge reads these same bounds, so a recalled preset changes
with them. A moved range or unit prints both sides and fails the build:

```
range or unit changed for parameters that have shipped:
  deessThr           -60..0 dB        -> -60..-6 dB
```

`tools/build-dmg.sh` additionally checks the image itself, which `param_ids`
cannot: that checker is compiled from `ChainParams.h`, so it can never say what a
bundle sitting in `dist/` contains. `host_test --ranges` loads the built bundles
the way a host does and prints the text at the bottom and top of every
parameter's range, and `Tools/param_ranges.py` compares that against the same
manifest:

```sh
native/build/host_test_artefacts/Release/host_test --ranges \
    "$HOME/Library/Audio/Plug-Ins/Components/VoxAtl.component" \
    dist/plugins/VoxAtl.vst3 > /tmp/params.tsv
python3 native/Tools/param_ranges.py native/Tests/param_ids.txt /tmp/params.tsv \
    dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3
```

```
ranges AudioUnit: 62 continuous and 18 option parameters compared
ranges VST3: 62 continuous and 18 option parameters compared
```

The bundles are named too, and held to the same rule the literal guard and the
decoder crosscheck use (`editor_stamp.bundle_carries_source_hash`): a bundle that
does not carry this tree's `VOXATL_EDITOR_SHA` was compiled from other editor
sources, so the ranges read out of it say nothing about the source in front of you.
It is reported `STALE` and the run stops before the counts are printed — otherwise
a leftover `dist/plugins` from an earlier build could be certified against a tree
that had since moved, which is the one thing this check exists to rule out.

The dump is guarded where it is produced, too. `host_test` takes the editor stamp
from the build it is compiled in, so `--ranges` can compare a bundle's hash with
this tree's before it prints a single row: a stale bundle is reported `STALE`, a
stale one among fresh ones refuses the whole run, and the exit status is 1 either
way — half a dump is indistinguishable from a good one to whoever reads the file.
A dump taken by hand therefore promises exactly what one taken by
`tools/build-dmg.sh` does, and passing the bundles to `param_ranges.py` stays as
the second gate for a dump produced by an older `host_test`.

A discrete parameter is checked by its option list instead of its bounds, since
its endpoints are names ("Off", "C#", "1x") and its numbers say nothing: the dump
samples each parameter at two resolutions and a list that comes out the same both
times is the option list (`getNumSteps()` cannot be trusted — the AU wrapper
reports two intervals for a two-way switch). A label that moves fails the build
just as a range does; a saved session, an automation lane and a preset all store
the *index*, so the same index showing a different word is silent. One convention
is handled rather than reported: a percent parameter stores 0..1 while the host
prints 0..100 %, so an endpoint matches at either scale.

To record additions, or to accept an intentional break, rewrite the manifest
deliberately:

```sh
native/build/param_ids native/Tests/param_ids.txt --update
```

Check it through the build rather than by hand right after editing
`ChainParams.h`: the checker carries the table it was compiled with, and CMake
rebuilds it as the guard's dependency.

## Where the port differs on purpose

- **Pitch detector lag buffer.** The worklet allocates 520 lag entries but can
  index up to `window − 2` (1022) at high sample rates, so above ~64 kHz its
  lags beyond 519 were silently dropped and it could not track below ~92 Hz at
  96 kHz. The native detector sizes the buffer for the whole window.
- **Coefficient stamps** also record the filter *type*, not just f / sr / q, so
  one object can be reused for a different section without stale coefficients.
- Everything else — window lengths, envelope times, the 0.45 confidence gate,
  the 7-hop unvoiced hold, the key's tie-only role in the tuner, the 0.891 limiter
  ceiling, the 0.85 decays on inactive bands, the mean-of-two-spectra envelope
  — is carried over unchanged.

## Not included

- No preset *bank file* beyond the host's own save/load: the eight factory
  presets live in `Source/FactoryPresets.h` and reach hosts through the program
  API described above, not as a bundled bank. The panel's LOAD PRESET still
  takes a JSON object exported from it.
- No AUv3, VST2 or CLAP, and no Windows/Linux binaries here: those are built
  from this same tree on those platforms (`cmake --build ... --target
  VoxAtl_VST3`). AAX is built only when it is asked for, under *Pro Tools (AAX)*
  above.

## Shipping

The macOS disk image (`dist/VoxAtl.dmg`, built from the repo root) carries both
bundles in `Plug-Ins/`, next to the browser panel, with copy instructions in its
`READ ME FIRST.txt`, and one script at its root. `Install Plug-Ins.command` bounds
its own `auval`: the first scan after the registrar restart can take minutes, so
the wait ends at `VOXATL_AUVAL_CEILING` — 900s by default, the same variable the
run reads under a shorter default of its own — and the lines that do it are in the
script, because a second script at the root is a contract on everyone who opens
the image. The installer waits longer than the run on purpose: its scan is a
report a person is watching, and a stop takes the verdict away rather than failing
anything, where the run's step is fatal and has a job to finish. A refusal and
a stop at the ceiling both keep the report and print its path, since a person who
closes that window has nothing else to send — and so does a scan that exits 0
without saying `AU VALIDATION SUCCEEDED`, which is not a pass here either, because
on real Macs the status and the banner have not always agreed. A stop at the
ceiling also prints
the command to run again with a longer wait — `VOXATL_AUVAL_CEILING=1800 bash
"<the image's Install Plug-Ins.command>"`, the script's own path quoted — because
a Finder double-click cannot carry a variable, and a line to paste can. The
packaging run's own ceiling is
`tools/auval-ceiling.sh`, and a run skips the installer's scan rather than paying
for it twice. The run's other
waits — `hdiutil` create, attach and detach, the `ditto` copies, `codesign
--verify`, `stapler` and the compiler — go through `tools/slow-watch.sh`, which
reports what is still running after its limit and lets it finish: stopping a copy
halfway is worse than waiting for it. The image is only ever
rebuilt from `dist/plugins/`, so a fresh `VoxAtl_All` build has to be copied there
first — the root README has the exact sequence.

### Releasing a notarised build

Nothing in this section has been run, and none of it can be from this checkout:
the certificate and the account are not here, and there is no remote to dispatch
to. It is written so each claim is answered by a file rather than by this
paragraph — the file is named where the claim is, and the suite that drives the
file is named beside it.

**Prerequisites.**

- A `Developer ID Application` certificate in a keychain this Mac can use.
  `security find-identity -v -p codesigning` lists it; its identity string is
  what `--identity` or `SIGN_IDENTITY` takes. An ad-hoc signature is refused by
  `tools/build-dmg.sh` itself; an Apple Development certificate is refused by the
  proof's keychain step, which accepts only an identity whose kind is
  `Developer ID Application` — the build's own check is the ad-hoc one, and
  notarisation would reject the other later.
- Apple's notary credentials, in one of the two shapes below.
- Xcode's command line tools: `xcrun -f notarytool` and `xcrun -f stapler` both
  answer, because the build submits with the first and validates with the
  second.
- A clean checkout of the commit being released. `git status --porcelain` empty:
  the record carries a bare commit only when the tree matched it, and
  `tools/same_source.sh` refuses a record that says the tree had changed.
- For a tag release, an AAX run for the same commit, signed with the PACE
  credentials, since a release pairs the image with that bundle's record.

**The notary credentials.** Either a stored keychain profile, which is what
`NOTARY_PROFILE` names:

    xcrun notarytool store-credentials VOXATL-NOTARY \
        --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" \
        --password "$APPLE_APP_PASSWORD"

or the three values themselves — `APPLE_ID`, `APPLE_TEAM_ID` and
`APPLE_APP_PASSWORD`, an app-specific password from Apple's account page. The
build's refusal is its own, and it names which of the two shapes is missing:
`tools/build-dmg.sh` stops before compiling anything when `--notarise` is asked
for with an ad-hoc identity or with no credential of either kind. The CI half of
that rule is the keychain step in `.github/workflows/headless-proof.yml`, gated on
`vars.NOTARISE_RELEASE`, which refuses each missing secret before it makes a
keychain: `DEVELOPER_ID_P12` (base64 of the certificate and key),
`DEVELOPER_ID_PASSWORD`, `APPLE_ID`, `APPLE_TEAM_ID`, `APPLE_APP_PASSWORD`. That
step's body is run against a stub `security` by `tools/notarise_path_test.sh`, so
the gate, the refusals and the teardown are decided without a certificate.

**Building it.** On the Mac that holds the certificate:

    SIGN_IDENTITY="Developer ID Application: Example Ltd (TEAM123456)" \
    NOTARY_PROFILE=VOXATL-NOTARY \
        tools/build-dmg.sh --notarise

(or `--identity` for the first, and the three `APPLE_*` values instead of the
profile). The same run can be made through the headless proof, where the switch
above adds `--notarise` through `packaging_flags` in `tools/headless_proof.sh` and
nothing else. What happens then is that script's notarisation block, in its own
order: sign the image, `notarytool submit --wait --timeout`, `stapler staple`,
`stapler validate`, `spctl --assess`. Its waits are the table below. The submit
is bounded twice: Apple is given `--timeout` (`VOXATL_NOTARY_TIMEOUT`, 1500 s) so
that a submission that stalls is answered by the service processing it, and the
run's own ceiling stops the client when it never answers at all — that one has
not been made, so there is nothing to staple and nothing to wait for. A submit
that reaches Apple's timeout is fatal too, and the image stops carrying the name
a release is published under: it is renamed `dist/VoxAtl.dmg.timed-out`, and the
submission id is printed, because the submission exists and can be asked about.

Before any of that, the credentials are asked a question of their own:
`notarytool history` behind the same profile or the same `APPLE_` values, under
`VOXATL_NOTARY_AUTH_CEILING` (60 s). A profile that is not on this Mac, or an
Apple ID with a wrong password, dies there — in seconds, before the build
spends an hour on an image nobody could send — and the run says which of the two
it asked.

A rejected submit is not left as one word. Its output is kept in
`dist/logs/notarisation-submit.txt`, the run reads the submission id out of it,
and `notarytool log` writes Apple's own reason to `dist/logs/notarytool-log.json`
before the run dies — the two files a failing job uploads with the rest of
`dist/logs`, so the first attempt can be read rather than repeated. A submit that
died before printing an id, and a log Apple will not hand over, are each said by
name instead.

**What the record must say.** `tools/verify-image.sh` is the reader, and
`--release` is the mode that matters: it holds the record's `signature` line to a
Developer ID, that identity to `codesign`'s Authority, the team to the one the
record names, and the image file to Apple's stapled ticket — and fails rather
than skips when `stapler` cannot be asked. So `CHECKS.txt` has to carry a
Developer ID `signature`, a bare `commit` (a tree with changes on top says so,
and `tools/same_source.sh` refuses it as a moved tree), `--notarise` in
`arguments`, and no skip this invocation does not explain — the first line counts
the skips, and `tools/build-dmg.sh`'s skip budget is what refuses an unexplained
one. The verifier's refusals and its one acceptance are fixtures in
`tools/packaging_gates_test.sh` (`release-refuses-adhoc`,
`release-refuses-unstapled`, `release-accepts-dev-id`);
`tools/release_check_test.sh` holds the workflow to asking the question at all,
and to asking it on the dispatch half only.

**Tag and dispatch.** A `v*` tag wakes the headless proof, which uploads the
image, the `dist/VoxAtl.dmg.sha256` the build wrote beside it, its `CHECKS.txt`
and its packaging log. Whatever takes the image out of that artifact — a
`workflow_run` pairing or a dispatch with no image named — puts it to that digest
before anything mounts it, so a download that stopped short fails by name instead
of reaching the release verifier as bytes nobody published.

A release is its tag, and the first step decides which commit that is. A
dispatch names the `tag` and the commit comes from it — refused when the checkout
has no such tag, when a `commit` is named that the tag does not point at, and
when the tag was cut from a commit main does not carry. The automatic half hands
over the run's `head_sha` and reads the tag off it, refusing a commit no `v*` tag
points at. Either way the checkout is pinned to the resolved commit, the run
lookup asks GitHub about it, and the image's record has to state that tag's
version — a `version` line that names another release is refused by the step
that reads the record. The dispatch then names an https URL for the image and
the digest from `dist/VoxAtl.dmg.sha256` — or, with no image named, takes the
newest headless proof run for that commit whose title says `notarised`. The
proof names each run after the build it made (`run-name` reads
`vars.NOTARISE_RELEASE`), so an ad-hoc rebuild of the same commit, which is
newer by definition, cannot shadow the image a release would ship; a commit with no such run is a refusal naming
`NOTARISE_RELEASE`, not a pair with whatever proof run happens to be newest. Only
the dispatch filters that way: a tag's automatic pairing is a source check and
still takes the newest successful run of each producer. That proof puts the image to
`tools/verify-image.sh --release` before uploading it, so the artefact a dispatch
is handed has already met the mode the dispatch will use. Which steps refuse, what each refusal is, and why the
automatic half has none of them — it pairs the newest successful run of each
producer for the commit, from the records alone — is the header of
`.github/workflows/release-check.yml`; the step order, the two dispatch
conditions and each refusal path are `tools/release_check_test.sh`'s, and the
pair comparison is `tools/same_source.sh`'s.

Each record is also held to its own run. The job asks GitHub for the `head_sha`
of the image's run and of the AAX run, and refuses a record whose `commit` line
is not that sha's prefix — so two records that agree with each other are not
enough, and an artifact from an older run or a record typed by hand cannot pair
with whatever else agrees. That check runs before the pair is compared, and a
dispatch that named its own image has no image run, which the step says in the
log rather than asking about an id that was never set. A run GitHub will not
answer for is refused, not assumed.

**What green means.** That the image and the bundle's record name one commit with
one tree, and — when both records carry a Developer ID — one signature; that the
image's signature and stapled ticket are a Developer ID a
downloader can open; that the file the job paired is the bytes the run published,
held to the digest in its own artifact before anything mounted it; and that the
bundle's record is the signer's, not the guard's for the ad-hoc build. It publishes nothing: the workflow holds
`contents: read` and `actions: read`, uploads nothing on success, and the release
is assembled by hand from the two runs. The assets it has to carry are the image,
its `.sha256`, `CHECKS.txt`, and the signed AAX bundle with its `.validated.txt`
and `.signed.txt`.

**Withdrawing one.** There is no tooling for it and nothing here holds write
scope, so this is policy rather than a command. Freeze the name: do not re-cut or
move the tag, because `tools/same_source.sh` compares the commit and the tree
hash, and a record carries no build id, so two images from one commit differ only
by their hash and a withdrawn one cannot be told from its replacement. Edit the
release's body to say what was wrong and which version replaces it, and choose
deliberately whether to delete the asset — downloads stop, the evidence goes — or
leave it under the notice. Ship the fix as a new commit and a new tag. Apple will
not un-notarise one image; the only lever there is revoking the certificate,
which invalidates every build made with it. The evidence for any of those
choices is `tools/verify-image.sh --release` on the exact downloaded file and the
digest in `dist/VoxAtl.dmg.sha256`, which is what the release check itself ran.

### The waits a run makes

Two supervisors, and the difference between them is the point: a ceiling that
stops (`tools/auval-ceiling.sh`) is for waits where no answer is a failed check,
and one that only reports (`tools/slow-watch.sh`) is for copies and Apple tools,
where a stopped `ditto` leaves half a bundle in the image. `hdiutil` is both:
`create` is only reported, because stopping it leaves a half-written image,
while a mount or a detach is stopped at `VOXATL_HDIUTIL_CEILING` — a mount that
never answered produced nothing worth keeping, and its half-mount is
force-detached before the run says it timed out (`tools/hdiutil-step.sh`). The notary client is the one Apple
tool under the stopping ceiling: a submit or a history that never answered has
made nothing, so stopping it loses nothing — where a stopped staple would leave
the ticket half written. The table is `tools/build-dmg.sh`
plus the steps it sources, `tools/host-step.sh`, `tools/legacy-step.sh` and
`tools/hdiutil-step.sh`; every
value falls back to the default beside it when the variable is set to something
that is not a number.

| Waited on | Ceiling | When it runs out |
| --- | --- | --- |
| `host_test --ranges`, `host_test`, `host_test --state` | `VOXATL_HOST_CEILING`, 600 s | fatal: the run stops, naming the command and its log |
| `auval`, the run's own scan | `VOXATL_AUVAL_CEILING`, 120 s | fatal; the step is skipped outright when no AU was installed |
| Intel `auval` (`arch -x86_64`) | `VOXATL_AUVAL_CEILING`, 120 s | fatal, after the shipped pair is restored |
| Intel `host_test` (`arch -x86_64`) | `VOXATL_HOST_CEILING`, 600 s | fatal, after the shipped pair is restored |
| Rosetta probe (`arch -x86_64 /usr/bin/true`) | `VOXATL_INTEL_PROBE_CEILING`, 30 s | a skip: `Plug-Ins-10.11` is dropped, the reason noted, the image still written |
| the cmake build, with the test targets it builds | `VOXATL_BUILD_SLOW_AFTER`, 900 s | reported only; the build finishes or fails on its own |
| Intel pair staging, the app copy, `codesign --verify` | `VOXATL_SLOW_AFTER`, 120 s | reported only; a copy or a seal that fails is fatal, a slow one is waited out |
| `hdiutil create`, `stapler staple`, `stapler validate` | `VOXATL_SLOW_AFTER`, 120 s | reported only; a broken image is caught by the verifier afterwards |
| `hdiutil attach`, `hdiutil detach` | `VOXATL_HDIUTIL_CEILING`, 120 s | fatal for a mount: the run names the wait, force-detaches the half-mount and stops; a stalled detach is stopped at the ceiling and says the volume may still be mounted |
| `xcrun notarytool submit --wait --timeout` | `VOXATL_NOTARY_TIMEOUT`, 1500 s to Apple; `VOXATL_NOTARY_CEILING`, 1800 s on the client | fatal both ways: at the ceiling nothing has been submitted and its words are kept; at Apple's timeout the id is printed and the image is renamed out of the release's name |
| `xcrun notarytool history`, before the build | `VOXATL_NOTARY_AUTH_CEILING`, 60 s | fatal, naming the profile or the Apple ID: a run whose credentials do not answer could not send anything it builds |
| `spctl --assess` after stapling | none | waits for Gatekeeper |
| `codesign --sign` of a Developer ID (`--timestamp`) | none | waits for Apple's timestamp server |
| `python3 -m cmake -B` on a fresh tree | none | waits for the configure |
| the image's `Install Plug-Ins.command` | `VOXATL_AUVAL_CEILING`, 900 s, in the script | waits for the install; its own `auval` runs only when it installs for this Mac, and a scan it stops keeps its report and names it; the run asks it to skip that scan — the bounded step has already scanned the pair it copies |
| `editor_snapshot`, `layout_check.py`, `selftest_check.py` | none | waits for the tool; the last drives headless Chrome |
| `status_check.py`, `parity_check.py`, `icon_check.py`, `vst3_validate.py` | none | waits for the tool; each reads the built app or a bundle and reports |
| `param_ranges.py`, `readme_options.py`, `readme_counts.py`, `editor_stamp.py` | none | waits for the tool; they read the record, the README and the parameter contract |
| `tools/verify-image.sh` over the finished image | none | waits for the verifier, whose own attach and detach are watched |

So the launches that are actually bounded are the ones whose silence is a verdict
— three host tests and two scans, plus the installer's own scan under the ceiling
it carries — and the Rosetta probe, whose silence is a
skip. Everything a certificate or Apple's tooling is asked to do is either
reported and waited out, or not bounded at all — except the submit, which is
stopped at `VOXATL_NOTARY_CEILING`, since a client stopped before Apple answered
has submitted nothing, and there is no queue of this run's to shorten. The
staple and the assess that follow are reported and waited out, because a ticket
stopped half written is worse than a slow one.

Whichever branch ends a launch, the process group it led is swept. A `host_test`
that exited while a helper it started still ran would otherwise leave that helper
holding the bundle, the plug-in folder or the log, and the poll would report a
finished step over it — the same leak the ceiling stops, one second earlier. A
survivor found after a normal exit is named on stderr and stopped, but the
exit status is not changed: a non-zero answer already means the ceiling, and a
leak reported as a timeout would name the wrong failure. A child that called
`setsid` has left the group and cannot be reached. `packaging_gates_test.sh`'s
`leaves-a-child-behind` is the case, with a command that leaves nothing as its
control.

The counts under *What was verified, and what could not be* are checked too,
against the logs the packaging run writes rather than against anyone's memory:
`Tools/readme_counts.py`
reads the tail of the `chain_test`, `preset_test` and `host_test` logs and compares
it with the sentence that quotes it, failing on a number that moved, on a log that
reports failures, and on a sentence that has disappeared — a figure nothing repeats
can drift back. It is only as good as the run: `tools/build-dmg.sh` runs those
three tests itself, so the logs belong to the image being built.

The image's own `READ ME FIRST.txt` is held too, to `Tests/param_ids.txt` rather
than to a log: it stated 74 parameters while the plug-in had 80, a number typed
into text that ships inside the DMG. `bootstrap.sh` writes the contract's count
into the copy it stages, so the text in the image cannot drift, and this gate is
what fails when the tracked copy is the stale one.

The root `README.md` states the same `host_test` result as well, in its own words
in the line about the minimal host, and the same run holds that sentence to the
same log: a figure stated in two places rots in whichever one is not being
watched. The root README's figure for the panel's own self-test is the fifth
log: `tools/selftest_check.py` runs `runDSPChecks` in headless Chrome, because the
answer only exists in a browser and a count of `add(` calls says nothing about
whether the checks pass. Each sentence is addressed from the repository root, so
the tool takes the logs only:

    python3 native/Tools/readme_counts.py /tmp/voxatl-chain_test.log \
        /tmp/voxatl-preset_test.log /tmp/voxatl-host_test.log \
        /tmp/voxatl-host_state.log /tmp/voxatl-selftest_panel.log

The figures, the gate list and the commit are printed from the tree by
`tools/state_at_head.sh`, so a note about the state at HEAD is regenerated
rather than remembered: the state line is the one a build record carries, the
gate list is `tools/run_workflow.sh --list` for each workflow, and the figures
come through `native/Tools/readme_counts.py --counts`, which reads them out of
the READMEs with the table above instead of a second copy. `tools/build-dmg.sh`
prints it from the step that holds those figures to a run's logs, and fails if it
cannot: the note is produced by a run that checked what it quotes.

## What the gates do not cover yet

Everything above is what a run on this machine or a hosted runner has actually
checked. These are the claims a release still makes on faith. They live here
rather than in a note carried beside the repository: a second copy of a gate
list drifts from the first, and the counts such a note would quote are already
anchored to their logs by `Tools/readme_counts.py`.

- **No real PACE wrap anywhere.** `tools/sign_aax_test.sh` stands a stub
  `wraptool` in for PACE's, and `.github/workflows/aax.yml` signs a bundle only
  when the repository sets `vars.PACE_SIGNING` and supplies PACE's four
  credentials — wraptool, the iLok account, the wrap configuration's GUID and a
  Developer ID — none of which a runner has. That step has never run, so no
  bundle here has been signed the way Pro Tools reads one, and the release
  check's signed branch is proven on records written by hand rather than by a
  signature, and a dispatch now refuses the guard's record on its own, so no
  pair this job can make today would pass it.
- **The image never carries the AAX.** Pro Tools loads only PACE-signed copies,
  so the format stays out of `dist/VoxAtl.dmg`: an `.aaxplugin` in the payload
  is a refusal in `tools/verify-image.sh`, not a second format shipped.
- **Developer ID and notarisation are unexercised.** Packaging here signs
  ad-hoc, which skips the Gatekeeper verdicts `tools/verify-image.sh` would
  otherwise count, and no image has been stapled. The headless proof now has a
  gated path that would make one — `vars.NOTARISE_RELEASE`, the certificate and
  the notary credentials as secrets, a keychain that exists for one run and is
  deleted under `always()` — and it has never run there either: what is proven is
  the wiring, with `security` stubbed and no certificate on disk. What it cannot
  say until a real run happens is whether Apple accepts the upload, whether the
  secret holds the right certificate, and whether a self-hosted runner is given
  the secrets at all. What the wiring does say is that a notarised image is put
  to `tools/verify-image.sh --release` before it is uploaded, and that an ad-hoc
  run is not — `tools/notarise_path_test.sh` drives both step bodies. The verifier's `--release`
  mode is the one path held to a Developer ID and a stapled ticket, and it is
  proven only against stubbed `codesign`, `spctl` and `xcrun`; no real signature
  or ticket has met it. `release-check.yml` runs it on a dispatch, on the image
  it downloads — or on one the dispatch names by URL and sha256, since a
  `--notarise` image needs the certificate and is built on a Mac, not a runner —
  after refusing an ad-hoc signature line from the record: the
  record is the claim, and the verifier is the file, so a record naming a
  Developer ID for an image nobody notarised fails there. The automatic half
  does not run it, because every image a runner builds is ad-hoc and refusing
  one would leave a tag's two builds uncompared. No image a runner can build
  would pass the mode, since that needs a certificate.
- **The AU half needs an installed Audio Unit, and the job that installs one
  has not run.** On a `--no-install` run `auval`, the AU's parameter ranges and
  the AU half of `host_test` are recorded as skipped, each with its reason in
  `CHECKS.txt`; `--install-here` is the path that takes them, and
  `.github/workflows/installed-au.yml` is the job that passes it. What is held in
  the tree is the refusal, not a run: with `--install-here` any of the three
  coming back skipped fails the run (`tools/auval_step_test.sh`,
  `tools/packaging_gates_test.sh`), and the job's first step fails by name when
  a runner has no console session rather than leaving that branch silent. No
  hosted runner's `auval` has answered for this tree.
- **The 10.11 pair is hand-built.** `tools/build-legacy.sh` makes it, not
  `build-dmg.sh`, and only an install-capable run stages it into the image, so
  a `--no-install` run validates its `BUILD.txt` and plists and leaves it out.
- **No failed run has uploaded anything.** The `dist/logs` uploads are read by
  `tools/gate_wiring_test.sh` — `if: failure() || cancelled()`, the path, in both
  gate jobs and in the packaging one — and what they would carry is driven at
  both exits, by
  `tools/keep-logs.sh` for the suites and by `build-dmg.sh`'s own copy for the
  packaging run. What no run here has done is upload one: an artifact reaches the
  runner's store through a step no walk executes, so `clean-package-record` is
  still a `uses:` step named and skipped.
- **Ruby is assumed.** Four suites read the workflows with it —
  `tools/gate_wiring_test.sh`, `tools/step_bodies_test.sh`,
  `tools/release_check_test.sh` and `tools/juce_pin_test.sh` — as does
  `tools/run_workflow.sh`, and each of them refuses with its own message when it
  is missing, so a job without ruby fails naming ruby rather than the
  workflows. No job's "tools the run needs" step installs or asserts it, and no
  runner image has been checked for it.
- **No workflow has run on a real runner.** `tools/run_workflow.sh` walks a
  workflow's `run:` bodies on this machine, in file order, with `RUNNER_TEMP`
  set — which is not a runner: no matrix, no secrets, no `github.*` context. A
  `uses:` step is named and skipped, or under `--stub-uses` stood in for without
  doing its work, so `actions/checkout`, the artifact uploads and the two
  downloads are unexercised here.

## What was verified, and what could not be

- The build itself: `VoxAtl_All` and every test target compile with **0 warnings
  from this tree** under JUCE's recommended warning flags (`-Wshadow`,
  `-Wfloat-equal`, `-Wdeprecated-declarations` …). Getting there removed four
  real smells rather than silencing them: coefficient/parameter caches now compare
  bitwise through `dsp/SameValue.h` instead of `==` on floats, `DeEsser::configure`
  no longer shadows its `freq` field with a parameter, the editor's processor
  reference is `proc` (it shadowed `AudioProcessorEditor::processor`), and two
  dead captures / a deprecated `Font` constructor are gone.

- `build/chain_test`: **282 checks, 0 failures**. Pitch detection on a 440 Hz
  tone, a 455 Hz tone pulled 41 cents onto A#4 by the tuner (residual 1.6 cents),
  C#4 in C major kept as C#4 rather than pulled to C4 or D4, and a tone swept
  across the A4/A#4 boundary that starts on A4, has to name A#4
  once the detector window clears the midpoint, and then arrive there in the
  output,
  bypass equal to the input delayed by the reported latency with zero error,
  de-esser reduction at 7.5 kHz with the sibilance readout inside the bite
  band, the limiter ceiling under +12 dB input, low-band and top-band
  compression at 60 Hz and 11 kHz, all three oversampling settings, silence,
  and a silent right channel. The de-esser, the limiter, the six bands, the
  zipper noise and the alias floor are asked at every rate a host can open —
  44.1, 48, 88.2, 96, 176.4 and 192 kHz — not only at 48, because each of them
  derives an envelope time, a crossover or a frame from the rate. Pitch and
  confidence, the formant stage's contribution to latency, the bypass null and
  each oversampling setting are checked at 44.1, 48, 88.2, 96 and 192 kHz, and
  every rate and block size a host can hand over is covered: 44.1, 48, 88.2,
  96, 176.4 and 192 kHz in blocks of 1, 2, 3, 7, 16, 64, 128, 256, 512 and 1024
  frames, each required to stay finite, audible, within 5 % of 440 Hz and
  reporting its own latency — 1966 samples at 44.1 kHz, 2049 at 48, 3931 at
  88.2, 4097 at 96 and above, where the shifter's grain is clamped. A chain
  re-prepared from 44.1 to 96 kHz mid-session, and one prepared twice at the
     same size and then at a smaller one, are three further checks.   Five of the rest ask how cleanly the chain works, not how much it does, and
  all five are spectra — the file carries its own FFT and a Blackman-Harris
  window because it links no JUCE. A tone at 10 kHz at 48 kHz, held at the same
  fraction of Nyquist at every rate, is driven into the top band and its alias
  floor read at each factor: at 48 kHz it is −71.1 dB below the tone at 1x,
  −74.3 at 2x and −94.5 at 4x, each one below the one before and 4x at least
  12 dB below 1x; the same ordering and margin hold at each of the six rates.
  The measurement starts at 5 kHz: below it sit the products the driven
  band's own envelope throws down, its rectification folded back, which
  are not alias images of the tone. That band is read on the same render
  at every rate and held 70 dB under the tone. It is worst where the
  envelope runs slowest — at 1x the band is at the host rate, and the
  residue is −78.0 dB at 96 kHz, −80.4 at 44.1, −80.9 at 48 and −78.9 at
  88.2, with the loudest line at 1.84, 2.0 or 4.0 kHz — and falls as the
  internal rate rises: −127.1 and −127.6 dB at 176.4 and 192 kHz, where
  those products sit at 7.35 and 8 kHz, above the floor, and the band
  holds only float noise. Freezing the gain, by raising band 6's
  threshold to 0 dB so the split is linear again, moves the 1x figures
  to −123.4, −120.8 and −127.6 dB at 44.1, 48 and 96 kHz and leaves the
  high-rate ones unchanged: what the bound covers is the envelope's
  intermodulation, not the crossover's arithmetic. The control is the
  same drive with the split out of the path, where the band reads −120.7
  to −135.7 dB and is required below −110 dB, so the figure is not the
  window's. DC is left out of both figures, and the render carries none:
  the DC bin reads −178 to −188 dBFS at 176.4 and 192 kHz. The bound
  sits 8 dB above the worst reading, so a regression has to be real to
  fail it.
  And a 1 kHz tone has its trim and its own band's threshold swept across it
  once per block; the test reads the image those steps leave one block rate
  either side of the tone and requires it 32 dB under the tone (−39.8 dB for
  the trim, −37.5 dB for the threshold at 48 kHz; the tightest rate is 44.1,
  where they are −38.0 and −35.3). The same sweeps put that image at −25.9 and
  −23.6 dB with every constant applied as a step, which is the failure the
  bound is for: per-sample smoothing over 8 ms is what takes it down, and 4 ms
  still clears the bound at −34.2 dB, so the test asks for the mechanism rather
  than for the time constant. A control left held is the reference: it sits at
  −109.7 dB at the block rate at 48 kHz, so the figure is the automation and
  not the measurement. The third spectrum runs a 100 Hz harmonic comb with a
  1.5 kHz formant through the formant stage at 0, +12 and −12 semitones: the
  spectral centroid moves from 1598 Hz to 3050 and 875 Hz at 48 kHz, and by the
  same proportion at every rate, including 88.2 kHz and above where the frame
  doubles to 2048 points. The fourth puts the shifter in the path, since a
  semitone control the shifter is stopped for says nothing about preservation:
  a 127.2 Hz comb, 49 cents below C3, is pulled 43–50 cents up to C3 by the
  tuner, and the envelope the shifter carried is fitted as a frequency scale
  against the source's, sampled at the render's own harmonics. With KEEP on
  that scale is 0.998–1.006 at the six rates (1.001 at 48 kHz); with KEEP off
  it is 1.021–1.034 (1.034 at 48 kHz), the pitch's own 1.025–1.03x, so the
  formants stay where the voice put them only when the stage is on. The pitch
  figure is detected from the render itself, so the shift the test is about is
  measured too.
- `build/preset_test_artefacts/Release/preset_test`: **0 failures**. A preset in
  the panel's saved shape loads with all 80 parameters applied (`mask` skipped as
  derived), each value checked in the panel's units, exported back to the panel's
  JSON, and loaded again.
- `auval -v aufx Vx01 VxAt` on the installed component: `AU VALIDATION
  SUCCEEDED`.
- Both bundles ad-hoc sign and verify; the VST3 exports `GetPluginFactory` and
  carries the standard `.vst3/Contents/{Info.plist,MacOS,Resources}` layout.

- `host_test`: **101 checks, 0 failures** on both bundles. Both instantiate at
  48 kHz / 512 frames, report 2049 samples (42.7 ms) of latency, render audible
  finite output, list all 80 parameters, write every declared default through the
  host and read it back bit for bit, keep the same parameter identities across
  two instantiations, and — with `bypass` written through the host — hand back the
  input delayed by exactly the reported latency (correlation 1.0000). It also
  covers the rates and block sizes a session can be opened at — the six above in
  blocks of 1, 2, 3, 7, 16, 64, 128, 256, 512 and 1024 frames, each configuration
  opened as its own instance, every one finite and audible and reporting one
  latency for the rate (1966 / 2049 / 3931 / 4097 samples), the figure following
  the rate rather than staying at the 48 kHz one — and then a live instance taking
  a rate change to 96 kHz, a repeated `prepareToPlay`, and a smaller block size,
  still producing audio. A gesture is
  checked as one edit: the test opens one on a parameter, writes three values and
  closes it, and requires the host-side callbacks to arrive as a single begin, the
  changes, then a single end, all naming that parameter — so a host records a drag
  as one undoable move rather than a stream of separate changes. (A hosted AU's
  editor is a wrapper around the plug-in's native view, so the drag itself is not
  driven from here; the editor's own controls are what call these, and
  `editor_snapshot` drives them.) The VST3
  wrapper adds two host-side parameters of its own — `Bypass` and the `Program`
  selector — so that bundle shows 82. Each also hands the host an editor of 980x690: the host sees a wrapper
  component around the plug-in's native view, not our JUCE child components, so
  the panel's contents are checked by `editor_snapshot` instead.
- `build/rt_safety_test_artefacts/Release/rt_safety_test`: **no allocation, lock
  or file call from `processBlock`** across 176,479 blocks, stereo and mono, with
  the callback demonstrably running. 768 of them are 48 kHz in 512-frame blocks;
  the other 175,711 re-prepare the same live instance at 44.1, 48, 88.2, 96, 176.4
  and 192 kHz in blocks of 1, 2, 3, 7, 16, 64, 128, 256, 512 and 1024 — what an
  interface or buffer change does to a running session — because a rate rebuilds
  every time constant from the rate and a one-frame block is where any "at least a
  grain" assumption would show up as work done inside the callback. 512 of them
  run while a second thread moves `mix`, `outGain`, a band threshold and a
  crossover through `setValueNotifyingHost` — a fader, an automation lane, the
  editor's knob — so
  the smoothing path is exercised the way a host exercises it, on values the
  audio thread does not own. A sweep that never arrived would be as vacuous as
  hooks that never fired, so that phase also requires the block peak to swing:
  about 1.6 million moves, peak 0.007 to 0.894. The test interposes
  `operator new`/`delete`, the malloc zone libc hands memory out from,
  `pthread_mutex_lock`/`trylock` and `open`/`openat`/`fopen`, and records a call
  only when it comes from the audio thread inside the callback — a message-thread
  allocation while a block renders is not the defect. It found 72 allocations and 72 frees a callback: `pullParams`
  built `bands.3.thr` and friends as a `juce::String`, converted them for the hash
  map, and did it for every band, every block. Those pointers are now resolved
  once in the constructor and the callback only loads them. `tools/build-dmg.sh`
  builds the test with the rest and runs it as part of the gate: `--selftest`
  first, which calls every hook from inside a callback and fails unless each one
  records, so the run that follows cannot pass by measuring nothing. The image's
  `CHECKS.txt` records both that the hooks were proven and what the run found,
  with how many blocks it covered. The headless job runs the same binary before
  the packaging run, so a broken harness or a regression fails in a minute rather
  than at the end of a packaging run, and its "what the image records" step
  refuses a record that carries no verdict.
- `build/cpu_bench`: **54 configurations**, the rows of `Tests/cpu_baseline.txt`
  and the list a desk run walks, measured at a 25 % threshold. It is not part of
  the packaging gate — the bench times this machine, and a build running beside it
  moves the result — so no pass count is quoted here; the count gate holds the
  matrix size to the baseline file instead. The full chain carries 15.9
  instances per core at 48 kHz / 2x / normal (6.3 % of one core per instance) on
  the development machine; the slowest configuration is 192 kHz / 4x at 3.2
  instances per core (31 %). 4x costs 1.5x the 2x load at the same rate and
  latency, the known price of the oversampled multiband, and 192 kHz / 4x still
  fits three instances on a core. `rt_safety_test` covers whether the callback
  may run; this covers whether it finishes inside the block.
- `host_test --state`: **35 checks, 0 failures** — the round trip a DAW performs
  when it saves and reopens. Both wrappers are driven through
  `getStateInformation` and `setStateInformation`, which nothing else in this
  tree calls: every parameter is first moved onto a value it did not start at
  (80 of 80 on the AU, 81 of 81 on the VST3), a second instance is loaded from
  the same blob so the comparison is against what the saved state actually
  contains rather than against what the test wrote, and every parameter must
  come back with both the value and the printed text that state has.
  Non-parameter state is the program: which factory program is loaded is not a
  parameter, so it is written beside them (a `currentProgram` attribute of the
  `<VoxAtl>` state root, which must be there and hold the program the instance
  was on) and read back by `setStateInformation`. The test loads a program,
  saves, then puts the instance back on `Default` before restoring, so the byte
  comparison below cannot pass by the program never having moved. The wrappers'
  own `getCurrentProgram()` answers are required, not printed: each must return
  the program the state was saved on, and name it what it was called then. That
  used to be the one real difference between the formats — the AU answered -1
  while the VST3 answered 2 for the same restore. The AU serves
  `kAudioUnitProperty_PresentPreset` from a cached `AUPreset` in the AU SDK's
  base object, and JUCE's AU wrapper refreshes it only when the processor
  reports a program change (`juce_audio_plugin_client_AU_1.mm`: the listener's
  `programChangedFlag` calls `refreshCurrentPreset()`), so a restore that only
  set the member left a host asking a reopened session which preset it was on
  with no answer. `setStateInformation` now sends that notification, and
  `setCurrentProgram` sends it too, so a program chosen inside the editor also
  reaches the host's preset display. The wrapper's VST3 `Program` parameter is
  still left out of the parameter comparison: it is the wrapper's view, synced
  on its own schedule, not state the plug-in writes.
  That blob is the other half of the claim: after the restore the plug-in must
  write back exactly the bytes it was given (4339 vs 4339 on the AU, 4775 vs
  4775 on the VST3) — which a lost program breaks, as it did when this field was
  first added and the attribute was read as text but never adopted: the AU and
  VST3 both failed on equal-sized, differing blobs. Where the envelope can be
  opened, the `<VoxAtl>` state must also carry exactly 80 `PARAM` elements and
  no other element, so an extra element fails the run instead of passing
  unexamined.
  A session saved before `currentProgram` existed is the same tree without that
  attribute, and those are not hypothetical: they are what a user reopens. The
  test cuts one from the saved blob (decode the VST3 wrapper's `IComponent`
  child, remove the attribute, put the bytes back), loads it onto an instance
  that was on program 3, and requires three things: all 80 parameters come back
  with the values that state holds, the same bytes loaded onto an instance that
  was on program 5 produce an identical state, and re-saving writes
  `currentProgram="0"` — Default — so the next load agrees. The fallback is a
  value rather than "leave the program this instance was showing": the values in
  an old state did not come from that program, and naming it beside them would
  label the sound with a preset it is not. The AU's envelope is a ClassInfo plist
  this host cannot open, so the case is exercised through the VST3 wrapper (the
  loader is shared) and the run says so on the AU's line; a final check fails the
  run if no wrapper covered it at all.
  `tools/build-dmg.sh` runs it, so no image ships without it. What the AU run
  proves is the envelope round trip, not the plug-in's own restore: the AU
  wrapper keeps a copy of every parameter in ClassInfo and puts them back
  itself, which is why a build with a gutted `setStateInformation` still passes
  there and fails on the VST3 with 66 of 81 parameters off.
- `editor_snapshot`: **0 layout problems** on both band 1 and band 6, with a
  980x690 PNG of each. It checks containment, control overlaps, text fit, text
  boxes inside their sliders and controls crossing a plate edge; it found the
  two editor bugs listed under *Editor*. Text fit is measured at the widest
  string a face can print, not only the one on screen: each face is opened the
  way a hand opens it (by taking its node), and every parameter it shows is
  driven through its whole range — both ends, zero, the eighths between them,
  fractional steps and values either side of each power of ten — with the value
  box re-measured on every distinct string it prints, 59 strings over 808
  readings across the six band faces and the knobs that are always on screen.
  The middle of a range matters as much as its ends: a sign and a fraction only
  appear in between, so `100.18 ms` (67 px in a 59 px box), `-23.9 dB` (55 in 50)
  and `-11.9 st` (51 in 50) overflowed while both ends of those ranges fit. That
  is why the knobs now print the unit and only the decimals the parameter's step
  needs, trailing zeros stripped, and round the value to what a four-character
  box can hold: `-24 dB`, `200 ms`, `12 st`, `100 ms`, and `12.00 kHz` for the
  widest frequency (98% of its box). The host's own parameter text is unchanged.
  Rounding is display only, and the audit holds it to that: `inGain` is driven to
  -23.9 dB through host automation, redrawn with `updateText()`, clicked and
  dragged 6 px through `Slider`'s own mouse handlers, and read back through
  `getCurrentValueAsText()`; the parameter must still hold -23.9 dB (-22.70 dB
  after the drag, never the rounded -24) while the box shows `-24 dB` and the
  host reports `-22.70 dB`. The boxes are read-only for the same reason:
  `setTextBoxStyle`'s second argument is `isReadOnly`, and the editor was passing
  `false`, which quietly re-enabled typing after `styleValueBox` had disabled it
  — so a reader could have typed the rounded `-24 dB` back into a knob holding
  `-23.9`. Both builders and the band-face builder now pass `true`.
- `tools/bundle_rule_test.sh`: the two rules both gates carry — `strays_in`, which
  says what should not be in a payload, and `missing_in`, which says what should be
  and is not — on synthetic trees: an AAX beside the AU, the allowed bundle's name
  under a path that is not the allowed one, one bundle per extension a host loads,
  a nest and a root bundle in one tree for the order of a multi-line answer, and
  the names the rule does not match (`.aax`, `.dpm`, a trimmed `.component`), then
  a whole, a half-staged and an empty payload through the gate around the rule,
  which is where the paths it must report are asserted. It first requires each pair
  of copies to be one function, defined once, then compares the two as text and
  puts every tree to one copy: identical text is the stronger claim, since a branch
  no tree reaches cannot differ either. The presence half is the exception and is
  run from both files on the same half-staged and whole trees, which must answer
  alike — a copy leaning on a helper only the packaging script defines would
  compare equal and fail where it is called. The packaging run executes it before
  it reads the payload, so a divergence fails the run that would have carried it
  into an image.
- `tools/root_list_test.sh`: the image's volume root, held to one list. The list
  is `tools/verify-image.sh`'s `root_expected`, and `tools/root-list.sh` is the
  parser the packaging run and `tools/clean_install_test.sh` both read it through;
  this suite drives the stage check on fixture stages built from that array, so
  it moves with the list and fails only when the check is wrong. Its cases are
  the two directions nothing else sees: a name the build stages and the list
  lacks — an image refused at the verifier's root check, twenty minutes in — and
  a name the list keeps that the build has stopped staging, an entry a stray
  could ride in under. It also holds the `--no-checks` record name, the pending
  state that call passes because the run asks before it writes the record, and
  that `tools/build-dmg.sh` calls the check once, before `hdiutil create`, with
  the module sourced. The one conditional entry, `Plug-Ins-10.11`, is the verifier's
  own line because the verifier ships alone and sources nothing; `root_allowed_for`
  applies it once for both readers, and this suite reads the name and the folder
  out of that line and holds the function to them, so the two cannot disagree
  about when the Intel pair is allowed.
- `tools/gate_wiring_test.sh`: every `tools/*_test.sh` is run by a step and
  named in one of these bullets. A suite nothing runs is a file, not a gate —
  `tools/legacy_swap_test.sh` sat in the tree unwired until this test existed —
  and a suite nothing names is one the next person never finds. It also parses
  every `tools/*.sh` with `bash -n`, because most of those are run by a Mac, a
  runner or a person rather than by this job: a script cut short would pass every
  gate that only reads it as text and fail on the machine that runs it. The step
  is read out of each job's `run:` text, so a `pull_request.paths` entry or a
  comment naming the file is not one. It then asks whether that job could ever fire on
  what the suite guards: a suite's subjects are its own file plus the files it
  names under `tools/` and `.github/` — a workflow whose step it reads, the
  Dependabot config it parses — and any other path it names that git tracks,
  which is how `aax_validate_test.sh` is about `native/CMakeLists.txt`, the file
  its constants check reads; a path it only built (`dist/`, `native/build`) is not
  one, since no commit changes it and a fresh clone does not carry it. That file
  is asked for by name, because a subject exists only while its file does: a
  deleted CMake file would otherwise fall out of the set and shrink what the job
  has to list rather than fail anything. Read from
  its own text, each job that lists paths has to reach every one of them, not
  some: one reached and two missed is two changes nobody answers for, and a
  suite two jobs run is only as covered as the job whose list is narrower. The
  failure names the job, the suite and the file. A job whose `pull_request`
  names no paths wakes on every pull request and counts as reaching all of them;
  a block that uses `paths-ignore:` or `branches:` is refused instead of read
  that way, since it excludes a set rather than naming one and would be credited
  with a reach no run gives it; so is a `types:` list that drops `opened`,
  `synchronize` or `reopened` — `[closed]` alone among them — because a change
  can reach the base branch without the job ever having run on it. Extra events
  in the list are fine: another activity cannot make a push go unchecked. A suite run only by jobs with no `pull_request`
  trigger, as on a tag or dispatch, is failed outright, since no commit ever
  reaches it. A paths entry
  whose file is gone fails too, so a rename cannot leave a path that wakes
  nothing. The same question is put to this file: every script named here under
  `tools/` or `native/Tools/` has to be in the tree, because a bullet pointing
  at a deleted suite fails nothing on its own — the four absorbed suites could
  have stayed named, and did, with every check still green. And to the steps: a
  `run:` body that runs `bash tools/…` is held to a file in the tree, since a
  step whose first command is missing fails on the runner a change later, where
  nothing in the diff points at the deletion.
  The question is asked in both directions. An entry that reaches nothing the
  job reads is decorative — a line left by a renamed suite or a tree that moved,
  which fails nothing on its own because a path that wakes no gate looks exactly
  like one that does. What a job reads is wider than what its suites are about:
  a step runs `tools/build-dmg.sh`, which reads the panel's `index.html` and,
  through the counts script, the root `README.md`, so the check follows the
  scripts a step runs to the end of the chain; `.gitignore` counts as read by any
  step that asserts a clean `git status`, since the ignore rules are consulted
  without the file being named. The check is one-sided in one way worth knowing:
  only a suite's subjects are mandatory, so deleting an entry for a file read
  solely by a build script — `index.html`, `README.md` — passes. It holds both
  halves of what a workflow may be as well: `uses:` names a commit rather than a
  tag, every workflow opens with
  `permissions: contents: read` and no scope that writes — a block granting
  `issues: write` beside it is a write token whatever the first line says — and
  every pin's version comment is held to `.github/action-pins.txt`, so a SHA
  moved without its release fails here rather than being approved as a claim. A
  workflow this test cannot read is refused once, by name and reason — the
  parser's own line, or the shape that is not a workflow: a list, a job that is
  not a mapping, a `steps` block that is not a list, each of which reads as no
  steps and blames every suite. One line rather than a wall of "run by no step"
  over a file nobody could read: the file is the failure, not the wiring. Held
  end to end by running this suite against a scratch tree with one unreadable
  workflow and asking for one failure and a non-zero exit. The workflow itself
  is walked on every run: `tools/run_workflow.sh --stub-uses gate-wiring.yml`,
  with the steps, the `uses:` steps and the steps carrying an `if:` counted out
  of the YAML, so a step added later that the walker passes over fails here
  instead of leaving the "walked end to end" claim true only in prose: the walk
  skips a conditional step for its condition and nothing else, which is how the
  upload a failing job needs stays out of it without being dropped. It
  runs in `.github/workflows/gate-wiring.yml`
  on `ubuntu-latest`, not in the packaging job: it reads files, so it costs
  seconds rather than an image build. A second job in that file runs the same
  suite list on `macos-15`, because all of it is bash and the steps it guards
  run where `bash` is 3.2: `mapfile`, `${x,,}` or `declare -A` passes on ubuntu
  and fails the step it was written for, and a suite that only ever ran on 5.1
  would call that green. Both jobs upload `dist/logs` when they fail or are
  cancelled, and so does the packaging job: a suite writes its scans into a work
  directory its own
  exit trap removes, and the sentences a failing case prints name files in it,
  so `tools/keep-logs.sh` copies the `.log` files out before the trap runs and
  prints each one by name. The suite drives that keeper — a failing directory
  kept and an earlier failure's file dropped, a passing suite leaving nothing —
  reads the four gate suites for the call in their traps, and reads all three
  jobs for a `uses: actions/upload-artifact` step under
  `if: failure() || cancelled()` whose path is `dist/logs`, because either half
  missing leaves a remote failure unreadable while the other looks right — and a
  cancelled one unreadable altogether, since the job log that would stand in for
  it goes with the machine. It holds the proof's two diagnostic steps to the same
  condition: a cancelled proof is the one whose snapshots of what it had already
  changed, and the script that puts them back, are the only account left.
- `tools/run_workflow.sh`: the workflows' `run:` bodies, executed here in file
  order. This repository has no remote, so no workflow has ever run; `--list`
  prints the plan, `--only <pattern>` walks one step, `--allow-conditional` runs
  steps carrying an `if:`, and `uses:` steps are reported and skipped because
  they need a runner. A step's condition is reported first, because a runner
  weighs it before it would need the action at all: a conditional `uses:` step
  is skipped by its `if:` rather than for wanting a runner, and is not stubbed
  for one either. `--stub-uses` stands in for `actions/checkout` alone: the
  tree being here is what a later step reads, and it is all gate-wiring.yml's
  steps ask for, so that job is walked end to end offline — and re-walked by
  `tools/gate_wiring_test.sh` on every run so the claim cannot go stale.
  Nothing else is stubbed, because nothing else could be stubbed honestly: the
  cache step is never reached with a key this walk could resolve, and an action
  it does not model is a skip that says so rather than a green. A step's
  `with:` map is not read at all. The first failure stops the walk with the job
  and step named, as a runner would, and `RUNNER_TEMP` and `GITHUB_OUTPUT` are
  fresh per step. No matrix, no secrets, no `github.*` context — a body that
  reads one fails the way it would with that value missing.
- `tools/run_workflow_test.sh`: that walk's own cases, on a fixture workflow —
  `--list` executes nothing, steps run in order with the conditional one
  skipped, a conditional `uses:` step is skipped by its `if:` and says so
  instead of asking for a runner, a `uses:` step with no stub is still skipped
  and never handed to bash, a body that writes `$GITHUB_OUTPUT` is still given
  one, the walk stops at the first failure and does not run the step after it,
  `--only` selects one step, and an unknown workflow or a pattern matching
  nothing exits 2. A workflow whose steps stop reading fails in the wiring test
  first: it finds no step for the suites that were in it.
- `.github/dependabot.yml`: what moves the action pins. It asks for the
  `github-actions` ecosystem at the repository root, weekly, with both actions
  in one group so the pair is reviewed together. Dependabot works off the `# vN`
  comment on each `uses:` line and rewrites SHA and comment in the same diff,
  so a security release upstream arrives with its version visible instead of a
  pin ageing unseen — which is why `tools/gate_wiring_test.sh` fails a pinned
  line with no comment, and fails if this file stops asking for that ecosystem
  at `/`.
- `tools/floor_rule_test.sh`: the minimum-macOS rule, which
  `tools/verify-image.sh` and `tools/aax_validate.py` read with different code —
  an awk one-liner over `vtool`'s text, and a block parser over the same text.
  The fixtures are compiled here and put to both, and the two answers have to be
  the same line; each fixture also has a known answer, because two copies agreeing
  on a wrong one is not a pass either. A universal binary at 12.0, one link at
  10.11 — where ld writes the older `LC_VERSION_MIN_MACOSX` for x86_64 and `minos`
  at 11.0 for arm64, so one file carries both load commands — a single x86_64
  slice on the older command, a single arm64 slice, and a file with no headers,
  which both must call nothing. The mixed bundle is asked per slice as well, so
  the fixture is shown to be two claims rather than one repeated. It is the check
  the AAX parser's `cmd` bug would have failed: the floor's `version` line follows
  `cmd LC_VERSION_MIN_MACOSX` rather than carrying that name, and reading it by
  the first word lost the x86_64 floor while every fixture above 11.0 hid it.
  `.github/workflows/clean-package.yml` runs it before the build, beside the
  bundle-rule test that holds the other two copies together.
- `tools/publish_hash_test.sh`: the checksum `publish_hash` writes beside the
  image, from the function itself rather than from a copy of it. It runs the step
  on a file standing in for the image and requires a `VoxAtl.dmg.sha256` beside it
  holding `shasum`'s own line — the image's hash and the bare filename — that
  `shasum -a 256 -c` accepts in another folder, which is what a downloader has;
  that `discard_image` takes the checksum with the image; that a folder the
  sidecar cannot be written into stops the run with the file named, rather than
  leaving an image nothing holds a hash for; and that a `shasum` answering `-c`
  with a mismatch stops the run — `publish_hash` reads its own sidecar back, so
  the two files cannot be published describing different bytes. It builds
  nothing and signs nothing, so it costs a second;
  `.github/workflows/clean-package.yml` runs it before the package.
- `tools/stamp_name_test.sh`: the file a `--no-checks` run leaves and the one
  the verifier refuses, tied by name rather than by comment. The name is read out
  of `tools/build-dmg.sh`, a small image is made holding exactly that file and
  nothing else, and the real verifier is asked about it: while the two spellings
  agree it answers `the image carries CHECKS-NOT-RUN.txt, not CHECKS.txt`, says
  the image was built with `--no-checks`, and stops. A rename on either side is a
  different answer, and since the producer is what names the fixture, a run that
  renames its stamp fails here before it can refuse a real image with the wrong
  sentence.
- `tools/install_choice_test.sh`: which pair the installer copies. The image
  carries `Plug-Ins`, whose floor is 12.0, and `Plug-Ins-10.11` for the systems
  below it, under the same two bundle names — so one of them is copied: macOS 11
  gets the Intel pair and a line saying why, macOS 12 gets the shipped pair and
  nothing about the other, and an image with no 10.11 folder installs the shipped
  pair and says it will not load there. The version is a `sw_vers` on `PATH` and
  the signature a stub, so nothing about the machine running it decides the
  answer.
- `tools/install_auval_test.sh`: the installer — the only script a user runs —
  in both halves. Its auval branch has
  four answers — validated, refused, a scan still running at its ceiling, and a
  zero status whose report does not say `AU VALIDATION SUCCEEDED` — and the three
  that are not a pass keep the report and print the path to it: the ~1200-line
  report is the only evidence a person can send once the window is closed. The
  ceiling is the run's own rule copied inline — `VOXATL_AUVAL_CEILING`, with a
  900s fallback of its own rather than the run's 120, because a person is watching
  and a stop is a report — and a case measures a stub that would sleep 20s against
  a one-second ceiling, reads its pid
  to prove it was stopped, asserts the pasteable line it prints against this
  image's own quoted path, and runs a ceiling that is not a number as its control.
  Every answer leaves the install itself at exit 0 —
  the copy and the signature are what a refusal says nothing about — and a
  throwaway-HOME install asks for none of it: no registrar restart, no auval.
  A packaging run asks for none of the scan either: `VOXATL_SKIP_AUVAL=1` still
  restarts the registrar — its own step needs the new list — and leaves the scan
  to that step, which is fatal and bounded where this one reports and is neither.
  The other half is every refusal, one case per die site, which no suite beside
  it reaches — and the last case reads those sites back out of the installer, so
  a new refusal, or a message that grew a second half, fails here rather than
  being met first by whoever ran the install: no folder to install from and
  nothing beside the script to find, a
  folder that is not one, no `HOME` (`env -u`, with the installer's own sentence
  rather than bash's, which is why its destinations are built after that check),
  a system that is not macOS (a `uname` stub), a destination whose parent it
  cannot write to, a copy it cannot replace (a bundle already there in a folder
  it can enter but not write), a copy it cannot land, a copy whose bytes are not
  the image's (a `cp` stub that drops an extra file), a bundle that does not
  verify (a `codesign` stub that says no), and a `Plug-Ins` folder holding
  neither bundle. Each case reads the exit status, the sentence a person would
  see, and that `Done.` never appears: a run that carried on past a refusal is
  the thing this half is for. Its last case is the positive form of that: the
  image carries no helper for the installer, so a script copied into a folder of
  its own must install both bundles. `killall`, `codesign`, `sw_vers`, `auval`,
  `uname` and the failing `cp` are stubs, HOME and TMPDIR are per case, so this
  Mac's system, Audio Unit list and plug-in folders are never read; it needs
  macOS only.
- `tools/slow_watch_test.sh`: the supervisor the run's copies and Apple tools are
  watched by. `tools/slow-watch.sh` reports a command that is still running after
  its limit and then waits for it — a stopped `ditto` leaves half a bundle in the
  image's folder, a stopped `hdiutil` a volume mounted under a half-written image,
  a stopped restore the Intel pair on this Mac — so the cases run stubs that
  outlive their limit and ask whether the report named the pid, whether the stub
  reached its last line, and whether the caller got the stub's own status rather
  than the supervisor's. It needs bash and about ten seconds: no bundle, no image,
  nothing macOS-only.
- `tools/legacy_block_test.sh`: the 10.11 step's blocks that need no bundle —
  the Intel auval and host test both under the run's ceilings, the installer call
  with its own scan stood down, and the probe executed: a stub `arch` answers at
  once under the 30s default, refuses with its own sentence, and hangs until a
  one-second ceiling stops it and names what waited. `packaging_gates_test.sh`
  needs built bundles to make its images; nothing here does, so a bare checkout
  runs these with the wiring job.
- `tools/notarise_block_test.sh`: the notarisation block `build-dmg.sh` reaches
  only with a Developer ID and Apple's credentials. It is cut out of the file by
  its own heading and executed against stubbed `xcrun`, `notarytool`, `stapler`
  and `spctl`: the four calls in the order they are made — submit, staple,
  validate, then Gatekeeper's assess — and what each refusal leaves behind, with
  Gatekeeper's refusal dying on the block's own sentence and the branch that is
  not notarising calling none of them. A rejected submit keeps its own words and
  Apple's log in the log directory, asks for no log when it printed no id, and
  still dies when the log cannot be fetched. A submit Apple lets time out is
  executed too: it dies before the staple, prints the submission id, and leaves
  the image under `VoxAtl.dmg.timed-out` rather than the release's name. The
  submit's `--timeout` is read from the run's value, so it is passed rather than
  assumed. The run's own preflight is cut out
  beside the block, so the two refusals that stop a `--notarise` run before it
  submits are executed too — an ad-hoc identity, and no credentials — and the
  submit is held to the credentials array that preflight builds, a keychain
  profile or the three `APPLE_` values. Nothing here needs a certificate, an
  account or a bundle.
- `tools/notarise_path_test.sh`: the headless proof's gated release image, and
  the switch that keeps every other run ad-hoc. When the repository sets
  `NOTARISE_RELEASE` and carries `DEVELOPER_ID_P12` plus Apple's three
  credentials, a step imports the certificate into a keychain that exists for one
  run and the proof adds `--notarise`; the job's last step deletes the keychain
  under `always()` whatever happened. None of that can be decided on a checkout —
  there is no certificate here and no Apple account — so the two step bodies are
  read out of `headless-proof.yml` and executed against stubbed `security`,
  `base64` and `uuidgen`: each missing secret is refused before the keychain is
  made, an Apple Development identity is refused by name, the identity that is
  there is exported from `find-identity`, and the teardown puts the login
  keychain's search list back before it deletes the keychain, twice over. The
  proof's own `packaging_flags` is extracted and run both ways, so the unset
  switch is the ad-hoc build; and the image the run notarised is put to
  `verify-image.sh --release` under the same switch, in a scratch tree with a stub
  verifier, so a notarised build no dispatch could accept fails where the
  certificate still exists rather than at the release check.
- `tools/waits_table_test.sh`: the waits table's claim to be the whole list.
  Every `run_within_ceiling`, `watch_slow` and `watch_slow_quiet` call site in
  `tools/build-dmg.sh` and `tools/legacy-step.sh` is named by a token only its
  own line carries, and each token has to be in one of those scripts and matched
  by a row of the table — while the number of tokens has to equal the number of
  call sites. So a launch added without a row fails on the count, and one that
  replaced another fails on the token it lost: the mapping cannot be satisfied by
  editing a single entry. A row with no call site is not a failure, because the
  table also lists launches nothing supervises — `notarytool`, `spctl`,
  `codesign --sign`, the cmake configure, the image's installer and the verifier.
- `tools/legacy_step_test.sh`: the 10.11 pair's two steps, driven. Both are
  `tools/legacy-step.sh`'s: `legacy_copy` stages `dist/legacy` into the image's
  `Plug-Ins-10.11` after reading the four things its `BUILD.txt` says and holding
  both bundles to this app's editor hash, and `legacy_stage` is the probe that
  this Mac can run the pair (`VOXATL_INTEL_PROBE_CEILING`, 30s), the swap armed
  before anything is installed, the installer asked to skip its own scan, the
  bounded auval and host test, and the restore — because reaching that branch in
  `tools/build-dmg.sh` means CMake, JUCE and a pair from `tools/build-legacy.sh`,
  and its ordering is what makes it safe. `ditto`, `arch`, `auval`, `host_test`
  and the image's installer are stubs recording one ordered file, so the cases
  read the order from what happened rather than from the text: the pair is copied
  before anything is armed, and the restore is the last thing before every stop —
  a scan or a host test still running at a three-second ceiling, an installer or
  a scan that refuses — each after the plug-ins are back. A stop leaves nothing
  of either: the scan's pid is checked, and the host stub spawns a process and
  waits for it, so the child the ceiling never knew about is held to the same
  standard as the pid it did. A BUILD.txt that does
  not say all four, one bundle of the two and a pair from other editor sources
  are the three stops before anything is copied or armed; a probe that cannot
  answer, a Mac without Rosetta and a run that cannot load an Audio Unit are the
  three skips, each dropping the payload folder so the image cannot carry what
  was not loaded. It needs bash and about ten seconds: no bundle, no image, no
  Rosetta.
- `tools/auval_step_test.sh`: the packaging run's auval step, without a build.
  The step is `tools/auval-step.sh` — the branch itself: the verdict, what it
  prints, the sentence the run ends with and the two skips — because reaching it
  inside `tools/build-dmg.sh` means CMake, JUCE and a bundle first; the ceiling it
  waits on is
  `tools/auval-ceiling.sh`, which the image does not carry — the installer it
  ships bounds its own scan inline, under the same variable. A stub
  `auval` on `PATH` and a one-second `VOXATL_AUVAL_CEILING` give the three
  answers: it validates — status and `AU VALIDATION SUCCEEDED` together, since a
  zero exit alone has lied — it refuses and prints its last lines, the first
  scan after the registrar restart is still running at the ceiling — which has to
  stop it in a second or two rather than after the scan, leave nothing of the
  process it started, and name the command it was waiting on. Both skips run as
  well — a machine without `auval`, and a run that installed no Audio Unit, which
  is the default — the second with a refusing stub on `PATH`, so a branch that
  fell through to the scan would die in its case instead of passing it. What it
  cannot reach is a packaging run against a built AU: the function is called here
  with `say`, `note`, `die` and `au_skip` shimmed, so a verdict nothing dies on or
  an error that stops naming its log fails here. Because the suite calls the
  function directly, `build-dmg.sh` is pinned to the call — one line, with the
  run's workdir and install mode — and to the two sources: a dropped call would
  leave every case green and a run that never asks, and a dropped source would
  leave `auval_check` undefined. The log the error names is asserted from the file
  itself, and from the failing scan's own line rather than its existence — the
  passing case wrote the same path first.
  The poll under it — `run_within_ceiling <seconds> <log> <command…>`, reporting
  the command's own status when it finished and `143` when it had to be stopped —
  is what the run puts its four `host_test` launches and the Intel pair's own
  auval through, so a wedged load or a cold list stops within
  `VOXATL_HOST_CEILING` (600s) or `VOXATL_AUVAL_CEILING` rather than spending the
  job's timeout. The Intel installer run is asked to skip its own scan, as an
  `--install-here` run is: its native auval cannot answer for an Intel copy on
  Apple Silicon, and the run scans that AU with `arch -x86_64` immediately after.
- `tools/bundle_icon_build_test.sh`: the bundle a single format's build leaves:
  `CFBundleIconFile` names the icon, the `.icns` is in `Contents/Resources`, and
  it is the drawing in `dist/icon`, byte for byte. Without an argument it uses
  the tree `tools/build-dmg.sh` leaves in `native/build`, where a configure has
  just rewritten the plist juceaide wrote; the configure takes the name out, a
  build of `VoxAtl_AU` puts it back, a second configure takes it out again and a
  build with nothing to link restores it, all in seconds.
  `.github/workflows/clean-package.yml` runs it once the package exists. With
  `--fresh` it configures a throwaway tree instead, as a clean checkout would:
  the configure writes the wrapper with an empty plist, the build names the icon
  in it, and the check costs one format's full JUCE build (minutes, LTO off).
  The packaging run dresses both formats through `VoxAtl_All` and the image gates
  read what that leaves, but neither builds one target on its own.
- `tools/aax_validate_test.sh`: `tools/aax_validate.py`'s refusals, one property per
  case, on fixture AAX bundles it compiles (a universal binary exporting the four
  ACF entry points, carrying the identifier, linked against the tree's floor) and
  ad-hoc signs: a bundle not named `.aaxplugin`, one slice, a header floor above
  the tree's, a floor written the old way beside one written as minos, no icon
  key, an icon key pointing at nothing, no identifier in the executable, an
  export missing, the wrong category in the defines, no defines at all (exit 2,
  unasked), a short version and a build number the tree does not build, a
  missing short version, no signature with and without `--allow-adhoc`, an
  ad-hoc one without it, a wrapped one, one codesign will not name, no
  Info.plist, no executable, and a path that is not a bundle — each required
  to print its exact line and exit 1 or 2, and the passing run's summary names
  the bundle it read, which is the line `.github/workflows/aax.yml` counts as
  the guard's verdict. `--record`, which the build's guard passes, writes the
  hash a passing run read beside the bundle and leaves nothing for a run that
  failed or could not ask every value: a record beside a bundle is what
  `tools/sign-aax.sh` reads as "this one was checked", so it has to mean that.
  The state line in it is the build's own when a build recorded one —
  `VOXATL_SOURCE_STATE`, which `.github/workflows/aax.yml` writes before it
  builds — so the suite asks for it both ways: a captured changed tree is carried
  verbatim, a captured clean tree stays clean with an untracked file beside it, and
  a capture holding nothing of that shape writes no record at all.
  The validator also asks its own question about the build:
  `--check-constants` reads `AAX_IDENTIFIER`, `AAX_CATEGORY`,
  `CMAKE_OSX_ARCHITECTURES`, `CMAKE_OSX_DEPLOYMENT_TARGET` and
  `project()`'s `VERSION` out of `native/CMakeLists.txt` and fails when its own
  copies of them have drifted, because a validator that agrees with a stale copy of
  the build would pass a bundle the build cannot make. The test asks that against
  the real file and against copies edited to file the plug-in elsewhere, build
  another version and raise the deployment target, so each refusal is proven;
  `aax_constants_guard` runs the same question on every build
  and `VoxAtl_All` depends on it, so either side changing fails the build that
  follows. It does not prove Pro Tools would load one: nothing here is
  PACE-wrapped. `.github/workflows/aax.yml` runs it before it configures.
- `tools/sign_aax_test.sh`: `tools/sign-aax.sh`'s refusals, with a stub wraptool
  where PACE's would be. It builds throwaway AAX bundles — a universal binary
  exporting the ACF entry points, so the validator the script now ends with can
  read them; one unsigned, one ad-hoc signed the way the build signs — and
  requires the script to exit 2 and
  name the missing piece when there is no bundle, no executable inside it, no
  wraptool or no variable; to exit 1 and say which step refused when the stub
  will not sign or will not verify; to leave no record when it refused, and the
  record it leaves when it did sign — beside the bundle rather than inside it,
  carrying the bundle's hash, the identity, the wrap GUID and a UTC time, with a
  rebuilt bundle no longer matching that hash, and with a bundle named by a path
  ending in a slash still leaving its record beside it; to refuse to call a
  bundle signed when codesign still reports the ad-hoc signature or none at all,
  and to refuse a wrapped bundle the strict validator rejects
  while still signing one whose category it cannot ask. It also holds the script
  to the guard's record: every fixture it signs carries one written the way the
  guard writes it (by the validator itself, or by hand for the shapes the
  validator refuses, whose cases are about what happens afterwards), and a bundle
  with no record, and one whose record names a bundle rebuilt since, are both
  refused before wraptool is asked. The one case that
  must say `signed` stubs codesign's answer, because no certificate exists on a
  build machine, and that case is also where the account, GUID, identity and in
  and out paths the stub was called with are checked. What it cannot show is
  PACE's wraptool making a real signature: that still needs the iLok account the
  script documents. It runs in CI beside the proof's own test, which needs no
  more than this one does.
- `tools/step_bodies_test.sh`: the four `run:` bodies CI reads and runs — the
  guard verdict and the release gate in `.github/workflows/aax.yml`, the
  verifier-summary pin in `.github/workflows/headless-proof.yml`, and the verdict
  step in `.github/workflows/clean-package.yml`. Each counts one passing summary
  in a log or reads one validator answer, and every branch fires only when what
  it reads is wrong: a guard that never ran, a verdict about another bundle or
  naming none, a pass counted twice, a line carrying failures, a skip tail the
  verifier's budget does not explain, an exit test loosened to "anything
  non-zero", a message grep dropped. A weakened branch keeps every job green, and
  the runs that would expose them need an AAX SDK or a console and minutes to an
  hour — which is why one suite drives all four, reading each body out of the
  workflow rather than copying it — under a name fragment that has to match one
  step, since a second step carrying it would be tested instead — and rendering
  the lines it must accept from
  `tools/aax_validate.py`'s summary format and `tools/verify-image.sh`'s summary
  and skip tail, so a reworded tool fails here instead of leaving a step matching
  nothing. The release gate's stub records what it was asked, which is how that
  step is held to running the validator with no flag and about the bundle the job
  built. It needs ruby for the YAML and nothing else — no bundle, no image, no
  mount — so `.github/workflows/gate-wiring.yml` runs it on every change to the
  files it reads, and the packaging and AAX jobs no longer carry it.
- `tools/juce_pin.sh`: the JUCE pin, read out of `native/bootstrap.sh` — the
  commit the three jobs key their `actions/cache` entry on, which is also the
  commit `bootstrap.sh` refuses the clone without, and `--tag` for the tag it is
  fetched by. `--verify` asks upstream whether that tag still points at that
  commit — the question `bootstrap.sh` otherwise answers after a clone, ninety
  minutes into a packaging run. It is the one mode that needs network, which is
  why it is run by hand before a bump rather than in CI. One reader, where each workflow used to carry its own sed: a bump
  moves every key or none, and a pin line that stops parsing fails the job that
  needed the key instead of writing `juce-` into it — a key every pin would then
  share, so nothing would ever miss the cache again.
- `tools/juce_pin_test.sh`: that reader, held to the file it reads. The commit it
  prints is `native/bootstrap.sh`'s, read there by python rather than by the same
  parser; a bump to both lines moves the key and the tag with no other edit; and
  a missing, doubled or short pin line is refused with the count or the value in
  the message. `--verify` is held against a local repository holding a
  lightweight tag and an annotated one — the second only to read through to a
  commit that is not its tag object, since JUCE tags 8.0.4 lightweight and that
  branch would otherwise never run. It also refuses a workflow that keys on the
  pin but extracts it itself, which is the state the three drifted into. And it
  holds each cache key that names `steps.<id>.outputs.<name>` to the same job's
  juce_pin.sh step: the id has to be that step's, read out of the YAML rather
  than the text, and the output one its body echoes — so renaming either, which
  keys every pin on `juce-` and misses forever, fails here instead of in a run.
  No runner, no network, no JUCE checkout.
- `tools/action_pins.py`: the pinned actions and the release each commit is. A
  `uses:` names a commit and the comment beside it claims a version; dependabot
  moves both, a hand edit can move one, and a `# v4` over a v3 commit is a claim
  nobody checked. The map in `.github/action-pins.txt` is the answer and the
  default mode checks it with no network — every pin present, the comment a
  prefix of the recorded release (`# v4` for `v4.2.3`), and no entry left that
  nothing uses. `--refresh` is the deliberate, networked half: it asks each
  action's tags which release the pinned commit is and rewrites the map, so the
  bump commit shows the version a reviewer is approving.
- `tools/legacy_swap_test.sh`: the way back from the Intel build, when a
  packaging run is cancelled between installing `dist/legacy` and putting the
  shipped bundles back. It drives the real `tools/install-plugins.sh` in a
  sandbox `HOME` over a marked Intel bundle, sends TERM and then INT, and
  requires the shipped AU and VST3 to be back with 143 or 130, and that the
  restore's install carried `VOXATL_SKIP_AUVAL=1` rather than scanning auval a
  second time after the run's bounded step has already asked; one control run
  takes the traps away and requires the same signal to leave the Intel build
  installed, so the assertion is known to be able to fail. One is killed with
  SIGKILL, which no trap sees: the marker the arm writes beside the two folders,
  `~/Library/Audio/Plug-Ins/.voxatl-legacy-swap`, is then the only record that
  the Intel pair is installed, and both of its readers are driven against that
  state — the image's installer, which a person runs, and `legacy_swap_recover`,
  which the next packaging run calls before it installs — each putting the
  shipped pair back and clearing the marker. `auval` and `killall` are stood in
  for and none of it reaches this Mac's plug-ins. It needs
  `codesign` for an ad-hoc signature and about twenty seconds, and
  `clean-package.yml` runs it before the package.
- `tools/headless_proof_test.sh`: `tools/headless_proof.sh`'s recording, diff and
  restore paths, with `/etc/ssh`, `launchctl`, `netstat`, the console owner and
  `build-dmg.sh` stood in for, plus synthetic packaging logs — a missing bundle,
  one built elsewhere, a VST3 that will not load, a registrar that could not
  answer, no evidence at all. It runs on a hosted runner, so a change to what the
  proof records or excuses is caught while no headless Mac is online — in
  `.github/workflows/clean-package.yml`, on every pull request, because the proof
  itself only runs once a tag exists.
- `tools/same_source.sh`: the release check that refuses an image and an AAX
  bundle built from different source states. "Same source" means the same
  commit, with both records saying the tree matched it. The bundle's record
  carries a `tree_hash` of its own, and the image's record carries hashes of
  what it staged; none of those is compared, because each names files the
  other build never touched. What both records do name — written by
  `tools/tree_hash.sh`'s `source_state` — is the commit, bare when the tree
  matched it and with `, with changes since that commit` after it when it did
  not, which is the claim a release makes and one a person can check with `git`.
  Both records also carry the `signature` line each was signed under, so the
  check holds the two to one identity as well: a pair from one commit signed by
  two Developer IDs is two products. An `ad-hoc` line or a record with no
  signature line names no identity to refuse over — every runner-built image is
  ad-hoc, and the automatic half must still compare those pairs — so the rule
  speaks only when both records name a Developer ID.
  Each writer takes that line before it compiles anything, so a file a build
  writes cannot make its own record say the sources moved, while an edit or a
  stray file already there is still said. One line rather than a commit and a
  separate clean-or-dirty line, because two halves of one fact can be read two
  ways. Not a shared hash, not a file
  manifest (each record carries one hash, not a list), and not a date either. A
  record saying "with changes since that commit" is refused rather than
  compared: two dirty trees are not one source even at one commit.
  It reads the image's `CHECKS.txt` and `<bundle>.validated.txt` (or
  `.signed.txt`), and its `--commit <12 hex>` `<bundle>` form holds one artefact
  to the checkout that built it — which is how `aax.yml` refuses a bundle built
  from another commit. A record naming a full hash is read too and compared by
  its first twelve, so the width a writer chose is not a difference between two
  records; any other length is refused as the shape it is. Everything the AAX job's build writes — `dist/`, the JUCE
  clone, `native/build-aax` and the record beside the bundle — is ignored, so a
  clean checkout's record keeps saying the tree matched its commit; a stray
  unignored file at link time is the one way to make it say otherwise.
  The cross-artefact form runs where both are in hand, which is
  `.github/workflows/release-check.yml`: it takes a commit — the dispatch's own
  unless another is named — finds the newest successful run of the proof
  workflow and of the AAX workflow for that commit, downloads the image's
  `CHECKS.txt` and the bundle's record
  — the signer's `.signed.txt` when that run signed the bundle, the guard's
  `.validated.txt`   otherwise — and runs the comparison. The checkout is pinned to that commit
  rather than left at the branch head: `tools/verify-image.sh` hashes the stage
  and fingerprints the tools out of the tree it is run from, and
  `tools/same_source.sh` compares the records against that tree, so the head
  would ask both questions of a commit nobody released. One step resolves the
  commit — the dispatch's input, or the finished run's `head_sha` — and the
  checkout and the run lookup both read it (`tools/release_check_test.sh`). It
  fires on a dispatch,
  for a commit a person names, and when either producer finishes: the one that
  finishes second finds both runs and compares the pair, the one that finishes
  first says its counterpart has not succeeded yet, and a pull request's run
  stops before the downloads because no image is built for one. A tag that builds
  both is therefore paired without anyone dispatching anything, and the mismatch
  is a red run rather than a step somebody has to recall. A dispatch also
  refuses an image whose record's signature line is ad-hoc, since that image
  runs only on the Mac that built it, a bundle record that is the guard's for an
  ad-hoc bundle, since only the signer's names one Pro Tools loads, and then
  puts the image to `tools/verify-image.sh --release`, so a record's claim is
  held to the file's signature and ticket. A dispatch may name an image of its
  own instead of the proof's — `tools/build-dmg.sh --notarise` needs the
  certificate, so the only image a release can ship is built on a Mac and handed
  in as an https URL with the sha256 the build wrote beside it — and the job then
  fetches it, holds it to that hash, and reads the record from the image's own
  root, where it is the stage's `CHECKS.txt` byte for byte — and holds the commit
  that record names to the one the dispatch is about, so a build of another
  commit is refused as that rather than as the stage hash and every tool
  fingerprint disagreeing, one check at a time. The AAX run is still
  found by commit, because the pair is the point. The procedure is five steps
  and no new machinery:
    1. check the tree out at the commit the dispatch will name, and build from
       it: `bash tools/build-dmg.sh --notarise`, on the Mac that holds the
       Developer ID. The record the build writes names the commit and says so
       when the tree had moved since (`tools/tree_hash.sh`), so a build from a
       dirty tree is refused by the comparison rather than shipped as that
       commit;
    2. keep `dist/VoxAtl.dmg` and `dist/VoxAtl.dmg.sha256`, which the build
       writes and checks against the image (`tools/build-dmg.sh`). What a
       dispatch takes is the 64 hex characters, not the whole line: anything
       else is refused as not a digest;
    3. do not open the image in Finder on the way — a `.DS_Store` on the
       volume is a root-allowlist refusal from `tools/verify-image.sh`;
    4. put the file behind an https URL, a release asset once there is a
       remote. The job refuses any other scheme, because nothing else can be
       vouched for;
    5. dispatch `release-check.yml` at the image's commit with `image` and
       `sha256`; it checks that commit out and reads both records against it.
       The AAX run for that commit still has to exist: a release pairs one image
       with one bundle, and the comparison is the point.
  The automatic half does none of
  those, because a source check must pair whatever the tag's two runs built.
  Finding the runs from the commit is the point: two ids typed from memory
  can name runs of different commits, and nothing would say so
  until the records were compared. The comparison is still made afterwards,
  because a record says what the build saw while a run's SHA only says where it
  began, and a workflow with no successful run for that commit is a refusal that
  names it. The signed record is the one a release points at, since the
  signature is part of the bundle it names, and the aax run uploads it beside the
  guard's only when `vars.PACE_SIGNING` is set and PACE's four secrets are
  supplied; the step prints which of the two it compared. A record path may be
  passed instead of the bundle it sits beside, since that text file is what a run
  uploads.
- `tools/postmortem_test.sh`: the account a finished packaging run gets. With a
  stub `gh`, it drives `tools/post-mortem.sh` through an artifact run, a run
  whose only artifact is the image, and a run with a record beside that image: a
  failed run's `failure.txt` supplies the last step and reason, an image-sized
  artifact is not downloaded and is named as skipped, and the step then comes
  from `gh run view --log`. The runner's `Set up job`/`Complete job`/post-action
  and `UNKNOWN STEP` lines are skipped, elapsed time is computed from the run's
  own timestamps, and the stop class follows the conclusion. The downloaded text
  is data; nothing in it is executed. It also reads
  `.github/workflows/post-mortem.yml` and holds its `workflow_run` trigger to the
  tree: every name under `workflows:` is a workflow's own `name:`, so a rename
  cannot leave the job subscribed to nothing, and `types:` still carries
  `completed`, so a run with no wake-up cannot go unreported. It reads the other
  direction too, from the workflows' own steps: a workflow that runs the image
  build (`tools/build-dmg.sh`, or the headless proof that drives it) has to be
  under `workflows:`, and the three the list was written against have to still
  package, so a new packager cannot be left out and one that stops packaging is
  an edit to both files rather than a requirement that shrank quietly.
- `tools/hdiutil_step_test.sh`: hdiutil's own ceiling, against a stub that never
  answers. A mount is stopped at its limit, the half-mount is force-detached, and
  the run gets a 124 whose sentence names the wait; a detach that stalls is
  stopped the same way, a mount that refuses keeps hdiutil's own words, and
  `tools/verify-image.sh` gives up at `VOXATL_HDIUTIL_CEILING` too. The incident
  it pins: `tools/stamp_name_test.sh` once sat in that mount for ten minutes.
- `tools/editor_shots_test.sh`: the checked-in screenshots, against the editor
  that draws them. `editor_snapshot --verify` renders afresh and compares
  all sixteen `editor-*.png`; this suite holds the modes themselves — a folder
  with a rotated copy and a missing one is refused with the file named, the pixel
  count and the refresh flag; a `--refresh` makes that same folder pass, from
  inside it and with no argument; and a verify leaves the folder it is checking
  untouched. It also holds the per-architecture rule, with `VOXATL_SHOT_ARCH`
  standing in for a machine that runs the other one: a missing `editor-arm64/` is
  one failure naming   the folder and the command, a refresh writes that folder and
  leaves the root's pictures byte for byte, and the set it writes passes the
  verify that refused it. It also holds `VOXATL_SHOT_FRESH`: a verify told where
  to draw writes all sixteen renders there and names that folder, which is the
  folder the editor job uploads when the comparison fails. A refresh writes
  provenance for either set (`editor-provenance.txt` at the root and
  `provenance.txt` in `editor-arm64/`) naming the macOS version/build and runner
  image; the suite checks both, reads a fixture in the runner's own
  `imagedata.json` shape through `VOXATL_RUNNER_IMAGE_DATA`, and holds a changed
  macOS version or runner image to one clear problem with no per-shot pixel
  failures, a missing file to its own message, and a local verify to checking
  presence and completeness without comparing runner values. On a copied pair of
  sets it drives the cross-set check: a name one set lacks, a shot resized, and
  a resampled audio shot give two problems and one reported difference, each
  naming both sides. It pins the same `VOXATL_STANDIN_SCREEN=1440x900` screen as
  the live capture, so the screen-fitted audio shot renders at 1240x831 on any
  runner instead of following the runner's display. It also damages
  one same-size shot in the set the running machine does not read — a rotation
  moves pixels above the 8-step limit, and a small shift of 3 per channel stays
  under that limit but moves too large a share — and requires each to fail,
  naming the shot as stale between the root's set and `editor-arm64/`. It also runs the
audit under that stand-in screen and requires the opening to land on
the 1240x831 grid, the screen the live capture pins itself to, and requires a
layout audit on the grid, the 620x415 scaled minimum, both zoom ends and the
1500x1500 square size, all with 0 layout problems. It needs the
  binary the packaging run builds, and a tree without one is told the command
  rather than passing on nothing.
-   `tools/editor_capture_step_test.sh`: the capture step's own failure branches,
  driven from the body in `clean-package.yml` against a stubbed session and a
  stub tool. No WindowServer, a console owned by `loginwindow`, an owner nothing
  can name, the tool's exit 4 (no display) and exit 5 (an unreadable shot) each
  fail the step with their own sentence, and a green run prints the three session
  facts first. The tool's exit 6 — the registrar or VST3 loader opened another
  copy — and exit 7 — the geometry differs — each have their own sentence, and
  both still leave the tool's capture log for the upload even though no live
  picture was written. It also holds the tool's opening and resized arguments,
  including both highlighted-difference paths, for both bundles: the installed
  AU and the built VST3, with separate logs and pictures, and that the build step
  asks for `VoxAtl_AU` and `VoxAtl_VST3`. It holds the `--hold` calls that compare
  the two opening live captures and the two resized live captures with each other.
  The failure upload's paths keep both logs, opening and resized difference images
  and live pictures, plus the AU/VST3 opening and resized comparisons, and a
  missing VST3 fails the step before either window opens. It also holds the choice
  of pictures: `uname` is stubbed, so an x86_64 run has to be held to the root
  `editor-band1.png` and `editor-scaled.png`, an arm64 run has to be held to
  `editor-arm64/editor-band1.png` and `editor-arm64/editor-scaled.png` and not the
  root renders, and an arm64 machine whose set or resized shot is missing fails by
  name before the tool runs. It also holds the
  editor job's matrix to both runners (`macos-15` as `editor` and
  `macos-15-intel` as `editor-intel`) and to each entry's expected architecture,
  drives the architecture check on a match and on both mismatches, and holds the
  failure-picture artifact name to the matrix runner so two failed runs cannot
  collide. And it holds the two ways an edit could bring
  the skip back: the step leaving the `editor` job, and its condition losing
  `always()`.
- `tools/editor_refresh_test.sh`: the screenshot refresh dispatch. It reads
  `.github/workflows/refresh-editor-shots.yml` and holds its trigger to
  `workflow_dispatch` alone, its scopes to `actions: read`, `contents: write` and
  `pull-requests: write`, and its matrix to `macos-15`/`macos-15-intel` with
  `arm64`/`x86_64`. It runs the architecture guard and the refresh/verify step
  against a stub snapshot tool on both architectures, checks the artifact upload,
  and drives the proposing step against a local bare remote: a valid pair replaces
  both sets, keeps the provenance and pushes a branch for a pull request; an
  unchanged pair makes no branch; a missing artifact, a short set, different
  names or incomplete provenance fails before anything is committed. The final
  `gh pr create` call is driven with a stub.
- `tools/editor_hold_test.sh`: the rule the shipped editor is held to, on
  pictures the suite draws itself. `plugin_editor_capture --hold <live.png>
  <checked-in.png>` compares two files with no bundle and no window, and the
  suite asks both numbers: a cell at 24 of 255 passes and is not counted, 25 is
  counted; two moved cells pass, three fail with the count, the limit of two
  and the picture named; a picture of something else fails, a live capture at
  half the shot's size is refused as a geometry difference (exit 7) rather than
  rescaled, and hold with one file, with two files too many, a shot that is not a
  PNG and a live capture that is not there each get their own status. Given a
  difference path, a mismatch writes a same-size PNG with changed pixels bright
  red over the dimmed capture, while a pass and a geometry refusal write no
  difference file. It also runs `--timeout-test zoom|resize [waiting|success]`
  with a plain component and a probe clock: at 5000 ms both bounded waits exit 7
  and name the target and actual size; at 4999 ms a wait still waiting exits 1
  and names its elapsed time without reporting a timeout, and a wait already at
  its target exits 0 with the resize or zoom-out line. It also runs
  `--zoom-target-test`, driving the same zoom-out lookup and click path on a
  nested tree with a scaled and translated wrapper, checking the centre it
  finds, that it falls back to the hosted native-view `zoomOut` report when
  the host tree has none, that a hidden control is refused, and that a
  malformed report is refused, plus the usage error for an extra argument. It
  needs the tool's binary and no display, so the packaging job runs it beside
  the capture it guards.
- `tools/release_check_test.sh`: the release check's own seam. Every other suite
  tests one artefact's record; this one tests the step that holds the two
  together, because nothing else in the tree has both. It reads the comparison
  step out of `.github/workflows/release-check.yml` and runs it against
  fabricated `image/dist/stage/CHECKS.txt` and
  `aax/VoxAtl.aaxplugin.validated.txt`: one commit passes, a bundle from
  another commit is refused by name, a bundle built from a changed tree is
  refused, and a missing record is refused rather than
  read as agreement. It also checks the two halves the step depends on — the
  proof's `voxatl-dmg` artifact still carrying `dist/stage/CHECKS.txt` and the
  digest it wrote beside the image, with the step that holds the downloaded image
  to that digest executed in a tree laid out as the download leaves it: the
  published image passes, different bytes fail before anything mounts them, and an
  artifact without the digest is refused by name; its place ahead of the release
  verifier is pinned by step order, so the file that gets mounted is the one that
  matched — and
  `aax.yml` still uploading `aax-record` with both of a bundle's records, the
  guard's and the signer's — since a rename there would leave the step reading an
  empty directory while every producer stayed green. The step that finds the runs
  is run too, against a stub `gh`: both workflows are asked for the one commit,
  successful runs only, the ids reach the steps that download them, and a commit
  with no AAX run is refused by the workflow's name. A dispatch's image run is
  the newest proof run whose title says `notarised`: the ad-hoc id is handed back
  as what a newer rebuild would be, and the step must take the other one, ask for
  `displayTitle` to do it, refuse with `NOTARISE_RELEASE` named when no run says
  so, while the automatic half still takes the newest and asks nothing about how
  it was built. The proof's own `run-name` is read out and must still say
  `notarised` from `vars.NOTARISE_RELEASE`, since that title is the only place a
  run states how it was built. A named image is the other
  way in: the lookup asks for no headless run then, a missing sha256, a hash that
  is not a digest and a URL that is not https are each refused by name, and a
  named image with no bundle run is still refused. The fetch step is run against
  stub `curl`, `hdiutil` and `shasum`: the record lands in
  `image/dist/stage/CHECKS.txt`, a hash that does not match stops the job, and an
  image with no root `CHECKS.txt` is refused. A record naming another commit is
  refused with both commits named, one that names none is refused for that, and
  one whose tree had moved still passes, since the pair comparison is what
  refuses a line that says so. One case gives the directory
  a guard record that agrees with the image and a signed record that does not, so
  the step is held to comparing the signed one whenever it is there. A dispatch's
  image record is held to the identity its signature line names: a Developer ID
  passes, and ad-hoc, absent and unknown lines are refused with the record and
  the reason named, by a step the suite holds to a dispatch alone, because the
  automatic half must keep pairing. The bundle's record is held to the same
  standard: the guard's record carrying `--allow-adhoc` is refused when no
  signer's record came with it, a signed run's record passes, and that step is
  held to a dispatch alone too. The image itself is put to
  `tools/verify-image.sh --release` on a dispatch, and the suite runs that step
  against a stub verifier: the flag, the path, a pass and a refusal that fails
  the job. It also holds the procedure in the release section to the files it
  is a procedure for: the record keys the image must carry and the one it must
  not, and the dispatch inputs the write-up names, read out of
  `tools/build-dmg.sh`, `tools/tree_hash.sh` and
  `.github/workflows/release-check.yml`, so the write-up cannot name a key
  nothing writes or miss an input the job grew. The trigger itself is held both
  ways: each producer's own `name:` has to be listed, and every name the trigger
  lists has to be a workflow in the tree, with `completed` its only type — a
  rename on either side cannot leave the pairing job waiting on a run that will
  never come. Ruby for the YAML, a stub `gh`
  for the lookup, no run and no artifact;
  `.github/workflows/gate-wiring.yml` runs it.
- `tools/release_dispatch_test.sh`: a dispatch of `release-check.yml`, step by
  step against stubs. `release_check_test.sh` decides each step body on its own;
  this one decides the line they form — the commit resolved, the runs looked up,
  the image fetched and held to the sha256 the dispatch named, the record copied
  out of it and read for its commit and identity, and that same file handed to
  `tools/verify-image.sh --release`. The image's bytes are a file `curl` serves,
  the volume inside them is a directory `hdiutil` mounts, `gh` answers the
  lookup, and the verifier is a stub in the scratch checkout that records what
  it was handed — so no certificate, no network and no mount are involved. Each
  refusal is exercised where it sits: a URL that is not https, and a digest that
  is missing, malformed or short, stop before anything is fetched; bytes that do
  not match stop before a mount; an image with no root `CHECKS.txt`, and one
  built at another commit, stop after it; an ad-hoc, unnamed or unknown
  signature is refused by the step that reads the record; and a verifier's own
  refusal fails the dispatch.
- `tools/same_source_test.sh`: that check's refusals, on records written the way
  the two builders write them — one commit and two clean records pass, two
  clean records naming different commits are refused by name, a changed tree on
  either side is refused as not from a clean checkout, a record with no commit
  line is refused as predating the source state, one commit signed by two
  Developer IDs is refused by the names it printed, an ad-hoc image beside a
  signed bundle still passes without claiming an identity, and no arguments is a
  usage error, not a pass.
- `tools/clean_install_test.sh`: the image's own installer, on a Mac that has none
  of it. Its header says `MANUAL:`, the one way out of the wiring test's reach
  check: it writes into the real user Library and `/Applications`, so no hosted
  runner may run it. Run it by hand after a packaging run, ideally on a Mac that
  has never had
  VoxAtl: it mounts the image read-only, runs `Install Plug-Ins.command` against
  the folder beside it, and requires what landed to be the image's bundles byte
  for byte, signed, unquarantined, validated by `auval` and loaded by
  `host_test` — and takes the image's root, and what may not ride in it, from
  the verifier's own list rather than keeping a second copy, so a file added to
  one is required by the other and a helper beside the installer is refused —
  then removes them and requires the AU to stop validating and the
  VST3 to stop loading. It installs once more from a copy of the folder that was
  quarantined first, because an image built here never carries that flag: what
  lands has to come out clean. Anything already installed is copied aside and
  compared with the original before either is removed, then put back however the
  script ends, so it is also safe on a Mac that plays them. It needs
  `build/host_test_artefacts/Release/host_test` and a login session for the AU
  half; without one that half is recorded as skipped and the VST3 half still runs.
  Those two are the only skips the run allows — the count of them is its own
  check, so a check that quietly stops running fails the run instead of hiding
  behind the same summary line.
  It is not part of the packaging gate: that installs the bundles it just built,
  and an image's installer being right on a machine that never had the plug-ins is
  a check for a clean Mac, not for every run. It is part of the release proof
  instead: the `headless` job runs it against the image a release tag just wrote,
  and fails a run whose log does not record the AU half as skipped.
- A direct AudioToolbox probe (throwaway, not in the tree) confirmed the AU
  accepts `AudioUnitSetParameter` with `noErr` and reads the value back, which is
  what `auval` passing implies.

The clean-checkout job (`.github/workflows/clean-package.yml`) makes two choices
worth keeping:

- It reads the verifier's verdict out of the run's own log rather than calling
  `tools/verify-image.sh` again: a second mount passes on its own while the
  run's gate is gone, so it never ties the claim to the run that wrote the
  image. The line it reads is that run's summary, it names the file the
  verifier read, and `tools/step_bodies_test.sh` holds the step to it.
- The checksum is read back in `publish_hash`, not in a workflow step. The
  function that writes the sidecar is the only place that can read it back
  before anything else touches the image, and it is what a local run uses too;
  a step would test a second implementation and leave the writer free to
  publish a wrong one. `tools/publish_hash_test.sh` runs that function.

The installed-Audio-Unit job, and what it alone can run:

- `.github/workflows/installed-au.yml` passes `--install-here`: the bundles go
  into the runner's own `~/Library/Audio/Plug-Ins` and the app into
  `/Applications`, and the three checks that need an installed copy open it —
  `auval`'s scan, the AU's parameter ranges read through the registrar, and the
  AU half of `host_test`. `tools/build-dmg.sh` empties its Audio Unit skip
  budget for that flag, so any of the three recorded as skipped fails the run
  instead of being counted.
- Its first step decides whether the runner can run them at all: the registrar
  answers only inside a login session, so `/dev/console` owned by `loginwindow`,
  `root`, `_mbsetupuser` or nobody means there is none, and the job fails there
  with that owner named and the three checks it costs. That is the branch
  `tools/headless_proof.sh` refuses from the other side — there an owner is a
  desktop, here it is the session being asked for.
- A green run is held to the record rather than to the exit code: the last step
  prints `dist/stage/CHECKS.txt` and requires the `auval` success line, an
  `AU:` range line, a host test with no failures and no `AU host test` skip.
  `tools/gate_wiring_test.sh` parses the file, holds its paths to files they
  name and its steps to one `tools/` script each that exists, and requires the
  record to be uploaded even when the job passes: the green run is the one whose
  `CHECKS.txt` shows the three checks were taken rather than skipped, and the
  runner goes with the job. No runner has executed any of it yet, which is the
  claim above, unchanged.

The headless proof, and why this Mac cannot show it:

- The tests run with or without a window server, and say which. `TestGuiLayer`
  asks CoreGraphics for a session dictionary, which a process outside a GUI
  session does not get, and prints `gui:   no window server, starting without
  JUCE's GUI layer`; inside one it prints `gui:   a window server is reachable,
  JUCE's GUI layer is up`. Note what the first line can and cannot prove:
  `VOXATL_NO_GUI_INIT=1` forces the display-less branch and `VOXATL_HEADLESS=1`
  sets it, so on a build machine the line shows that the branch ran — not that the
  machine has no window server. The console owner is what shows that; see below.
- `tools/headless_proof.sh` is the CI entry point. It refuses unless nobody owns
  the console and runs `VOXATL_HEADLESS=1 bash tools/build-dmg.sh --no-install`.
  It also measures what a packaging attempt can leave behind: before the run it
  records /etc/ssh (kind, mode, owner, size, mtime, and a sha256 where the file is
  readable, so a generated host key shows up by its arrival even though its 0600
  root contents cannot be read), the launchd overrides from `launchctl
  print-disabled` plus the disabled*.plist hashes, and the LISTEN set from
  `netstat`; it records the same three afterwards and prints every difference. A
  pass requires the machine to be as it was, so a changed file, override or
  listening port fails the run whatever the packaging did, and the commands that
  put it back are written to `…/restore.sh` and printed by
  `bash tools/headless_proof.sh --restore`. That is the check rather than a
  memory: turning Remote Login on for such a machine leaves host keys and a
  `com.openssh.sshd` override behind, and a run that stopped half way left both
  there with nothing to say so. A machine that already carries them before a run
  is reported as the baseline — a run inherits it, and cannot catch it.
  Exit codes: 0 packaging finished, wrote the image, passed every gate it ran and
  left the machine unchanged; 1 a gate failed; 2 refused to start; 4 the run
  changed the machine, or its state could not be re-read, so nothing here is a
  pass. Snapshots are kept under
  `~/Library/Application Support/VoxAtl/headless-proof`, one directory per run,
  with `last` pointing at the newest and the ten newest kept — not in /tmp, which
  macOS clears, so a restore script still points at copies that exist after a
  reboot. There is deliberately no override
  for the refusal: because `VOXATL_HEADLESS=1` forces the display-less branch, a
  desk run would otherwise report a pass it cannot support.
- What such a machine can and cannot check, and what exit 0 therefore means.
  `--no-install` is deliberate: `auval` validates the *installed* Audio Unit, so
  `build-dmg.sh` skips it when told to leave the plug-ins alone, and hands the host
  test the VST3 alone rather than skipping it: the AU half of that test needs the
  registrar, the VST3 half does not, and a run that skipped both would report a
  pass over a plug-in no host had loaded.

  The parameter ranges are not skipped either. An Audio Unit is reached through
  the Audio Component registrar, and that answers only inside a login session:
  this machine has none, and installing the bundle does not help, because the
  registrar it would have to appear in is the session's. A bundle that was never
  installed is invisible to it for the same reason, so `--no-install` on a desk
  cannot read the AU's ranges either. A VST3 is loaded from its own bundle and
  needs no such service, so the run reads the shipped ranges from the VST3 — all
  80 parameters compared with `Tests/param_ids.txt` — and `CHECKS.txt` records the
  AU's as skipped. The gate itself runs on this machine as it does on a desk, over
  the format that can be opened.

  Exit 0 therefore means: the image was written, every gate that machine can run
  passed — the parameter ranges, the host test and the state round trip among them,
  over the VST3 — and the Audio Unit was never opened. `CHECKS.txt` says both, the
  AU skips counted in its first line, and the workflow's "what the image records"
  step fails a run whose record does not name the VST3 ranges, a clean host test,
  a clean state round trip, the real-time safety verdict with its block count, or
  the commit this job checked out — `CHECKS.txt` writes `with changes since that
  commit` when the tree was dirty, and a tag must ship the commit it names — so a
  green job cannot mean the contract went unread, the plug-in went unloaded, the
  callback went unchecked or the image was built from an edited tree.

  A bundle `host_test` calls `STALE` or `MISSING`, or a VST3 it cannot read, is a
  gate failure — exit 1 — and `build-dmg.sh`'s message says which of those it was.
- The whole CI job is that one command, which is the point of the script.
  `.github/workflows/headless-proof.yml` is that job, and it does nine things
  around the command:

  - names the console owner and the build's tools before anything is built, so a
    refusal or a missing tool fails in its own words;
  - starts from nothing: `native/build`, `dist/plugins` and any `dist/VoxAtl.dmg`
    from an earlier run are deleted, because a self-hosted workspace survives
    between runs and `build-dmg.sh` reuses the build tree it finds, so without
    this a stale one could be what the proof reports on. It builds nothing
    itself: the packaging run configures into the empty directory and builds
    what it needs — one build rather than two, and one target list rather than
    two that can drift;
  - asks, before the packaging run, whether the VST3 it just built opens:
    `host_test --ranges` against it, reported as a notice and never as a failure,
    because the packaging run's gate is the authority. The AU cannot be asked
    about from a build tree at all — the registrar loads an installed copy, and
    `host_test` refuses a dump whose loaded path is not the bundle it was given;
  - builds and runs `rt_safety_test` before the packaging run, on the same tree
    and the same binary the packaging run will use. It fails the job rather than
    warning, because a callback that allocates is a defect: a broken harness or a
    regression costs a minute here instead of the whole run;
  - runs the one command and annotates a failure with the exit code that explains
    it;
  - reads the finished image back with the same verifier the packaging run ends
    with, `tools/verify-image.sh`, instead of a copy of its checks: the app and
    every plug-in folder present and verifying; the app and every bundle carrying
    the team the record's signature line names, or none when it says ad-hoc — a
    bundle signed by a second Developer ID still verifies on its own, and a signed
    image does not always report a team of its own to compare against; the
    architectures and minimum macOS in their Mach-O headers the ones the record
    claims; every plist the image carries the version and floor the record
    states — the app, the AU and the VST3, and the Intel pair when the run
    staged one, whose floor is the one its own line states; both version keys,
    and the floor only where a plist states one, because JUCE writes none for
    the AU and the VST3 — which is what stops an image shipping the version a
    configure last wrote rather than the one this tree builds. Which plists
    those are is the image's answer, not the script's list: one it does not
    read is a failure, so a helper's or a framework's plist cannot arrive
    unchecked; `Editor-SHA.txt`
    the hash it names; `CHECKS.txt` byte-identical to the
    record sealed inside the app; the hashes the record states for its stage and
    its tools — the installer held to `tools/install-plugins.sh`'s line out of the
    image, the stage and the other tools held to the checkout when it is there —
    and the image's signature the one it describes —
    put to Gatekeeper as well, for the image and each bundle, when that line
    claims a Developer ID, since a seal stays intact when the certificate behind
    it is revoked. That last part means a Developer ID image has to be notarised
    and the ticket stapled to it before it verifies: an intact seal alone is
    refused, and the verifier's line names the reason —

        FAIL  Gatekeeper rejects the image as a downloaded disk image
              (source=Unnotarized Developer ID origin=Developer ID Application: …)

    — while the ticket itself is asked about with `xcrun stapler validate` on the
    image file, so an image Apple notarised but never stapled fails here instead
    of only on a downloader's offline Mac:

        FAIL  the image carries no notarisation ticket
              (VoxAtl.dmg does not have a ticket stapled to it)

    The ticket is a property of the file, so that check is made whatever the
    verifier's Mac has Gatekeeper set to; a Mac without the developer tools says
    it could not ask rather than answering. The packaging run's `--notarise` is
    the step that signs, notarises and staples in one go. Nothing in the
    workflow names an architecture or a macOS version: the record is what the
    image is held to, so a constant that drifts from the build fails here
    instead of passing;
  - checks the gates themselves: `tools/packaging_gates_test.sh` builds a small
    image from the real bundles and puts stubbed `codesign`, `spctl` and `xcrun`
    first on PATH, reaching each branch deliberately — a wrong team, an image
    that reports no TeamIdentifier, Gatekeeper off, a rejected image, a stray
    bundle and a stray bundle-named file, a payload whose bundles are gone, one
    missing a single bundle and one missing its app, the optional 10.11 payload
    with and without its record line and with a plist naming another version, a
    plist the verifier does not read, an AAX planted at the volume root, beside
    the AU and nested inside the app, an app plist naming another version, one
    claiming a floor the tree does not build, a record stating no version at all,
    an installer whose bytes are not the ones the record fingerprints, a
    `packaging/stage` that moved
    since the record was written, a machine with no checkout, where the stage hash
    and the tool fingerprints are skips, and a checkout that has lost
    `tools/tree_hash.sh`, where they are not: the tools directory the script sits
    in is what decides whether a checkout is there, so a lost helper buys no
    allowance. Three run the run's own waits rather than their text — the range
    dump, the host test and the state round trip, which are functions in
    `tools/host-step.sh` — and a fourth the cleanup a
    failed run ends through, which has to copy the logs of the checks that did
    not pass — the run's own auval, the Intel scan's and the Rosetta probe's, all
    written in the work directory the trap then deletes — out to `dist/logs`,
    leave a check that passed where it wrote, name each file it kept so a remote
    reader knows what to fetch, clear that directory when the run starts so an
    older failure's logs are never handed over as this one's, and leave a run
    that wrote no log with the manifest rather than an empty directory. The
    directory is `step()`'s: made at the first step and given an `in-flight`
    marker naming the step, when it began, its pid and the arguments, because a
    SIGKILL or a step timeout ends the shell before any trap runs, and that
    marker — in the directory a job uploads, not the work directory the trap
    owns — is the whole of what such a run says. Every stop that reaches the trap
    removes it, `failure.txt` naming the step itself, and a green run leaves
    neither. Each step in the job log also opens a `::group::` and prints a
    `::notice::` flight line naming the step, start, pid and deadline (epoch
    seconds in `VOXATL_PACKAGING_DEADLINE`, or 90 minutes from the script starting);
    the trap closes the group, and a failed run prints one `::error::` naming the
    step, status and sentence. The completed run's own account is
    `.github/workflows/post-mortem.yml`: it wakes on the clean-checkout, headless
    and installed-AU workflows, downloads only their small artifacts — the
    failure logs, records and diagnostics, never the image — and otherwise
    fetches the run log, then writes one summary naming the last step,
    elapsed time and stop class. Beside the logs — alone when the run kept none — it writes
    `failure.txt`: the step it died in, the sentence the run printed, the status
    the shell was leaving with — read by the exit trap before the restore, which
    answers 0 whoever it puts back; where no sentence was recorded the status
    decides the reason, 130 or 143 naming the signal that stopped the run and
    anything else a command that failed without a word, with the command and where
    the shell was when it ran: an ERR trap records the text the shell was about to
    run and the file it came from, adding the line where the shell's answer is
    that command's own and naming the function in the line's place where it is
    not — bash 3.2 answers a failure inside a function with the line the
    function's body began on, and a line a reader would follow to `host_check() {`
    is worse than none; the trap records nothing from a command substitution's
    subshell, so a failure whose status was read leaves no note to be mistaken
    for the stop — the commit the run
    started from and the arguments it was given, one line each, because a
    download of `dist/logs` has no job log beside it to say what it is a
    download of. Beside those logs go the
    two files the image's record is made of — the record itself, written at that
    moment with a value the run never reached named rather than left blank, and
    the tool list of every script it ran — because the trap deletes the work
    directory holding both, and the logs alone cannot say which sources and
    scripts produced them. What counts as the failing check's is decided by what
    the logs held when the step began: `step()`
    records a checksum of every log beside it, and one that still holds what it
    held belongs to a check that said something else — at the second's
    resolution the run can read, a fast failure and the check just before it are
    the same instant, which is how a passing dev-parity log rode into `dist/logs`
    beside the failure. Names alone fail the other way: a path an earlier build
    left would drop a log the failing check has just rewritten. That cleanup, its
    manifest and record writer, the step that records the checksums, the die whose
    sentence the manifest prints and the ERR trap that records the command are
    still extracted out of `build-dmg.sh` and driven with
    shims — a failure after dev parity keeps the host test's log and not parity's
    with their times made identical, a log an earlier build left at the failing
    check's own path is kept once it is rewritten, and the manifest names the step,
    the sentence, the status, the commit and the arguments, or says that a signal
    left no sentence; a shim that runs a bare `false` proves the line recorded for
    it, counted out of the shim itself, one that runs `false` inside a
    function proves the function is named where a line would send a reader to the
    body's first line, and one that leaves through an `exit` of its own after
    handling a failure proves that handled failure is not passed off as the stop
    that ended the run, and one that signals its own shell to SIGKILL proves the
    marker is what a run no trap reaches leaves — while the
    three host steps are called as the functions the run calls, so a reworded
    comment in the run is no longer a change to the test, and the one call site
    each keeps in `build-dmg.sh` is what the suite pins. A stub
    that hangs for twenty seconds under a one-second ceiling gives, for each wait,
    the sentence a stalled run prints, the stop, and the death of the process it
    started. A second stub
    spawns a grandchild and waits, and the poll is run on it directly: both pids
    are gone afterwards, because the ceiling stops the command's whole process
    group — one that stopped only the child left the host it opened running. The
    host test and the state round trip are also run against a stub that answers,
    which holds the command rather than its shape: the arguments it is called
    with, the `/tmp` log its output landed in and the line the run prints back
    from that log are compared, so a dropped `--state` or a log moved elsewhere
    fails here instead of in a release run whose host test certified nothing.
    The Intel 10.11 block is no longer pinned here: it is a step of its own,
    `tools/legacy-step.sh`, and `tools/legacy_step_test.sh` drives every path of
    it, ordering included. The verifier's
    `--release` mode has a case each way: an ad-hoc
    record it refuses, and a Developer ID image carrying its ticket it still
    accepts. `build-dmg.sh` does not pass it — a `--notarise` run has already
    refused an ad-hoc identity and stapled the ticket before it verifies, so the
    flag there could refuse nothing — and `release-check.yml` runs it only on a
    dispatch, after the record's ad-hoc signature line has been refused, since
    an unconditional step would refuse the automatic half's pairing; the suite
    drives that step against a stub verifier as well as the record steps against
    written records. The
    volume's root is held to exactly the entries `build-dmg.sh` stages there: both
    sides are sorted the same way and both directions of the comparison are read,
    so `comm -13` refuses what only the volume has — a `.DS_Store`, a forgotten
    `.command`, an old helper, and a `.Trashes` nothing created, since the image
    mounts read-only — and `comm -23` refuses a staged name the volume lacks,
    naming it as missing rather than passing a short root. The bundle rule only
    looks for bundles, and there are cases planting the stray files and the
    directory, and deleting `READ ME FIRST.txt` from the volume.
    It also runs `tools/waits_table_test.sh` and requires its two derived claims,
    so a supervised launch added to `build-dmg.sh` or `legacy-step.sh` without a
    waits-table row stops the job that builds the run, not only the wiring job.
    And it runs in two phases, `--phase images` and `--phase run`: the mounted
    cases are most of the wall clock, the script-only ones take seconds, and a
    workflow step asks for one at a time with its own minutes — 30 for the images,
    10 for the run cases — each printing the phase, the time it took and its budget
    of 1200s and 300s (1500s for both, each overridable by its own
    `VOXATL_GATES_*_BUDGET`, and all of them answered by `--budgets` from the one
    function the note prints): a budget it warns past rather than fails, since a
    runner slow at mounting is not a change that broke anything.
    `tools/gate_wiring_test.sh` holds both phases to a step, so half the suite
    cannot stop running while this bullet still says it does, and holds each
    budget under the minutes of every step that runs that phase — a budget outgrown
    by its step would be a kill before the note it exists to print. It asks the
    suite for the budgets and parses the steps rather than grepping the workflow
    text, so a phase named in a comment reaches nothing, and the number held
    against a step is the one the note would print. A step running
    a phase with no `timeout-minutes` anywhere, on the step or on its job, is a
    refusal rather than a skip: nothing bounds that phase, so the budget would be
    compared against nothing, and the refusal names the workflow and the job. A run that
    is killed outright — a `kill -9`, or a job cancelled mid-phase — leaves
    no trap to run: the volume it had mounted stays at a `voxatl-vtest.*` or
    `voxatl-verify.*` directory in `TMPDIR`, and the directory stays with it.
    The next start recovers both before it mounts anything, and it does not have
    to wait for them to age: a run writes its pid into its work directory, so a
    mount whose owner pid is gone is detached and its tree removed at once, a
    live owner's is left alone, and only a tree carrying no owner file — an older
    run, or one from before this rule — falls back to an age guard of half an
    hour. Beside the pid sits a watcher, started with the work directory: once
    that pid is gone it names the case the run had reached, on the log and in a
    `killed-at` file the next start prints before it removes the tree, and a run
    that reaches its summary stops it first, so a finished log never carries the
    line. `supervised-death` drives both halves: a watcher whose run is taken
    away speaks, and one stopped at the end of a run says nothing.
    The case that holds it makes an aged mountpoint of each name, a fresh
    one, a fresh one whose tree is gone, one whose owner is dead, one whose owner
    is this very shell, and one that is not this tree's, and runs the sweep
    against a stub `hdiutil`. Three further cases read the packaging run's
    script rather than run it: that it asks `dist/plugins` the payload rule,
    that it still calls `discard_image`, and — running the plist step itself in
    a throwaway tree — that a plist naming another version stops the run, and
    that the Intel pair's two plists are held to it when `dist/legacy` is
    there. A passing case also
    requires the verifier's summary to name the image it read, since
    `clean-package.yml` now reads that line to decide a packaging run passed:
    without the name, a verdict about another file would look the same.
    That proves the reasoning, not Apple's tools: no certificate is used and no
    image is notarised, so a pass here says the reasoning holds, and the
    packaging run's own verify step is still what puts Apple's tools to a real
    image. Both this job and the clean-checkout job run it after their own build,
    so a gate that stopped refusing fails there too. The verifier holds its skips
    to the same accounting the packaging run uses for its AU checks: the names are
    compared, not the count, so no skip is explained when it runs from the
    checkout, and a copy with no checkout may explain the stage hash and the tool
    fingerprints — the two gates that read the tree — and nothing else. A gate that
    quietly stopped being asked fails the run, and so does one skip standing in
    for another while the total stays the same;
  - runs the image's own installer against it: `clean_install_test.sh` mounts
    `dist/VoxAtl.dmg`, runs the `Install Plug-Ins.command` it carries against the
    `Plug-Ins` folder beside it, and requires what lands to be the image's bundles
    byte for byte, signed, unquarantined and loaded by `host_test`, then removes
    them and requires the VST3 to stop loading. This is the one part of the image
    the packaging run never runs — it installs the bundles it has just built — so
    the only installer in play here is the image's own copy. The AU half is
    recorded as skipped, for the same reason the ranges come from the VST3, and
    the step does not take the run's exit code as the whole claim: a run whose
    VST3 checks vanished also ends with two skips and nothing failing. So it
    matches the summary line whole — its check count, its zero failures and its
    two skips — and requires the line naming the VST3 the host opened. The script
    also fails a third skip: a skip counts without replacing the check it stands
    in for, so one more would leave the summary reading exactly the same. A
    shorter run prints a summary of the same shape, and none of these checks lets
    a green job read as one that opened the Audio Unit;
  - uploads `dist/VoxAtl.dmg`, `CHECKS.txt` and
    `/tmp/voxatl-headless-packaging.log` on every outcome, and, when the job
    failed, a second artifact holding the state snapshots, the restore script and
    the clean-install log — the installer's own report, kept as a file because a
    failed step's scrollback is gone once the job ends. That upload is
    `always()`, not `success()`: a run that fails at a gate wrote no image, and
    the log is exactly what explains that. Nothing stale can be
    shipped in its place, because the run starts with no image on disk.

  It asks for the `headless` label, so a machine has to be given that label
  deliberately. Its preflight fails on a hosted runner, because such a runner
  auto-logs a user in, has a window server, and so the script refuses it with
  exit 2 rather than passing on a forced line — that refusal is the check doing
  its job, and the fix is a machine with no console login, not a flag.

  What a green run needs is the paragraph above: a machine with no console login,
  which is what the `headless` label promises. The job then ends at exit 0 with an
  image, the header check reads it back, the record is held to naming the ranges
  it read, and the image and the log arrive as one artifact.
- **This Mac cannot demonstrate it.** `pawn` is logged in at the console
  (`stat -f '%Su' /dev/console` names a user, and `gui/502` is a live login), and
  such a session hands CoreGraphics a dictionary to every process that user
  starts, ssh included. Reached over ssh the editor still printed `gui:   a
  window server is reachable, JUCE's GUI layer is up` with `1 display(s)`, and
  the script refuses to start here (exit 2) rather than pretend otherwise. Both
  shapes were run over ssh to confirm this rather than assume it: the ordinary
  packaging run died at `auval` (`FATAL ERROR: didn't find the component`, with
  `auval -a` listing zero `VxAt` components), and the `--no-install` run the
  proof itself made died at the ranges step (`no plugin type in …`) — that was the
  gate asking the registrar, which is why it now reads the VST3 there. What is not
  exercised here is the other end of the proof — a run that gets past the console
  gate and writes the image; that needs a machine with no console login. ssh reaches the machine,
  it does not remove the Aqua session already on it.

What the host sees, precisely: neither AUv2 nor VST3 carries a *string* parameter
ID — both formats number their parameters — so a DAW lists our names next to
numbers it does not let us choose. Our string IDs (`bands.2.thr`, `xf.1`, …) stay
the plug-in's internal identity: they are the keys of the preset JSON, the
APVTS state and the editor. The AU derives its numbers by hashing those string
IDs, so they are stable across builds.

The host's program API is filled from `Source/FactoryPresets.h`: eight programs
— `Default`, `Lead Vocal`, `Backing Vocal`, `Spoken Word`, `Podcast Warm`,
`Bright Air`, `Tight Radio`, `Smooth Take`. `getNumPrograms()` reports eight,
`getProgramName()` names them in that order, and `setCurrentProgram(i)` is a
complete state change: it resets every parameter to its default and then applies
that program's own values, so the sound does not depend on what was loaded
before it. An out-of-range index is ignored rather than clamped: `setCurrentProgram(99)`
loads nothing and leaves the plug-in on the program it had, rather than handing
the host a different program under the number it asked for. Through VST3 the host
drives the wrapper's own `Program` parameter, which the wrapper bounds by the
list it published, so only the AU passes a raw index through — `host_test`
checks that path on the AU.
`changeProgramName()` is a no-op: the table is the source of truth, and a rename
would not survive the next build. This is the list Logic's preset menu and the
VST3 program list read; `auval` prints it (`ID: 0 Name: Default` … `ID: 7 Name:
Smooth Take`), and `host_test` checks the count, the names and their order, that
each program moves at least one parameter away from `Default`, that loading one
twice gives the same values, and that a second instance lists the same programs.

Both hosts are installed here — Logic Pro X 11.0.1 (build 6029) and GarageBand
10.4.11 (build 5961) in `/Applications`, versions read from each app's
`Info.plist`. Each host's Audio Unit scan lists the plug-in
(`au_componentDesc = aufx/Vx01/VxAt`, `au_name = VoxAtl: VoxAtl`, reported under
`com.apple.logic10` and `com.apple.garageband10`). That is a listing, not an
instance: GarageBand's open project (`KUTESTER1.band`) contains no `VoxAtl` at
all, and on 2026-11-17 Logic held a blank `Untitled 1` with one `Audio 1` track
and no plug-in on it either.

The pass attempted on 2026-11-17 got no further than that. The screen was
unlocked and both hosts were running (Logic pid 93179, GarageBand pid 97416), but
this process still cannot see either one: a TextEdit window reported
`onscreen=yes` at 141,62 is missing from every frame it captures too, so this is
not a Logic problem, and `tccd` attributes each `screencapture` request to
`com.freebuff.desktop` (pid 11782, the same process as the first attempt, so a
Screen Recording grant made while it was running has not taken effect).

Driving the host by label failed the same way. Logic 11.0.1 has no Plug-in
Manager menu item, so the click was aimed through System Events at the path
Apple documents (Logic Pro > Settings > Plug-in Manager, behind Enable Complete
Features); System Events read the menu bar and the Track menu's items, but
reports zero windows for either host, and the AX driver in `dist/hostpass/` is
unsigned, so `tccd` refuses it as `<ID of InvalidCode>` and no element could be
read or pressed. Nothing was inserted, no editor was opened, no parameter name
or latency figure was read from either host, and no project was saved or
reopened; both hosts were left as they were found. The record sheet in
`native/AU-manual-checklist.md` is blank on purpose: the 2026-11-17 pass was
blocked before the AU was inserted by the missing Screen Recording permission, so
it is an unrun pass, not a passed one.

The scan log and `auval` report below carry the rest: the 15:10 scan predates
today's 18:55 install, so it does not speak for the binary now on disk.

Read without a screen, the 2026-11-18 record says what the host did and nothing
more. Logic's newest scan log (`AUScan18-11-2026_09-46-45.plist`, rewritten
after that morning's 04:39 install) says at 09:46:47 `VoxAtl no need to start
validator because of status success` — a cached success, so that launch skipped
the validator rather than passing it afresh. GarageBand reads the same shared
cache, `~/Library/Caches/AudioUnitCache/com.apple.audiounits.cache`, which carries a
`VoxAtl` entry under `VxAt`/`Vx01` and, like every `AUScan` log, no instance
count. Neither file can show the plug-in on a track; that would take a project
file. What the AU publishes is separate and does answer: `auval -v aufx Vx01
VxAt` on the installed copy ends `AU VALIDATION SUCCEEDED.` with 80 published
parameters and its latency property passing, and `host_test` reads 2049 samples
(42.7 ms) at 48 kHz. This is scan/cache and API evidence, not a GUI observation:
it says the host accepted and can instantiate the component, not that its window
was seen or its output heard.

### The passes that were attempted, 2026-11-16

The build staged at 12:34 was installed with `tools/install-plugins.sh` and Logic
Pro X was launched at 12:43 to do the insert-and-play pass. It never drew a
window: this Mac's screen was locked (`CGSSessionScreenIsLocked = Yes`), Logic
logged AppKit errors every few seconds, and it never answered its quit event — it
had to be stopped with `SIGTERM`. No track, no insert, no editor, no save.
GarageBand was not launched for that attempt; the same locked session would have
met it.

A second attempt at 14:53, unlocked, got as far as the host and no further:
Logic Pro X launched and its Audio Unit scan again listed `aufx/Vx01/VxAt`.

A third attempt at 16:25, also unlocked, settled the rest that this section can
claim. Both hosts launch and stay up (GarageBand was launched for the first time
in these attempts). Nothing shows a VoxAtl in GarageBand: its process has no copy
of the component mapped and its window tree is not exposed, so it cannot be said
to be running one. For Logic the machine shows less than "an instance on a track
with its editor open", and what it does show is worth stating exactly. The Audio
Unit binary is mapped in Logic's process — `lsof` lists
`/Users/pawn/Library/Audio/Plug-Ins/Components/VoxAtl.component/Contents/MacOS/VoxAtl`
— so the component is loaded there. The project it has open is
`~/Music/Logic/Untitled 1.logicx`, and that file does not carry an insert: its
`MetaData.plist` says `NumberOfTracks => 0`, and its `ProjectData` (written
17:40:45) contains no `aufx`/`VxAt` identifier anywhere. Anything loaded in
memory is therefore unsaved, and no track holding it can be shown from the file.
The window server lists twelve windows for Logic and none at the editor's size,
and the accessibility tree exposes its menu bars but no window elements at all
(each `AXWindows` entry is the application element itself, with no children), so
no editor window can be named or observed today. The plug-in's own
`editor.log` records an editor alive from 12:11:42 to 17:38:42 at 1143x766,
ending two minutes before that 17:40:45 save, but the log does not record which
process hosted it, so it does not attribute the window to Logic. The plug-in was
not inserted into either project by this tree: both
were already open on work that is not this tree's, and this process cannot see the
screen — `screencapture` still comes back as bare wallpaper because Screen
Recording is not granted to it, so the accessibility layer answers and the pixels
do not. Choosing an insert slot would have been pressing unlabelled controls
blind. What that costs is the interactive column exactly: no latency reading as a
host prints it, no preset recall observed across a project reopen, no picture of
the editor in a host window. `native/AU-manual-checklist.md` is still the pass
that closes them, and it needs either Screen Recording for this process or a
person at the machine.

What the launch did settle is the scan side. Logic's audio-unit scan of the
installed bundle wrote `AUScan16-11-2026_12-43-27.plist` into
`~/Library/Caches/AudioUnitCache/Logs` and recorded, at 12:43:29:

    VoxAtl no need to start validator because of status success

The 15:10 scan from the second attempt recorded the same line — `VoxAtl no need
to start validator because of status success` — so every launch since has taken
VoxAtl as valid without re-running the validator against the installed binary.

Logic lists VoxAtl as valid — but from its own cache, without re-running the
validator on the freshly installed binary, so that line is weaker evidence than
`auval` and does not prove that this binary is the one Logic would host.

`auval -v aufx Vx01 VxAt` against that same installed build passes every section:
open times 53.3 ms cold and 7.9 ms warm, component version 1.0.0, mono and stereo
(1-1, 2-2), render tests at 22050, 44100, 48000, 96000 and 192000 Hz, the
recommended properties Latency, Tail Time and Bypass Effect all verified, and a
custom UI section reporting `Cocoa Views Available: 1`
(`JUCE_AUCocoaViewClass_1ff1a17967e6c64e`) — a host can ask for the editor, which
says nothing about what it draws once opened.

It publishes 80 parameters, each printed by name and ID: Key, Mix, Comp On, Solo,
Crossover 1–5, Scale, Limiter, Oversample, Latency, Input, Output, Bypass, B1–B6
On / Freq / Gain / Q / Ratio / Attack / Release / Thresh / Makeup, De-ess On /
Freq / Thresh / Range, Pitch On, Strength, Formant, Keep Formants, Retune, Listen.
One warning came with them, and it was real: `B1 Freq` "did not retain default
value when set". The AU wrapper maps the host's normalised value through the
range's skewed float `pow()`/`exp()` pair, which does not always invert — 55 Hz
came back 54.999985 after a set, so anything that wrote the parameter left the
default it advertises. `roundTripStable()` in `PluginProcessor.cpp` now declares
each continuous default on a value that pair maps to itself, moving 55 Hz by
1.5e-5 Hz (still `55.00 Hz`); the default then returns bit for bit.
`auval -v aufx Vx01 VxAt` on the installed build reports no warnings at all.

Latency as a host reads it: `host_test` gets 2049 samples from
`getLatencySamples()` — 42.7 ms at 48 kHz, 46.5 ms at 44.1 kHz — and its bypass
check confirms the bypassed signal arrives delayed by exactly that many samples
(101 checks, 0 failures, AU and VST3). The `Latency` parameter is `normal`; what
Logic itself prints for latency is unobserved.

What the editor draws was checked without a host at all:
`native/build/editor_snapshot` renders it offscreen, reports 0 layout problems at
1145x767, and its labels match the 80 published names — KEY, RETUNE, STRENGTH,
FORMANT, KEEP, SCALE, LATENCY, DE-ESSER FREQ/THRESH/RANGE, ENGINE MIX/IN/OUT,
DYNAMIC EQ MB/SOLO/FREQ/GAIN/Q/THRESH/RATIO/ATTACK/RELEASE/MAKEUP, PITCH ROLL.
So the names are right and the drawing is right; only a host window would prove the
editor opens *in a host*.

The LATENCY menu used to disagree with the header: it read `NORMAL (21.3 ms)`
while the host was told 2049 samples, because the label counted the shifter's
grain alone and left out the formant stage's 1024 frames — 1025 samples is the
chain with KEEP off, so the reported latency was right and the label was wrong.
Both now come from `VoiceChain::targetLatency`, the same call that sets the
latency handed to the host: at 48 kHz with KEEP on the menu reads
`NORMAL (42.7 ms)`, with KEEP off `NORMAL (21.4 ms)`, and it is rewritten when
the sample rate or KEEP moves. `editor_snapshot` reads the menu back and fails
if any mode's figure differs from `targetLatency` for that mode.

`native/AU-manual-checklist.md` is the manual pass that closes the rest: the
install steps that put this tree's build in `~/Library/Audio/Plug-Ins/Components`
(including the ad-hoc signature a host needs before it will list an unsigned
bundle), the insert path in each host, what every step should show, and a sheet
for recording the result. Run it with Screen Recording granted to the process
doing it: the session here is unlocked now, and every capture still comes back as
bare wallpaper without that permission, which is the only thing keeping the
interactive column short.

## Preset bridge details

Array-valued panel settings map onto dotted indices: `bands[2].thr` becomes
`bands.2.thr`, `bands[5].freq` becomes `bands.5.freq`, `xf[4]` becomes `xf.4`.
Two values need translating, and both directions are covered: `oversample` is
stored as 1/2/4 in the panel and as a choice index in the host, and
`latencyMode` stores the panel's value `high` (its label there is SMOOTH) rather
than the label.

The JSON is versioned: `formatVersion` is 2, and a file without the field is
version 1 — the shape the panel writes. The loader upgrades a document before it
applies anything (`migratePreset`): the keys the panel derives (`mask`) and keeps
for its own monitoring (`cue`, `cueOn`, `monitor`) are dropped, the current
version is stamped, and no value is reinterpreted, because a migration that
guessed at what a number meant is where a preset would change sound between
builds without anyone noticing. A document from a newer build is refused before
migration rather than read with v2's rules, and a version that is not a number is
a broken file rather than a newer one. `preset_test` pins the migration: the
upgraded document declares version 2, drops those keys, keeps the values it was
written with, migrates to itself on a second pass, and hands the same parameter
values to the plug-in whether the file arrives as v1 or already upgraded.

## Browser parity: the headless render test

`native/Tests/render_compare.sh` renders the browser chain headlessly and diffs
the plug-in's chain against it sample for sample. The worklet is a plain script
with no imports, so JavaScriptCore's `jsc` shell runs it with three shims
(`sampleRate`, `AudioWorkletProcessor`, `registerProcessor`) in place of the
worklet globals — no browser and no Node needed:

    python3 -m cmake --build build --target render_compare
    native/Tests/render_compare.sh /tmp/vx-render             # profiles and programs
    native/Tests/render_compare.sh /tmp/vx-render --presets  # programs only
    native/Tests/render_compare.sh /tmp/vx-render --profiles # profiles only

`tools/render-web-chain.js` generates a 2 s recording (220 Hz with vibrato,
three harmonics, a noise floor and fades) and writes it out next to the worklet's
render; the C++ test reads that same file, so both chains see identical samples
rather than two attempts at the same waveform. It then processes the recording
through `VoiceChain` in the worklet's 128-frame render quantum and compares every
sample. A case that agrees prints one line with its largest difference; one that
does not adds the level of both sides, the best alignment and the first mismatched
samples, so a drift can be read without a second run.

The suite has two halves. Eight diagnostic profiles at 48 kHz separate the
stages, so a mismatch points at one of them rather than at "the chain": `bypass`
(dry path), `bare` (trims and limiter), `nomb` (de-esser only), `nopitch`,
`nostrength` (shifter at unity), `nobands`, `noformant` and `default`. The
factory-program matrix is the configuration set the golden audio half
fingerprints: every program in `FactoryPresets.h`, at 44.1, 48 and 96 kHz,
through all three oversampling factors, 0.4 s per case. The programs reach the
browser side as JSON that `render_compare --write-cases` writes from
`FactoryPresets.h` in the worklet's parameter shape, so the web render of a
program is that program rather than a second transcription of it. The same call
prints the matrix one case per line, so the runner iterates the configurations in
`FactoryPresetParams.h` instead of keeping its own copy of the rates and factors.
A profile name neither side knows is an error, not a fallback to the defaults: a
case that quietly compared the panel with itself would pass without testing
anything.

All eighty cases pass: `bypass` is bit-identical, the stage profiles land within
1.5e-7, `noformant` and `default` within 8.5e-5, and the worst factory-program
case (Podcast Warm at 96 kHz) is **1.93e-4** — float32 rounding in the chain's
filters and shifter, not different maths.

Written against the port as it stood, the test found six real differences, all
fixed:

- `multiband` was prepared at the base rate while the worklet configures it with
  `sr * os`. Every crossover sat at half its intended frequency and every
  attack/release ran twice as fast, so the plug-in applied 5.19 dB less gain
  reduction than the browser (RMS 0.0817 vs 0.0449).
- `Multiband::prepare` never passed the rate to the floating bands, so their
  band-pass and envelope stayed tuned for 48 kHz while running at 96 kHz: another
  3.17 dB.
- `PitchShifter::read` truncated the delay to an integer before wrapping, while
  taking the fraction from the un-truncated delay — it read one sample late with
  the interpolation weights exchanged, which put the shifted path up to 2.5e-2
  away from the browser's.
- With that fixed, the remaining 1.5e-4 was the shifter doing in `float` what
  the worklet does in `double`; matching the precision took it to 8.5e-5.
- The first configuration after `prepare()` glided instead of starting: the
  shifter slid from the default grain and the gain trims from 0 dB, while the
  worklet snaps at construction. A program with the high latency mode (Smooth
  Take) was 431 samples late for its first second. Both now snap until the chain
  has rendered a sample; a live change still glides.
- `LR4` crossovers summed in `float`. At the 384 kHz an oversampled 96 kHz host
  reaches, their 80 Hz band edges sit close enough to 1 that float rounding left
  the six bands 3.8e-3 short of the input, so the crossover split now runs in
  `double` as the worklet does; the envelope follower keeps its coefficients and
  state in `double` for the same reason. The rest of the chain's filters stay in
  `float`: doing them all in double cost up to 40 % of the real-time headroom at
  192 kHz.

Two things the test surfaced that are not plug-in bugs: `>> float` stops at the
first float32 subnormal, which silently truncated a reference file (the comparator
parses as `double`), and with `formantOn:false` the browser chain decays to ~1e-43
after about 10 ms — the web panel's own formant-off path is producing silence,
which the profile now pins to a number.

## Editor

`PluginEditor` builds its controls from the same parameter table: pitch, de-esser,
compressor/master and one band face at a time, plus LOAD PRESET /
SAVE PRESET, RESET, a gain-reduction bar per band, the pitch readout and the
LUFS-S figure. The EQ head carries the panel's six band chips (`LOW` … `AIR`) and
its strip is the panel's `.eq-face`: STATE, FREQ, GAIN, Q, THRESH, RATIO, ATTACK,
RELEASE, MAKEUP and GAIN REDUCTION as cells, with the curve reading the selected
band out at its node. Knobs are thin gold arcs in the panel's palette.

The colours are the web panel's, taken from the custom properties at the top of
`styles/app.css` rather than eyeballed: ink is its cool `#cfe3ef` (not the warm
cream used before), captions are `--ink-dim` `#5c7f97`, the yellow, teal, orange
and blue are `--yellow`, `--teal`, `--orange` and `--blue`. The background is
`<body>`'s three-stop gradient, `#061925` → `#03101a` → `#02090f`, with its two
radial glows painted over it (`paintChassis`). Every plate is one `.panel`
(`paintPlate`): a 12px radius with a soft drop shadow, `#061a28` under a top-light
gradient that fades out by a third of its height, a 1px `#12415c` border, a lit
top edge and a shadow gathering along the bottom. The header is the panel's
`.topbar`, a plate carrying the readouts with the gold hairline under them;
switches are `.btn` chips that turn into the gold "live" pill when on, and text
buttons use the `.btn` gradient (`#0e3147` → `#071c29`, `#1a4a65` hairline).
Colour only: every position in the editor comes from the same layout constants as
before, so the panel and the web page still line up control for control.

The header is the mouth set as an app-icon mark: a 52x52 rounded tile filled
with the logo gold, the mouth knocked out of it dark (32px tall, the tile's
radius 13), with `VOXATL` smaller beside it at 24px in Permanent Marker and
the strapline inline to its right in the same face at 12px. The header keeps one dim
state line — key, scale, formant, latency, oversampling — right-aligned against
the meter's edge, so the band reads mark, wordmark, state, meter. The tile
carries the mark's one gold glow, as the CSS does, and no offset shadow.

Pitch (with its cents), loudness and the de-esser's gain reduction sit in the
rail's `STATE` plate below the preset buttons, in the same plate language as the
section panels. That rail space was empty, and the two readout rows it carries
were what made the header dense; the timer writes `pitchText`, `lufsText` and
`deessText` and the plate paints them, so nothing new to lay out.

`VOXATL_HEADER` switches the header for comparison: `lockup-a` draws the mark as
an outlined dark tile with a gold rim, and `wordmark` the previous header, where
the mouth drew the `O` inside a 30px wordmark with the readouts beneath it. The
app-icon lockup is the default.

The rack's static half — chassis, plates, their drop shadows, the wordmark and
the section heads — is painted once into an image at the display's pixel
density and blitted; only the readouts (status pill, the three header badges,
the note plate, the de-esser's bite and GR, the roll's meta line and the footer
meters) are repainted on the 30 Hz timer, together with the three live displays.
Painting every plate live cost about 88 ms a frame on this Mac and the timer ran
three times faster than the UI could paint, which is what made sliders drag
behind the pointer; a full repaint now measures about 27-32 ms and a timer tick
about 7 ms. `editor_snapshot` prints both numbers and fails if a tick outgrows
the 33.3 ms it has.

The header's latency badge shows what the host is compensating for
(`getLatencySamples()`), not the chain's own smoothed figure, which is only
published once audio has run through it — an editor opened on a stopped
transport used to read `0.0 ms`.

The PITCH ROLL keeps the panel's keyboard under the lanes: keys left to right
as a real piano, the full 88 keys A0–C8 rather than the take's range stretched
across the width, gold for the notes in the chosen key and blue for the rest.
The accidentals are near-black with that colour on their rim, the naturals have
a lit back edge and front lip, and larger C labels sit on the ruler and keys, so
a narrow take keeps piano-sized keys and the notes stay readable.

The editor resizes: the whole rack is laid out on one 1240x831 grid and drawn
through a single scale, so dragging the grip in the bottom-right corner (or a
host resizing the window) gives the panel at another size rather than a reflow.
The rack opens at the grid's 1240 px, or the largest that fits this screen,
whichever is smaller: `widestOnScreen()` takes 94% of the display's usable area
and converts the height bound through the aspect ratio. A host opens the plug-in
window at the editor's size, and a rack taller than the screen used to open with
its top above the menu bar, where the window cannot be grabbed or moved — on a
1280x800 display the rack now opens at 1143x766 instead of 1240x831. The `1x`
chip is that same fitted size, and zooming stops at it, so the buttons cannot
put the window somewhere it cannot be dragged back from. `editor_snapshot` prints the opening size and checks every plate still lands inside the editor
through the scale transform at it. It also runs the layout audit on the 1240x831
design grid, the 620x415 scaled minimum, every distinct size the zoom chips
reach and the off-aspect 1500x1500 host size, mapping child and plate bounds
through the scale transform so an overlap or a control crossing a painted plate
edge is caught at the size where it appears. The same stand-in is read from
`VOXATL_STANDIN_SCREEN=WxH` inside the editor itself, so the process that loads
the built AU for the live capture can pin its opening too; the capture uses a
screen that fits the whole rack and opens on the 1240x831 grid the checked-in
shots are rendered at. `VOXATL_EDITOR_RESIZE=WxH` is the live capture's matching
hook for the resized shot: after the opening view is captured, the editor's timer
takes that exact size and resizes its own host window, which works for both the
AU and VST3 wrappers where a host-driven resize does not. `editor_snapshot`
exercises the hook offscreen on its timer turn: valid sizes move the editor, and
empty, malformed, trailing-character or non-positive values leave it where it was.
`VOXATL_EDITOR_ZOOM_TARGET=<file>` is the live capture's matching hook for the
zoom chip: on each layout the editor writes the visible `zoomOut` centre and area
in its own coordinates, so the capture reads the control's position from the
editor instead of private JUCE internals. `editor_snapshot` exercises that report
offscreen at the 620x415 scale.

The shape is locked to that grid's aspect ratio — the plates, the fader columns
and the analyser keep their proportions — and the limits are half size
(620x415) to double (2480x1662). The corner grip itself stays in editor
coordinates, so it never scales with the rack. Two chips at the right end of
the top bar, `-` and `+`, are the fallback for a host window that hides the
grip: each steps the rack by a quarter of its width on the same path, clamped
to those limits, and `1x` beside them goes straight back to the grid's own
1240 px. `editor_snapshot` clicks them and checks the rack grows to 1550 px,
returns to 1240, reaches 1938 px and comes back to 1240 from the `1x` chip.

Every size the editor is given is logged, one line per change, to
`~/Library/Application Support/VoxAtl/editor.log` beside the settings file:

    1.0.0  2026-11-15 14:47:14  editor 1143x766  window 1143x762 at 148,63  fits 1143px  tick 42
    1.0.0  2026-11-15 14:47:34  alive 20s  tick 600  editor 1143x766
    1.0.0  2026-11-15 14:47:56  closed after 42s  tick 1260  editor 1143x766

Every line leads with the build version, so a log written by an older plug-in is
obvious at a glance rather than read as a report on this one. The version is in
the window itself too, at the end of the wordmark's microcopy
(`PITCH · DE-ESS · DYNAMIC EQ · v1.0.0`), so a host still serving an older copy
says which build it is running without a log being opened; it is compiled from
the same `VOXATL_VERSION` the report prints. `editor_snapshot` holds the header to
it: the audit runs on a build machine with no display and no pasteboard as well
as on a desktop — nothing it checks is fitted to a screen, and the report's text
is checked where it is built rather than by reading a clipboard back, so only the
handoff to the pasteboard is skipped (and said out loud in the log; the run starts
with a `session:` line saying which kind of session it was). With no display at all it
stands a 1440x815 laptop screen in, prints it, and holds the opening to it — the
window has to sit inside 95% of that screen and above the rack's 620x415 — so the
fitting is still checked on a build machine instead of being skipped. On a desk the
same path is reachable with `VOXATL_STANDIN_SCREEN=1440x815`. JUCE's GUI layer is
started only where CoreGraphics says a window server is reachable — the audit puts
no window on a screen, so on a build machine it starts without one, and its first
line (`gui:`) says which way it went. `VOXATL_NO_GUI_INIT=1` forces the same start
on a desk, which is how it is checked. The header check
holds the header to it: the microcopy is one value the header draws and the test reads, so a build
whose version drops out of the window fails, and the string is measured in the
header's own font against the 220 px box it has (130 px today), and then against
the pixels: the audit reads the row it drew and measures the ink, which has to run
the same length (129 px of ink today, held to ±8 px), start at the left edge of its
box (0 px in today, held to 6) and be a 7 px line's height. It is checked against
the caption above it rather than against a remembered y: VOCAL SUITE's ink and the
microcopy's have to read as two separate bands with a 10 px gap (6–14), with the
microcopy's first ink 3 px into its own box (1–5), so vertical drift fails the same
way horizontal drift does. Its ink is held to a colour as well: every inked pixel's
step off its own row of plate is fitted against the step the palette's ink asks for
— #6d92a6 at 0xaa, spelled out in the test rather than read back from the editor, so
a drifted colour cannot pass by being compared with itself — and the audit prints how much
of that colour the rasteriser put down and how far the ink leans off the tone, since
the length of the step is only the glyph coverage while its direction is the colour.
Ink below 30% of the strength fails as too faint to read, ink past 110% fails as
more than its own alpha, and ink more than 6% off the tint fails as the wrong colour.
The VOCAL SUITE caption above it is held to its own palette tone the same way, through
`headerSuiteColour()`: #f0cf6b at 0xff, 217 ink px at 68% of that colour's strength and
0.1% off its tint today. Its strip starts at its box's own left edge, so the wordmark's
gold — which overhangs its run by about a pixel — is not read as the caption's ink. The
two lines therefore cannot be swapped for each other's colour, or for a neighbouring
palette gold: #ffd23d reads 15% off, and the muted blue 38%. The three badges in the
top bar — SR, oversampling, latency — are held the same way through
`headerChipColour()` and `headerChipBox()`: 113, 69 and 90 ink px today, at 55%, 51%
and 50% of #8fb0c4's strength and within 0.1% of its tint. Each is measured inside the
chip's own border, which is stroked in a bluer grey, so a frame cannot pass for text,
and a badge whose text is not drawn at all fails on its ink count instead. That frame
is held to its own tone as well, through `headerChipBorderColour()`: #1a4a65 at 0x66,
read on all four sides — each edge's line against the fill three pixels inside it,
with the strips inset past the rounded corners so what is measured against is the
chip and not the plate behind it. A 1 px stroke centred on the box edge covers two
lines at half each, so a correct border reads 48-52% of the stroke the palette puts
down across its four sides (held to 35-70%, which a different alpha moves), and its
tint to within 10% (2-3% today, 8-bit quantisation on a one-pixel line). Each side
is read on its own, so one edge recoloured fails alone: a gold top reads 256% at
77% off the tone with the other three sides still at 48%, and a gold left edge the
same the other way round. The four rounded corners are read too, and they need a
different reference: three pixels inside a corner is still the corner, so each
sample is compared with the chip's own fill taken 2.5 px in along the arc's
radius, at the same angle. Because a 1 px stroke on an arc lands between pixels,
the reading takes the most-stroked of the four pixels the arc point falls between
rather than one rounded guess — a single guess reads the fill and finds nothing,
and a guess rounded outward reads the plate and inverts. Corners read 67-75% of
the stroke against the sides' 48-52% (an arc crosses its pixel more fully than a
straight edge splits two rows), held to 50-90% and 12% tint, so a corner drawn
only at the corners fails all four while the four sides stay at 48-52%: gold on
the arcs alone reads 261-266% at 75-76% off the tone. The cover floor is proven
the other way as well: the same arcs drawn at a tenth of the hairline's alpha read
10-15% of the stroke and fail as faded, while the straight runs beside them stay
at 48-52% — so it is the strength of the corner stroke being measured, not whether
anything was drawn there (a couple of those corners fall far enough under the
sample floor to be reported absent instead, which the next paragraph covers). The ceiling is proven the same way: the arcs at
twice the hairline's alpha read 191-192% and fail as *heavier than its alpha* on
all four corners of all three badges, with the straight runs still at 48-52% and
the tint still inside its 12% (3%) — a cover reading in both directions, over the
floor and over the ceiling, with the other two checks silent. The presence floor
under both of those is exercised too: with the four corner arcs never stroked, all
twelve corners read *not drawn: 0 sample(s) carry the stroke*, and at 1% alpha
they read the same. A corner sample only counts when its colour step leans along
the palette's tone — the cosine test is scale-invariant, so anti-aliasing (which
only shortens the palette's own step) always passes while a neighbouring piece of
chrome drawn in another hue does not. That gate is what makes the top-left corners
reachable: without it the chip's boundary against the plate kept six or more
samples alive there however invisible the arc was, and they could only ever fail
as *faded*. A faint arc that is really drawn still lands in that branch — at a
tenth of the hairline's alpha the corners read 10-15% and fail as faded — so the
three branches stay distinct: absent, faint and heavy. The sides stay at 48-52%
throughout. Inked in the
plate's gold the frame reads 81% off its tint; at 0x20 alpha it reads 18% of the
stroke; at 0x00 it reads 4% — each of those fails the audit.
So a header that draws
the label and loses the build, or draws the whole lot somewhere else, fails on the
window it produced rather than on a crop somebody forgot to look at. `window` is the
bounds the host handed the editor's peer, `fits` is the widest
rack this screen can show, and `tick` is how many times the editor's timer has
run. A heartbeat line follows every ten seconds for as long as the editor is
alive, so a window that looks frozen shows its size line and then nothing, while
a live editor keeps counting — that is the difference between a host window that
never got a message loop and one that is painting but will not move. The closing line says how long the editor
lived and how many ticks it got, so a session where the timer never ran is
unmistakable. When a host opens the plug-in window somewhere
unusable, that line says exactly what happened — the log is the report, not a
guess. It trims itself at 64 KB to the last 200 entries, writes at most one size line
per timer tick, and skips a size it has already written. The footer's `LOG` chip puts a
report on the clipboard and says `COPIED` for a moment, so it needs no Terminal.
The report starts with the build (`VoxAtl 1.0.0  AU Vx01 VxAt  <OS>`), the build
that wrote the history (`log 1.0.0  matches this build`, or `log 0.9.4  STALE:
not from this build` when the lines below came from another version — an empty
log says `log empty`), the screen the window is on (usable and
total size, and the display's scale factor) and the window's size and position in
screen coordinates — then a `--- last N log line(s) ---` header and the eight most
recent entries — it writes a `copied N line(s) to the clipboard` line
too. `editor_snapshot` checks the current size is in it, that its tick count is
above zero, that the clipboard gets the lines when the chip is clicked, and that
the closing line appears when the editor is destroyed.

The EQ curve binds its parameter pointers once, when the editor is built: asking
the state for `bands.3.freq` by name on every resample point meant building four
`juce::String`s per band, some thousands of allocations a frame. With the
pointers held, the curve's repaint went from 4.4-4.8 ms to 2.8-2.9 ms.

Its frame, dB rows and frequency labels never change between frames, so they are
painted once into an image at the display's pixel density and blitted; only the
spectrum, the curve, the crossover ticks and the nodes are redrawn. That took the curve's paint from 2.8-2.9 ms to 1.8-2.1 ms of a frame.

The window takes the mouse. The six split bands are six nodes you grab: across for
frequency, up and down for gain, with the five crossover ticks along the bottom
dragging the splits, each held inside its neighbours' 1.35x gap so a split cannot
invert the band it defines.
Grabbing one selects it, so the face below follows the hand instead of having to be
picked first; the wheel moves that node's Q, and a double-click on a band isolates
its range. The drags are `EqCurve::dragHandle` and `EqCurve::dragCrossover`, which
the mouse handlers and the audit both call — what the audit exercises is the path a
hand takes. `editor_snapshot` aims at the six points and requires ink at each, drags
band 2 onto band 3's frequency (315 to 2200 Hz today) and checks that the parameter
followed, that the face selection followed with it, and that a split dragged at the
right-hand edge stops at 667 Hz, where its neighbour allows it. It also listens to
the host-side gesture callbacks: a band drag must arrive as one begin, its changes,
then one end, a click that takes a node without moving it must send nothing, and an
editor destroyed mid-drag must close the gesture it left open.

The spectrum's bins sit on fixed log-frequency columns, so their x positions and
in-range test are worked out once per size and sample rate, and its path storage is
reused; only each bin's level is read per frame. Measuring the block showed where
its cost was: reading the 426 levels and building the path took 0.008 ms, while
stroking the 426-segment line took 0.13 ms. The stroke costs per segment, so the
line is simplified to a Ramer-Douglas-Peucker polyline allowed to deviate by a
quarter pixel - 17 points carry the same drawing for a tone, the stroke falls to
0.060-0.075 ms, and the block with it from about 0.14 ms to 0.08 ms. Against the
unsimplified drawing the whole editor differs in 278 of 878,215 pixels, worst
channel 3 of 255: the faint line's antialiasing, not its shape. The simplifier may only spend a fraction of what
the stroke costs, so its work budget is priced from the frame before: the ms the
stroke took and the ms each distance test took are both measured, and the budget
is half the former divided by the latter, clamped to between 4 and 64 distance
tests per column. A
smooth frame therefore keeps a small budget and a jagged one earns a big one, and
neither can spend more than it saves. `editor_snapshot` prices both cases by
feeding a tone and then seeded white noise: the tone's frame budgets 4,107 distance
tests, spends 1,283 and costs 0.004 ms against a 0.034 ms stroke, drawing 17 points
of 426; the noise frame budgets 24,926, spends 5,580, costs 0.036 ms against a
0.318 ms stroke and draws 370 of 426. If a frame still runs out of budget, every
point is kept rather than untested geometry dropped, so the line is never coarser
than the unsimplified one. Both costs are measured in the editor thread's CPU
time, so a busy machine that preempts the thread does not inflate one cost and
fail the timing check.

The width is remembered as a preference, in `VoxAtl.settings` under the user's
Application Support folder, and written when the editor closes or the zoom chips
are used. So the rack opens at the size it was last left at, in any project,
until a host replaces it with a window size of its own. `editor_snapshot` leaves
an editor at 1550 px, opens a fresh one and checks it comes back at 1550.

The editor draws every word in one face, Permanent Marker (Apache 2.0), and it is
the only font compiled into the plug-in: `BinaryData::PermanentMarkerRegular_ttf`,
generated from `assets/fonts` by `juce_add_binary_data`. The web panel loads its
own copies from `assets/fonts` with the licence files beside them — the same
Permanent Marker for the page's `.logo` wordmark, since the two are meant to read
as one product, plus Bangers (OFL 1.1) for the headings — but the plug-in embeds
neither and needs no font installed on the machine.

`editor_snapshot` writes a 2x crop of the header band, a 6x one of the mark,
a 3x one of the rail's state plate (`editor-rail.png`),
named for the header in use (`editor-header-appmark.png`,
`editor-mark-appmark.png`, or `wordmark` / `lockup-a` under `VOXATL_HEADER`), so
the glyph can be judged at the size it is drawn and against the panel's SVG.

`editor_preview` opens the same editor in a real window, for looking at the panel
without a DAW (it is a development target and is never shipped):

    python3 -m cmake --build build --target editor_preview
    open build/editor_preview_artefacts/Release/editor_preview.app

Reading that window at 1:1 turned up four display faults, all fixed: the
oversample menu printed `2xx` (its choice text already ends in x), ratio and
strength read `2.50 :1` and `100.0 %` where the panel writes `2.50:1` and `100%`
tight against the figure, the meter's six rows stopped 10px short of their box so
it read as a striped hatch rather than six level bars, and with no note tracked
the header printed a placeholder dash followed by `+0.0 c`, claiming a cents
reading that did not exist. The OVERSAMPLE menu was also 212px wide for two
characters and left the row stretched; it is 120px now.

The section plate titles (`PITCH`, `DE-ESSER`, `COMPRESSOR | MASTER`, `BAND
FACE`) are set in the same display face, in each plate's own accent colour, so
the panel reads as one design with the wordmark. They are drawn through
`drawDisplayLine`, which places the baseline from the glyphs' ink box: a display
face's ascenders reach above the ascent `drawText` reserves, and the first
attempt lost the tops of the letters.

The panel is 980x690 and is laid out from one set of constants at the top of
`PluginEditor.cpp` — plate position and height, title band, switch row, caption
gap, knob height — which the painted plates and the controls both read. Each
plate is therefore: title, one row of switches and menus (menus carry their
caption to the left, on the same line), then a row of knobs whose captions, arcs
and value boxes stack downward from one baseline. Nothing is positioned by guess:
`editor_snapshot` renders the editor and fails on any overlap or overhang.

Two bugs it caught, both fixed:

- every ON switch and menu sat in the same 24px band as the painted section
  title, so `PITCH`/`DE-ESSER`/`SOLO` captions were drawn under the controls;
- `rebuildFace()` destroyed the band-face sliders before their
  `SliderParameterAttachment`s, so changing the face menu touched a freed slider
  and crashed. The attachments are now detached first.
