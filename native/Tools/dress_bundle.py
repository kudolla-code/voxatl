#!/usr/bin/env python3
"""Dress a built plug-in bundle: its icon, then an ad-hoc signature.

Two moments need this, and they are not the same job:

  --before-build   a configure rewrote Info.plist and left CFBundleIconFile empty
                   without relinking, so the bundle a host would load has no icon.
                   A bundle that already names the drawing needs nothing here —
                   and is deliberately left alone, signature and timestamps with
                   it. When one does need dressing, the signature codesign writes
                   is not a rebuild: the binary's timestamp is put back to what it
                   was, because CMake decides whether to relink a format by
                   comparing that file with its objects. Leaving codesign's stamp
                   on it made a bundle linked before the shared code moved look
                   newer than its objects — the link was skipped, and the VST3
                   kept playing last week's chain while the AU relinked.

  --after-link     the link just wrote a new binary, so the signature it replaced
                   is stale whatever the icon says: dress and sign every time.

`Tools/bundle_icon.py` does the icon and says what is wrong with the bundle; this
adds the decision about when to sign, which is the part the relink depends on.
"""

import argparse
import os
import pathlib
import subprocess
import sys

import bundle_icon


def link_outputs(bundle: pathlib.Path) -> list:
    """The files a link writes: the Mach-O under Contents/MacOS, whose timestamp
    CMake compares with the objects to decide whether this format relinks."""
    macos = bundle / "Contents" / "MacOS"
    if not macos.is_dir():
        return []
    return [path for path in macos.iterdir() if path.is_file()]


def main(argv) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("bundle")
    parser.add_argument("--icns", required=True)
    parser.add_argument("--before-build", action="store_true",
                        help="leave a bundle that needs no dressing untouched")
    parser.add_argument("--after-link", action="store_true",
                        help="dress and sign a bundle the link just wrote")
    args = parser.parse_args(argv[1:])
    if args.before_build == args.after_link:
        print("error: name one of --before-build or --after-link", file=sys.stderr)
        return 2

    bundle = pathlib.Path(args.bundle)
    icns = pathlib.Path(args.icns)
    if not icns.is_file():
        print(f"error: {icns} is missing", file=sys.stderr)
        return 1
    if not bundle.exists():
        if args.before_build:
            print(f"  absent   {bundle.name}  (nothing built yet; nothing to dress)")
            return 0
        print(f"error: {bundle} is not there after its link", file=sys.stderr)
        return 1
    if args.before_build and bundle_icon.current(bundle, icns):
        print(f"  current  {bundle.name}  already names {bundle_icon.ICON_NAME}.icns;"
              " left as the link wrote it")
        return 0

    # what the link wrote, before the signature lands on it
    kept = {path: path.stat().st_mtime for path in link_outputs(bundle)}

    problems = bundle_icon.dress(bundle, icns)
    if problems:
        for problem in problems:
            print("error: " + problem, file=sys.stderr)
        return 1
    signed = subprocess.run(["codesign", "--force", "--deep", "--sign", "-", str(bundle)])
    if signed.returncode != 0:
        print(f"error: codesign failed for {bundle}", file=sys.stderr)
        return 1
    if args.before_build:
        # the signature is not a rebuild: hand the binary back the timestamp its
        # link gave it, so a format whose sources moved still relinks
        for path, when in kept.items():
            os.utime(path, (path.stat().st_atime, when))
    print(f"  icon     {bundle.name}  {bundle_icon.ICON_NAME}.icns, ad-hoc signed"
          + (", link timestamp kept" if args.before_build else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
