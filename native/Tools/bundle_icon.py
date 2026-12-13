#!/usr/bin/env python3
"""Give a plug-in bundle VoxAtl's icon.

macOS takes a bundle's icon from `CFBundleIconFile` in Contents/Info.plist — a
bare name that resolves to Contents/Resources/<name>.icns. juceaide writes that
key empty and copies no .icns, so both formats open in Finder as a blank page and
a host that reads the bundle's icon has nothing to draw.

This copies the drawing the app carries into the bundle and names it, then reads
the key back and checks the file is there: the point is the built bundle, not the
command that was meant to run.

    python3 native/Tools/bundle_icon.py --icns dist/icon/VoxAtl.icns \\
        dist/plugins/VoxAtl.component dist/plugins/VoxAtl.vst3
"""

import argparse
import pathlib
import shutil
import subprocess
import sys

ICON_NAME = "VoxAtl"


def plutil(*args):
    return subprocess.run(["plutil", *args], capture_output=True, text=True)


def icon_key(plist: pathlib.Path):
    """The bundle's CFBundleIconFile, or None when the key is not there."""
    result = plutil("-extract", "CFBundleIconFile", "raw", str(plist))
    return result.stdout.strip() if result.returncode == 0 else None


def set_icon_key(plist: pathlib.Path) -> bool:
    """Name the icon in Info.plist, whether the key is empty or absent."""
    for verb in ("-replace", "-insert"):
        if plutil(verb, "CFBundleIconFile", "-string", ICON_NAME, str(plist)).returncode == 0:
            return True
    return False


def current(bundle: pathlib.Path, icns: pathlib.Path) -> bool:
    """True when this bundle already names the drawing and carries it.

    Dressing it again would copy the same file and set the same key, so the only
    thing that would change is a timestamp — which is exactly what the build must
    not do to a bundle it has not relinked: `Tools/dress_bundle.py` asks this
    before signing one, because codesign rewrites the binary and a bundle that
    looks newer than its objects is a link CMake will skip.
    """
    plist = bundle / "Contents" / "Info.plist"
    if not plist.is_file() or icon_key(plist) != ICON_NAME:
        return False
    target = bundle / "Contents" / "Resources" / (ICON_NAME + ".icns")
    return (target.is_file() and target.stat().st_size > 0
            and target.read_bytes() == icns.read_bytes())


def dress(bundle: pathlib.Path, icns: pathlib.Path) -> list:
    """Copy the icon in and name it; the problems found, in the order found."""
    problems = []
    plist = bundle / "Contents" / "Info.plist"
    if not plist.is_file():
        return ["%s is not a bundle with an Info.plist" % bundle]
    resources = bundle / "Contents" / "Resources"
    resources.mkdir(parents=True, exist_ok=True)
    target = resources / (ICON_NAME + ".icns")
    shutil.copyfile(icns, target)

    if not set_icon_key(plist):
        problems.append("%s: could not set CFBundleIconFile" % bundle.name)
    name = icon_key(plist)
    if name != ICON_NAME:
        problems.append("%s: CFBundleIconFile is %r, not %r" % (bundle.name, name, ICON_NAME))
    if not target.is_file() or target.stat().st_size == 0:
        problems.append("%s: %s is missing or empty" % (bundle.name, target.name))
    elif target.read_bytes() != icns.read_bytes():
        problems.append("%s: %s is not the drawing that was asked for" % (bundle.name, target.name))
    return problems


def main(argv) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--icns", required=True)
    parser.add_argument("bundles", nargs="+")
    args = parser.parse_args(argv[1:])

    icns = pathlib.Path(args.icns)
    if not icns.is_file():
        print("error: %s is missing" % icns, file=sys.stderr)
        return 1

    problems = []
    for name in args.bundles:
        bundle = pathlib.Path(name)
        if not bundle.exists():
            problems.append("%s does not exist" % bundle)
            continue
        found = dress(bundle, icns)
        if found:
            problems += found
        else:
            print("  icon  %s  %s.icns (%d bytes)" % (bundle.name, ICON_NAME,
                                                      (bundle / "Contents" / "Resources"
                                                       / (ICON_NAME + ".icns")).stat().st_size))

    for problem in problems:
        print("error: " + problem, file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
