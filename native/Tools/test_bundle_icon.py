#!/usr/bin/env python3
"""Tests for bundle_icon.py's fixtures: the states a build leaves a bundle in.

The first two are not refusals but the failures the icon gate had to catch:
juceaide writes CFBundleIconFile empty, and a bundle with no Contents/Resources has
nowhere for the .icns to go. The dressing step is what repairs both, and the way to
know it still does is to hand it a bundle in that state and read the bundle back:

- an empty CFBundleIconFile is named, and the .icns in Contents/Resources is the
  drawing that was asked for;
- a bundle with no Contents/Resources gets the folder made and the icon copied into
  it;
- a path that is not a bundle is refused, with the line and the exit code that say
  so, and nothing is written through it — neither a file that exists nor a name that
  is not there.

Each fixture is a real bundle-shaped folder with a real Info.plist, and the script is
run as CMake runs it — `python3 Tools/bundle_icon.py --icns … <bundle>` — so what is
proven is the command the build runs, not a function called directly. plutil is the
script's own tool, so this needs macOS, as the build does.
"""
import pathlib
import plistlib
import subprocess
import tempfile
import unittest

TOOLS = pathlib.Path(__file__).resolve().parent
SCRIPT = TOOLS / "bundle_icon.py"
ICON = b"icns\x00\x00\x00\x10pretend this is the drawing\n"


def run(*args):
    """The step as the build runs it, quoting nothing it would not quote."""
    return subprocess.run(["python3", str(SCRIPT), *args], capture_output=True, text=True)


class BundleIconFixtures(unittest.TestCase):
    """A temporary folder holding the icon and the bundles each case dresses."""

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self._dir.name)
        self.icns = self.root / "VoxAtl.icns"
        self.icns.write_bytes(ICON)

    def tearDown(self):
        self._dir.cleanup()

    def bundle(self, name="VoxAtl.component", icon="", resources=True):
        """A bundle as juceaide leaves it: Contents/Info.plist, and the icon key as given."""
        path = self.root / name
        contents = path / "Contents"
        contents.mkdir(parents=True)
        plist = {"CFBundleIdentifier": "com.voxatl.fixture", "CFBundleName": "VoxAtl"}
        if icon is not None:
            plist["CFBundleIconFile"] = icon
        (contents / "Info.plist").write_bytes(plistlib.dumps(plist, fmt=plistlib.FMT_XML))
        if resources:
            (contents / "Resources").mkdir()
        return path

    def icon_key(self, bundle):
        """What the plist says now, read with plistlib rather than through plutil."""
        info = (bundle / "Contents" / "Info.plist").read_bytes()
        return plistlib.loads(info).get("CFBundleIconFile")

    def test_an_empty_icon_key_is_named(self):
        bundle = self.bundle(icon="")
        self.assertEqual("", self.icon_key(bundle))

        result = run("--icns", str(self.icns), str(bundle))

        self.assertEqual(0, result.returncode, result.stderr)
        self.assertEqual("", result.stderr)
        self.assertEqual("VoxAtl", self.icon_key(bundle))
        self.assertEqual(ICON, (bundle / "Contents" / "Resources" / "VoxAtl.icns").read_bytes())
        self.assertIn("icon  VoxAtl.component  VoxAtl.icns (%d bytes)" % len(ICON), result.stdout)

    def test_a_bundle_with_no_resources_folder_gets_one(self):
        bundle = self.bundle(icon="", resources=False)
        self.assertFalse((bundle / "Contents" / "Resources").exists())

        result = run("--icns", str(self.icns), str(bundle))

        self.assertEqual(0, result.returncode, result.stderr)
        self.assertEqual("VoxAtl", self.icon_key(bundle))
        self.assertEqual(ICON, (bundle / "Contents" / "Resources" / "VoxAtl.icns").read_bytes())

    def test_a_path_that_is_not_a_bundle_is_refused(self):
        loose = self.root / "not-a-bundle"
        loose.write_text("this is a file, not a bundle\n")

        result = run("--icns", str(self.icns), str(loose))

        self.assertEqual(1, result.returncode)
        self.assertEqual("error: %s is not a bundle with an Info.plist" % loose, result.stderr.strip())
        self.assertEqual("", result.stdout)
        self.assertEqual("this is a file, not a bundle\n", loose.read_text())
        self.assertFalse((self.root / "Contents").exists())

        # a name nothing is at is a different message, and is refused too
        missing = self.root / "gone.component"
        result = run("--icns", str(self.icns), str(missing))

        self.assertEqual(1, result.returncode)
        self.assertEqual("error: %s does not exist" % missing, result.stderr.strip())
        self.assertFalse(missing.exists())


if __name__ == "__main__":
    unittest.main()
