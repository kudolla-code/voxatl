#!/usr/bin/env python3
"""Check the icon each bundle actually gets: what Finder reads, not just the key.

`CFBundleIconFile` is a name, and a name proves nothing. A bundle can set it to a
missing file, to an `.icns` with a header and no images in it, or leave it empty and
let Finder draw the generic application icon — and every one of those looks fine in
`plutil -p`, which is how an empty key can sit in a shipping build through a whole
round of checks that only ever asked whether the key existed.

This resolves the key the way Finder does and then reads the file it lands on:

    python3 tools/icon_check.py dist/stage/VoxAtl.app dist/plugins/VoxAtl.component

Then it compares what it decoded against the tree's `dist/icon/VoxAtl.iconset`: a
bundle can name a perfectly good `.icns` that holds a *different* drawing — an old
mark, a recoloured one, a placeholder — and that is still the wrong icon on screen.

For each bundle it reads `Contents/Info.plist`, follows `CFBundleIconName` (the asset
catalog route, which Finder prefers and which needs a real `Assets.car` behind it)
and `CFBundleIconFile`, then parses the `.icns` container: magic, declared length,
well-formed elements, and image data for the sizes Finder samples — 16, 32, 128,
256, 512 and 1024 pixels — with each PNG's own declared size matching the element's
and its IEND present, so a truncated or blank picture fails here rather than in the
Finder.

Exit 0 when every bundle resolves a readable icon, 1 when one does not (naming the
bundle and what is wrong), 2 when it was given nothing to check.
"""
import pathlib
import plistlib
import re
import struct
import subprocess
import sys
import tempfile
import zlib

# element type -> the pixel size Finder samples at that slot
SIZES = {
    b"ic04": 16, b"ic05": 32, b"icp4": 16, b"icp5": 32, b"icp6": 64,
    b"ic07": 128, b"ic08": 256, b"ic09": 512, b"ic10": 1024,
    b"ic11": 32, b"ic12": 64, b"ic13": 256, b"ic14": 512,
}
WANTED = (16, 32, 128, 256, 512, 1024)
PNG = b"\x89PNG\r\n\x1a\n"
ROOT = pathlib.Path(__file__).resolve().parents[1]
ICONSET = ROOT / "dist/icon/VoxAtl.iconset"


def plist_of(bundle):
    path = bundle / "Contents/Info.plist"
    if not path.is_file():
        return None, "%s has no Contents/Info.plist" % bundle.name
    try:
        with open(path, "rb") as handle:
            return plistlib.load(handle), None
    except (plistlib.InvalidFileException, ValueError) as broken:
        return None, "%s's Info.plist does not parse (%s)" % (bundle.name, broken)


def resolve(bundle, info):
    """The icon file Finder would open, following both keys it can use."""
    problems = []
    name = info.get("CFBundleIconName")
    if name is not None:
        catalog = bundle / "Contents/Resources/Assets.car"
        if not isinstance(name, str) or not name.strip():
            problems.append("%s sets an empty CFBundleIconName" % bundle.name)
        elif not catalog.is_file() or catalog.stat().st_size == 0:
            problems.append("%s names the asset-catalog icon %r but has no Assets.car behind it, "
                            "so Finder would draw nothing" % (bundle.name, name))
    named = info.get("CFBundleIconFile")
    if named is None:
        return None, problems + ["%s has no CFBundleIconFile" % bundle.name]
    if not isinstance(named, str) or not named.strip():
        return None, problems + ["%s has an empty CFBundleIconFile, so Finder falls back to the "
                                 "generic application icon" % bundle.name]
    relative = named if named.endswith(".icns") else named + ".icns"
    carrier = bundle / "Contents/Resources" / relative
    if not carrier.is_file():
        return None, problems + ["%s names %r but Contents/Resources has no %s"
                                 % (bundle.name, named, relative)]
    if carrier.stat().st_size == 0:
        return None, problems + ["%s carries an empty %s" % (bundle.name, relative)]
    return carrier, problems


def read_icns(path, label):
    """The image data in the container, keyed by pixel size, or what is wrong with it."""
    data = path.read_bytes()
    problems = []
    if data[:4] != b"icns":
        return {}, ["%s's %s does not start with an icns header" % (label, path.name)]
    if len(data) < 8:
        return {}, ["%s's %s stops after the magic" % (label, path.name)]
    declared = struct.unpack(">I", data[4:8])[0]
    if declared != len(data):
        problems.append("%s's %s declares %d bytes but is %d"
                        % (label, path.name, declared, len(data)))
    offset, elements = 8, 0
    while offset + 8 <= len(data):
        kind = data[offset:offset + 4]
        size = struct.unpack(">I", data[offset + 4:offset + 8])[0]
        if size < 8 or offset + size > len(data):
            problems.append("%s's %s has a broken %r element at byte %d"
                            % (label, path.name, kind.decode("ascii", "replace"), offset))
            break
        payload = data[offset + 8:offset + size]
        size_at = SIZES.get(kind)
        if size_at is not None:
            elements += 1
            # the small slots are Apple's ARGB packing, the rest are PNG
            if not payload:
                problems.append("%s's %s has no image data for %d px" % (label, path.name, size_at))
            elif payload[:8] == PNG:
                width, height = struct.unpack(">II", payload[16:24])
                if (width, height) != (size_at, size_at):
                    problems.append("%s's %s holds a %d px slot with a %dx%d picture"
                                    % (label, path.name, size_at, width, height))
                elif not payload.rstrip(b"\x00").endswith(b"IEND\xaeB`\x82"):
                    problems.append("%s's %s holds a cut-off %d px picture"
                                    % (label, path.name, size_at))
            elif payload[:4] != b"ARGB":
                problems.append("%s's %s holds a %d px image that is neither PNG nor ARGB"
                                % (label, path.name, size_at))
        offset += size
    if offset != len(data):
        problems.append("%s's %s has %d trailing bytes after its elements"
                        % (label, path.name, len(data) - offset))
    if not elements:
        problems.append("%s's %s carries no image of any size" % (label, path.name))
        return {}, problems
    return expand(path, label, problems)


def expand(path, label, problems):
    """Ask Apple's own decoder for the pictures the container holds."""
    images = {}
    with tempfile.TemporaryDirectory(prefix="voxatl-icon-") as work:
        target = pathlib.Path(work) / "expanded.iconset"
        result = subprocess.run(["iconutil", "-c", "iconset", str(path), "-o", str(target)],
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        if result.returncode != 0:
            detail = (result.stdout or "").strip().splitlines()
            problems.append("%s's %s does not expand: %s"
                            % (label, path.name, detail[-1] if detail else "iconutil failed"))
            return {}, problems
        for file in sorted(target.glob("*.png")):
            named = re.match(r"icon_(\d+)x(\d+)(@2x)?\.png$", file.name)
            if named is None:
                continue
            size = int(named.group(1)) * (2 if named.group(3) else 1)
            blob = file.read_bytes()
            if not blob:
                problems.append("%s's %s expands to an empty %s" % (label, path.name, file.name))
            elif blob[:8] != PNG:
                problems.append("%s's %s expands to a %s that is not a PNG"
                                % (label, path.name, file.name))
            else:
                width, height = struct.unpack(">II", blob[16:24])
                if (width, height) != (size, size):
                    problems.append("%s's %s expands to a %s holding a %dx%d picture"
                                    % (label, path.name, file.name, width, height))
                else:
                    images[size] = blob
    missing = [size for size in WANTED if size not in images]
    if missing:
        problems.append("%s's %s has no readable image for %s px, which Finder samples"
                        % (label, path.name, ", ".join(str(size) for size in missing)))
    return images, problems


def read_png(blob):
    """The pixels of an 8-bit RGBA PNG — what every icon in this project is."""
    if blob[:8] != PNG:
        raise ValueError("not a PNG")
    width, height = struct.unpack(">II", blob[16:24])
    depth, colour, interlace = blob[24], blob[25], blob[28]
    if (depth, colour, interlace) != (8, 6, 0):
        raise ValueError("depth %d, colour type %d, interlace %d" % (depth, colour, interlace))
    offset, parts = 8, []
    while offset + 8 <= len(blob):
        length = struct.unpack(">I", blob[offset:offset + 4])[0]
        kind = blob[offset + 4:offset + 8]
        if kind == b"IDAT":
            parts.append(blob[offset + 8:offset + 8 + length])
        elif kind == b"IEND":
            break
        offset += 12 + length
    raw = zlib.decompress(b"".join(parts))
    stride, previous, rows, cursor = width * 4, bytes(width * 4), bytearray(), 0
    for _ in range(height):
        kind = raw[cursor]
        line = bytearray(raw[cursor + 1:cursor + 1 + stride])
        cursor += 1 + stride
        if kind == 1:                      # Sub
            for i in range(4, stride):
                line[i] = (line[i] + line[i - 4]) & 0xFF
        elif kind == 2:                    # Up
            for i in range(stride):
                line[i] = (line[i] + previous[i]) & 0xFF
        elif kind == 3:                    # Average
            for i in range(stride):
                left = line[i - 4] if i >= 4 else 0
                line[i] = (line[i] + ((left + previous[i]) >> 1)) & 0xFF
        elif kind == 4:                    # Paeth
            for i in range(stride):
                a = line[i - 4] if i >= 4 else 0
                b = previous[i]
                c = previous[i - 4] if i >= 4 else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else (b if pb <= pc else c))) & 0xFF
        elif kind != 0:
            raise ValueError("PNG filter %d" % kind)
        rows += line
        previous = line
    return width, height, bytes(rows)


def iconset_pictures(directory):
    """The drawing the tree says this icon should be, by pixel size.

    The reference is the iconset *encoded by iconutil* and read back the same way as
    the bundle's, not the PNGs themselves: the 16 and 32 px slots in an `.icns` are
    Apple's ARGB packing, which is not the PNG's bytes, so comparing those two
    directly would fail on a correct icon. Both sides go through the one encoder and
    come back as pixels, which is where a different drawing shows up.
    """
    directory = pathlib.Path(directory)
    with tempfile.TemporaryDirectory(prefix="voxatl-icon-reference-") as work:
        reference = pathlib.Path(work) / "iconset.icns"
        result = subprocess.run(["iconutil", "-c", "icns", str(directory), "-o", str(reference)],
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        if result.returncode != 0:
            detail = (result.stdout or "").strip().splitlines()
            raise RuntimeError("%s does not make an icns: %s"
                               % (directory, detail[-1] if detail else "iconutil failed"))
        problems = []
        images, trouble = expand(reference, directory.name, problems)
        if trouble:
            raise RuntimeError("; ".join(problems))
        pictures = {}
        for size, blob in images.items():
            try:
                pictures[size] = read_png(blob)
            except (ValueError, zlib.error) as broken:
                raise RuntimeError("%d px cannot be read back: %s" % (size, broken))
        return pictures


def compare_pictures(problems, label, images, reference, name):
    """The pictures the bundle gave back, against the ones the tree drew."""
    for size in sorted(reference):
        if size not in images:
            continue
        try:
            got = read_png(images[size])
            expected = reference[size]
        except (ValueError, zlib.error) as broken:
            problems.append("%s's %d px picture cannot be read back: %s" % (label, size, broken))
            continue
        if got != expected:
            problems.append("%s's %d px picture is not the drawing in %s"
                            % (label, size, name))


def main(argv):
    arguments = []
    iconset = ICONSET
    index = 1
    while index < len(argv):
        if argv[index] == "--iconset" and index + 1 < len(argv):
            iconset = pathlib.Path(argv[index + 1])
            index += 2
            continue
        arguments.append(argv[index])
        index += 1
    bundles = [pathlib.Path(argument) for argument in arguments]
    if not bundles:
        sys.stderr.write("usage: icon_check.py [--iconset DIR] BUNDLE [BUNDLE ...]\n")
        return 2
    if not iconset.is_dir():
        sys.stderr.write("icon  %s is missing: there is no drawing to compare against\n" % iconset)
        return 2
    try:
        reference = iconset_pictures(iconset)
    except RuntimeError as broken:
        sys.stderr.write("icon  %s\n" % broken)
        return 2
    problems = []
    for bundle in bundles:
        info, broken = plist_of(bundle)
        if broken:
            problems.append(broken)
            continue
        carrier, trouble = resolve(bundle, info)
        problems.extend(trouble)
        if carrier is None:
            continue
        images, trouble = read_icns(carrier, bundle.name)
        problems.extend(trouble)
        if trouble:
            continue
        before = len(problems)
        compare_pictures(problems, bundle.name, images, reference, iconset.name)
        checked = [size for size in sorted(images) if size in reference]
        if not checked:
            problems.append("%s's pictures match nothing in %s" % (bundle.name, iconset))
            continue
        if len(problems) != before:
            continue
        print("icon  %s: %s, %s px, %.0f KB of PNG data from iconutil, pixels match %s"
              % (bundle.name, carrier.name,
                 " ".join(str(size) for size in sorted(images, reverse=True)),
                 sum(len(blob) for blob in images.values()) / 1024.0, iconset.name))
    for problem in problems:
        sys.stderr.write("icon  %s\n" % problem)
    if problems:
        print("icon  %d problem(s) with the icons Finder would read" % len(problems))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
