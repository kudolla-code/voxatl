# Loading the AU in Logic Pro X and GarageBand — manual checklist

`host_test` loads both bundles through JUCE and `auval` proves macOS can
instantiate the Audio Unit, but neither opens it in a real host: the AU scans
recorded on this machine report `au_instanceCount = 0`, which means the plug-in
was found and offered, never inserted. This is the pass that closes that gap. It
needs a person, a pair of ears and about twenty minutes; record what you see in
the sheet at the end so the README can stop calling it unverified.

The two hosts installed here, read from each app's `Info.plist`:

| host | version | build |
| --- | --- | --- |
| `/Applications/Logic Pro X.app` | 11.0.1 | 6029 |
| `/Applications/GarageBand.app` | 10.4.11 | 5961 |

The plug-in as the hosts see it:

| | |
| --- | --- |
| AudioComponent | `aufx` / `Vx01` / `VxAt` |
| registered name | `VoxAtl: VoxAtl` |
| bundle identifier | `local.voxatl.plugin` |
| installed AU | `~/Library/Audio/Plug-Ins/Components/VoxAtl.component` |
| latency, 48 kHz, NORMAL | 2049 samples (42.7 ms) |

Both hosts group their Audio Units menus by the manufacturer code, so look for
**VxAt** and then **VoxAtl: VoxAtl**. (An older install note in
`dist/stage/READ ME FIRST.txt` says the manufacturer reads `VoxAtl`; if a menu
shows that at the top level it is the same entry — the registration itself is
`VxAt`.)

## Step 0 — install this tree's build first

The copy already installed here is older than the tree: the binary in
`~/Library/…/VoxAtl.component` is dated 01:05 today, the build in
`native/build` 11:59. A host caches the bundle it validated, so testing the
installed copy would test an older plug-in than the source in front of you.

Quit Logic and GarageBand first if either is open. Then, from the project root:

```bash
python3 -m cmake --build native/build --target VoxAtl_AU VoxAtl_VST3 -j 8
rm -rf dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3
cp -R native/build/VoxAtl_artefacts/Release/AU/VoxAtl.component \
      native/build/VoxAtl_artefacts/Release/VST3/VoxAtl.vst3 dist/plugins/
codesign --force --sign - dist/plugins/VoxAtl.component
codesign --force --sign - dist/plugins/VoxAtl.vst3
bash tools/install-plugins.sh dist/plugins
```

The two `codesign` lines are not optional. The CMake build leaves the bundles
**unsigned** (`codesign -dv` on a fresh build says "code object is not signed at
all"), and macOS 14 does not list an unsigned Audio Unit with its registrar at
all. `--sign -` is the ad-hoc signature `tools/build-dmg.sh` uses on a machine
with no Developer ID.

`tools/install-plugins.sh` removes the old bundle rather than copying over it,
clears the quarantine flag, restarts `AudioComponentRegistrar` so a host re-reads
its AU list, and runs `auval` on the copy it just made. It should end with:

```
auval: AU VALIDATION SUCCEEDED
```

`tools/build-dmg.sh` performs all of this itself, signing the bundles and running
`auval` the same way, so the commands above are for when you want to install a
build by hand rather than through the image. Its `chain_test` step includes the
zipper-noise measurement, which passes now that the trims and the band constants
are smoothed per sample; that check was red when this list was written.

## Logic Pro X 11.0.1

1. [ ] **File → New → Empty Project** (or open an existing one). Keep 48 kHz for
       the first pass.
2. [ ] Add an audio track (**Track → New Audio Track**) and put something on it —
       record a few seconds, or drag an audio file onto the timeline.
3. [ ] Open the channel strip: press **X** for the Mixer, or use the Inspector.
4. [ ] Click an empty **insert slot** → **Audio FX** → **Audio Units** →
       **VxAt** → **VoxAtl: VoxAtl**.
5. [ ] **Expected:** the plug-in window opens, the slot reads `VoxAtl: VoxAtl`,
       and the rack draws at its 1240×831 aspect — top bar, pitch, de-esser,
       bands, engine, meters — with no clipped or missing text.
6. [ ] Play. **Expected:** audio passes and the panel's meters move (input and
       output peaks, the six gain-reduction rows).
7. [ ] Drag **Strength** and then **Mix**, playing between changes.
       **Expected:** the sound changes and the value Logic shows for that
       parameter matches the panel.
8. [ ] Click **BYPASS** on the panel, then release it. **Expected:** dry, then
       processed again — this also proves the parameter reaches the audio thread.
9. [ ] Read the latency: the panel's LATENCY figure, against the 2049 samples
       (42.7 ms) expected at 48 kHz in NORMAL mode. Logic compensates
       automatically, so the check is that the figure is the expected one and
       that a dry/wet comparison shows no comb filtering.
10. [ ] **Save** (⌘S), **quit** Logic, reopen the project. **Expected:** every
        parameter comes back, the editor reopens at the same size, the slot still
        reads `VoxAtl: VoxAtl`.
11. [ ] Bounce (**File → Bounce → Project or Section**) and listen to the file:
        no click at the start, no dropout, the correction audible on a sung note.
12. [ ] Repeat steps 5–9 in a **44.1 kHz** project and a **96 kHz** project
        (**File → Project Settings → Audio**).
        **Expected:** the plug-in reloads at the new rate, tracking stays
        correct, and no track goes silent (a NaN in the chain silences it).

## GarageBand 10.4.11

GarageBand exposes Audio Unit **effects** only, which is what this plug-in is
(`aufx`). Its insert slots are in Smart Controls, not in a mixer.

1. [ ] **File → New → Empty Project**, choose the **Audio** (voice) track type,
       48 kHz.
2. [ ] Select the track and press **B** to open **Smart Controls**.
3. [ ] In the plug-in area of that pane (the strip under the track controls,
       above the EQ) click an empty **plug-in slot** → **Audio Units** →
       **VxAt** → **VoxAtl: VoxAtl**.
4. [ ] If `VxAt` is missing from that menu: quit GarageBand, run
       `killall -9 AudioComponentRegistrar`, reopen GarageBand. It reads the AU
       list once, at launch, and an empty bundle cache hides a fresh install.
5. [ ] **Expected:** the plug-in window opens and draws exactly as it did in
       Logic (step 5 above).
6. [ ] Record or play a few seconds. **Expected:** audio passes and the meters
       move.
7. [ ] Change **Strength** and **Mix**, and toggle **BYPASS**. **Expected:** the
       sound follows each change.
8. [ ] **File → Save As…**, quit, reopen. **Expected:** the insert is still on the
       track and every parameter is restored.
9. [ ] **Share → Export Song to Disk** and listen to the exported file.

## Record the result

Fill this in — `ok` or `fail` per cell, with the exact message for any failure —
and this file can quote the run instead of asking for one.

| check | Logic 11.0.1 | GarageBand 10.4.11 |
| --- | --- | --- |
| AU appears under VxAt | | |
| window opens and draws correctly | | |
| audio passes, meters move | | |
| parameter edit audible | | |
| BYPASS audible | | |
| latency as expected | | |
| save → reopen restores everything | | |
| bounce / export clean | | |
| 44.1 kHz project | | |
| 96 kHz project | | |

Date: ____________  Machine: ____________

## If something fails, capture this

- `auval -v aufx Vx01 VxAt` — the whole report, not the tail; it ends in
  `AU VALIDATION SUCCEEDED` when macOS can load the bundle at all.
- `codesign --verify --strict --verbose=1 ~/Library/Audio/Plug-Ins/Components/VoxAtl.component`
  and `plutil -p …/VoxAtl.component/Contents/Info.plist` (the `AudioComponents`
  entry is what a host reads).
- Host logs, which name the component it asked for and whether it instantiated:
  `log show --last 5m --predicate 'process CONTAINS "AUHostingService"'`
  (Logic hosts Audio Units out of process; GarageBand's AU list comes from
  `AudioComponentRegistrar`, so `log show --last 5m --predicate 'process == "AudioComponentRegistrar"'`
  covers the "not listed" case).
- A crash report from `~/Library/Logs/DiagnosticReports/`, and the plug-in
  window itself if it draws wrongly — that is the one claim `auval`, `host_test`
  and `editor_snapshot` cannot make, because none of them shows the panel inside
  a host.
