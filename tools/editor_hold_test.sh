#!/usr/bin/env bash
# The rule the shipped editor is held to, on pictures this suite draws itself.
#
#     bash tools/editor_hold_test.sh        (exit 0 = every check passed)
#
# native/Tests/plugin_editor_capture.mm holds a live capture of a built AU's
# editor to a checked-in shot with two numbers: a cell of a sixteenth-by-sixteenth
# grid of means counts as moved when it differs by more than 24 of 255, and at
# most two cells may be past that. Both were measured on this tree's bundle — the
# right shot left none (worst 5), another window state at the same size left 14 —
# and a number measured once, on one machine, is a claim rather than a gate. So
# the tool compares two files when asked, with no bundle and no window:
#
#     plugin_editor_capture --hold <live.png> <checked-in.png> [<diff.png>]
#
# and this suite drives that mode on pictures whose every cell it sets: a copy of
# itself; one cell moved by 8, by 24 and by 25 of 255, which are the step either
# side of the threshold and the step on it; a change the grid smooths to two
# moved cells, which is the last that passes; one that reaches three, which does
# not; a moved region and a picture of something else; and a live capture at half
# the shot's size, which is refused as different geometry rather than rescaled
# away — the capture pins its opening to the shot's own size. Its --timeout-test
# mode drives the real wait branch with a plain component and a probe clock: at
# 5000 ms both bounded waits fail with exit 7 and their sizes named, one
# millisecond before it a wait still waiting exits 1 and names its elapsed time,
# and one already at its target exits 0, all without a window or a sleep. Its
# --zoom-target-test asks the same zoom-out lookup and click path where it
# clicks on a nested, transformed tree, so the live capture cannot drift back to
# a remembered point.
#
# A capture in a window needs a display, and a runner may not have one — the rule
# would then go untested wherever the capture skips. This needs no display, no
# Audio Unit and no checked-in shot, so the packaging job runs it beside the
# capture it guards. The counts below come from JUCE's own resampler, which is the
# same arithmetic on every machine; a change to it fails here rather than moving
# what the shipped editor is compared against.
set -u

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$root/tools/keep-logs.sh"

checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\neditor hold  %d checks, %d failures\n' "$checks" "$failures"; }
expect() { # expect <what> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"
    else fail "$1 (expected '$2', got '$3')"; fi
}
has() { # has <what> <needle> <haystack>
    case "$3" in
        *"$2"*) ok "$1" ;;
        *) fail "$1 (no '$2' in: $(printf '%s' "$3" | tr '\n' '|'))" ;;
    esac
}

# Resolved, because the tool prints the path it was given and a TMPDIR with a
# trailing slash would otherwise compare a doubled one against a single.
work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-editor-hold.XXXXXX")" && pwd)"
trap 'keep_logs_if_failed "$failures" "$work"; rm -rf "$work"' EXIT

# The binary the packaging run builds, or one a configured tree can make. A bare
# checkout is told which command to run rather than passing on nothing.
app="plugin_editor_capture_artefacts/Release/plugin_editor_capture.app/Contents/MacOS/plugin_editor_capture"
bin="${VOXATL_PLUGIN_EDITOR_CAPTURE:-}"
if [ -z "$bin" ]; then
    for cand in "$root/native/build/$app" \
                "$root/native/build/${app/Release/Debug}"; do
        [ -x "$cand" ] && { bin="$cand"; break; }
    done
fi
if [ -z "$bin" ] && [ -f "$root/native/build/CMakeCache.txt" ] && command -v python3 >/dev/null 2>&1; then
    ( cd "$root" && python3 -m cmake --build native/build --target plugin_editor_capture ) \
        > "$work/build.log" 2>&1 || true
    [ -x "$root/native/build/$app" ] && bin="$root/native/build/$app"
fi
if [ -z "$bin" ]; then
    fail "there is no plugin_editor_capture binary: build one with \`python3 -m cmake --build native/build --target plugin_editor_capture\`, or point VOXATL_PLUGIN_EDITOR_CAPTURE at one"
    summary
    exit 1
fi

# The pictures, drawn here rather than checked in: 256x160 is sixteen grid cells
# across and ten down, so every cell of the shot sits on one 16x16 block of one
# colour. Python writes the PNGs — standard library only, so a runner with
# nothing installed can still make them.
cat > "$work/png.py" <<'PY'
import os, struct, sys, zlib

W, H, CELL = 256, 160, 16


def colour(cx, cy):
    b = cx + 17 * cy
    return ((20 + 37 * b) % 200, (30 + 11 * b) % 200, (25 + 53 * b) % 200)


def write(path, w=W, h=H, moved=None, step=1, invert=False):
    moved = moved or {}
    rows = []
    for y in range(h):
        row = bytearray(b"\x00")
        for x in range(w):
            cx, cy = (x * step) // CELL, (y * step) // CELL
            r, g, b = colour(cx, cy)
            if invert:
                r, g, b = 200 - r, 200 - g, 200 - b
            d = moved.get((cx, cy), 0)
            row += bytes((min(255, r + d), min(255, g + d), min(255, b + d)))
        rows.append(bytes(row))
    raw = b"".join(rows)

    def chunk(kind, data):
        return (struct.pack(">I", len(data)) + kind + data
                + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF))

    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)
    with open(path, "wb") as fh:
        fh.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr)
                 + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


out = sys.argv[1]
write(os.path.join(out, "base.png"))
write(os.path.join(out, "faint.png"), moved={(2, 2): 16})
write(os.path.join(out, "on-step.png"), moved={(2, 2): 50})
write(os.path.join(out, "past-step.png"), moved={(2, 2): 52})
write(os.path.join(out, "two.png"), moved={(2, 2): 120})
write(os.path.join(out, "three.png"), moved={(2, 2): 150})
write(os.path.join(out, "region.png"),
      moved={(x, y): 30 for x in range(1, 4) for y in range(1, 4)})
write(os.path.join(out, "other.png"), invert=True)
write(os.path.join(out, "half.png"), w=W // 2, h=H // 2, step=2)
PY
cat > "$work/check_diff.py" <<'PY'
import struct, sys, zlib

path = sys.argv[1]
data = open(path, "rb").read()
assert data[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"
pos, idat = 8, b""
w = h = depth = ctype = None
while pos < len(data):
    length = struct.unpack(">I", data[pos:pos + 4])[0]
    kind = data[pos + 4:pos + 8]
    chunk = data[pos + 8:pos + 8 + length]
    pos += 12 + length
    if kind == b"IHDR":
        w, h, depth, ctype, _, _, _ = struct.unpack(">IIBBBBB", chunk)
    elif kind == b"IDAT":
        idat += chunk
assert depth == 8 and ctype in (2, 6), f"unexpected PNG format {depth}/{ctype}"
bpp = 3 if ctype == 2 else 4
stride = w * bpp
raw = zlib.decompress(idat)
rows, prev, p = [], bytearray(stride), 0
for _ in range(h):
    ft = raw[p]
    p += 1
    row = bytearray(raw[p:p + stride])
    p += stride
    for i in range(stride):
        a = row[i - bpp] if i >= bpp else 0
        b = prev[i]
        c = prev[i - bpp] if i >= bpp else 0
        if ft == 1:
            row[i] = (row[i] + a) & 255
        elif ft == 2:
            row[i] = (row[i] + b) & 255
        elif ft == 3:
            row[i] = (row[i] + ((a + b) >> 1)) & 255
        elif ft == 4:
            pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
            pr = a if pa <= pb and pa <= pc else (b if pb <= pc else c)
            row[i] = (row[i] + pr) & 255
        elif ft != 0:
            raise ValueError(f"bad filter {ft}")
    rows.append(row)
    prev = row

def pixel(x, y):
    return tuple(rows[y][x * bpp:x * bpp + 3])

assert (w, h) == (256, 160), f"size is {w}x{h}"
changed = pixel(40, 40)
unchanged = pixel(8, 8)
assert changed == (255, 0, 0), f"changed cell is {changed}, not bright red"
assert max(unchanged) <= 60, f"unchanged cell is {unchanged}, not dimmed"
print(f"{w}x{h} changed {changed}, unchanged {unchanged}")
PY
if command -v python3 >/dev/null 2>&1 && python3 "$work/png.py" "$work" > "$work/png.log" 2>&1; then
    ok "the suite's pictures are on disk: a 16x10 grid of one colour per cell"
else
    fail "the pictures could not be drawn with python3, so the rule cannot be asked: $(tail -2 "$work/png.log" 2>/dev/null | tr '\n' '|')"
    summary
    exit 1
fi
cells=160

hold() { # hold <live> <shot> -> hold_rc and hold_out
    hold_out="$("$bin" --hold "$1" "$2" 2>&1)"
    hold_rc=$?
}

# 1. The same picture twice: the comparison agrees with itself before it is asked
#    to disagree, which is what a broken reader fails first.
hold "$work/base.png" "$work/base.png"
expect "a shot held to itself matches" 0 "$hold_rc"
has "and every cell is counted, none of them moved" \
    "held to base.png: 0 of $cells cells differ by a visible step (worst 0 of 255)" "$hold_out"

# 2. A cell moved by 8 of 255: a difference the grid does not call visible, so the
#    picture passes and the step is not counted. The grid is what keeps a
#    resample's edge noise from failing a good capture, and this is that rule.
hold "$work/faint.png" "$work/base.png"
expect "a cell moved by 8 of 255 still matches" 0 "$hold_rc"
has "and it is not counted, though the worst step is 8" \
    "(worst 8 of 255)" "$hold_out"

# 3. The threshold itself, from both sides: 24 of 255 is not past the step (the
#    comparison is a strict `>`), and 25 is. One is the largest step a picture can
#    carry and still pass; the other is the smallest it cannot.
hold "$work/on-step.png" "$work/base.png"
expect "a cell whose worst step is exactly 24 of 255 still matches" 0 "$hold_rc"
has "and it is not counted as a moved cell" \
    "0 of $cells cells differ by a visible step (worst 24 of 255)" "$hold_out"
hold "$work/past-step.png" "$work/base.png"
expect "a cell whose worst step is 25 of 255 matches, one moved cell being allowed" 0 "$hold_rc"
has "and it is counted as one" \
    "1 of $cells cells differ by a visible step (worst 25 of 255)" "$hold_out"

# 4. Two moved cells: the last case that passes. The allowance is a number, not a
#    feeling, so the case on it and the case past it are both asked.
hold "$work/two.png" "$work/base.png"
expect "two moved cells still match" 0 "$hold_rc"
has "and the sentence says two" \
    "held to base.png: 2 of $cells cells differ by a visible step" "$hold_out"

# 5. Three moved cells: one past the allowance, which is the failure the packaging
#    job reports. It has to name the count, the limit and the picture, or the
#    reader cannot tell what moved.
hold "$work/three.png" "$work/base.png"
expect "three moved cells do not match" 3 "$hold_rc"
has "the failure names how many cells moved and the limit they passed" \
    "3 of $cells cells differ by a visible step (worst 72 of 255) against a limit of 2" "$hold_out"
has "and names the picture it compared" "The capture is $work/three.png" "$hold_out"

# 6. A region of nine cells moved by 30 of 255: what a panel that changed its
#    colour looks like. The interior cells take the full step and the edges part
#    of it, so four come out past it — the count is the grid's, not the pen's.
hold "$work/region.png" "$work/base.png"
expect "a region of nine cells moved by 30 does not match" 3 "$hold_rc"
has "and the cells it moved are counted, not the pixels it changed" \
    "4 of $cells cells differ by a visible step" "$hold_out"

# 7. A picture of something else: another editor, or the same one in another
#    window state, which is the case the grid exists for.
hold "$work/other.png" "$work/base.png"
expect "a picture of something else does not match" 3 "$hold_rc"

# 8. A live capture at half the shot's size: the opening is pinned to the shot's
#    grid, so a picture of another size is a geometry mismatch, not something to
#    rescale into a pass. Its own status names both sizes and says why.
hold "$work/half.png" "$work/base.png"
expect "a live capture at half the shot's size is refused as different geometry" 7 "$hold_rc"
has "and the refusal names the live size and the shot's" \
    "the live capture is 128x80 and the checked-in shot is 256x160" "$hold_out"
has "and says it does not rescale, because the capture is pinned to the shot" \
    "does not rescale" "$hold_out"
has "and says nothing was compared" "nothing was compared" "$hold_out"

# 9. The ways in that are not a comparison: hold with one file, hold with three,
#    a shot that is not a PNG, and a live capture that is not there. Each has its
#    own status, so a mistyped path cannot read as a mismatch or as a match. A
#    shot that cannot be read is 5, not 3: nothing was compared, and the packaging
#    step would otherwise say the editor draws something other than the shot.
"$bin" --hold "$work/base.png" > "$work/usage.log" 2>&1
expect "hold with one file is a usage error" 2 "$?"
has "and the usage names both ways in" "usage: plugin_editor_capture" "$(cat "$work/usage.log")"
"$bin" --hold "$work/base.png" "$work/base.png" extra another > "$work/usage2.log" 2>&1
expect "hold with two files too many is a usage error" 2 "$?"
printf 'not a picture\n' > "$work/notes.txt"
hold "$work/base.png" "$work/notes.txt"
expect "a shot that is not a PNG is refused as unreadable, not as a mismatch" 5 "$hold_rc"
has "and the sentence names the file it could not read" \
    "not a PNG the capture can be held to, so nothing was compared" "$hold_out"
has "and it says nothing was compared" "nothing was compared" "$hold_out"
hold "$work/missing.png" "$work/base.png"
expect "a live capture that is not there is a capture failure, not a mismatch" 1 "$hold_rc"

# 10. A mismatch can leave a picture for a person to look at: the same size as
#     the capture, the live window dimmed and the pixels past the visible step
#     bright red. A pass and a geometry refusal write no difference file, so a
#     stale or empty image is not uploaded as if there had been a comparison.
diff="$work/diff.png"
"$bin" --hold "$work/three.png" "$work/base.png" "$diff" > "$work/diff.log" 2>&1
expect "a mismatch with a difference path still fails" 3 "$?"
has "and says where it wrote the highlighted difference" \
    "wrote highlighted difference $diff" "$(cat "$work/diff.log")"
if [ -f "$diff" ] && python3 "$work/check_diff.py" "$diff" > "$work/diff-check.log" 2>&1; then
    ok "the difference image is the capture's size, red where it changed and dim elsewhere"
else
    fail "the difference image is missing or wrong: $(tail -1 "$work/diff-check.log" 2>/dev/null)"
fi
pass_diff="$work/pass-diff.png"
"$bin" --hold "$work/base.png" "$work/base.png" "$pass_diff" > "$work/pass-diff.log" 2>&1
expect "a pass with a difference path still matches" 0 "$?"
if [ ! -e "$pass_diff" ]; then
    ok "a pass writes no difference image"
else
    fail "a pass wrote a difference image"
fi
geo_diff="$work/geo-diff.png"
"$bin" --hold "$work/half.png" "$work/base.png" "$geo_diff" > "$work/geo-diff.log" 2>&1
expect "a geometry refusal with a difference path still exits 7" 7 "$?"
if [ ! -e "$geo_diff" ]; then
    ok "a geometry refusal writes no difference image to overlay"
else
    fail "a geometry refusal wrote a difference image"
fi

# 11. The bounded waits after the live capture starts a resize: with a plain
#     component that stays at 1240x831 and a probe clock at 5000 ms, both the
#     zoom-out wait and the VOXATL_EDITOR_RESIZE wait must fail at once with exit
#     7 and name the target, actual size, timeout and stage. One millisecond
#     before the limit, a wait still waiting must not time out: it names itself
#     and exits 1 instead of hanging. At that same point with the editor already
#     at the target size, the success branch must fire and exit 0.
"$bin" --timeout-test zoom > "$work/timeout-zoom.log" 2>&1
expect "a zoom-out wait that never reaches 992x665 fails with geometry status" 7 "$?"
has "and names the timeout, target and actual size" \
    "timed out after 5000 ms waiting for the zoom-out control through the host window to resize the editor to 992x665; it is still 1240x831" \
    "$(cat "$work/timeout-zoom.log")"
"$bin" --timeout-test resize > "$work/timeout-resize.log" 2>&1
expect "a resize wait that never reaches 620x415 fails with geometry status" 7 "$?"
has "and names the hook, timeout, target and actual size" \
    "timed out after 5000 ms waiting for the editor to resize to the pinned 620x415 scaled grid; it is still 1240x831 after VOXATL_EDITOR_RESIZE=620x415" \
    "$(cat "$work/timeout-resize.log")"
"$bin" --timeout-test zoom waiting > "$work/timeout-zoom-waiting.log" 2>&1
expect "a zoom-out wait one millisecond before 5000 ms does not reach the timeout branch" 1 "$?"
has "and names the wait and its elapsed time" \
    "the timeout test ended with the zoom-out control wait still waiting at 4999 of 5000 ms" \
    "$(cat "$work/timeout-zoom-waiting.log")"
if grep -Fq 'timed out after' "$work/timeout-zoom-waiting.log"; then
    fail "a zoom-out wait before 5000 ms reported a timeout"
else
    ok "a zoom-out wait before 5000 ms reports no timeout"
fi
"$bin" --timeout-test resize waiting > "$work/timeout-resize-waiting.log" 2>&1
expect "a resize wait one millisecond before 5000 ms does not reach the timeout branch" 1 "$?"
has "and names the wait and its elapsed time" \
    "the timeout test ended with the editor resize wait still waiting at 4999 of 5000 ms" \
    "$(cat "$work/timeout-resize-waiting.log")"
if grep -Fq 'timed out after' "$work/timeout-resize-waiting.log"; then
    fail "a resize wait before 5000 ms reported a timeout"
else
    ok "a resize wait before 5000 ms reports no timeout"
fi
"$bin" --timeout-test zoom success > "$work/timeout-zoom-success.log" 2>&1
expect "a zoom-out wait that reaches 992x665 before 5000 ms succeeds" 0 "$?"
has "and says the zoom-out control resized the editor" \
    "zoom-out control resized editor 1240x831 -> 992x665" "$(cat "$work/timeout-zoom-success.log")"
if grep -Fq 'timed out after' "$work/timeout-zoom-success.log"; then
    fail "a zoom-out success before 5000 ms reported a timeout"
else
    ok "a zoom-out success before 5000 ms reports no timeout"
fi
"$bin" --timeout-test resize success > "$work/timeout-resize-success.log" 2>&1
expect "a resize wait that reaches 620x415 before 5000 ms succeeds" 0 "$?"
has "and says the editor resized" "resized editor 620x415" "$(cat "$work/timeout-resize-success.log")"
if grep -Fq 'timed out after' "$work/timeout-resize-success.log"; then
    fail "a resize success before 5000 ms reported a timeout"
else
    ok "a resize success before 5000 ms reports no timeout"
fi
"$bin" --timeout-test bogus > "$work/timeout-usage.log" 2>&1
expect "an unknown timeout test stage is a usage error" 2 "$?"
has "and names the timeout test in the usage" \
    "plugin_editor_capture --timeout-test zoom|resize" "$(cat "$work/timeout-usage.log")"
"$bin" --timeout-test zoom bogus > "$work/timeout-case-usage.log" 2>&1
expect "an unknown timeout test case is a usage error" 2 "$?"
has "and names the timeout test cases in the usage" \
    "plugin_editor_capture --timeout-test zoom|resize [waiting|success]" "$(cat "$work/timeout-case-usage.log")"

# 12. The live capture clicks the top bar's `-` zoom chip at the centre of the
#     control it finds by component ID, not at a remembered point. The offscreen
#     check drives the same lookup on a nested tree, including a scaled and
#     translated wrapper, refuses a missing or hidden control, and covers the
#     hosted native-view report fallback and malformed reports.
"$bin" --zoom-target-test > "$work/zoom-target.log" 2>&1
expect "the offscreen zoom-out target check passes" 0 "$?"
has "and finds the nested control at its centre" \
    "finds a nested zoomOut control and its centre (1143.0,42.0)" \
    "$(cat "$work/zoom-target.log")"
has "and maps a scaled and translated control's centre" \
    "maps a scaled and translated zoomOut control to its visible centre (924.4,53.6)" \
    "$(cat "$work/zoom-target.log")"
has "and refuses a hidden zoomOut control" \
    "refuses an editor whose only zoomOut control is hidden (no visible component has the component ID \"zoomOut\")" \
    "$(cat "$work/zoom-target.log")"
has "and falls back to the native-view zoomOut report" \
    "falls back to the native-view zoomOut report and uses its centre (1143.0,42.0)" \
    "$(cat "$work/zoom-target.log")"
has "and refuses a malformed editor zoomOut report" \
    "refuses a malformed editor zoomOut report (the editor's zoomOut report is not four valid numbers)" \
    "$(cat "$work/zoom-target.log")"
has "and counts all five offscreen checks" \
    "zoom target  5 checks, 0 failures" "$(cat "$work/zoom-target.log")"
"$bin" --zoom-target-test extra > "$work/zoom-target-usage.log" 2>&1
expect "an extra argument after the zoom target test is a usage error" 2 "$?"
has "and names the zoom target test in the usage" \
    "plugin_editor_capture --zoom-target-test" "$(cat "$work/zoom-target-usage.log")"

summary
[ "$failures" -eq 0 ]
