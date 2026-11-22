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
    python3 tools/aax_validate.py build/.../VoxAtl.aaxplugin --allow-adhoc

The identifier and the category are the two values Pro Tools keys saved state and
menu placement to, and this project ships one of each: IDENTIFIER and CATEGORY
below mirror AAX_IDENTIFIER and AAX_CATEGORY in native/CMakeLists.txt. The
identifier is a string in the executable and is checked there. The category is not
recorded in a bundle at all — the wrapper turns it into a number at run time — so
it is checked against the `JucePlugin_AAXCategory` the binary was compiled with,
read from `JuceLibraryCode/*/Defs.txt` in the build tree above the bundle, or from
`--defs`. A copy of the bundle away from its build tree has no defines to read: the
run says so and exits 2, a skip rather than a pass.

The signature is the last thing Pro Tools reads, and the build leaves the bundle
ad-hoc signed — the signature macOS accepts for a bundle built here and Pro Tools
never loads. So an ad-hoc bundle is a failure unless `--allow-adhoc` says this run
is checking a build rather than a bundle for Pro Tools (the AAX build passes that
flag for exactly that reason). A bundle with no signature at all fails either way,
and a PACE-wrapped one passes only when codesign names the authority it carries.

Exit 0 when every check passed, 1 when one failed, 2 when there is nothing to check
or a value could not be asked (no defines, no codesign) — the same shape as
`vst3_validate.py`, so a packaging run can record a skip instead of a pass.
"""
import argparse
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys

# native/CMakeLists.txt's AAX_IDENTIFIER and AAX_CATEGORY, and what every build of
# this plug-in puts in its binary. One plug-in, one pair: a validator that could be
# told other values would be checking a bundle this project does not make.
IDENTIFIER = "local.voxatl.aax"
CATEGORY = "Effect"
ARCHS = ("x86_64", "arm64")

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


def say(line):
    print("aax   %s" % line)


def failed(line):
    print("FAIL  %s" % line)


def name_of_category(bit):
    return next((name for name, value in CATEGORIES.items() if value == bit), str(bit))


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


def signature_of(bundle):
    """What codesign says about the bundle's signature, or None when it cannot be asked.

    `codesign -dv` writes its description to stderr, and an unsigned bundle is one
    of the answers it gives (`code object is not signed at all`) rather than a
    failure this function should hide, so the text is returned whole.
    """
    tool = shutil.which("codesign")
    if tool is None:
        return None
    try:
        finished = subprocess.run([tool, "-dv", str(bundle)], capture_output=True,
                                  text=True, timeout=60)
    except (OSError, subprocess.SubprocessError):
        return None
    return (finished.stdout or "") + (finished.stderr or "")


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


# The file the three constants above are copies of, unless --cmake says otherwise.
CMAKE = pathlib.Path(__file__).resolve().parent.parent / "native" / "CMakeLists.txt"


def cmake_constants(path):
    """What native/CMakeLists.txt hands the wrapper: identifier, category, slices."""
    try:
        text = path.read_text()
    except OSError as problem:
        raise ValueError("could not read %s: %s" % (path, problem.strerror))

    def find(pattern, what):
        matched = re.search(pattern, text, re.M)
        if matched is None:
            raise ValueError("%s names no %s" % (path, what))
        return matched.group(1).strip()

    identifier = find(r"^\s*AAX_IDENTIFIER\s+(\S+)", "AAX_IDENTIFIER")
    category = find(r"^\s*AAX_CATEGORY\s+(\S+)", "AAX_CATEGORY")
    slices = find(r'set\(CMAKE_OSX_ARCHITECTURES\s+"([^"]+)"', "CMAKE_OSX_ARCHITECTURES")
    return identifier, category, " ".join(sorted(slices.split(";")))


def check_constants(path):
    """Fail when the copies above no longer say what the build says.

    A stale copy is the quiet failure: the validator and the build agree with each
    other while both disagree with what Pro Tools reads, so a bundle passes a check
    that describes a plug-in this tree no longer makes. The build runs this as a
    guard, and the fixture test runs it against a CMakeLists it has edited.
    """
    try:
        identifier, category, slices = cmake_constants(path)
    except ValueError as problem:
        failed(str(problem))
        return 1
    wanted = (("the identifier", identifier, IDENTIFIER),
              ("the category", category, CATEGORY),
              ("the architectures", slices, " ".join(sorted(ARCHS))))
    failures = 0
    for what, built, checked in wanted:
        if built == checked:
            say("%s %s gives the wrapper is the one this file checks" % (what, path.name))
        else:
            failures += 1
            failed("%s %s gives the wrapper is %s, and this file checks %s"
                   % (what, path.name, built, checked))
    return 1 if failures else 0


def main(argv):
    parser = argparse.ArgumentParser(description="Check the structure of an AAX bundle.")
    parser.add_argument("bundle", nargs="?", help="the .aaxplugin bundle to check")
    parser.add_argument("--check-constants", action="store_true",
                        help="check IDENTIFIER, CATEGORY and ARCHS against the "
                             "values native/CMakeLists.txt builds with")
    parser.add_argument("--cmake", default=None,
                        help="the CMakeLists.txt to read for --check-constants "
                             "(default: native/CMakeLists.txt beside this file)")
    parser.add_argument("--defs", default=None,
                        help="the Defs.txt the bundle was compiled with "
                             "(default: JuceLibraryCode/*/Defs.txt above the bundle)")
    parser.add_argument("--allow-adhoc", action="store_true",
                        help="accept the ad-hoc signature the build makes: a check of "
                             "a build, not of a bundle Pro Tools would load")
    args = parser.parse_args(argv[1:])
    if args.check_constants:
        return check_constants(pathlib.Path(args.cmake).expanduser() if args.cmake else CMAKE)
    if not args.bundle:
        parser.error("give the .aaxplugin bundle to check")
    bundle = pathlib.Path(args.bundle).expanduser()
    if not bundle.is_dir():
        sys.stderr.write("aax   %s is not a directory\n" % bundle)
        return 2

    checks = failures = 0
    unasked = False
    wanted_category = CATEGORIES[CATEGORY]

    def check(passed, line):
        nonlocal checks, failures
        checks += 1
        if passed:
            say(line)
        else:
            failures += 1
            failed(line)

    def unreadable(what):
        check(False, "could not read the %s of Contents/MacOS/%s" % (what, executable_name))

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
        unreadable("architectures")
    elif [arch for arch in ARCHS if arch not in present]:
        check(False, "%s carries %s; %s missing"
              % (executable_name, " ".join(present) or "no slice",
                 " ".join(arch for arch in ARCHS if arch not in present)))
    else:
        check(True, "%s carries %s" % (executable_name, " ".join(ARCHS)))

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

    occurrences = binary.read_bytes().count(IDENTIFIER.encode())
    if occurrences:
        check(True, "the executable carries the AAX identifier %s (%d occurrence%s)"
              % (IDENTIFIER, occurrences, "" if occurrences == 1 else "s"))
    else:
        check(False, "the executable does not carry the AAX identifier %s" % IDENTIFIER)

    defines = pathlib.Path(args.defs).expanduser() if args.defs else defines_beside(bundle)
    built_category = define(defines, "AAXCategory")
    if built_category is None:
        unasked = True
        where = ("the defines at %s name no JucePlugin_AAXCategory" % defines if args.defs
                 else "no defines sit beside this bundle")
        say("%s, and a bundle records no category of its own — the wrapper turns it into a "
            "number at run time — so %s (%d) could not be checked; pass --defs"
            % (where, CATEGORY, wanted_category))
    elif not built_category.isdigit() or int(built_category) != wanted_category:
        check(False, "the defines it was built with file it under %s, not %s (%d)"
              % (built_category if not built_category.isdigit()
                 else name_of_category(int(built_category)), CATEGORY, wanted_category))
    else:
        check(True, "the defines it was built with file it under %s (%d)"
              % (CATEGORY, wanted_category))

    names = exports_of(binary)
    if names is None:
        unreadable("exports")
    else:
        missing = [entry for entry in REQUIRED_ENTRIES if entry not in names]
        if missing:
            check(False, "does not export %s" % ", ".join(missing))
        else:
            check(True, "exports the ACF entry points Pro Tools resolves (%s)"
                  % ", ".join(REQUIRED_ENTRIES))

    details = signature_of(bundle)
    if details is None:
        unasked = True
        say("codesign is not on PATH, so the signature Pro Tools reads could not be "
            "asked about: this run does not count as a pass")
    elif "not signed at all" in details:
        # First, because no flag excuses it: --allow-adhoc says the signature a
        # build makes is enough for this run, not that none is.
        check(False, "carries no code signature at all")
    elif "Signature=adhoc" in details:
        if args.allow_adhoc:
            check(True, "carries the ad-hoc signature this build makes (--allow-adhoc): "
                        "not a bundle Pro Tools would load")
        else:
            check(False, "carries only the ad-hoc signature this build makes, which Pro "
                         "Tools will not load: sign it with tools/sign-aax.sh, or pass "
                         "--allow-adhoc to check a build")
    else:
        authority = next((line.split("=", 1)[1].strip() for line in details.splitlines()
                          if line.startswith("Authority=")), "")
        if authority:
            check(True, "is signed by %s" % authority)
        else:
            check(False, "codesign names no signing authority for it")

    print("\naax   %d checks, %d failure%s" % (checks, failures, "" if failures == 1 else "s"))
    if failures:
        return 1
    if unasked:
        sys.stderr.write("aax   the category was not checked: this run does not count as a pass\n")
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
