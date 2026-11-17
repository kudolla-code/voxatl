#!/usr/bin/env python3
"""Run Steinberg's own VST3 validator over a built bundle.

The AU has `auval`; the VST3 has nothing on macOS that checks it unless you build
Steinberg's validator out of the VST3 SDK (`public.sdk/samples/vst-hosting/validator`,
installed here as `~/bin/valide`). That binary is the only thing that examines a
bundle the way a VST3 host will: class registration, bus layouts, state, sample
accuracy, silence flags, resume/suspend — 47 tests by default, 537 with `-e`.

    python3 tools/vst3_validate.py dist/plugins/VoxAtl.vst3
    python3 tools/vst3_validate.py dist/plugins/VoxAtl.vst3 --extensive
    python3 tools/vst3_validate.py BUNDLE --validator /path/to/valide

Exit 0 when every test passed, 1 when any failed (printing Steinberg's own
`[Failed]` lines), 2 when there is no validator to run or nothing to run it on —
the same shape as the other checks, so packaging can tell "rejected" from
"could not be asked" and record a skip rather than a pass.
"""
import argparse
import os
import pathlib
import re
import shutil
import subprocess
import sys

RESULT = re.compile(r"^Result:\s*(\d+)\s+tests passed,\s*(\d+)\s+tests failed", re.MULTILINE)


def find_validator(explicit=None):
    """An explicit path, then $VST3_VALIDATOR, then PATH, then where it was installed."""
    if explicit:
        path = pathlib.Path(explicit).expanduser()
        return str(path) if path.is_file() else None
    named = os.environ.get("VST3_VALIDATOR")
    if named:
        path = pathlib.Path(named).expanduser()
        if path.is_file():
            return str(path)
    for name in ("valide", "validator"):
        found = shutil.which(name)
        if found:
            return found
    for candidate in (pathlib.Path.home() / "bin/valide",
                      pathlib.Path("/Applications/VST3Validator.app/Contents/MacOS/valide")):
        if candidate.is_file():
            return str(candidate)
    return None


def version_of(validator):
    try:
        first = subprocess.run([validator, "-version"], capture_output=True, text=True,
                               timeout=20).stdout.strip().splitlines()[0]
    except (OSError, subprocess.SubprocessError, IndexError):
        return "unknown version"
    matched = re.search(r"VST\s*([0-9.]+)", first)
    return matched.group(1) if matched else first


def main(argv):
    parser = argparse.ArgumentParser(description="Validate a VST3 bundle with Steinberg's validator.")
    parser.add_argument("bundle", nargs="?", help="the .vst3 bundle to validate")
    parser.add_argument("--validator", default=None,
                        help="path to valide (default: $VST3_VALIDATOR, valide on PATH, ~/bin/valide)")
    parser.add_argument("--extensive", action="store_true", help="run the 537-test extensive suite")
    parser.add_argument("--timeout", type=int, default=600, help="seconds before the validator is killed")
    args = parser.parse_args(argv[1:])
    if not args.bundle:
        parser.error("give the .vst3 bundle to validate")
    bundle = pathlib.Path(args.bundle)
    if not (bundle / "Contents/MacOS").is_dir():
        sys.stderr.write("vst3  %s is not a VST3 bundle\n" % bundle)
        return 2
    validator = find_validator(args.validator)
    if validator is None:
        if args.validator:
            sys.stderr.write("vst3  no validator at %s\n" % args.validator)
        else:
            sys.stderr.write("vst3  no Steinberg validator: pass --validator, set VST3_VALIDATOR or "
                             "install one as ~/bin/valide\n")
        return 2

    command = [validator] + (["-e"] if args.extensive else []) + [str(bundle)]
    try:
        finished = subprocess.run(command, capture_output=True, text=True, timeout=args.timeout)
    except subprocess.TimeoutExpired:
        sys.stderr.write("vst3  the validator did not finish in %d s\n" % args.timeout)
        return 2
    output = finished.stdout + finished.stderr
    result = RESULT.search(output)
    failed_lines = [line for line in output.splitlines() if "[Failed]" in line or line.startswith("Error")]
    if result is None:
        tail = "\n".join(output.strip().splitlines()[-8:])
        sys.stderr.write("vst3  the validator printed no result (exit %d):\n%s\n" % (finished.returncode, tail))
        return 1
    passed, failed = int(result.group(1)), int(result.group(2))
    if finished.returncode != 0 or failed or passed == 0:
        for line in failed_lines[:15]:
            sys.stderr.write("vst3  %s\n" % line.strip())
        print("vst3  %d tests passed, %d test(s) failed" % (passed, failed))
        sys.stderr.write("vst3  Steinberg's validator rejected %s\n" % bundle.name)
        return 1
    print("vst3  %d tests passed, 0 failed (%s, Steinberg %s)"
          % (passed, bundle.name, version_of(validator)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
