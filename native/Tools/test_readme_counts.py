#!/usr/bin/env python3
"""Tests for readme_counts.py's sweep of figures no suite anchors.

The state round trip and the AU-and-VST3 host figure are easy to lose from the
suite table: the README still reads correctly, but nothing holds the number. This
plants exactly that omission and requires the tool to fail on both sentences.
"""
import contextlib
import io
import pathlib
import tempfile
import unittest
from unittest import mock

import readme_counts


ROOT = pathlib.Path(__file__).resolve().parents[2]
LOGS = ("chain", "preset", "host", "state", "selftest")


def readmes():
    return {
        "native/README.md": (ROOT / "native/README.md").read_text(),
        "README.md": (ROOT / "README.md").read_text(),
    }


def log_text(suite, texts):
    """A log that reports the figure this suite's README sentence states."""
    match = suite["sentence"].search(texts[suite["readme"]])
    if match is None:
        raise AssertionError("suite %r no longer has a README sentence" % suite["name"])
    groups = match.groups()
    if suite["unit"] == "checks":
        return "%s checks, 0 failures\n" % groups[0]
    if len(groups) == 2:
        return "%s checks, %s failures\n" % groups
    return "%s failures\n" % groups[0]


class UnanchoredFigureTest(unittest.TestCase):
    def setUp(self):
        self.texts = readmes()
        self.suites = list(readme_counts.SUITES)

    def run_tool(self, suites):
        """Run main() against the real READMEs with `suites` as its anchors."""
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            (root / "native").mkdir()
            for name, text in self.texts.items():
                (root / name).write_text(text)

            logs = []
            for name in LOGS:
                suite = next(suite for suite in self.suites if suite["log"] == name)
                path = root / (name + ".log")
                path.write_text(log_text(suite, self.texts))
                logs.append(str(path))

            errors = io.StringIO()
            with mock.patch.object(readme_counts, "SUITES", suites), \
                    contextlib.redirect_stderr(errors), \
                    contextlib.redirect_stdout(io.StringIO()):
                status = readme_counts.main(
                    ["readme_counts.py", "--root", str(root)] + logs)
            return status, errors.getvalue()

    def test_state_and_au_figures_are_anchored_today(self):
        status, errors = self.run_tool(self.suites)
        self.assertEqual(0, status, errors)

    def test_four_logs_are_rejected(self):
        errors = io.StringIO()
        with contextlib.redirect_stderr(errors):
            status = readme_counts.main(
                ["readme_counts.py", "chain", "preset", "host", "selftest"])
        self.assertEqual(2, status)
        self.assertIn("usage:", errors.getvalue())

    def test_unanchored_figures_fail(self):
        kept = [suite for suite in self.suites
                if suite["name"] != "host_test --state"
                and "AU and VST3" not in suite["sentence"].pattern]
        self.assertEqual(len(self.suites) - 2, len(kept))

        status, errors = self.run_tool(kept)

        self.assertEqual(1, status, errors)
        self.assertIn("a test count nothing checks", errors)
        self.assertIn("host_test --state", errors)
        self.assertIn("AU and VST3", errors)
        self.assertIn("2 problem(s)", errors)


if __name__ == "__main__":
    unittest.main()