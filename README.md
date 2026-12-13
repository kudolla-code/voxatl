# VoxAtl — Vocal Suite

A real-time vocal plugin (Web Audio `AudioWorklet`, runs in the browser) with
**auto-tune, split-band de-esser and a Waves C6-style dynamic multiband
compressor**, a colour spectrum analyser, pitch + key detection, low-latency
modes and 2×/4× oversampling — plus a master section (input/output trim,
latency-aligned dry/wet mix, bypass, output limiter), factory presets and A/B
compare.

## Install on macOS

`dist/VoxAtl.dmg` is a drag-to-Applications disk image. The app inside is a thin
launcher: it serves the bundled panel on `127.0.0.1` and opens it in the default
browser, because the panel is ES modules plus an `AudioWorklet` and no browser
will load those from `file://`. Loopback counts as a secure context, so the
microphone prompt works without a certificate. Quitting the app stops the
server, leaving nothing running, and opening it again while it runs just brings
its tab back — one server, one port, no second copy. The browser tab carries the
app icon from `icon-192.png`.

The same image carries the native chain in `Plug-Ins/`: `VoxAtl.component` (AU)
and `VoxAtl.vst3`, built from `native/` and ad-hoc signed. They are the same DSP
and the same 80 parameters as the panel, so a preset crosses between them. The
image's `Install Plug-Ins.command` (double-clicked from the volume) copies them
into `~/Library/Audio/Plug-Ins/Components` and `…/VST3`, compares each copy with
the image, clears the download flag, refreshes the AudioUnit list and runs
`auval` — the same script `tools/build-dmg.sh` runs on every build, so the route a
user takes is exercised there too, into a throwaway HOME unless `--install-here`
is passed. That installer is self-contained: its `auval` is bounded inline, at
`VOXATL_AUVAL_CEILING` (900s by default), because the first scan after the
registrar restart can take minutes and a shared file for it would be a second
script at the volume's root — a contract on everyone who opens the image. It
waits longer than the packaging run's own fatal step: its scan is a report the
person installing is watching, and stopping it takes the verdict away rather than
failing anything.
`READ ME FIRST.txt` keeps the two manual copies as the alternative, plus the
Gatekeeper steps and the `auval -v aufx Vx01 VxAt` check. The plug-ins are never
installed by the app itself — that stays a plain launcher, and the copy is the
user's.

`tools/build-dmg.sh` ends by running that same script, but into a scratch `HOME`
inside its own work directory: both bundles into `…/Library/Audio/Plug-Ins`, and
`VoxAtl.app` into `…/Applications`, compared and verified the way the real install
does. A release build is run on somebody's Mac, and the plug-ins and app already
installed there are not its to replace. `--install-here` asks for the real folders
— `~/Library/Audio/Plug-Ins` and `/Applications` — on a machine that plays through
what it builds. Replacing the app matters as much as the plug-ins: an older panel
beside newer plug-ins makes its own notice ("these plug-ins are not the ones this
build was made with") fire against the app, and new panel work would never reach
the copy being launched. `--no-install` installs nothing anywhere. A running app
is not stopped; quit and reopen it to pick up the build. In CI,
`.github/workflows/installed-au.yml` is the job that passes `--install-here` on a
runner whose user is logged in, so `auval`, the AU's parameter ranges and the AU
half of the host test run there instead of being recorded as skipped.

The app's server pushes that status instead of the panel asking for it. It watches
the two bundles and the record (`stat` every 0.4 s, which is all it takes to notice
a replacement) and streams the answer as server-sent events on
`/__plugin-events`: one event on connect, then one each time a bundle changes. A
panel left open repaints as the installer finishes — measured at 0.36 s after the
copy landed, while the installer was still running its `auval` — with no reload,
no relaunch and no timer: the panel makes no request at all while nothing changes
(0 fetches in 20 idle seconds, against 4 in 11 s when it polled). The browser
reconnects a dropped stream by itself, and `focus`/`visibilitychange` still ask
once, so a laptop that slept through the change is right when its owner comes
back. The development server has no such endpoint, so there the stream fails
quietly and the notice simply stays as it was loaded.

Rebuild the whole distribution with one command:

```sh
tools/build-dmg.sh
```

It builds the AU and VST3, copies and signs them into `dist/plugins`, refreshes
`VoxAtl.app/Contents/Resources/app` from the site sources (and refuses to go on if
the copy does not match them), stages `dist/stage/Plug-Ins`, signs the app, and
writes `dist/VoxAtl.dmg`. It then verifies every signature, runs
`auval -v aufx Vx01 VxAt`, the host test, the editor's offscreen audit
(`editor_snapshot`: layout, zoom, the size log and its clipboard report, and the
spectrum's simplification) and the panel's layout check, writes the image's
SHA-256 to `dist/VoxAtl.dmg.sha256` beside it — in the form `shasum -a 256 -c`
reads back, which is the line the image's own READ ME FIRST tells a downloader to
run — and prints it. The image and that checksum are removed together before a new
image is written, so a run that stops after writing one and before its hash leaves
no sidecar describing an image that is no longer there. `auval` and the AU half of
the host test need an Audio Unit
installed for this Mac, so a run that does not pass `--install-here` records them
as skipped; the image says so in its first line rather than counting them as met.
Those three are named — `auval`, `AU ranges` and `AU host test` — and the run
fails if the Audio Unit checks it skipped are not exactly the ones its invocation
explains, so a check that goes quiet while another starts skipping cannot hide
behind an unchanged total.
The Intel 10.11 payload is left out of such an image for the same reason: it is
staged only after that same check loaded it, so a release image that has to carry
`Plug-Ins-10.11` is built with `--install-here`.

Every format target depends on a dress step that runs before its build, and the
same step runs after its link. A configure rewrites each bundle's `Info.plist`
through juceaide with an empty `CFBundleIconFile`, and a bundle whose link is
current never reaches a post-build step; the before-build run re-dresses it, so a
build of one format, a reconfigure with nothing to relink, and a fresh link all
leave a bundle the image's icon gate accepts.

`VOXATL_HEADLESS=1` runs the checks the way a build machine does: the editor
audit, the host test and the typed-text test start without JUCE's GUI layer
(`native/Tests/TestGuiLayer.h`), and the audit fits its window to a stood-in
1440x815 screen. The DSP chain test links no JUCE at all, and the panel's layout
check and self-test drive a headless browser, so neither ever needs a window
server. Each log has to show it — `no window server`, or `no GUI layer, and none
to start` — or the run fails, so a green headless build cannot be one that quietly
used this Mac's screen.

`--no-checks` refuses to run on its own; with `--allow-unchecked` as well it skips
the verification, and only on an ad-hoc image: with `--identity` (or
`SIGN_IDENTITY`) naming a real certificate that pairing is refused outright, so a
release-signed image that met no gates cannot be produced.

Whatever it ran is written into the image beside the app, so a build can be judged
after the fact: `CHECKS.txt` lists each check and what it found, and an image built
with `--no-checks` carries `CHECKS-NOT-RUN.txt` instead, saying so in its first
line. Only one of the two names is ever present, and both are plain text you can
read from the mounted volume without opening the app. `tools/verify-image.sh`
refuses such an image with that one line and stops: with no record in it, there is
nothing to hold it to. Its first line says how many
checks ran and which were skipped, its `commit` line names the commit the image was
built from (with `with changes since that commit` when the tree moved after it),
its `gatekeeper` line quotes what `spctl --status` answered on this Mac, which is
what decides whether the image's `spctl` verdicts counted or were skipped, and its
`tools` list hashes every script the build ran.

The same record travels **inside** the app, so it does not need the image to be
read: `VoxAtl.app/Contents/MacOS/VoxAtl --record` prints it, and `--about` opens
it as a page served by the app itself (`about.html`, which reads
`BUILD-RECORD.txt` from the panel folder). The panel reaches it without being
opened: a discreet `BUILD RECORD` link in the header's top-right corner opens the
same page in its own tab, and it sits in the bar's top padding out of the flow, so
the header keeps its measured shape at every width. The record is written before
the app is signed, and the app is signed and verified again after it, so the seal
covers the file the About page shows.

`--notarise` adds the Apple step: it signs the image, submits it with
`notarytool … --wait`, staples the ticket, validates it and has Gatekeeper assess
the result:

```sh
SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
NOTARY_PROFILE=voxatl-notary tools/build-dmg.sh --notarise
```

`NOTARY_PROFILE` is a keychain profile from `xcrun notarytool store-credentials`;
`APPLE_ID` + `APPLE_TEAM_ID` + `APPLE_APP_PASSWORD` work instead. Without a
Developer ID the step refuses before building anything, since an ad-hoc signature
cannot be notarised. The ticket is stapled to the **image**, not the app: the
app's executable is the launcher script, so Gatekeeper judges the image it
arrived in.

(`packaging/stage` holds the tracked app skeleton — `Info.plist`, the launcher
script, `serve.py`, the README and the `/Applications` symlink.
`native/bootstrap.sh` materialises it as `dist/stage`; `build-dmg.sh` runs that
step, adds the panel copy, the icon and `Plug-Ins/`, and writes the disk image
from that output.)

The icon is drawn by `tools/icon.py`, which needs no image library: the shapes
are signed distance fields sampled per pixel and the PNG is written by hand, in
two of the panel's colours — key gold and sea blue — on a transparent field. No
plate sits behind the mark, so it has no square edge of its own and keeps its
shape on a light or a dark desktop: a gold arm and a sea-blue arm meet in a V,
the ring behind them is gold except for the blue arc where it climbs, and a row
of key dashes sits at the foot. Regenerate it at each size the icon is asked for
rather than resampling one bitmap, then wrap the iconset:

```sh
mkdir -p /tmp/VoxAtl.iconset
python3 tools/icon.py /tmp/VoxAtl-1024.png 1024
for spec in 16:icon_16x16 32:icon_16x16@2x 32:icon_32x32 64:icon_32x32@2x \
            128:icon_128x128 256:icon_128x128@2x 256:icon_256x256 \
            512:icon_256x256@2x 512:icon_512x512 1024:icon_512x512@2x; do
    python3 tools/icon.py "/tmp/VoxAtl.iconset/${spec#*:}.png" "${spec%%:*}"
done
iconutil -c icns /tmp/VoxAtl.iconset -o /tmp/VoxAtl.icns
```

(`icon_16x16` … `icon_512x512@2x`, the ten sizes `iconutil` expects.) The icon is
not tracked: `bash native/bootstrap.sh` draws it into `dist/icon` on every
checkout with `tools/icon.py`, and the drawing is deterministic, so the commands
above are for changing the drawing rather than for preparing a build. The panel's
own copies come
from the same drawing: `python3 tools/icon.py icon-192.png 192` for the tab icon,
and `python3 tools/icon.py /tmp/i.png 32 --ico favicon.ico` for the `.ico`.

The AU and the VST3 carry it too. juceaide writes `CFBundleIconFile` empty and
copies no `.icns`, so both bundles opened in Finder as a blank page; the build now
runs `native/Tools/bundle_icon.py`, which copies `dist/icon/VoxAtl.icns` into each
bundle's `Contents/Resources` and names it in `Info.plist`. It runs before the
ad-hoc signing step, because a resource added after `codesign` leaves the
signature stale, and packaging checks both bundles name the icon and carry the
same bytes as `dist/icon/VoxAtl.icns`. A key naming the right file is not the same
as an icon on screen, though, so `tools/icon_check.py` resolves `CFBundleIconFile`
(and `CFBundleIconName`, which needs a real `Assets.car` behind it) the way Finder
does and expands the `.icns` through `iconutil`: the app and both plug-ins have to
give back real pictures at 16, 32, 128, 256, 512 and 1024 px, which an empty key can
never do. Those pictures are then compared pixel for pixel with
`dist/icon/VoxAtl.iconset` — encoded and read back the same way, since the 16 and
32 px slots are Apple's ARGB packing rather than the PNG's bytes — so a bundle
carrying a good `.icns` of the *wrong* drawing fails too. Finder, and any host that reads a bundle's icon, shows the mark; hosts that draw their own plug-in tiles (Logic's Audio Units
list, for one) still show their own.

### First run on another Mac

The bundle is ad-hoc signed (`codesign --sign -`). That lets it run on this
machine but does not satisfy Gatekeeper: `spctl --assess -t exec` reports
`rejected`, so a copy that arrived over the internet has to be opened once with
right-click → Open, or `xattr -dr com.apple.quarantine /Applications/VoxAtl.app`.
The disk image carries `READ ME FIRST.txt` with those steps. Removing them for
good needs an Apple Developer ID certificate: `tools/build-dmg.sh --notarise`
signs with it, has Apple notarise the image and staples the ticket, after which a
plain double-click works on a Mac that has never seen it.

### Plug-ins: AU and VST3

`native/` is a C++ port of the whole chain behind a JUCE plugin, and it builds an
**Audio Unit** and a **VST3** from one set of sources:

```
native/build/VoxAtl_artefacts/Release/AU/VoxAtl.component
native/build/VoxAtl_artefacts/Release/VST3/VoxAtl.vst3
dist/plugins/            (copies of both, signed)
```

The AU validates with `auval -v aufx Vx01 VxAt` — `AU VALIDATION SUCCEEDED` —
and the VST3 with Steinberg's own validator out of the VST3 SDK, which macOS does
not ship: `tools/vst3_validate.py dist/plugins/VoxAtl.vst3` runs its whole suite
(`--extensive` runs the long one), and packaging runs the same tool against every
image and records how many tests passed, or records that no validator was
installed. It looks for
`$VST3_VALIDATOR`, then `valide` on `PATH`, then `~/bin/valide`, which is where
this Mac has one; build it with CMake from `steinbergmedia/vst3sdk`, target
`validator`, passing `XCODE_VERSION` in the environment when only the Command Line
Tools are installed. Both bundles are ad-hoc signed by the build; macOS 14 will not list an
unsigned Audio Unit with its registrar at all. Parameter IDs are this panel's own
key paths (`bands.2.thr`, `xf.1`, `strength`, `deessFreq`, …) in the panel's own
units, and LOAD / SAVE in the plugin editor's top bar read and write exactly the
JSON the panel keeps in `localStorage`, so a preset dialled in here opens there
and back.

A minimal host (`native/Tests/host_test.cpp`) loads both bundles through JUCE's
AudioUnit and VST3 formats the way a DAW does — the AudioUnit from its installed
copy, the VST3 from the build's own bundle — and fails if the code it opened is
not the file it was handed. It instantiates them, renders audio, flips `bypass` by
parameter, and lists all 80 parameters: 101 checks, 0 failures. On both formats it
also writes every parameter's declared default through the host and reads it back
bit for bit, so a skewed range whose two directions do not invert cannot ship a
default that moves when a host sets it.
That includes the rates and block sizes a session can be opened at — 44.1, 48, 88.2,
96, 176.4 and 192 kHz in blocks of 1 to 1024 frames — and a rate change and a
repeated `prepareToPlay` on a live instance.
It also opens a gesture on a parameter, writes three values and closes it, and
requires the callbacks to arrive as one begin, the changes, then one end — so a
drag reaches a host as one undoable edit rather than a stream of separate changes.
Both formats also expose eight factory programs — `Default`,
`Lead Vocal`, `Backing Vocal`, `Spoken Word`, `Podcast Warm`, `Bright Air`,
`Tight Radio`, `Smooth Take` — through the host's program API, which is what
Logic's preset menu and the VST3 program list read; loading one resets every
parameter and then applies that program's values, so a program is a complete
state. Note that neither AUv2 nor VST3 carries string parameter IDs; a host
lists the parameter *names* next to numbers it assigns, while the panel's IDs
stay internal to the preset JSON and the plugin's state.

`native/README.md` carries the build steps, the full parameter table, and the
short list of what the port changes on purpose — the worklet's pitch detector
could not track below ~92 Hz at 96 kHz because its lag buffer was too small, and
the native coefficient stamps also record the filter type.

Windows and Linux are not built here — this machine has no MSVC or Linux
toolchain — but they are the same sources: `cmake --build build --target
VoxAtl_VST3` on either platform. AU is macOS-only by definition.

### Which Macs the plug-ins open on

Both bundles carry an x86_64 and an arm64 slice and report **macOS 12** as their
minimum: an Intel Mac loads the Intel slice, an Apple Silicon Mac the arm64 one,
natively rather than through Rosetta. The packaging step reads both facts back out
of the Mach-O headers (`lipo -archs`, and `minos` from `otool -l`) and fails the
image if they are wrong, because they used to be: the deployment target was set
after `project()`, where CMake's own empty cache entry wins, so every bundle
claimed macOS 14.0 while `CMakeLists.txt` said 12.0 and nothing noticed — a Mac on
14 loads it either way.

**Intel Macs on 10.11 (El Capitan) through 11** are served by a second build:

```sh
bash tools/build-legacy.sh      # -> dist/legacy, x86_64, macOS 10.11+
bash tools/install-plugins.sh dist/legacy
```

That build is what a Mac on 10.11–11 needs, and the image carries a copy of it
once it has been made *and loaded*: `Plug-Ins-10.11` sits beside `Plug-Ins`, but
only when the packaging run installed it, validated it with `auval` and ran
`host_test` against it on a Mac that can execute it — a folder of Intel binaries
nothing has opened is not shipped, not even when `dist/legacy` exists. The
installer takes a folder, so on the older Mac run

```sh
bash "Install Plug-Ins.command" "Plug-Ins-10.11"
```

instead of double-clicking it. (The app itself needs 12.0 — the browser panel
does not run on 10.11 — so the older machine is served the plug-ins only.)

10.11 is the oldest this source tree can reach: JUCE 8 stops at
`#error "Building for OSX 10.10 and earlier is no longer supported!"` in
`juce_TargetPlatform.h`, and its own message there is "you can create apps that
run on macOS 10.11+". The script reads each bundle's minimum back and refuses one
that came out newer.

**Snow Leopard (10.6) is not reachable from this tree.** Not a flag: JUCE 8
refuses to compile for it, a Mac with Xcode 16 has no 10.6 SDK to link against,
and the DSP is C++17 while the last JUCE that ran on 10.6 (4.x) is C++11 built
with Xcode 4. A 10.6 build would be a port of this code to that JUCE generation
and its 32-bit-era AU wrapper — a different project, not a setting here.

## Run

```bash
python3 tools/serve-panel.py
```

Open <http://127.0.0.1:5173>, click **ENGAGE**, allow the microphone.
Use **headphones** — monitoring through speakers will feed back.

`tools/serve-panel.py` serves the folder through the app's own request handler —
it loads `Contents/Resources/serve.py` rather than re-implementing it — so every
response carries `Cache-Control: no-store`, which `http.server` itself does not
send. That sharing is checked rather than assumed: `tools/parity_check.py` starts the
development server beside the app and compares the plug-in status, the event
stream's frames and the update pushed when an installed bundle changes — once with
the app's `serve.py` run directly, and once through the launcher a double-click
goes through, which picks its own port and starts that server itself. When an app is
installed in `/Applications` both comparisons are repeated on that copy, against
this tree's server serving its panel, so an installed app that fell behind fails in
packaging rather than in someone's Dock; a machine with no installed copy says so
and skips that pair. Packaging fails the image if any of them stop answering alike. The panel's DSP self-test is run twice
for the same reason: once against `src/`, and once — `tools/selftest_check.py --app
dist/stage/VoxAtl.app` — against the copy inside the built app, after asking the
app's own server for that copy's modules, so a bundle that fell behind the tree
cannot ship while the check on the tree passes. Without it Chromium
answers a plain reload from its heuristic cache and a stylesheet edit can stay
invisible in the tab you already have open; with it, a reload always fetches what
is on disk — including a panel copied into the app bundle, which is served by
passing that folder:

```bash
python3 tools/serve-panel.py 5175 dist/stage/VoxAtl.app/Contents/Resources/app
```

The packaged app does the same thing for itself: its launcher serves the bundled
panel through `Contents/Resources/serve.py`, which sends exactly those three
headers. It has to, because the panel a browser loads now comes out of a signed
bundle with nothing in the URL to tell it apart from the last one — a cached
`styles/app.css` would show the stylesheet the image used to have while the
shipped one sat unread on disk. `python3 -m http.server` sends no `Cache-Control`
at all, so the packaging step checks the copy it is about to sign and fails
before the signature if the stylesheet does not come back `no-store`.

The app also checks its own plug-ins against itself. Packaging writes the editor
hash the image's plug-ins were built from into `Contents/Resources/Editor-SHA.txt`,
and the app's server compares that with the hash baked into each plug-in installed
under `~/Library/Audio/Plug-Ins`. When they differ — an older build still
installed, or one never installed — the panel says so in a strip above the rack,
naming which bundle is stale: a host loading last week's plug-in beside this
week's panel is a difference nothing in the panel could otherwise show.
`http://127.0.0.1:<port>/__plugin-status.json` is the same answer as JSON, and a
development server answers the same two endpoints, because it runs that same
`serve.py`: at the project root there is no `Editor-SHA.txt` beside the panel, so
the answer says `ok: null` and the strip stays hidden; pass the bundled panel
folder and the development server compares the installed plug-ins exactly as the
app does, live.

There is no build step: plain ES modules, no dependencies.

### The panel cannot scroll sideways

The rack folds from 900 px down to a phone, and a row wider than the panel it
sits in does not wrap — it pushes the whole document outwards, 288 px of page in
a 240 px window. The app serves the panel, so there is no window edge to show
that: the last column of controls is simply off screen. A headless browser walks
the widths the panel is built for and holds the one number that matters:

```bash
python3 tools/layout_check.py                     # 240 … 1240 px
python3 tools/layout_check.py --widths 240,320    # a narrower sweep
python3 tools/layout_check.py --chrome /path/to/chrome
```

Each width is an iframe the size of that viewport, so the panel's own media
queries answer for it; the check fails when the document is wider than the
viewport and names the elements that pushed it.

A second fault hides inside the first: a control cut off by a box of its own — a
button running past a panel with `overflow: hidden` — clips nothing outwards, so
the page never grows and the control is simply unreachable, at every width. Each
width therefore also lists every control that sticks out of the nearest ancestor
that hides its overflow, naming the control, the box that cuts it and by how many
pixels (`auto` is not reported: a scrollbar reaches those).

The report has a self-test of its own, because a check that passes proves nothing
about whether it can fail: `--selftest` clips the panel's own STOP button in a
measured copy and requires the report to name it, with the document still the
width of the window, so the sideways check could not have been the one to notice.
`tools/build-dmg.sh` runs the sweep and then the self-test as part of packaging,
and records both verdicts with the rest of the checks.

## Controls

| Section | Controls |
| --- | --- |
| **AUTO-PITCH** | key + scale (9 scales), retune 0.35–200 ms, strength, on/off — **all four pitch controls are the same vertical faders used across the rack** (KEY steps in semitones, so arrow/wheel input clears a whole step rather than rounding back) — **FORMANT** −12…+12 st with a **KEEP** toggle (formant preservation: the spectral envelope is held in place while the pitch moves, so retuning does not drag the vocal tract with it). Big note readout with cents needle, detected vs. target note. |
| **AUTO KEY** | listens 4 s of chroma, resolves key/mode with Krumhansl–Schmuckler profiles, applies key + scale. |
| **PITCH ROLL** | full-width strip along the bottom, with a **horizontal full 88-key piano** (A0–C8) under the timeline (Melodyne-style: pitch up the Y axis, time left to right), so a narrow take no longer stretches its few octaves into giant keys, where **gold keys are notes in the chosen key/scale** — the gold carries the tonic's shade (C is the plain gold, and the hue walks the circle of fifths by 1.6° per key), so a key change is visible on the keyboard, and the roll's **IN KEY legend swatch is painted from the same stops** so it always shows the gold of the scale you are in — and blue keys are everything else, with the accidentals near-black and that colour on their rim so they read as raised keys rather than more coloured blocks — and **the lanes follow that key too**: the in-scale rows are tinted with the *same* gold the keys are painted from (they change shade with the tonic), the **tonic row is a gold spine** running down the strip, a soft blue tick still marks every C so the octaves stay findable when the key is not C, and out-of-scale rows keep the blue — so the grid and the keyboard under it read as one key rather than a gold keyboard under a fixed-yellow grid. A **SCALE** toggle in the roll header turns that highlight off for a plain keyboard (the key still breaks exact ties in the tuner), and **the three visual switches — SCALE, CUE and whether the lock log is open — are remembered** in `localStorage` (`voxatl.roll.view`), the way the EQ face is, so a reload opens the strip the way it was left — beside a 12 s scrolling log — gold trace = sung pitch, ember trace = the note the tuner is pulling it to, white dot + detune notch at the playhead — where the **gold is the key's gold, not a fixed yellow**: the sung trace, the bloom under it, the row glow that follows the voice, the live playhead line and its dot are all painted from the same tint as the keys and lanes, so a key change recolours the trace with everything else and the strip has no fixed yellow left anywhere (C still gives the plain gold, `#ffd23d`, so nothing moves for the default key — the dot is a shade off `#fff6c9` where it is lifted toward cream from the tint). The **ember turns the other way**: the target trace, the target key's outline and bar, the sung→target arc and its arrowhead, the sustained halo's hot end and the correction tag's hot ink all take an ember whose hue walks *down* as the gold walks up. That widening cannot be left unclamped — on the flat side of the circle the gold walks down too, and a full counter-rotation walked the ember straight into it (F♯ put the pair 5.7° and ΔE 18 apart, i.e. one orange). So the ember is held at a **minimum 23° hue distance**: past that point it stops counter-rotating and goes redder instead. Measured over all twelve keys the pair now sits **22.8°–40.9° and ΔE 41–76** apart, and C is still exactly `#ff8a4a`, so the default key is unchanged. **The cool side is audited the same way and needs no clamp of its own**: it is a fixed blue (`#6098ff`) while the gold only spans 36.5°–54.1° of hue, so across all twelve keys its ink stays **127°–170°** away from that key's gold and at least **ΔE 39** anywhere it is drawn. The blue used to arrive slowly — cream at 4 cents was still a third of the way from blue, a **5% saturation grey-blue haze** that said nothing about direction — so the cream→blue ramp now reaches full blue by **7.5 cents instead of 10**: the same 4-cent fringe is `rgb(177,191,217)` at **18% saturation**, still pale enough to read as "almost in tune" but unmistakably cool (its ΔE from the key gold rose 30 → 39, further from the gold, not nearer). The measurement still holds across all twelve keys; the ember needed holding back because it walks with the key, and this does not. **Below the note the last stretch of the way to ember is taken slightly early**: the lean starts only past 25 cents and adds 12% of the ramp at half a semitone, because a straight ramp still held a fifth of its blue at 40 cents — a mauve halo sitting beside an ember that was nearly there. A 42-cent miss is now `rgb(246,139,84)` rather than `rgb(230,140,103)`, nothing inside 25 cents moves at all, and both sides still meet exactly at the ember. **The breathing crest takes the same lean**, so a wide miss breathes its way to ember sooner as well as resting hotter: the crest at half a semitone is `rgb(255,109,49)` (85% of the way into the deep ember, was 70%), `rgb(253,113,55)` at 42 cents, `rgb(241,118,71)` at 35 — while the trough still returns to the resting ink, so the breath reads as warmth travelling, not as a tint that flickers. **The note you are singing lights up on the keyboard** (white outline) and glows across the roll; the note the tuner is snapping to carries an **ember outline with a bar across the top of its key**, so input and corrected target can be read side by side (they overlap when you are in tune); the **key's tonic keeps an ember bar** along the bottom edge of every octave. Along the left edge a **note ruler** labels every C octave with semitone ticks, and pins the exact name of the note you are singing on the ruler (tag + tick into the roll) for as long as the trace passes it — the tag and its tick are painted from **the same key gold as the keys and lanes**, so the ruler carries the key too and nothing on the strip keeps a fixed yellow note label (the legend's RULER TAG swatch is drawn from that same gold, so it can never disagree). The keyboard **flashes white on the target key when a new note locks** (~0.5 s decay), and the flash scales with the **size of the interval jumped**. **The bloom carries the halo's inertia**: its strength runs through the same asymmetric follower (150 ms rising / 520 ms releasing) instead of switching with the envelope, so it opens over ~150 ms rather than popping on the frame the lock fires — a fast vibrato that re-locks every few tens of milliseconds keeps re-arming, and when the wobble *stops* the light lets go over about half a second (full → 0.70 → 0.52 → 0.38 at 160 / 320 / 480 ms, still 0.13 a second later) instead of cutting dead at the end of the envelope. Reduced motion takes the raw envelope, so there is no bloom there to ease, and a reset clears the strength outright. A new target has to survive a **settle window** (110 ms by default) before it flashes: vibrato parked on a note boundary dithers the tuner between two keys every few tens of milliseconds, and without that window it would re-fire the flash (and write a row into the lock log) for as long as the wobble lasted. Because the window only has to sit above half a vibrato period, it is a **SETTLE stepper** in the roll header — 60–240 ms in 10 ms steps (`voxatl.roll.settle`), so a fast narrow vibrato can be told apart from a slow wide one instead of being guessed at — a semitone step is a soft bloom, a fifth a clear pulse, an octave leap blazes (full strength at an octave) — so a new note shows how far it moved; between flashes the target key keeps a **faint sustained halo** whose strength follows the distance from the voice to the target in cents **on a log scale** — nearly half of full weight at 10 cents, three quarters at 25, saturating at half a semitone — so small drifts stay visible while a wide miss tops out instead of blowing out. **Inside 2.5 cents the halo is off entirely**: a note you have actually hit should not keep a smudge on it. It eases back in over the next 4 cents rather than switching at a line, so a voice standing on the threshold cannot strobe it — and **its strength carries the breathing's inertia**: a miss that resolves fades the glow over about half a second (1 → 0.815 → 0.687 → 0.537 → 0.431 at 0.2 / 0.4 / 0.8 / 1.5 s) instead of dropping on the frame the cents cross, while a widening miss brightens within ~200 ms. The tune-in gate multiplies *after* that follower, so coming into tune still shuts the halo off at the 2.5-cent line rather than leaving a fading smudge on a note that is hit. The halo is also **coloured by direction** — warm amber above the note, cool blue below it, mixed from the neutral cream as it crosses — so it says which way to move as well as how far, and it **heats on the correction tag's own curve**: the same 0–50 cent ramp the tag's ink uses, applied to the halo, so a 20-cent miss glows exactly the tag's `#ffb987`, a 45-cent one the tag's `#ff9254` and a 50-cent one ember (`#ff8a4a`) — above the note it takes the tag's ink outright, below it the blue is warmed toward that same ember, which keeps the direction readable until the miss is wide enough that *how wrong* is the whole message — and **that heat has the breathing's inertia**: a miss resolving from half a semitone lets the ember go over about 1.5 s (1 → 0.877 → 0.732 → 0.663 → 0.614 at 0.2 / 0.6 / 1.0 / 1.7 s) instead of snapping the tint on the frame the cents cross, while a wider miss warms back within ~200 ms. The follower is dropped whenever the halo is not drawn, so the next one warms into its miss rather than appearing already hot, and reduced motion takes the raw value because there is no animation there to smooth. Past **35 cents** off it starts a gentle **~1.7 Hz breathing** of the glow (it keeps going until the correction is back inside 26 cents, so a drift parked on the line cannot chatter), which makes a badly flat note noticeable without watching the needle — and the **breathing deepens as the miss grows**, 15% swing at the 35-cent edge rising to 30% at half a semitone, so the halo says *how* far out a note is and not just that it is out; the rate is not fixed either: it eases from **~1.7 Hz at the 35-cent edge to ~1.2 Hz at half a semitone**, so a note that is nowhere near the target settles rather than flutters, and the phase is accumulated rather than read off the clock so the change of rate never jumps the wave (a faster flutter would read as alarm rather than attention) — and **the rate itself has inertia**: a widening miss slows the breath within ~150 ms, while a miss that pulls back toward the edge climbs to the fast flutter over roughly half a second (measured: 1.21 → 1.42 Hz in the first 380 ms, ~1.60 Hz after 1.3 s) instead of snapping on the frame the cents cross; and **the depth rides that same follower**, so a wide miss does not lose its size on the frame its cents cross either: resolving from half a semitone to the edge takes the swing 30% → 25.5% → 18% → 17% over successive seconds instead of dropping to 15% at once, while widening restores the full 30% within about 150 ms — size and speed settle together, which is why the breath reads as one thing letting go rather than two things changing, and the lag state is dropped when the breathing stops entirely below 26 cents and it holds a steady 15–30% lift instead of pulsing under reduced motion — and **the swell carries heat**: at the crest of each breath the halo's ink is pushed from its resting colour toward a deeper ember (up to ~65% of the way at half a semitone out, nothing at all below the 35-cent edge), so a very wide miss breathes *warmer* and not just brighter, settling back to its tag colour between breaths; the heat rides the same swell as the brightness, so crest and warmth arrive together, and with no swell under reduced motion there is no heat breathe either — it fades out under the flash so the two never compete, the input/target highlight **ghosts to 34% while the input is unpitched or breathy** and clears entirely once it is silent, and while that lasts **the whole keyboard sinks under a light veil** (so a tracking loss is visible from the strip alone, without reading the header), which **eases in over 200 ms and out over 420 ms** rather than snapping — a dropout arrives as a shadow that settles and leaves as one that lifts, faster in than out, and a pitch that flickers across the 300 ms line reads as one fade instead of a blink (a steady veil, no ramp, under reduced motion) — and while it is ghosted the strip header shows an **UNPITCHED / BREATHY** tag, so a dimmed keyboard reads as "not tracking" rather than "broken", and that tag **flares once as it arrives** (an amber flare that **blooms out of the tag's own resting ink over 150 ms and lets go over 520 ms** — the same asymmetric ramps the halo's heat, its glow and the lock flash use — instead of starting at full amber and cutting at the end of a fixed 700 ms; the two halves are separate keyframes with a shared peak colour, so there is no seam between them) so a dropout catches the eye without reading the header — it only fires on the appearance, never on repeat, so a sustained breath stays quiet. The tag **rides the veil's own ramps** — 200 ms in, 420 ms out, instant under reduced motion — and its box collapses as it goes, so the chips beside it glide into place rather than jumping the instant the state changes, which makes the whole transition read as one motion across keyboard and header instead of a tag that snaps on ahead of it. Beside it a **stability figure** counts the dropouts and the share of tracked singing time that stayed locked (`3 drops · 96%`): a dropout is counted once per fall into breathy, and the percentage is over singing time only, so silence never dilutes it. The totals are **kept in localStorage**, so a run's rating carries over between takes and reloads (the tooltip spells out the singing time behind it), and a small **RESET** button beside it clears them back to zero. Amber below 90%. Next to the figure a **register split** (`LOW 1 · MID 1 · HIGH 1`) files every dropout under the register of the last pitch that tracked — **LOW** up to B3 (chest), **MID** C4–F4, **HIGH** F♯4 and up by default, because those edges are movable: a **SPLITS** chip beside it carries two ‹ › steppers (`SPLITS ‹B3› · ‹F4›`, one semitone per click) that set where chest hands over to mix and mix to head for your own voice, since the break sits at a different note for every singer. Next to them a one-click **LEARN** places both from where the drops actually happened: every dropout is filed under the note being sung when tracking let go, and each boundary goes just below a **gap between those notes** — a gap is where the drops stop and start again, i.e. where one register's trouble ends and the next one's begins — taking the widest, busiest gap for the top break and the widest one below it for the bottom, so the three buckets stay in order (a few drops over at least two notes are needed; until then the button is disabled and its tooltip carries the running count). For a few seconds after the click **the strip shows its working**: a `LEARNED FROM 15 DROPS` caption over one bar per note that dropped — length by drop count, hotter where the cluster is heaviest — with the two new boundaries ruled across them and labelled with their notes, so the lesson can be read against the pitch it came from instead of the splits just moving; it holds ~3 s and fades over ~1 s (no fade under reduced motion, a straight clear) — and **the fade runs on the same inertia as the rest of the strip**, 150 ms arriving / 520 ms letting go, so the caption settles into place instead of appearing at full strength and its last light goes out over about half a second rather than ending on the frame the fade timer runs out (the overlay is cleared when its eased strength drops below 2%, not when the clock says so; measured 0.70 at 160 ms into the fade, 0.38 at 480, 0.20 at 800, 0.10 at 1.2 s) — and **it waits**: while the pointer is over the plate the overlay stays at full strength instead of running its hold out (the strip's tooltip says so), and leaving restarts the hold, so a long look at the bars is possible and the fade only starts once you are done. A single-note cluster gets a minimum plate height so there is always something to aim at, not a two-pixel sliver. A boundary stops one semitone short of its neighbour so no bucket can empty, both are kept in their own `localStorage` key (`voxatl.track.splits`) so RESET clears the counts and leaves your voice alone, and its tooltip follows the new edges immediately, listing the same three rows as dropouts *and* the share of that register's singing time that stayed locked, so a weak spot shows up as a number instead of a hunch. Two chips sit there: a **live correction** (`NOW +7 c` — the signed cents the voice sits off its target right now, amber when sharp and blue when flat past ±25 c) that **holds its peak**: when the voice pulls back in from a wider point the chip reads `PK +18 c` — the extreme of the last 0.9 s, on a dashed border so it never looks like the live number — which is what makes a fast vibrato swing readable at all, since the instantaneous figure is gone before the eye lands on it. `PK` latches for 320 ms once it appears (a vibrato re-crosses the gap every cycle, and the label must not flicker), the old extreme is released when the hold runs out so a later, smaller swing can arm it again, and a new target starts the peak over and beside it a small debug chip that prints the **last lock's correction in cents and the interval it jumped** (e.g. `-12 c · 2 st`, negative = sung flat), which is the readout for judging the two signals against each other on real singing. The **LOCKS** button opens the same numbers as a **table for the whole take** — one row per lock (time, note, correction, interval and **the vibrato swing it landed in**; flat corrections blue, sharp ones amber), newest first, last 400 locks kept — the VIB column is the peak-to-peak cents over the second leading into that lock, so a `24 c` row says the note was found inside a wide vibrato while a plain `+4 c` beside a `–` says it was locked from a held note, and a correction that only appears on the vibrato rows is a tracking problem rather than a tuning one; rows from **30 c p-p upward get marked** — a quiet 2 px ember edge down the row and the swing figure warmed to `#ffc98f`, with the swing named in the row's tooltip — so a take's vibrato-locked notes can be picked out by scanning the left edge instead of reading every VIB cell, and a stale `–` is never marked — above the rows a **one-line summary** — which opens with **what the take is being tuned to**, `C MAJOR · formant 0 st · slot –`: the key and scale at the moment of reading (the same cents mean a different note once the key moves), the formant state and its signed semitones (`off` when the shift is bypassed), and **which A/B side is live** (`A` or `B`, `–` when nothing has been stored), so the live view names its target the way the copied sheet does instead of leaving the numbers unattributed — then `24 locks · 6 wide-vib · median +6 c · biggest jump 7 st · vibrato 12 c p-p`, the count of vibrato-marked locks (the same 30 c p-p line the rows are edged at) right after the total, so a take can be judged vibrato-heavy by one figure instead of counting ember edges down the table — `0 wide-vib` says the take was clean of it rather than leaving the reader guessing — followed by **`18% in vib`**, the share of *this session's* singing time spent inside a wide vibrato on that same 30 c p-p line, which is the denominator the wide-vib count otherwise lacks: `6 wide-vib` means one thing in a take that was 18% vibrato and another in one that was 60%, and the count alone cannot say which. It is measured over the session rather than the running totals the stability figure keeps, so numerator and denominator never come from different lifetimes, reads `–` until 800 ms of singing, and starts over with the drop counter's RESET — and the median rather than the mean so a single wild note cannot move it, and under it **a per-register breakdown of the same corrections** — `LOW -20 c (2) · MID +8 c (1) · HIGH -1 c (2)`, each bucket's own median and lock count, filed by the register that note falls in under the current SPLITS, so a take can be read as *flat down low, fine in the middle, drifting sharp up top* at a glance instead of one number hiding three different habits. Each of those figures **wears its own direction and size**: blue when the register sits flat, amber when it sits sharp, faded in from the neutral teal on the same 0–50 cent curve the correction tag uses, and **put in bold past 25 cents** — so a register with a real habit stands out of the line while a couple of stray cents stay quiet; a register with no locks reads `–` in the neutral and never takes a colour — and each bucket also carries **the warmest halo crest it has breathed**, as `LOW -20 c (2, 78%)`: the fraction of the way to deep ember the crest of that register's widest miss reaches, sampled from the strip while notes in that register are tracked, so a wide miss down low and one up top can be compared in one line instead of watched one note at a time. That figure **wears its own heat**: the same cream→ember walk the halo's ink takes as a miss widens, read on the halo's own scale (a crest starts at 25%, inside the warning edge, and reaches 100% at the deep ember), so `30%` is a pale cream `rgb(255, 207, 164)` while `78%` is nearly the ember `rgb(255, 158, 99)` — and past `60%` it goes bold, at the same place the halo would be visibly hot, which is why the two figures in a bucket agree about what stands out instead of competing. It starts over with the drop counter's RESET, like the other per-register figures, and the COPY sheet's register table carries the same number in a `CREST %` column — and under the line sits a one-row **legend written in its own inks**, `REGISTER LINE · median flat · median sharp · bold = 25 c or more · crest %: cream → ember · bold = 60% or more`, with the two bold samples actually bold, so the coloured line explains itself inside the dialog instead of needing the README open beside it — and **the items are live**: hovering one plates the figures it names in the line above (`median flat` plates every flat bucket, `median sharp` the sharp ones, `bold = 25 c or more` only those past that line, `crest %` every percentage, `bold = 60% or more` only the hot ones), in a soft amber plate that marks the figures without recolouring them, so `bold = 60% or more` answers *which* of the three that is; leaving the item takes the plate away, and the spans are marked by what they are (`hl-med` with `is-flat`/`is-sharp`, `hl-crest` with `is-hot`) so the link survives the 4 Hz redraw; it appears with the first lock and goes when the log is cleared, and both lines redraw on the same 4 Hz clock — and **vibrato as peak-to-peak cents over the last second**, sampled from every telemetry frame whether or not the log is open, so a phrase can be judged after it is sung rather than caught live: it is redrawn on a 4 Hz clock while the dialog is open, and reads `–` when the last second went quiet instead of quoting a swing that has gone — and with **COPY**, which puts the summary line, then a `KEY` row (`C` · `MAJOR`, read off the key and scale at the moment of copying, since the same cents mean a different note once the key is moved), then a `FORMANT` row (`ON` · `+2 st` — the shift's state and its signed semitones, `0 st` when it is not moved), because the formant moves where the voice sits without moving its pitch, so the take's timbre is only reproducible if it travels with the key), then a `RETUNE` row (`12 ms` · `100%`, the glide and the strength the correction was pulling with — the same cents read differently at 5 ms and at 120, so they belong beside the key), then a `CHAIN` row (`2x` · `NORMAL 21.3 ms` — oversampling and latency mode, named as their selects name them, because how much of the correction's own detail survived belongs with the take), then **the dynamics it ran through**: `DEESS` (`ON` · `6.5k` · `-34 dB` · `10 dB` — state, frequency, threshold and range), `COMP` (`ON` then the four bands' thresholds and ratios, `-26 / -28 / -30 / -32` and `2.5 / 2 / 2.5 / 3`) and `COMP XO` (`110 / 900 / 5200`, the crossovers that decide what those four bands are), then the two dynamic floats under the names the rack gives them — `FLOAT LO  ON  250 Hz  -30 dB  6 dB`, `FLOAT HI  ON  7.2k  -34 dB  6 dB` (state, frequency, threshold, range) — and a `TRIM` row for the ends of the chain, `0 dB in` · `0 dB out` · `100% mix`, so the sheet describes the signal path end to end rather than its middle, since a take shaped by a harder compressor or a hotter input is not the same performance as one that was not, then a `SPLITS` row naming where the buckets were drawn (`LOW ≤ B3 · MID C4–E4 · HIGH ≥ F4`, read off the steppers at the moment of copying — without it two pasted takes cannot be compared, since LOW/MID/HIGH mean different notes for different voices), then a small register table (`REGISTER / MEDIAN C / LOCKS` — one row per register with plain signed numbers, `-30.5` or `6`, an empty cell where a register has no locks, so a spreadsheet gets columns it can sort instead of one cell holding the whole coloured line), then the header row and the table itself on the clipboard as tab-separated text in the order shown, so a paste into a spreadsheet lands in five columns and a paste into notes keeps the rows straight and the numbers travel with it; the button says COPIED for a moment, falls back to a selection copy where the async clipboard is denied, and is disabled while the log is empty — plus CLEAR to empty it and CLOSE or Esc to dismiss. It is a fixed overlay that costs the layout no height and is kept in memory for the session, so the comparison can be read after a phrase instead of caught live as the chip goes by. When the sung note and the target are **different keys**, a thin **white→ember arc** connects them across the keyboard, so the size and direction of the correction are obvious even between distant notes, an **ember arrowhead lands on the target key**, aimed along the arc's approach, so the end you are being pulled toward is unmistakable (the sung end stays plain), and **the head grows with the span** — 7 px long on a semitone, 11 px on an octave — so a wide correction reads before you read the caption, and the arc is **labelled with its span in semitones at the midpoint** (`4 st`) in type that **scales with the span too** (7.7 px on a semitone, 10 px on an octave, plate growing with it) so its length reads as a number — and on the same key the type **scales with the correction** instead (8.5 px at 15 cents, 9 px at 25, 9.8 px at 45), so a note 50 cents out is set as large as an octave leap rather than shrinking to the smallest tag simply because there was no interval to measure, and on that same curve **the tag heats up**: the cream ink (`#ffd9b0`), its outline and the plate behind it walk toward ember as the miss grows (`#ff9254` at 45 cents, ember at 50), so size and heat rise together and a badly off note looks hot as well as large — a real interval keeps the neutral cream, where the span is already the message; the caption lifts clear of the line when the keys are only a semitone or two apart, rather than hiding the connector under itself. The arc itself is absent when you are on the target — and then the tag drops the span it would always read as `0 st` and rides the key with **just the correction in cents**, signed the way you have to move (`-20 c` for a voice 20 cents sharp), so the same-key case says the one thing left to do. A **legend **painted into the roll itself** (top-left, on its own dark plate, so it costs no layout height and the 13 px it used to take go back to the roll) names all five colours — **SUNG** (white outline, the note you are singing), **TARGET** (ember outline, the note it is being retuned to), **IN KEY** (gold key, inside the selected key/scale), **OUT OF KEY** (blue key, outside it) and **RULER TAG** (the flat-gold name tag that pins the sung note on the left-hand ruler) — all in one row. **Hovering any entry** puts its one-line explanation on the canvas tooltip (with a `help` cursor), so the legend doubles as the glossary for everything the strip draws. The strip header shows the live note, cents, target and Hz, and beside it **the tuning target itself** — `C MAJOR · formant 0 st` (or `formant off`, or `+0.2 st`, since the shift steps in tenths) — in the same words the lock log's summary opens with, so the key and the formant can be read on the strip without opening the log; it is redrawn from the key fader, the SCALE select, the KEEP toggle and the FORMANT fader, and it costs the header no height (both chips sit on the one row, the target taking the free space the meta line used to). Like the EQ, the canvas **re-measures itself once the layout has settled** (`load`, `document.fonts.ready`, and a `ResizeObserver` on the canvas), so the drawing buffer matches the box on the first load instead of starting a couple of pixels short and staying there. |
| **DE-ESSER** | three **vertical faders** — crossover 2.5–12 kHz, threshold, range — plus listen (solo the sibilance band) in the header. **BITE** under the faders is a live readout: it tracks the hot spot inside the split band and shows how that energy spreads across the band's four sub-ranges, so you can see where sibilance actually lands instead of guessing at the crossover. The four sub-band energies are read off the frame spectrum the formant stage has already transformed — one octave wide and tapered from the centre, so the split opens the same way the filter bank it replaced did — and the de-esser's own bandpass bank runs only when FORMANT is off and there is no spectrum to borrow. It idles (`–`) until the de-esser is reducing by more than 0.15 dB. |
| **DYNAMIC EQ** | a true **parametric EQ** in the Pro-Q idiom, **no knobs**: a summed response curve built from four RBJ peaking bells (frequency / ±18 dB gain / Q) drawn over the live spectrum. Drag a band node for frequency + gain, wheel it for Q; drag a floating node for its frequency and cut depth; drag the crossover ticks along the bottom (they set the compressor splits). Dynamic reduction hangs below the curve as a shaded band. **Double-click a band node to solo its frequency range** (the rest of the spectrum dims, a SOLO badge appears; double-click again to leave). The **digital face** exposes the selected band as **the same vertical faders used elsewhere in the rack** — freq, gain, Q, threshold, ratio, attack, release, makeup (six for a floating band) — each with drag, wheel, arrow keys and double-click-to-default, plus a live gain-reduction cell. The panel header also carries the compressor's **MB** switch and the selected band's **SOLO** switch, so the dynamics sit with the equaliser rather than in ENGINE. A **FACE** button in the panel header **collapses the strip**, handing its 58 px (and the 6 px gap) to the response curve — 133 → 197 px — and restores it just as cleanly; the display re-measures itself on the toggle, so dragging and reading the curve stay accurate in both states — and it measures again once the surrounding layout and fonts have settled (`load`, `document.fonts.ready`) and follows the canvas with a `ResizeObserver`, so the first load is as accurate as a toggle: 133 px in the box is 133 px in the drawing buffer, not the 135 the constructor used to snapshot. **The state is remembered** (`localStorage` key `voxatl.eq.face`), so the EQ opens the way you left it — the class goes on before the first paint and the curve re-measures on the next tick, so a collapsed face never flashes open on reload. |
| **ENGINE** | latency mode, oversampling 1×/2×/4×, sample rate / latency readouts, and a **CUE** toggle: a single short flash round the window edge whenever tracking drops, so a dropout is visible while you are watching the DAW. It is silent and never vibrates — nothing reaches the mic or the take — and it fires on the fall into breathy and **once more if that hold passes a second still unpitched** — a note that simply does not come back says so again, without counting as a second dropout — never as a strobe: one cue per event, and one hold cue per stretch. The two are **shaped differently on purpose**: the dropout is a ~60 ms flash, while the hold cue is the same edge **easing in over two thirds of a second** (a 1.5 s animation whose attack is 10× slower) and lingering afterwards, and **both durations are steppable independently** — two ‹ › pairs in the ENGINE header (`CUE ‹600 ms› · ‹1.5 s›`) set the flash (200 ms–1.2 s) and the hold ramp (0.6–3 s) in 100 ms steps, kept in `localStorage` (`voxatl.cue.speed`) because this is how you want to be told, not part of the sound; the keyframes are percentage-based, so the hold's attack stays fractionally the slower one at any setting, and **a 92×18 strip beside them draws both envelopes** on one time axis scaled to the longer of the two — the flash's spike above, the hold's ramp below, each marked at its own peak — so the two speeds can be judged by eye instead of by waiting for a dropout, and it **replays**: once per cycle (the axis' own length, e.g. 1.5 s, plus a ~0.9 s pause) a playhead runs across both lanes at the real speed — the finished shape drawn faint, the part already played bright, and a head sitting at the edge's current strength at that instant, so the flash spike and the hold ramp are *felt* as well as compared. Each stepper click **restarts the replay from its first frame** (painted synchronously, so the new speed is visible before the next animation frame) rather than leaving you waiting for the current cycle to end — the new length is what you see play. **RESET VIEW replays it as well**, so the restored `600 ms` / `1.5 s` shows itself instead of changing under a static drawing, and **so does picking a preset** — a preset is a whole setting recalled at once, and **it carries the cue speed too**, so the preview plays the timings it brought: NATURAL TUNE sets `800 ms` / `2.0 s`, HARD TUNE `500 ms` / `1.2 s`, POP POLISH the default `600 ms` / `1.5 s`, BROADCAST `900 ms` / `2.4 s`, ROBOT `300 ms` / `1.0 s` (a quantised correction gets a cue that snaps with it), WHISPER `1.1 s` / `2.8 s` (a quiet voice needs the longest look at its cue), AIR `700 ms` / `1.7 s`, and INIT puts the default back. **The field says so before the choice is made**: hovering (or focusing) the PRESET select opens a small plate under it, `CUE SPEED CARRIED BY EACH PRESET` and then one row per preset — `NATURAL TUNE  800 ms / 2.0 s`, `WHISPER  1.1 s / 2.8 s`, `USER  as saved` — built when the pointer arrives so it always quotes the presets as they are, with the values in the cue's own amber. The plate is a child of the rack rather than the field because the top bar clips its own overflow, it is positioned from the field's rect, and it is `pointer-events: none` and absolutely positioned, so it costs the 900 px layout nothing and never steals the click from the select. A saved USER preset keeps whatever cue speed it was saved with. The cue lives in its own field on the preset rather than in `params`, and is stripped before the params merge so it never reaches the audio graph; until the cue controls exist (the startup recall runs before them) the field is ignored and the cue restores from its own remembered value. **The replay also starts by itself the first time the panel is on screen** (an `IntersectionObserver` on the preview at half visibility, disconnected after the first sighting), so a new visitor sees the shapes move without touching a stepper, and a panel that sits below the fold spends its pass when it is scrolled to rather than before anyone looked. Under reduced motion nothing replays and the two shapes simply sit there finished. That pair takes a second line in the ENGINE header (296 px is not enough for title, switch and both), and the panel gives the 22 px back out of its own gaps and padding so the page stays exactly 900, so a note that is not coming back feels like something settling on the take rather than one more dropout flashing past. Under reduced motion both hold a steady edge (no animation) and only their duration tells them apart. |
| **MASTER** (footer) | input trim ±24 dB, dry/wet mix, output trim ±24 dB, monitor level — **faders, not knobs, like everything else that is continuous** — **bypass**, **limiter** (−1 dBFS ceiling) with its live gain-reduction readout. |
| **REC** (footer) | records the processed vocal to a **48 kHz mono 16-bit WAV**, with a running timer; stopping downloads the take as `voxatl-take-<timestamp>.wav` and leaves a **SAVE** link for a second copy. The tap sits after the whole chain and before the monitor gain, so the file is the processed signal at unity, not whatever you are monitoring at. Capped at 5 minutes. |
| **PRESETS** (header) | INIT, NATURAL TUNE, HARD TUNE, POP POLISH, BROADCAST, ROBOT, WHISPER, AIR — and **the three character presets say what they are in their settings**: **ROBOT** is the hardest thing in the list, `100%` strength with a `0.4 ms` glide (every other preset walks the pitch in), the de-esser's range cut to `4 dB`, and a cue that snaps with it (`300 ms` / `1.0 s`); **WHISPER** is built for a voice that is barely there — `+10 dB` input, `50%` strength, a `40 ms` glide, the de-esser moved up to `8 kHz` (`-38 dB`, `8 dB` range), a `-4 dB` cut at `110 Hz` under a `+3 dB` lift at `350 Hz` and `+2 dB` at `3.5 kHz`, and the slowest cue of the set (`1.1 s` / `2.8 s`); **AIR** leaves the tuner and the de-esser at their defaults and works the top of the spectrum instead — `+4 dB` at `12 kHz` (Q `0.6`), `+1.5 dB` at `4 kHz`, `-1 dB` and `-1.5 dB` trims at `90` and `500 Hz`, all four bands at `2–2.5:1` — with a cue a little quicker than default (`700 ms` / `1.7 s`); **SAVE** stores the whole panel as `USER` in localStorage; **A/B** stores the current settings as A, then as B, then flip-flops between them, so you can compare a tweak against where you started — and **where you left the panel is remembered**, like the roll's switches: the preset last picked (`voxatl.preset.last`) and both A/B sides plus which one was live (`voxatl.ab`) come back on reload, with the panel on the live A/B side if there is one, since that is the sound that was on screen (and the PRESET dropdown still shows the preset you picked, as it did before the reload). |

Knobs: drag vertically, **shift** for fine, wheel to nudge, double-click to reset.
Faders: click anywhere on the track to jump there, drag to ride the value, wheel
or arrow keys to nudge, double-click to reset.
Shortcuts: **space** engages/stops, **B** toggles bypass, **L** toggles the limiter.

Type: the wordmark and the accents use Permanent Marker — the same face the
plug-in's editor draws — and panel headings use Bangers, both vendored in
`assets/fonts` (OFL 1.1 / Apache 2.0 licences included) so the plugin needs no
network access.

## DSP notes

- **Pitch detection** — NSDF at 512-sample hop on a 2×-decimated window
  (65 Hz–1 kHz), parabolic lag interpolation, earliest-peak selection to reject
  octave errors. The autocorrelation itself is done **through the FFT**: the
  frame is zero-padded to 2048 samples, its power spectrum transformed back, and
  the first 1024 lags are then exactly `Σ x[i]·x[i+lag]` — two transforms instead
  of ~350 strided dot products, agreeing with the brute-force sum to 2e-7 of the
  frame energy.
- **Pitch shifting** — pitch-synchronous dual-grain delay line with
  complementary sin²/cos² windows; grain length sets the latency mode
  (512/1024/2048 frames ≈ 10.7 / 21.3 / 42.7 ms at 48 kHz). Retune speed is a
  one-pole glide on the correction in cents, so 0.35 ms reads as hard-tuned and
  200 ms as a natural glide; the shifter's own ratio adds a ~3.5 ms constant at
  48 kHz, small enough that the setting is not buried under the old ~17 ms, but
  the analysis hop is still the floor at the fast end.
- **Parametric EQ** — four RBJ peaking biquads ahead of the compressor, one per
  band, ±18 dB with Q 0.3–6. At 0 dB gain the coefficients reduce to b == a, so
  a flat band is exactly unity and the chain stays transparent. The curve in the
  display is evaluated from the same coefficient maths as the filter, so the
  picture is the response you hear.
- **Solo** — the LR4 crossover tree already isolates each band, so solo simply
  hands that band's post-compression signal to the output and leaves the
  floating cuts out of it. Works with the compressor switched off too.
- **De-esser** — LR4 split, 0.4 ms / 55 ms peak detector driving gain on the
  high band only, so the vocal body is untouched.
- **Multiband** — three LR4 splits into four bands, stereo-linked peak
  detectors, per-band makeup; the two floating bands are bandpass-detected
  dynamic bell cuts riding on the summed signal.
- **Formant preservation** — an STFT stage after the shifter (1024-point FFT,
  75% overlap, Hann) takes a peak-picked spectral envelope, re-reads it at
  `f / factor` and applies the ratio as a real, phase-preserving gain, where
  `factor = 2^(semis/12) / shifterRatio`. The `1 / ratio` term holds the
  formants still while the tuner moves the pitch; the semitone control moves
  them independently (a Little-AlterBoy-style character change). It adds
  1024 samples ≈ 21 ms of latency, reported in the header, and the dry path is
  delayed to match so the mix stays aligned. The frame is transformed **once per
  channel** — the mono spectrum the envelope needs is the mean of the two, which
  is a linear operation on spectra, so the separate mono transform is gone — and
  those same two spectra are what the de-esser's sibilance readout borrows. A
  frame now costs two forward transforms and two inverse ones instead of three
  and two, and the de-esser's eight bandpass filters per sample are replaced by
  a few hundred tapered bins per hop.
- **Tuning stability** — the target is always the nearest actual semitone, so
  a note outside the key is followed where it was sung (C♯4 in C major stays
  C♯4, not C4 or D4); the key/scale only decides an exact tie (within 0.1 cent
  of the midpoint). A ~70 ms unvoiced
  hold keeps the correction through consonants instead of releasing and gliding
  back in.
- **Oversampling** — 31-tap windowed-sinc halfband FIR (Blackman), polyphase
  interpolation up and FIR + decimate down, wrapping the multiband stage.
- **Metering** — the IN and OUT meters carry a peak-hold marker (holds 1.2 s,
  then falls 20 dB/s) with a numeric dBFS readout, plus a **LUFS-S** short-term
  loudness figure: K-weighted (BS.1770 filter shapes, derived at the running
  sample rate) over a 3 s window, reported **mono-equivalent** so it matches a
  mono export. A 0.4 FS 1 kHz tone reads ≈ −11.2 LUFS-S, and −6 dB of output
  trim moves it by exactly 6 LU — that is the calibration the self-test pins.
- **Recording** — a small `take-recorder` AudioWorklet taps the analyser node
  (after the chain, before the monitor gain) and posts 8192-sample chunks; a
  `stop` message flushes the partial buffer and answers `done`, so the take ends
  on the exact sample. Stop encodes everything to a 16-bit mono WAV in memory —
  no server, no encoder dependency.
- **Sibilance readout** — four bandpasses at 1.15 / 1.6 / 2.2 / 3.0× the
  crossover (Q 2.6) run on the split signal; their smoothed energies give the
  bar profile, and the energy-weighted geometric mean of the band centres is the
  BITE frequency. Accuracy in the band is within about ±7 % (a 7 kHz tone under a
  6 kHz crossover reads 7.45 kHz). Content below the crossover still shows up in
  the lowest sub-band, so the reading bottoms out near 1.15× the crossover
  rather than following it down — below the split point nothing is being
  de-essed anyway.
- **Mix / bypass** — the dry path runs through its own delay line set to the
  shifter's nominal delay (grain + 1, plus the formant stage's 1024 samples when
  it is on), so dry and wet are *timed* together. A granular shifter's delay is
  still time-varying, so a 50% mix does not sum perfectly: measured on a 440 Hz
  tone it loses about 8 dB, identical whether the formant stage is in or out.
  Treat MIX as a blend, not a parallel clean path.
- **Limiter** — instant attack, ~1.4 s release on a shared stereo gain, −1 dBFS
  ceiling, after the output trim.
- All audio-callback code is allocation free and coefficients only recompute
  when a control moves.

## Verification

**RESET VIEW** in the footer puts every remembered panel setting back in one click, **in place and without reloading** — the button says `RESET OK` for a moment afterwards — or **`NO CHANGES`** when the view was already at its defaults — answering in both cases rather than claiming work it did not do, and keeping its width either way (so nothing in the footer reflows) — and **its tooltip answers the same question before the click**: recomputed as the pointer arrives (and after each reset), it either says that everything is already at its default (that the click would change nothing and the button would say `NO CHANGES`) or **names what is waiting** with its live value. That list gets its **own plate rather than a `title` attribute** — a native tooltip cannot be relied on to wrap a long list, and one line per setting is the readable shape — so the tooltip is an absolutely positioned 336 px mono plate above the button (8.5 px on the 12.75 px rhythm of the legend, an amber `·` per row, costing the layout no height), with a lead line, a `WAITING TO BE RESET` head, then one row each: `CUE on`, `scale highlight off`, `lock log open`, `settle 120 ms`, `splits ‹C4› · ‹F4›`, `cue 700 ms / 1.5 s`, `EQ face closed`, `last preset`, `A/B slots`. The same plate opens on **keyboard focus**, and **every control that can take the focus wears the same visible focus ring while it holds it** — a 1 px amber outline (`#ffd23d`) 2 px outside the control, plus a soft halo, on buttons, **faders** (which keep their own track glow as well), **toggles**, the **› ‹ steppers**, the EQ's **band chips and face switches**, the lock log's **COPY / CLEAR / CLOSE** and the **selects** — all 59 of the panel's focusable controls, so tabbing through it is never invisible, including the 19 faders and 9 toggles that are not buttons at all. **The panel's own shortcuts stay out of a focused control's way**: Space still engages or stops the microphone when nothing is focused, but once the focus is on a button, a fader, a select or any other interactive element it is left alone — Space is how a focused button is pressed, and the shortcut used to swallow it, so pressing Space on a focus ring started the mic instead of activating what was under it. The shortcut is skipped whenever the focused element is a `button`, link, `[role=slider]`, `[tabindex]` or contenteditable. There is no knob mounted anywhere (the EQ reads and nudges every exact value on its digital face, by design), but the kit's knob carries the same ring and its own arrow-key nudge, so it cannot become the one control that takes the focus without showing it and this tooltip is reachable without a pointer. The input modality is tracked by hand (any key press marks keyboard, a pointer press marks pointer) rather than left to `:focus-visible` alone, so the ring and the plate can never disagree about whether a keyboard put the focus there: one delegated `focusin`/`focusout` pair gives every `.btn` its `is-keyfocus` class, a pointer press strips it from whatever held it, and a pointer-focused button never gets it. Escape closes the plate while the ring stays, a pointer press drops the ring, and leaving the button takes both away. It hides on leave, blur, Escape and on the click itself (where the button's own `RESET OK` / `NO CHANGES` is the reply), so the hover answers *what* a reset would undo and not merely that something would be undone, because nothing else on screen moves when the click lands — so a take in progress keeps its trace, its lock log and its audio graph. Each control is reset through the same setter the UI itself uses (visuals, stored value and audio cannot disagree): the scale highlight back on, the cue off, the lock log closed, the settle at 110 ms, the register edges at B3/F4, the cue speed at 600 ms / 1.5 s, the EQ face open — then every toggle and select is re-synced from that state. The two keys with no live control (`voxatl.preset.last`, `voxatl.ab`) are removed outright, so the next load opens a default preset and empty A/B slots; the rest are rewritten with their defaults. A saved USER preset and the run's stability totals are kept: those are content, not view (RESET beside the stability figure clears the totals).

Click **RUN SELF-TEST** in the footer. It renders test tones through the real
worklet in an `OfflineAudioContext` and measures 29 checks: nearest-note pitch
accuracy (including a note outside the key), pitch-stage bypass, de-esser
high/low ratios, where the sibilance readout places a 7 kHz and a 10.5 kHz
bite, low-band compression, other-band transparency, crossover unity, 4×
oversampling gain flatness, telemetry/latency,
0% mix returning dry, module bypass, input and output trim accuracy, the limiter
ceiling, EQ boost/cut accuracy at 1 kHz, EQ selectivity at 100 Hz, band-solo
isolation, formant peak movement (0 / ±12 st) and that formants do not disturb
tuning, LUFS-S calibration (absolute level and 6 LU per 6 dB of trim), and
NaN/runaway safety.

That run is not only a button. `tools/selftest_check.py` drives the same
`runDSPChecks` in headless Chrome as part of packaging, so the figure above is one
a run produced — not a count of `add(` calls — and any failing check stops the
image with its name. It takes about 25 s and is recorded with the other checks.

## CPU and latency

What the chain costs, measured by rendering 2 s of a moving 220 Hz tone through
the real worklet in an `OfflineAudioContext` at 48 kHz stereo and comparing the
render time with the audio length (so 100 % = one whole core for one instance).
This was on a 2019 Intel MacBook in Chrome, i.e. a slow end of the range:

| Chain | Share of one core |
| --- | --- |
| everything on, 2× oversampling | ~59 % |
| formant off | ~42 % |
| multiband at 1× instead of 2× | ~50 % |

So on this machine the defaults leave roughly 40 % of a core free, and an Apple
silicon laptop has several times that headroom. The two things that cost the most
are the formant stage (a 1024-point STFT every 256 samples, ~17 points) and the
multiband's 2× oversampling (~9 points); the de-esser makes up most of the rest.

The pitch detector's autocorrelation used to be the third cost — one correlating
sum per lag. It now runs through the FFT (see **DSP notes**), which took the same
4 s render in this same harness from **2566 ms to 2122 ms** (median of three
each: 64 % → 53 % of a core), and the correlation step on its own from **3.8 ms
to 0.87 ms** per analysis at the 93.8 Hz analysis rate — 4.4× on the part that
changed, so pitch tracking no longer shows up next to the formant stage.

The same stage shares its frame with the de-esser: measured in an interleaved
A/B (4 s render, pitching off, formant + de-ess on, timed around
`startRendering` only), **1334 ms → 1164 ms** for the same audio in this
session's Chrome, i.e. ~13 % less, or about 4 points of a core — two runs in
opposite order put it at 14.6 % and 11 %, and the spread across repeats was
under 5 %.

Latency is fixed by the grain length and the blocksize, not by the CPU load. It
is the same in milliseconds at any sample rate, and the header readout adds the
browser's own `baseLatency` + `outputLatency` on top (5–20 ms on a laptop):

| LATENCY | pitch chain | with FORMANT |
| --- | --- | --- |
| LOW | 13.3 ms | 34.7 ms |
| NORMAL | 24.0 ms | 45.3 ms |
| HIGH | 45.3 ms | 66.7 ms |

The formant stage always adds one 1024-sample frame (21.3 ms), so if you want the
lowest possible monitoring latency switch FORMANT off; if you want the smallest
CPU load, do the same and drop OVERSAMPLE to 1×.

## Known limits

- Pitch shifting is monophonic and time-domain: strong consonants and wide
  vibrato show the usual granular artefacts.
- Mic latency is bounded by the browser/OS buffer plus the grain length shown in
  the header; the app cannot set the hardware buffer size.
- 4× oversampling multiplies the multiband CPU cost — use 2× on older machines.
- Bypass still runs the DSP internally and only swaps the output to the delayed
  dry path (cheap to implement, not a CPU-saving bypass).
- Presets, the last preset picked and both A/B slots are kept in localStorage, so a reload comes back on the sound that was on screen. A slot is a full copy of the panel (~2 KB each), stored when it is written.
- Formant shifting is a magnitude-envelope warp, not a full spectral
  transposition: wide settings (±12 st) move the envelope decisively, while
  small shifts of a few semitones only partially compensate. Auto-tune itself
  moves pitch by at most ±50 cents (±3%), where the formant drag is inaudible.
- The four EQ bells have their own frequencies; they are independent of the
  compressor's crossover points (the vertical dashed ticks and the shaded
  reduction zones still follow the crossovers).
