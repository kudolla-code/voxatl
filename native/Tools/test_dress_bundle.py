#!/usr/bin/env python3
"""Fixtures for dress_bundle.py: when the dressing step may and may not touch a bundle.

The rule the relink depends on is the one a stale VST3 broke: a before-build run
must leave a bundle that already names its icon exactly as the link wrote it.
`codesign` rewrites the binary, and CMake decides whether to relink a format by
comparing that file with its objects — so a before-build step that signs for no
reason makes a bundle linked from older sources look current. Each fixture is a
real bundle-shaped folder with a real Info.plist, and `codesign` is a stub on PATH
that records what it was asked to sign:

- a current bundle: `current`, exit 0, codesign never called, the binary's mtime
  unchanged;
-   an empty CFBundleIconFile: the key set, the icon copied, signed once, and the
  binary's timestamp still the one the link gave it — codesign rewrites the file,
  and a before-build signing that moved the timestamp is what made a bundle look
  newer than its objects and skip its relink;
- an icon that is not the drawing asked for: replaced, signed once;
- --after-link on a current bundle: signed every time, because the link wrote a
  new binary and the signature over the old one is gone;
- no bundle before a build: `absent`, exit 0; after a link: exit 1;
- both flags or neither: a usage error, since neither moment is the other's.
"""
import os
import pathlib
import plistlib
import subprocess
import tempfile
import unittest

TOOLS = pathlib.Path(__file__).resolve().parent
SCRIPT = TOOLS / "dress_bundle.py"
ICON = b"icns\x00\x00\x00\x10pretend this is the drawing\n"
OTHER_ICON = b"icns\x00\x00\x00\x10a different drawing\n"


class DressFixtures(unittest.TestCase):

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self._dir.name)
        self.icns = self.root / "VoxAtl.icns"
        self.icns.write_bytes(ICON)
        # codesign is the build's tool, and what matters here is only whether it
        # ran: a stub that records its arguments and takes an exit status stands
        # in for the real one without needing a signed bundle
        self.log = self.root / "codesign.log"
        self.stub = self.root / "bin"
        self.stub.mkdir()
        codesign = self.stub / "codesign"
        codesign.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$CODESIGN_LOG"\n'
                            'exit "${CODESIGN_STATUS:-0}"\n')
        codesign.chmod(0o755)

    def tearDown(self):
        self._dir.cleanup()

    def run_dress(self, *args, status=None):
        env = dict(os.environ)
        env["PATH"] = str(self.stub) + os.pathsep + env["PATH"]
        env["CODESIGN_LOG"] = str(self.log)
        env.pop("CODESIGN_STATUS", None)
        if status is not None:
            env["CODESIGN_STATUS"] = str(status)
        return subprocess.run(["python3", str(SCRIPT), *args], capture_output=True,
                              text=True, env=env)

    def bundle(self, name="VoxAtl.component", icon="VoxAtl", drawing=ICON):
        path = self.root / name
        contents = path / "Contents"
        contents.mkdir(parents=True)
        plist = {"CFBundleIdentifier": "local.voxatl.fixture", "CFBundleIconFile": icon}
        (contents / "Info.plist").write_bytes(plistlib.dumps(plist))
        resources = contents / "Resources"
        resources.mkdir()
        (resources / "VoxAtl.icns").write_bytes(drawing)
        binary = contents / "MacOS" / "VoxAtl"
        binary.parent.mkdir()
        binary.write_bytes(b"\xcf\xfa\xed\xfe binary the link wrote\n")
        os.utime(binary, (1_000_000_000, 1_000_000_000))
        return path

    def binary(self, bundle):
        return bundle / "Contents" / "MacOS" / "VoxAtl"

    def icon_key(self, bundle):
        return plistlib.loads((bundle / "Contents" / "Info.plist").read_bytes())["CFBundleIconFile"]

    def signed(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def test_a_current_bundle_is_left_exactly_as_the_link_wrote_it(self):
        bundle = self.bundle()

        result = self.run_dress(str(bundle), "--icns", str(self.icns), "--before-build")

        self.assertEqual(0, result.returncode, result.stderr)
        self.assertIn("current  VoxAtl.component", result.stdout)
        self.assertEqual([], self.signed())
        self.assertEqual(1_000_000_000, int(self.binary(bundle).stat().st_mtime))

    def test_an_empty_icon_key_is_dressed_and_signed(self):
        bundle = self.bundle(icon="")

        result = self.run_dress(str(bundle), "--icns", str(self.icns), "--before-build")

        self.assertEqual(0, result.returncode, result.stderr)
        self.assertEqual("VoxAtl", self.icon_key(bundle))
        self.assertEqual(ICON, (bundle / "Contents" / "Resources" / "VoxAtl.icns").read_bytes())
        self.assertEqual(1, len(self.signed()))
        self.assertIn(str(bundle), self.signed()[0])
        self.assertEqual(1_000_000_000, int(self.binary(bundle).stat().st_mtime))

    def test_an_icon_that_is_not_the_drawing_is_replaced(self):
        bundle = self.bundle(drawing=OTHER_ICON)

        result = self.run_dress(str(bundle), "--icns", str(self.icns), "--before-build")

        self.assertEqual(0, result.returncode, result.stderr)
        self.assertEqual(ICON, (bundle / "Contents" / "Resources" / "VoxAtl.icns").read_bytes())
        self.assertEqual(1, len(self.signed()))
        self.assertEqual(1_000_000_000, int(self.binary(bundle).stat().st_mtime))

    def test_after_a_link_even_a_current_bundle_is_signed(self):
        bundle = self.bundle()

        result = self.run_dress(str(bundle), "--icns", str(self.icns), "--after-link")

        self.assertEqual(0, result.returncode, result.stderr)
        self.assertNotIn("current", result.stdout)
        self.assertEqual(1, len(self.signed()))

    def test_a_bundle_the_link_did_not_write_is_refused(self):
        missing = self.root / "gone.component"

        before = self.run_dress(str(missing), "--icns", str(self.icns), "--before-build")
        self.assertEqual(0, before.returncode, before.stderr)
        self.assertIn("absent   gone.component", before.stdout)
        self.assertEqual([], self.signed())

        after = self.run_dress(str(missing), "--icns", str(self.icns), "--after-link")
        self.assertEqual(1, after.returncode)
        self.assertIn("not there after its link", after.stderr)

    def test_a_failed_signature_fails_the_step(self):
        bundle = self.bundle(icon="")

        result = self.run_dress(str(bundle), "--icns", str(self.icns), "--before-build",
                                status=1)

        self.assertEqual(1, result.returncode)
        self.assertIn("codesign failed", result.stderr)

    def test_the_moment_has_to_be_named(self):
        bundle = self.bundle()

        for flags in ((), ("--before-build", "--after-link")):
            result = self.run_dress(str(bundle), "--icns", str(self.icns), *flags)
            self.assertEqual(2, result.returncode, flags)
            self.assertIn("name one of --before-build or --after-link", result.stderr)


if __name__ == "__main__":
    unittest.main()
