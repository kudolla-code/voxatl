#!/usr/bin/env python3
"""Draw VoxAtl's app icon and write it as a 1024 px PNG.

No image library is available here, so the shapes are described as signed
distance fields and sampled per pixel with a one-pixel edge, and the PNG is
written by hand (zlib + struct). Two colours, the panel's own: the key gold and
a sea blue, on a transparent field — no plate behind them, so the mark sits on
whatever the icon is drawn over.

Usage: python3 tools/icon.py out.png [size]
"""

import math
import os
import struct
import sys
import zlib

GOLD = (247, 199, 62)
GOLD_LIT = (255, 228, 141)
GOLD_DEEP = (166, 116, 24)
SEA = (26, 126, 158)
SEA_LIT = (104, 202, 224)
SEA_DEEP = (10, 62, 86)


def clamp01(x):
    return 0.0 if x < 0 else 1.0 if x > 1 else x


def mix(a, b, k):
    return tuple(a[i] + (b[i] - a[i]) * k for i in range(3))


def sd_round_box(px, py, cx, cy, hw, hh, r):
    qx = abs(px - cx) - (hw - r)
    qy = abs(py - cy) - (hh - r)
    ax, ay = max(qx, 0.0), max(qy, 0.0)
    return math.hypot(ax, ay) + min(max(qx, qy), 0.0) - r


def sd_capsule(px, py, ax, ay, bx, by, r):
    pax, pay = px - ax, py - ay
    bax, bay = bx - ax, by - ay
    denom = bax * bax + bay * bay
    h = 0.0 if denom == 0 else clamp01((pax * bax + pay * bay) / denom)
    return math.hypot(pax - bax * h, pay - bay * h) - r


def coverage(d):
    """One-pixel edge: 1 inside, 0 outside, linear across the boundary."""
    return clamp01(0.5 - d)


def over(dst, src, a):
    return (dst[0] + (src[0] - dst[0]) * a,
            dst[1] + (src[1] - dst[1]) * a,
            dst[2] + (src[2] - dst[2]) * a,
            dst[3] + (1.0 - dst[3]) * a)


def render(size):
    s = size / 1024.0          # everything below is authored on a 1024 grid
    ring_cx, ring_cy = 512 * s, 466 * s
    ring_r, ring_t = 344 * s, 26 * s

    v_w = 120 * s
    top_y, foot_y = 262 * s, 676 * s
    arm_dx = 206 * s
    v_cx = 512 * s

    ticks = [(x, i % 2 == 0) for i, x in enumerate([322, 417, 512, 607, 702])]
    tick_y, tick_h, tick_w = 884 * s, 34 * s, 54 * s

    rows = []
    for y in range(size):
        py = y + 0.5
        row = bytearray()
        # both arms darken towards the foot, so a flat colour still has depth
        k = clamp01((py - top_y) / (foot_y - top_y))
        gold_arm = mix(GOLD_LIT, GOLD_DEEP, k)
        sea_arm = mix(SEA_LIT, SEA_DEEP, k)
        for x in range(size):
            px = x + 0.5
            col = (0.0, 0.0, 0.0, 0.0)

            # the halo ring: gold all the way round, sea blue where it climbs,
            # so the two-tone V has a two-tone ring behind it
            d_ring = abs(math.hypot(px - ring_cx, py - ring_cy) - ring_r) - ring_t / 2
            a_ring = coverage(d_ring)
            if a_ring > 0:
                ang = math.degrees(math.atan2(py - ring_cy, px - ring_cx))
                hot = 0.0
                if -156 <= ang <= -54:
                    hot = math.sin(((ang + 156) / 102) * math.pi) ** 0.7
                col = over(col, mix(mix(GOLD, GOLD_DEEP, 0.35), SEA, hot), a_ring)

            # the V: gold arm, sea-blue arm, round caps and a shared foot
            d_left = sd_capsule(px, py, v_cx - arm_dx, top_y, v_cx, foot_y, v_w / 2)
            d_right = sd_capsule(px, py, v_cx + arm_dx, top_y, v_cx, foot_y, v_w / 2)
            a_left, a_right = coverage(d_left), coverage(d_right)
            if a_left > 0:
                col = over(col, gold_arm, a_left)
            if a_right > 0:
                col = over(col, sea_arm, a_right)

            # the scale's notes, small enough to read as a keyboard at 32 px
            for tx, is_gold in ticks:
                d_tick = sd_round_box(px, py, tx * s, tick_y, tick_w / 2, tick_h / 2, tick_h / 2)
                a_tick = coverage(d_tick)
                if a_tick > 0:
                    col = over(col, GOLD if is_gold else SEA, a_tick)

            row += bytes((max(0, min(255, round(col[0]))),
                          max(0, min(255, round(col[1]))),
                          max(0, min(255, round(col[2]))),
                          max(0, min(255, round(col[3] * 255)))))
        rows.append(bytes(row))
    return rows


def write_png(path, rows, size):
    raw = b"".join(b"\x00" + r for r in rows)

    def chunk(tag, data):
        return (struct.pack(">I", len(data)) + tag + data
                + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF))

    png = (b"\x89PNG\r\n\x1a\n"
           + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0))
           + chunk(b"IDAT", zlib.compress(raw, 9))
           + chunk(b"IEND", b""))
    with open(path, "wb") as f:
        f.write(png)


def write_ico(path, png_path):
    """A one-image .ico: browsers accept a PNG payload inside the ICO header."""
    with open(png_path, "rb") as f:
        png = f.read()
    header = struct.pack("<HHH", 0, 1, 1)
    entry = struct.pack("<BBBBHHII", 32, 32, 0, 0, 1, 32, len(png), 22)
    with open(path, "wb") as f:
        f.write(header + entry + png)


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "icon.png"
    size = int(sys.argv[2]) if len(sys.argv) > 2 else 1024
    write_png(out, render(size), size)
    print(f"wrote {out} ({size}x{size})")
    if "--ico" in sys.argv:
        ico = sys.argv[sys.argv.index("--ico") + 1]
        tmp = out + ".32.png"
        write_png(tmp, render(32), 32)
        write_ico(ico, tmp)
        os.remove(tmp)
        print(f"wrote {ico} (32x32 ico)")
