#!/usr/bin/env python3
"""Check the shape of a built AAX bundle — what Pro Tools reads before loading it.

Pro Tools does not take an AAX plug-in on trust: the bundle carries the
.aaxplugin extension, a binary with the architectures the machine might be, an
icon the Finder and the plug-in menu can draw, the AAX identifier the wrapper
registers and the category it files the plug-in under, and the ACF entry points
the host resolves in the executable. `codesign --verify` says none of that, and
nothing on a Mac without Pro Tools and a PACE-signed copy can load the bundle to
find out, so it is examined instead:

    python3 tools/aax_validate.py native/build/VoxAtl_artefacts/Release/AAX/VoxAtl.aaxplugin
    python3 tools/aax_validate.py dist/plugins/VoxAtl.aaxplugin --defs ~/defs/Defs.txt
    python3 tools/aax_validate.py BUNDLE --identifier local.voxatl.aax --category Effect

The identifier and the category are the two values Pro Tools keys saved state and
menu placement to, so they are the two a run has to agree with. The identifier is
a string in the executable and is checked there. The category is not recorded in
a bundle at all — the wrapper turns it into a number at run time — so it is
checked against the `JucePlugin_AAXCategory` the binary was compiled with, read
from the `JuceLibraryCode/*/Defs.txt` in the build tree above the bundle, or from
`--defs`. A copy of the bundle away from its build tree has no defines to read:
the run says so and exits 2, a skip rather than a pass.

Exit 0 when every check passed, 1 when one failed, 2 when there is nothing to
check or a value could not be asked — the same shape as `vst3_validate.py`, so a
packaging run can record a skip instead of a pass.
"""
import argparse
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys

# JUCE's AAX_CATEGORY names and the bits they become: index 0 is "no category",
# every other name is 1 << (position in JUCE's list - 1).
CATEGORIES = {
    "None": 0,
    "EQ": 1,
    "Dynamics": 1 << 1,
    "PitchShift": 1 << 2,
    "Reverb": 1 << 3,
    "Delay": 1 << 4,
    "Modulation": 1 << 5,
    "Harmonic": 1 << 6,
    "NoiseReduction": 1 << 7,
    "Dither": 1 << 8,
    "SoundField": 1 << 9,
    "HWGenerators": 1 << 10,
    "SWGenerators": 1 << 11,
    "WrappedPlugin": 1 << 12,
    "Effect": 1 << 13,
    "MIDIEffect": 1 << 14,
}

# acfbaseapi.h: "The plugin must export their ACFRegisterPlugin,
# ACFRegisterComponent, ACFGetClassFactory and ACFCanUnloadNow functions".
REQUIRED_ENTRIES = ("ACFRegisterPlugin", "ACFRegisterComponent",
                    "ACFGetClassFactory", "ACFCanUnloadNow")
OPTIONAL_ENTRIES = ("ACFStartup", "ACFShutdown")


def say(line):
    print("aax   %s" % line)


def failed(line):
    print("FAIL  %s" % line)


def load_plist(bundle):
    try:
        with open(bundle / "Contents" / "Info.plist", "rb") as handle:
            return plistlib.load(handle)
    except (OSError, plistlib.InvalidFileException, ValueError):
        return None


def slices_of(binary):
    tool = shutil.which("lipo")
    if tool is None:
        return None
    try:
        finished = subprocess.run([tool, "-archs", str(binary)], capture_output=True,
                                  text=True, timeout=30)
    except (OSError, subprocess.SubprocessError):
        return None
    return finished.stdout.split() if finished.returncode == 0 else None


def exports_of(binary):
    """The names the executable exports, as nm spells them.

    `nm -g` lists external symbols of every slice; a defined one carries T, which
    is what the host can resolve. Undefined ones (the system frameworks) are not.
    """
    tool = shutil.which("nm")
    if tool is None:
        return None
    try:
        finished = subprocess.run([tool, "-g", str(binary)], capture_output=True,
                                  text=True, timeout=60)
    except (OSError, subprocess.SubprocessError):
        return None
    if finished.returncode != 0:
        return None
    names = set()
    for line in finished.stdout.splitlines():
        matched = re.match(r"^[0-9a-fA-F]+\s+[TtSs]\s+_?(\w+)$", line.strip())
        if matched:
            names.add(matched.group(1))
    return names


def defines_beside(bundle):
    """The JuceLibraryCode/Defs.txt the bundle was built with, if it is still there."""
    for parent in list(bundle.parents)[:6]:
        library = parent / "JuceLibraryCode"
        if library.is_dir():
            found = sorted(library.glob("*/Defs.txt"))
            if found:
                return found[0]
    return None


def define(defines, name):
    if defines is None:
        return None
    try:
        text = defines.read_text(errors="replace")
    except OSError:
        return None
    matched = re.search(r"JucePlugin_%s=([^;\x1f\x1e]*)" % name, text)
    return matched.group(1).strip() if matched else None


def main(argv):
    parser = argparse.ArgumentParser(description="Check the structure of an AAX bundle.")
    parser.add_argument("bundle", nargs="?", help="the .aaxplugin bundle to check")
    parser.add_argument("--identifier", default="local.voxatl.aax",
                        help="the AAX identifier Pro Tools should see (default: local.voxatl.aax)")
    parser.add_argument("--category", default="Effect",
                        help="the AAX category, as a JUCE name or its number (default: Effect)")
    parser.add_argument("--arch", action="append", default=None,
                        help="an architecture that has to be present (default: x86_64, arm64)")
    parser.add_argument("--defs", default=None,
                        help="the Defs.txt the bundle was compiled with "
                             "(default: JuceLibraryCode/*/Defs.txt above the bundle)")
    args = parser.parse_args(argv[1:])
    if not args.bundle:
        parser.error("give the .aaxplugin bundle to check")
    bundle = pathlib.Path(args.bundle).expanduser()
    if not bundle.is_dir():
        sys.stderr.write("aax   %s is not a directory\n" % bundle)
        return 2

    checks = failures = 0
    unasked = False

    def check(passed, line):
        nonlocal checks, failures
        checks += 1
        if passed:
            say(line)
        else:
            failures += 1
            failed(line)

    wanted_archs = args.arch or ["x86_64", "arm64"]

    category_text = args.category
    if category_text.lower().startswith("aax_eplugin"):
        category_text = re.sub(r"^aax_eplugincategory_", "", category_text, flags=re.I)
    if category_text.isdigit():
        wanted_category = int(category_text)
        category_name = next((name for name, bit in CATEGORIES.items() if bit == wanted_category),
                             str(wanted_category))
    else:
        category_name = next((name for name in CATEGORIES if name.lower() == category_text.lower()), None)
        if category_name is None:
            parser.error("unknown AAX category %r: one of %s, or its number"
                         % (args.category, ", ".join(CATEGORIES)))
        wanted_category = CATEGORIES[category_name]

    plist = load_plist(bundle)
    if plist is None:
        sys.stderr.write("aax   %s carries no readable Contents/Info.plist\n" % bundle.name)
        return 2
    executable_name = plist.get("CFBundleExecutable") or bundle.name.split(".")[0]
    binary = bundle / "Contents" / "MacOS" / executable_name
    if not binary.is_file():
        sys.stderr.write("aax   %s carries no Contents/MacOS/%s\n" % (bundle.name, executable_name))
        return 2

    check(bundle.name.endswith(".aaxplugin"), "the bundle is named .aaxplugin (%s)" % bundle.name)

    present = slices_of(binary)
    if present is None:
        checks += 1
        failures += 1
        failed("could not read the architectures of Contents/MacOS/%s" % executable_name)
    elif [arch for arch in wanted_archs if arch not in present]:
        check(False, "%s carries %s; %s missing"
              % (executable_name, " ".join(present) or "no slice",
                 " ".join(arch for arch in wanted_archs if arch not in present)))
    else:
        check(True, "%s carries %s" % (executable_name, " ".join(wanted_archs)))

    icon_key = (plist.get("CFBundleIconFile") or "").strip()
    icon_file = bundle / "Contents" / "Resources" / (icon_key if icon_key.endswith(".icns")
                                                    else icon_key + ".icns")
    if not icon_key:
        check(False, "CFBundleIconFile is empty, so Finder and the plug-in menu have nothing to draw")
    elif not icon_file.is_file():
        check(False, "CFBundleIconFile is %s but Contents/Resources/%s is missing"
              % (icon_key, icon_file.name))
    else:
        check(True, "CFBundleIconFile is %s and resolves to Contents/Resources/%s"
              % (icon_key, icon_file.name))

    data = binary.read_bytes()
    occurrences = data.count(args.identifier.encode())
    if occurrences:
        check(True, "the executable carries the AAX identifier %s (%d occurrence%s)"
              % (args.identifier, occurrences, "" if occurrences == 1 else "s"))
    else:
        check(False, "the executable does not carry the AAX identifier %s" % args.identifier)

    defines = pathlib.Path(args.defs).expanduser() if args.defs else defines_beside(bundle)
    built_category = define(defines, "AAXCategory")
    built_identifier = define(defines, "AAXIdentifier")
    if built_category is None:
        unasked = True
        where = ("the defines at %s name no JucePlugin_AAXCategory" % defines if args.defs
                 else "no defines sit beside this bundle")
        say("%s, and a bundle records no category of its own — the wrapper turns it into a "
            "number at run time — so %s (%d) could not be checked; pass --defs"
            % (where, category_name, wanted_category))
    elif not built_category.isdigit() or int(built_category) != wanted_category:
        built_name = built_category
        if built_category.isdigit():
            built_name = next((name for name, bit in CATEGORIES.items()
                               if bit == int(built_category)), built_category)
        check(False, "the defines it was built with file it under %s, not %s (%d)"
              % (built_name, category_name, wanted_category))
    else:
        check(True, "the defines it was built with file it under %s (%d)"
              % (category_name, wanted_category))
        if built_identifier is not None:
            if built_identifier == args.identifier:
                check(True, "the defines it was built with register %s" % built_identifier)
            else:
                check(False, "the defines it was built with register %s, not %s"
                      % (built_identifier, args.identifier))

    names = exports_of(binary)
    if names is None:
        checks += 1
        failures += 1
        failed("could not read the exports of Contents/MacOS/%s" % executable_name)
    else:
        missing = [name for name in REQUIRED_ENTRIES if name not in names]
        if missing:
            check(False, "does not export %s" % ", ".join(missing))
        else:
            check(True, "exports the ACF entry points Pro Tools resolves (%s)"
                  % ", ".join(REQUIRED_ENTRIES))
        extras = [name for name in OPTIONAL_ENTRIES if name in names]
        if extras:
            say("also exports the optional %s" % ", ".join(extras))

    print("\naax   %d checks, %d failure%s" % (checks, failures, "" if failures == 1 else "s"))
    if failures:
        return 1
    if unasked:
        sys.stderr.write("aax   the category was not checked: this run does not count as a pass\n")
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
