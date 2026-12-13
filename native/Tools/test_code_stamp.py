#!/usr/bin/env python3
"""Fixtures for code_stamp.py: the bundles it must pass and the ones it must refuse.

The tool's whole job is to tell a format linked from this tree's sources from one
that was not, and the state that matters is the one that shipped a stale VST3: a
bundle that exists, looks finished, and holds a binary built before the shared
code moved. So the fixtures are bundle-shaped folders with a real
Contents/MacOS/VoxAtl in them:

- the hash the sources have now, in the binary: `stamped`, exit 0;
- another hash: `STALE`, exit 1, and the line names the bundle;
- nothing at all: `MISSING`, exit 1 — unless `--if-present` was asked for, which
  is a build guard pointing at a tree that has not been built yet;
- the header the build compiles says the same hash `print` answers, and is not
  rewritten when the sources have not moved (a rewrite would relink both formats
  for nothing).

`--sources` is read as well: the hash has to cover the DSP headers, because a
change to one of them is precisely what left the VST3 behind.
"""
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest

TOOLS = pathlib.Path(__file__).resolve().parent
SCRIPT = TOOLS / "code_stamp.py"
sys.path.insert(0, str(TOOLS))
import code_stamp  # noqa: E402  (the hash the fixtures compare with)


def run(*args):
    return subprocess.run(["python3", str(SCRIPT), *args], capture_output=True, text=True)


class CodeStampFixtures(unittest.TestCase):

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self._dir.name)
        self.sha = code_stamp.source_hash()

    def tearDown(self):
        self._dir.cleanup()

    def bundle(self, name="VoxAtl.vst3", payload=None):
        """A bundle shaped like the build leaves one: Contents/MacOS/<binary>."""
        path = self.root / name
        macos = path / "Contents" / "MacOS"
        macos.mkdir(parents=True)
        (path / "Contents" / "Info.plist").write_text("<plist/>")
        (macos / "VoxAtl").write_bytes(payload if payload is not None else b"\xcf\xfa\xed\xfe")
        return path

    def test_a_bundle_carrying_this_hash_is_stamped(self):
        bundle = self.bundle(payload=b"\xcf\xfa\xed\xfe" + self.sha.encode() + b"\x00")

        result = run("check", str(bundle))

        self.assertEqual(0, result.returncode, result.stdout + result.stderr)
        self.assertIn("stamped  %s  (VoxAtl)" % bundle, result.stdout)

    def test_a_binary_built_from_other_sources_is_stale(self):
        bundle = self.bundle(payload=b"\xcf\xfa\xed\xfe" + b"0" * 64)

        result = run("check", str(bundle))

        self.assertEqual(1, result.returncode)
        self.assertIn("STALE    %s" % bundle, result.stdout)
        self.assertIn(self.sha[:16], result.stdout)
        self.assertNotIn("stamped", result.stdout)

    def test_a_bundle_that_is_not_there_is_missing_or_absent(self):
        missing = self.root / "gone.vst3"

        result = run("check", str(missing))

        self.assertEqual(1, result.returncode)
        self.assertEqual("MISSING  %s" % missing, result.stdout.strip())

        result = run("check", "--if-present", str(missing))

        self.assertEqual(0, result.returncode, result.stderr)
        self.assertIn("absent   %s" % missing, result.stdout)

    def test_one_stale_among_fresh_refuses_the_run(self):
        fresh = self.bundle(name="VoxAtl.component", payload=self.sha.encode())
        stale = self.bundle(payload=b"0" * 64)

        result = run("check", str(fresh), str(stale))

        self.assertEqual(1, result.returncode)
        self.assertIn("stamped  %s" % fresh, result.stdout)
        self.assertIn("STALE    %s" % stale, result.stdout)

    def test_the_header_names_the_hash_and_is_not_rewritten_for_nothing(self):
        header = self.root / "generated" / "CodeStamp.h"

        printed = run("print")
        self.assertEqual(0, printed.returncode, printed.stderr)
        self.assertEqual(self.sha, printed.stdout.strip())
        self.assertEqual(64, len(self.sha))

        self.assertEqual(0, run("write", str(header)).returncode)
        self.assertIn('#define VOXATL_CODE_SHA "%s"' % self.sha, header.read_text())

        # a build reruns the generator on every configure and after every source
        # edit; writing the same body again would change the header's mtime and
        # relink both formats for it
        os.utime(header, (1_000_000_000, 1_000_000_000))
        self.assertEqual(0, run("write", str(header)).returncode)
        self.assertEqual(1_000_000_000, int(header.stat().st_mtime))

    def test_the_hash_covers_the_shared_code_not_only_the_editor(self):
        sources = run("sources")
        self.assertEqual(0, sources.returncode, sources.stderr)
        names = sources.stdout.split()

        for expected in ("PluginEditor.cpp", "PluginProcessor.cpp",
                         "dsp/VoiceChain.cpp", "dsp/VoiceChain.h", "dsp/PitchShifter.h"):
            self.assertIn(expected, names)


if __name__ == "__main__":
    unittest.main()
