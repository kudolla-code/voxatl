#!/usr/bin/env python3
"""Check the shape of a built AAX bundle — what Pro Tools reads before loading it.

Pro Tools does not take an AAX plug-in on trust: the bundle carries the
.aaxplugin extension, a binary with the architectures the machine might be, an
icon the Finder and the plug-in menu can draw, the minimum macOS each slice's
headers need and the version its plist reports, the AAX identifier the wrapper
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

The floor and the version are claims the bundle makes about itself rather than
values this project picks per format: every slice's Mach-O headers name the
minimum macOS they need, and the plist's CFBundleShortVersionString and
CFBundleVersion name the build. Both are held to what native/CMakeLists.txt
builds — the deployment target and project()'s VERSION, copied below and kept
honest by --check-constants — because a cache that quietly raised the floor, or a
plist left by a configure, can leave a bundle that opens only above the macOS the
README promises while every check above it passes.

The signature is the last thing Pro Tools reads, and the build leaves the bundle
ad-hoc signed — the signature macOS accepts for a bundle built here and Pro Tools
never loads. So an ad-hoc bundle is a failure unless `--allow-adhoc` says this run
is checking a build rather than a bundle for Pro Tools (the AAX build passes that
flag for exactly that reason). A bundle with no signature at all fails either way,
and a PACE-wrapped one passes only when codesign names the authority it carries.

With --record, a run that passed also writes what it read beside the bundle, as
<bundle>.validated.txt: the bundle's hash, the source state the tree was in,
how many checks passed, the time and the validator that wrote it. The build's
guard passes it, so the bundle a build leaves says which one was read, and
tools/sign-aax.sh — the step that gives it the PACE signature — refuses a bundle
with no such record or one that no longer hashes to it. That is the tie between
the two: a bundle rebuilt, or already signed, after the guard ran would otherwise
carry a signature nothing here earned. The hash is tools/tree_hash.sh's, asked of
that file rather than spelled out again, so the two sides cannot hash one bundle
two ways, and so is the state line, which is the build's own when it exported one
(VOXATL_SOURCE_STATE) and this run's otherwise.

Exit 0 when every check passed, 1 when one failed, 2 when there is nothing to check
or a value could not be asked (no defines, no codesign) — the same shape as
`vst3_validate.py`, so a packaging run can record a skip instead of a pass.
"""
import argparse
import datetime
import hashlib
import os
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
# Its CMAKE_OSX_DEPLOYMENT_TARGET and project() VERSION. Same argument as above:
# these are what this tree builds, so a copy checking other values would pass a
# bundle this project does not make.
MINIMUM_MACOS = "12.0"
VERSION = "1.0.0"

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


def same_version(left, right):
    """12, 12.0 and 12.0.0 are the same claim: trailing zeros are not a version."""
    def parts(text):
        words = str(text).split(".")
        while len(words) > 1 and words[-1] == "0":
            words.pop()
        return words
    return parts(left) == parts(right)


def floors_of(binary, slices):
    """Each slice's minimum macOS, as vtool names it; None when it cannot be asked.

    One block per architecture: `minos` under LC_BUILD_VERSION, and the `version`
    under LC_VERSION_MIN_MACOSX, which a pre-10.12 deployment target still writes.
    That load command comes after `cmd` on its own line, and `version` also names
    the tool that linked the slice, so the marker is what tells the two apart. vtool
    prints no architecture header for a single-slice file, so its one floor is
    given to the slices lipo read.
    """
    tool = shutil.which("vtool")
    if tool is None:
        return None
    try:
        finished = subprocess.run([tool, "-show-build", str(binary)],
                                  capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.SubprocessError):
        return None
    if finished.returncode != 0:
        return None

    def floor_in(block):
        found = re.search(r"^\s*minos +(\S+)$", block, re.M)
        if found:
            return found.group(1)
        if re.search(r"^\s*cmd +LC_VERSION_MIN_MACOSX$", block, re.M):
            found = re.search(r"^\s*version +(\S+)$", block, re.M)
            if found:
                return found.group(1)
        return None

    blocks = re.split(r"^.*\(architecture ([^)]+)\):\s*$", finished.stdout, flags=re.M)
    if len(blocks) == 1:
        floor = floor_in(blocks[0])
        return {} if floor is None else dict.fromkeys(slices, floor)
    floors = {}
    for arch, block in zip(blocks[1::2], blocks[2::2]):
        floor = floor_in(block)
        if floor is not None:
            floors[arch] = floor
    return floors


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


# The file the constants above are copies of, unless --cmake says otherwise.
CMAKE = pathlib.Path(__file__).resolve().parent.parent / "native" / "CMakeLists.txt"


def cmake_constants(path):
    """What native/CMakeLists.txt builds with: identifier, category, slices, floor, version."""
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
    floor = find(r'set\(CMAKE_OSX_DEPLOYMENT_TARGET\s+"([^"]+)"',
                 "CMAKE_OSX_DEPLOYMENT_TARGET")
    version = find(r"^project\(\s*VoxAtl\s+VERSION\s+(\S+)", "the project's VERSION")
    return (identifier, category, " ".join(sorted(slices.split(";"))), floor, version)


def check_constants(path):
    """Fail when the copies above no longer say what the build says.

    A stale copy is the quiet failure: the validator and the build agree with each
    other while both disagree with what Pro Tools reads, so a bundle passes a check
    that describes a plug-in this tree no longer makes. The build runs this as a
    guard, and the fixture test runs it against a CMakeLists it has edited.
    """
    try:
        identifier, category, slices, floor, version = cmake_constants(path)
    except ValueError as problem:
        failed(str(problem))
        return 1
    wanted = (("the identifier", identifier, IDENTIFIER),
              ("the category", category, CATEGORY),
              ("the architectures", slices, " ".join(sorted(ARCHS))),
              ("the deployment target", floor, MINIMUM_MACOS),
              ("the project version", version, VERSION))
    failures = 0
    for what, built, checked in wanted:
        if built == checked:
            say("%s %s gives the wrapper is the one this file checks" % (what, path.name))
        else:
            failures += 1
            failed("%s %s gives the wrapper is %s, and this file checks %s"
                   % (what, path.name, built, checked))
    return 1 if failures else 0


def captured_state():
    """The source state a build recorded before it linked, if it recorded one.

    A workflow build exports VOXATL_SOURCE_STATE naming a file that holds the
    line tools/tree_hash.sh's source_state wrote before the build ran. The record
    is about what the bundle was built from, and a file the build itself writes
    is not part of that: taken after the link, the line would call the sources
    changed for something the build had just produced. A build with no capture —
    a person's, or a suite's — states the tree as the record is written, which is
    the same line unless something has touched the tree since.

    A capture that does not hold that one line is the caller's bug rather than a
    state to record, so it raises: the run writes no record and the build that
    asked for one fails, instead of shipping a claim nothing supports.
    """
    path = os.environ.get("VOXATL_SOURCE_STATE")
    if not path:
        return None
    try:
        lines = pathlib.Path(path).read_text().splitlines()
    except OSError:
        lines = []
    if len(lines) == 1 and lines[0].startswith("commit  "):
        return lines
    raise ValueError("VOXATL_SOURCE_STATE names %s, which does not hold one "
                     "source_state line, so there is no tree to record" % path)


def facts(bundle):
    """The bundle's hash and the source state above it, from tree_hash.sh.

    One call, because that file holds both facts: the hash of a directory, and
    the record line naming the commit the tree was at. Asking twice would take
    two answers from two moments of a build, and spelling either out here is how
    this record and the image's would come to disagree about what was built — so
    the line is carried as that file writes it, columns included, rather than
    parsed and re-spaced.

    The state is the build's own when it captured one, and the walk that would
    take it here is skipped rather than made redundant: see captured_state.

    The repository is found by walking up from the bundle rather than assumed,
    because git reports changes under the directory it is asked about: a bundle
    two levels down would not see a dirty file at the top of the tree. A bundle
    outside every repository is asked about where it sits, and its record says
    it has no commit to name: signing a copy away from its build tree starts
    with that record, so refusing to write one would lose the only tie between
    the copy and a gate that read it.
    """
    tool = pathlib.Path(__file__).resolve().parent / "tree_hash.sh"
    root = next((parent for parent in [bundle, *bundle.parents]
                 if (parent / ".git").exists()), None)
    if not tool.is_file() or shutil.which("bash") is None:
        return None, []
    try:
        captured = captured_state()
    except ValueError as problem:
        sys.stderr.write("aax   %s\n" % problem)
        return None, []
    script = '. "$1" && tree_hash "$2"'
    if captured is None:
        script += '; source_state "$3"'
    try:
        finished = subprocess.run(
            ["bash", "-c", script, "_", str(tool), str(bundle),
             str(root or bundle)], capture_output=True, text=True, timeout=300)
    except (OSError, subprocess.SubprocessError):
        return None, []
    lines = finished.stdout.splitlines()
    if finished.returncode != 0 or not lines:
        return None, []
    if captured is not None:
        return lines[0].strip(), captured
    if len(lines) < 2:
        return None, []
    return lines[0].strip(), lines[1:]


def record_beside(bundle, checks, allow_adhoc):
    """Write the hash this run passed beside the bundle; its path, or None.

    tools/sign-aax.sh signs only a bundle that still hashes to the line written
    here, which is what ties the signature to a bundle somebody read. It sits
    beside the bundle for the same reason the signing record does: a file inside
    a bundle is a change to what a signature covers, and the hash it states would
    never match again.
    """
    digest, state = facts(bundle)
    if digest is None:
        return None
    try:
        stamp = hashlib.sha256(
            pathlib.Path(__file__).read_bytes()).hexdigest()[:12]
    except OSError:
        return None
    when = datetime.datetime.now(datetime.timezone.utc).strftime(
        "%Y-%m-%d %H:%M:%S UTC")
    lines = [
        "%s, read by tools/aax_validate.py" % bundle.name,
        "",
        "sha256          %s" % digest,
        *state,
        "checks          %d, no failures%s"
        % (checks, ", --allow-adhoc" if allow_adhoc else ""),
        "validated       %s" % when,
        "validated by    tools/aax_validate.py %s" % stamp,
        "",
        "# a bundle that no longer hashes to this sha256 is not the one this",
        "# record was written for, and tools/sign-aax.sh will not sign it.",
    ]
    record = bundle.parent / (bundle.name + ".validated.txt")
    try:
        record.write_text("\n".join(lines) + "\n")
    except OSError:
        return None
    return record


def main(argv):
    parser = argparse.ArgumentParser(description="Check the structure of an AAX bundle.")
    parser.add_argument("bundle", nargs="?", help="the .aaxplugin bundle to check")
    parser.add_argument("--check-constants", action="store_true",
                        help="check IDENTIFIER, CATEGORY, ARCHS, MINIMUM_MACOS and "
                             "VERSION against the values native/CMakeLists.txt builds with")
    parser.add_argument("--cmake", default=None,
                        help="the CMakeLists.txt to read for --check-constants "
                             "(default: native/CMakeLists.txt beside this file)")
    parser.add_argument("--defs", default=None,
                        help="the Defs.txt the bundle was compiled with "
                             "(default: JuceLibraryCode/*/Defs.txt above the bundle)")
    parser.add_argument("--allow-adhoc", action="store_true",
                        help="accept the ad-hoc signature the build makes: a check of "
                             "a build, not of a bundle Pro Tools would load")
    parser.add_argument("--record", action="store_true",
                        help="write <bundle>.validated.txt beside a bundle that "
                             "passed: the hash tools/sign-aax.sh holds the "
                             "bundle it signs to")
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

    floors = floors_of(binary, present or ARCHS)
    if floors is None:
        unreadable("minimum macOS version")
    else:
        # Only the slices that are there: a missing one is the check above's, and a
        # second line about a slice that does not exist would be this check failing
        # for that one's reason.
        there = [arch for arch in ARCHS if present is None or arch in present]
        wrong = [arch for arch in there
                 if not same_version(floors.get(arch, ""), MINIMUM_MACOS)]
        if not wrong:
            check(True, "%s needs macOS %s on every slice" % (executable_name, MINIMUM_MACOS))
        else:
            claims = sorted({floors.get(arch, "no floor") for arch in wrong})
            check(False, "%s needs macOS %s on %s, and this tree's deployment target is "
                         "macOS %s" % (executable_name, " and ".join(claims),
                                       " ".join(wrong), MINIMUM_MACOS))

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

    for key in ("CFBundleShortVersionString", "CFBundleVersion"):
        claimed = str(plist.get(key) or "").strip()
        if claimed and same_version(claimed, VERSION):
            check(True, "%s is %s, the version this tree builds" % (key, claimed))
        else:
            check(False, "%s is %s, and this tree builds %s"
                  % (key, claimed or "empty", VERSION))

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

    # The bundle is named in the summary, so a build log that carries this line
    # says which bundle was read and not only that something passed: a job that
    # counts the line can then hold it to the bundle it built, the way the disk
    # image's verifier names the image it read.
    print("\naax   %s  %d checks, %d failure%s"
          % (bundle, checks, failures, "" if failures == 1 else "s"))
    if failures:
        return 1
    if unasked:
        sys.stderr.write("aax   the category was not checked: this run does not count as a pass\n")
        return 2
    if args.record:
        record = record_beside(bundle.resolve(), checks, args.allow_adhoc)
        if record is None:
            failed("every check passed, but the record beside %s could not be "
                   "written: tools/sign-aax.sh would then refuse the bundle as "
                   "one nothing had validated" % bundle)
            return 1
        say("the hash of what passed is in %s" % record)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
