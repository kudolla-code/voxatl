/* A minimal host: loads the built AU and VST3 through JUCE's plugin formats the
   way a DAW would, instantiates each, renders audio through it, checks the
   latency it reports, drives it by parameter ID, lists every parameter the host
   can see (identity, name, current text, normalised value, steps), and writes
   each declared default back through the format to require the same bits.

   Usage: host_test [bundle ...] — with no arguments it looks in dist/plugins and
   in the build's own artefacts directory. Exit status is non-zero if any check
   fails. `--ranges` prints the parameter ranges instead, and refuses a bundle
   that does not carry this tree's editor hash: a dump has to say where it came
   from. `--state` saves the state through the wrapper, moves every parameter,
   restores it and requires them all to come back. */
#include <juce_audio_processors/juce_audio_processors.h>
#include <juce_audio_utils/juce_audio_utils.h>

#include "TestGuiLayer.h"
#include "../Source/dsp/ChainParams.h"
#include "../Source/FactoryPresets.h"
#include "EditorStamp.h" // this tree's VOXATL_EDITOR_SHA, baked in by the build

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <set>
#include <string>
#include <vector>

#if JUCE_MAC
#include <mach-o/dyld.h>
#endif

namespace {

int failures = 0;
int checks = 0;

void check(bool ok, const std::string& what) {
    ++checks;
    if (!ok) ++failures;
    std::printf("%s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
}

constexpr double kSampleRate = 48000.0;
constexpr int kBlock = 512;

/* A hosted parameter keeps the plug-in's own string ID when the format has one
   (VST3); AUv2 addresses parameters by number, so there the host-facing identity
   is the parameter's name. */
juce::String parameterId(juce::AudioProcessorParameter* p) {
    if (auto* hosted = dynamic_cast<juce::HostedAudioProcessorParameter*>(p)) return hosted->getParameterID();
    return {};
}

juce::String identityOf(juce::AudioProcessorParameter* p) {
    const auto id = parameterId(p);
    const bool numeric = id.isNotEmpty() && id.containsOnly("0123456789");
    return numeric ? p->getName(64).trim() : id;
}

const voxatl::ParamSpec* specForName(const juce::String& name) {
    static const auto specs = voxatl::parameterSpecs();
    for (const auto& spec : specs)
        if (name.trim() == juce::String(spec.name).trim()) return &spec;
    return nullptr;
}

const voxatl::ParamSpec* specForId(const std::string& id) {
    static const auto specs = voxatl::parameterSpecs();
    for (const auto& spec : specs)
        if (spec.id == id) return &spec;
    return nullptr;
}

/* What each format hands the host, kept so the two can be compared once both
   have loaded: a session moving from the AU to the VST3 must find the same
   parameters under the same names and with the same step counts. */
struct Exposed {
    juce::String format;
    std::vector<juce::String> rows; // "name|steps"
};
std::vector<Exposed> exposedByFormat;

int countByName(juce::AudioPluginInstance& instance, const juce::String& name) {
    int n = 0;
    for (auto* p : instance.getParameters())
        if (p->getName(64).trim().equalsIgnoreCase(name)) ++n;
    return n;
}

std::vector<juce::String> identitySequence(juce::AudioPluginInstance& instance) {
    std::vector<juce::String> out;
    for (auto* p : instance.getParameters()) out.push_back(identityOf(p));
    return out;
}

int countMatching(juce::AudioPluginInstance& instance, const juce::String& wanted) {
    int n = 0;
    for (auto* p : instance.getParameters()) {
        const auto identity = identityOf(p);
        if (identity.equalsIgnoreCase(wanted) || parameterId(p) == wanted) ++n;
    }
    return n;
}

bool setParameter(juce::AudioPluginInstance& instance, const juce::String& wanted, float value) {
    for (auto* p : instance.getParameters()) {
        const auto identity = identityOf(p);
        const auto name = p->getName(64).trim();
        // exact identity, or a name that starts with the id followed by a space
        // (the band faces are named "B3 Thresh" for the id bands.2.thr)
        if (identity.equalsIgnoreCase(wanted) || name.equalsIgnoreCase(wanted)
            || parameterId(p) == wanted) {
            p->setValueNotifyingHost(juce::jlimit(0.0f, 1.0f, value));
            return true;
        }
    }
    return false;
}

struct Rendered {
    std::vector<float> sent, received;
    float peak {0.0f};
    bool finite {true};
};

/* Render a 440 Hz tone through the instance, keeping both the signal that went
   in and the signal that came out so latency can be measured, not assumed. */
Rendered render(juce::AudioPluginInstance& instance, int blocks) {
    Rendered result;
    result.sent.reserve((size_t) kBlock * (size_t) blocks);
    result.received.reserve((size_t) kBlock * (size_t) blocks);

    juce::AudioBuffer<float> buffer(2, kBlock);
    juce::MidiBuffer midi;
    double phase = 0.0;
    const double inc = 2.0 * juce::MathConstants<double>::pi * 440.0 / kSampleRate;

    for (int b = 0; b < blocks; ++b) {
        for (int i = 0; i < kBlock; ++i) {
            const float v = float(0.25 * std::sin(phase));
            phase += inc;
            buffer.setSample(0, i, v);
            buffer.setSample(1, i, v);
            result.sent.push_back(v);
        }
        instance.processBlock(buffer, midi);
        for (int i = 0; i < kBlock; ++i) {
            const float v = buffer.getSample(0, i);
            if (!std::isfinite(v)) result.finite = false;
            result.peak = std::max(result.peak, std::fabs(v));
            result.received.push_back(v);
        }
    }
    return result;
}

double correlationAtLag(const Rendered& r, int lag) {
    if (lag < 0 || lag >= int(r.received.size())) return 0.0;
    double num = 0.0, den = 0.0, power = 0.0;
    for (int i = lag; i < int(r.received.size()); ++i) {
        const double dry = r.sent[(size_t) (i - lag)];
        const double wet = r.received[(size_t) i];
        num += dry * wet;
        den += dry * dry;
        power += wet * wet;
    }
    return (den > 0.0 && power > 0.0) ? num / std::sqrt(den * power) : 0.0;
}

std::vector<juce::File> defaultCandidates() {
    const juce::File exe = juce::File::getSpecialLocation(juce::File::currentExecutableFile);
    const juce::File cwd = juce::File::getCurrentWorkingDirectory();
    std::vector<juce::File> out;
    for (const auto& base : {exe.getParentDirectory().getParentDirectory().getParentDirectory(), cwd, cwd.getParentDirectory()})
        for (const char* name : {"dist/plugins/VoxAtl.component", "dist/plugins/VoxAtl.vst3"})
            out.push_back(base.getChildFile(name));
    return out;
}

std::vector<juce::String> parameterRows(juce::AudioPluginInstance& instance) {
    std::vector<juce::String> rows;
    for (auto* p : instance.getParameters()) {
        const int steps = p->getNumSteps();
        rows.push_back(p->getName(64).trim() + "|"
                       + (steps > 1000000 ? juce::String("continuous") : juce::String(steps)));
    }
    return rows;
}

/* The files a bundle keeps its code in, in the same order the tooling looks:
   Contents/MacOS when it holds anything, then Contents, then the bundle itself.
   Kept in step with Tools/editor_stamp.py's `binaries`, because the two answer
   the same question about the same bundle. */
std::vector<juce::File> bundleBinaries(const juce::File& bundle) {
    std::vector<juce::File> found;
    for (const char* inner : {"Contents/MacOS", "Contents"}) {
        const auto dir = bundle.getChildFile(inner);
        if (! dir.isDirectory()) continue;
        for (const auto& entry : juce::RangedDirectoryIterator(dir, false, "*", juce::File::findFiles))
            found.push_back(entry.getFile());
        if (! found.empty()) return found;
    }
    found.push_back(bundle);
    return found;
}

bool fileContains(juce::File file, const std::string& needle) {
    juce::MemoryBlock data;
    if (! file.existsAsFile() || ! file.loadFileAsData(data)) return false;
    const auto* first = static_cast<const char*>(data.getData());
    return std::search(first, first + data.getSize(), needle.begin(), needle.end())
           != first + data.getSize();
}

/* True when the bundle carries the hash of the editor sources this binary was
   built from. The build bakes VOXATL_EDITOR_SHA into the editor and a
   64-character hash is kept verbatim by the optimiser, so the bundle answers
   this itself — the same test `Tools/editor_stamp.py check` makes.

   `--ranges` applies it before printing a single row. A dump made by hand
   (`host_test --ranges dist/plugins/... > dump.tsv`) would otherwise certify
   ranges read out of a bundle compiled from other sources, which is the one
   thing the dump is used to rule out. */
bool carriesThisTreesEditorHash(const juce::File& bundle) {
    const std::string wanted(VOXATL_EDITOR_SHA);
    for (const auto& file : bundleBinaries(bundle))
        if (fileContains(file, wanted)) return true;
    return false;
}

/* The code the host actually opened, as against the bundle it was handed.

   An Audio Unit is chosen by description, not by path: the system registrar
   answers with whichever installed copy declares that id, so a bundle named on
   the command line can be ignored in favour of the one under ~/Library — a
   dist/legacy build then reports the installed build's parameters, counts and
   latency under its own name, and every check passes on code no host loaded.
   The registrar will not say which file it read (JUCE writes the path it was
   asked for into the description), but the process will: the image it loaded is
   named by dyld. The path has to be the bundle's own binary, not merely a file
   with the same bytes — two copies of one build are still two files, and a gate
   that accepted the twin would be certifying a copy of the code under test. */

/* Every VoxAtl image dyld has mapped in this process, in load order. Snapshot it
   around createPluginInstance: the difference is the image *this* instantiation
   opened, so a later check cannot be satisfied by a copy that was already there.
   Both formats are listed because host_test can load the AU and the VST3 in one
   run; the snapshot, not the format name, says which one is new. */
juce::StringArray voxatlImagesInProcess() {
    juce::StringArray out;
   #if JUCE_MAC
    const uint32_t images = _dyld_image_count();
    for (uint32_t i = 0; i < images; ++i) {
        const char* const name = _dyld_get_image_name(i);
        if (name == nullptr) continue;
        const auto path = juce::File(name).getFullPathName();
        if (path.contains("/VoxAtl.component/") || path.contains("/VoxAtl.vst3/")) out.add(path);
    }
   #endif
    return out;
}

juce::String whatWasLoadedInsteadOf(const juce::File& bundle,
                                    const juce::StringArray& before,
                                    const juce::StringArray& after) {
   #if JUCE_MAC
    const auto binaries = bundleBinaries(bundle);
    auto belongsToBundle = [&binaries](const juce::String& path) {
        const juce::File image(path);
        for (const auto& binary : binaries)
            if (image == binary) return true;
        return false;
    };

    juce::StringArray added;
    for (const auto& path : after)
        if (! before.contains(path)) added.add(path);

    if (! added.isEmpty()) {
        juce::StringArray foreign;
        for (const auto& path : added)
            if (! belongsToBundle(path)) foreign.add(path);
        if (foreign.isEmpty()) return {};
        return foreign.joinIntoString(", ");
    }

    /* Nothing new: the instance reused code that was already mapped (a second
       instance, or this format was loaded by an earlier argument). Then the only
       proof left is that the named bundle's own binary is what was mapped. */
    if (after.isEmpty()) return "no VoxAtl code is loaded in this process";
    for (const auto& path : after)
        if (belongsToBundle(path)) return {};
    return after.joinIntoString(", ");
   #else
    juce::ignoreUnused(bundle, before, after);
    return {};
   #endif
}

/* The one check both modes make on a loaded instance: the image this call opened
   is the bundle named, and a mismatch names the code that was loaded instead. */
bool loadedTheBundleNamed(const juce::File& file, const juce::StringArray& before,
                          const juce::StringArray& after) {
    if (const auto instead = whatWasLoadedInsteadOf(file, before, after); instead.isNotEmpty()) {
        check(false, "the host loaded " + instead.toStdString() + ", not "
                         + file.getFullPathName().toStdString()
                         + " (an Audio Unit loads from its installed copy, so name that path)");
        return false;
    }
    // Name the image dyld mapped, not just the bundle asked for: the pass line
    // should be evidence of which file ran, and a copy with the same contents
    // still has a different path.
    juce::String loaded;
   #if JUCE_MAC
    for (const auto& path : after)
        for (const auto& binary : bundleBinaries(file))
            if (juce::File(path) == binary) loaded = path;
   #endif
    check(true, "the host loaded "
                    + (loaded.isNotEmpty() ? loaded : file.getFullPathName()).toStdString()
                    + ", the bundle named");
    return true;
}

/* The range as the shipped bundle reports it, one row per parameter: the
   endpoint texts a host shows (they carry the unit) and the IDs/names needed to
   tie them back to Tests/param_ids.txt. `--ranges` prints these rows instead of
   running the checks, so tools/build-dmg.sh can compare a built bundle against
   the recorded contract — a bundle whose table moved would otherwise only be noticed by
   loading it in a DAW. */
void dumpRanges(juce::AudioPluginFormatManager& manager, juce::AudioPluginFormat& format,
                const juce::File& file) {
    juce::OwnedArray<juce::PluginDescription> types;
    format.findAllTypesForFile(types, file.getFullPathName());
    if (types.isEmpty()) {
        std::fprintf(stderr, "no plugin type in %s\n", file.getFullPathName().toRawUTF8());
        std::exit(1);
    }
    juce::String error;
    const auto imagesBefore = voxatlImagesInProcess();
    std::unique_ptr<juce::AudioPluginInstance> instance =
        manager.createPluginInstance(*types[0], kSampleRate, kBlock, error);
    const auto imagesAfter = voxatlImagesInProcess();
    if (instance == nullptr) {
        std::fprintf(stderr, "cannot instantiate %s: %s\n", file.getFullPathName().toRawUTF8(),
                     error.toRawUTF8());
        std::exit(1);
    }
    if (const auto instead = whatWasLoadedInsteadOf(file, imagesBefore, imagesAfter); instead.isNotEmpty()) {
        std::fprintf(stderr, "cannot dump %s: the host loaded %s instead — name the installed copy\n",
                     file.getFullPathName().toRawUTF8(), instead.toRawUTF8());
        std::exit(1);
    }
    instance->setPlayConfigDetails(2, 2, kSampleRate, kBlock);
    instance->prepareToPlay(kSampleRate, kBlock);
    for (auto* p : instance->getParameters()) {
        std::printf("range\t%s\t%s\t%s\t%s\t%s\n", format.getName().toRawUTF8(),
                    parameterId(p).toRawUTF8(), p->getName(64).trim().toRawUTF8(),
                    p->getText(0.0f, 24).toRawUTF8(), p->getText(1.0f, 24).toRawUTF8());
        // A discrete parameter's endpoints are names ("Off", "C#", "1x"), so its
        // bounds say nothing about it — the whole list does. getNumSteps() cannot
        // be trusted for this: the AU wrapper reports two intervals for a two-way
        // switch. Sampling does it: neighbouring values that print the same word
        // are one option, and a list that comes out identical at two resolutions
        // is the option list. A continuous parameter prints a new number at each
        // sample, so its list changes with the resolution and it is left alone.
        auto optionsAt = [p](int probes) {
            juce::StringArray labels;
            for (int i = 0; i <= probes; ++i) {
                const juce::String text = p->getText(float(i) / float(probes), 24);
                if (labels.isEmpty() || labels[labels.size() - 1] != text) labels.add(text);
            }
            return labels;
        };
        const auto coarse = optionsAt(32), fine = optionsAt(64);
        if (coarse.size() > 1 && coarse.size() <= 33 && coarse.joinIntoString("\n") == fine.joinIntoString("\n")) {
            std::printf("opts\t%s\t%s\t%s\t%s\n", format.getName().toRawUTF8(),
                        parameterId(p).toRawUTF8(), p->getName(64).trim().toRawUTF8(),
                        coarse.joinIntoString("|").toRawUTF8());
        }
    }
}

void listParameters(juce::AudioPluginInstance& instance) {
    const auto& params = instance.getParameters();
    // `address` is what a session stores: the AU numbers its parameters and VST3
    // names them, so on the AU this is the value saved automation is keyed by.
    std::printf("\n  %-8s %-24s %-24s %-12s %-8s %s\n", "address", "identity", "name", "text", "value", "steps");
    for (auto* p : params) {
        const juce::String text = p->getText(p->getValue(), 16);
        const int steps = p->getNumSteps();
        const juce::String stepsText = steps > 1000000 ? "continuous" : juce::String(steps);
        const juce::String address = parameterId(p);
        const juce::String identity = identityOf(p);
        const juce::String name = p->getName(24);
        std::printf("  %-8s %-24s %-24s %-12s %-8.3f %s\n",
                    (address.isEmpty() ? juce::String("-") : address).toRawUTF8(),
                    identity.toRawUTF8(),
                    name.toRawUTF8(),
                    text.toRawUTF8(),
                    p->getValue(),
                    stepsText.toRawUTF8());
    }
}

/* What a session saves is whatever the wrapper hands out of
   AudioProcessor::getStateInformation — the AU's ClassInfo plist, the VST3
   component state — and what it loads back goes through setStateInformation.
   Neither of those is reached by a test that calls the processor's own XML
   methods, so this drives the same two calls a DAW makes.

   What each format can prove differs, and it was measured rather than assumed
   (a build whose setStateInformation restored nothing was run through this):
   the AU wrapper keeps its own copy of every parameter value in ClassInfo and
   puts them back itself, so that run still passes on the AU and it is the
   envelope round trip that is certified there. The VST3 wrapper restores
   through the component's state, so the plug-in's own restore is what the
   VST3 run exercises — with the mutation it fails, 66 of 81 parameters off. */
struct ParamState {
    juce::String identity;
    float value {0.0f};
    juce::String text;
};

/* `skipHostProgram` leaves out the VST3 wrapper's own "Program" parameter. It is
   not state the plug-in writes: the wrapper keeps it as a view of the program
   list and syncs it on its own schedule, so two instances restored from the same
   bytes can disagree about it for a moment, and a comparison there measures the
   wrapper's timing rather than what came back. The program itself is checked
   through getCurrentProgram() and through the state the plug-in writes. */
std::vector<ParamState> snapshotParameters(juce::AudioPluginInstance& instance,
                                           bool skipHostProgram = false) {
    std::vector<ParamState> out;
    for (auto* p : instance.getParameters()) {
        if (skipHostProgram && p->getName(64).trim().equalsIgnoreCase("Program")) continue;
        out.push_back({identityOf(p), p->getValue(), p->getText(p->getValue(), 32)});
    }
    return out;
}

/* The plug-in's own state inside whatever envelope the format wraps it in. The
   VST3 wrapper keeps a "VST3PluginState" element holding the component's bytes
   as base64; the AU keeps a ClassInfo plist this host cannot open. Where the
   plug-in's XML can be found, it is returned so what is in it can be counted
   rather than assumed. */
std::unique_ptr<juce::XmlElement> findPluginState(juce::XmlElement& envelope) {
    auto looksLikeState = [](juce::XmlElement* xml) {
        return xml != nullptr && xml->getNumChildElements() > 0
               && xml->getChildElement(0)->hasTagName("PARAM");
    };
    if (looksLikeState(&envelope)) return std::unique_ptr<juce::XmlElement>(new juce::XmlElement(envelope));

    for (auto* child : envelope.getChildIterator()) {
        juce::MemoryBlock decoded;
        if (! decoded.fromBase64Encoding(child->getAllSubText().trim()) || decoded.getSize() == 0)
            continue;
        std::unique_ptr<juce::XmlElement> inner(
            juce::AudioProcessor::getXmlFromBinary(decoded.getData(), int(decoded.getSize())));
        if (looksLikeState(inner.get())) return inner;
    }
    return nullptr;
}

/* Removes the program a state names, in place: what a build older than
   currentProgram wrote is the same tree without that attribute. The VST3
   wrapper's base64 child is decoded, stripped and put back; the AU keeps a
   ClassInfo plist this host cannot open, so it answers false there and the caller
   says so rather than pretending the case was covered. */
// Set by whichever format can carry the old-format case, so the run as a whole
// says whether it was covered through a host wrapper at all.
static bool oldStateExercised = false;

bool oldStateBytes(juce::XmlElement& envelope, juce::MemoryBlock& out) {
    auto looksLikeState = [](juce::XmlElement* xml) {
        return xml != nullptr && xml->getNumChildElements() > 0
               && xml->getChildElement(0)->hasTagName("PARAM");
    };
    for (int i = 0; i < envelope.getNumChildElements(); ++i) {
        juce::MemoryBlock decoded;
        if (! decoded.fromBase64Encoding(envelope.getChildElement(i)->getAllSubText().trim())
            || decoded.getSize() == 0)
            continue;
        std::unique_ptr<juce::XmlElement> inner(
            juce::AudioProcessor::getXmlFromBinary(decoded.getData(), int(decoded.getSize())));
        if (! looksLikeState(inner.get()) || ! inner->hasAttribute("currentProgram"))
            continue;
        inner->removeAttribute("currentProgram");
        juce::MemoryBlock reencoded;
        juce::AudioProcessor::copyXmlToBinary(*inner, reencoded);

        /* Rebuilt rather than edited in place: setText() appends a text node to an
           element that already has one, so writing the new bytes over the old ones
           leaves both and the envelope still decodes to the state it had. */
        juce::XmlElement rebuilt(envelope.getTagName());
        for (int a = 0; a < envelope.getNumAttributes(); ++a)
            rebuilt.setAttribute(envelope.getAttributeName(a), envelope.getAttributeValue(a));
        for (int c = 0; c < envelope.getNumChildElements(); ++c) {
            auto* copy = new juce::XmlElement(*envelope.getChildElement(c));
            rebuilt.addChildElement(copy);
            if (c == i) {
                copy->deleteAllChildElements();
                copy->addTextElement(reencoded.toBase64Encoding());
            }
        }
        juce::AudioProcessor::copyXmlToBinary(rebuilt, out);
        return true;
    }
    return false;
}

void testStateRoundTrip(juce::AudioPluginFormatManager& manager, juce::AudioPluginFormat& format,
                        const juce::File& file) {
    std::printf("\n== %s through %s: saved state\n", file.getFileName().toRawUTF8(),
                format.getName().toRawUTF8());
    juce::OwnedArray<juce::PluginDescription> types;
    format.findAllTypesForFile(types, file.getFullPathName());
    check(! types.isEmpty(), "the bundle offers a plugin type through "
                             + format.getName().toStdString()
                             + " (an Audio Unit is visible only inside a login session: the "
                               "registrar answers only there)");
    if (types.isEmpty()) return;

    juce::String error;
    const auto imagesBefore = voxatlImagesInProcess();
    std::unique_ptr<juce::AudioPluginInstance> instance =
        manager.createPluginInstance(*types[0], kSampleRate, kBlock, error);
    const auto imagesAfter = voxatlImagesInProcess();
    check(instance != nullptr, "instantiated by the host (" + error.toStdString() + ")");
    if (instance == nullptr) return;
    if (! loadedTheBundleNamed(file, imagesBefore, imagesAfter)) return;
    instance->setPlayConfigDetails(2, 2, kSampleRate, kBlock);
    instance->prepareToPlay(kSampleRate, kBlock);

    auto& params = instance->getParameters();
    /* The VST3 wrapper adds a "Program" parameter of its own: writing it loads a
       factory program, which resets every other parameter. That is a preset
       change, not a parameter edit, so it is left out of the move below — with
       it in, the last program loaded decides the state under test and the check
       meant to prove the restore works would be measuring the preset table. */
    auto isProgramSelector = [](juce::AudioProcessorParameter* p) {
        return p->getName(64).trim().equalsIgnoreCase("Program");
    };
    /* The program is state the host does not hold as a parameter, so it is the
       non-parameter state this test can move and then require back. Loaded
       before the parameters are moved: setCurrentProgram resets them all. */
    const int programCount = instance->getNumPrograms();
    const int programBeforeSave = programCount > 2 ? 2 : 0;
    const juce::String programNameBeforeSave = instance->getProgramName (programBeforeSave);
    instance->setCurrentProgram(programBeforeSave);
    int movable = 0;
    // A different value on every parameter, none of them the one it started at,
    // so a state that restored the first few and gave up would still be caught.
    // Each value is put on the grid the parameter can actually hold: a switch
    // and a choice list store an index, so 0.11 on a two-way switch is not a
    // value that can come back and asking for it would test the format's
    // quantising rather than the plug-in's state.
    for (int i = 0; i < params.size(); ++i) {
        auto* p = params[i];
        if (isProgramSelector(p)) continue;
        ++movable;
        const float startedAt = p->getValue();
        const int steps = p->getNumSteps();
        float value = float((i * 37 + 11) % 101) / 100.0f;
        if (steps > 0 && steps < 1000) {
            value = float(std::lround(double(value) * steps)) / float(steps);
            if (std::fabs(value - startedAt) < 1e-4f)
                value = juce::jlimit(0.0f, 1.0f, value + 1.0f / float(steps));
            if (std::fabs(value - startedAt) < 1e-4f)
                value = juce::jlimit(0.0f, 1.0f, value - 1.0f / float(steps));
        }
        p->setValueNotifyingHost(value);
    }
    const auto movedTo = snapshotParameters(*instance, true);

    float hostProgramBeforeSave = 0.0f;
    for (auto* p : params)
        if (p->getName(64).trim().equalsIgnoreCase("Program"))
            hostProgramBeforeSave = p->getValue();

    juce::MemoryBlock saved;
    instance->getStateInformation(saved);
    check(saved.getSize() > 0, "the host can save state through the wrapper ("
                                   + std::to_string(saved.getSize()) + " bytes)");

    /* What that state means, measured the only way the host can measure it: a
       second instance loaded with the same blob. The host's own value right
       after a write is not the plug-in's value — a switch sent 0.5, or a choice
       sent a value between two indexes, is rounded by the parameter and the
       format's cached copy still says what was sent — so comparing a restored
       instance against the numbers this test wrote would compare two rounding
       paths. Both sides here are restored from the same bytes. */
    juce::String referenceError;
    std::unique_ptr<juce::AudioPluginInstance> reference =
        manager.createPluginInstance(*types[0], kSampleRate, kBlock, referenceError);
    check(reference != nullptr, "a second instance loads the same state (" + referenceError.toStdString() + ")");
    if (reference == nullptr) { instance->releaseResources(); return; }
    reference->setPlayConfigDetails(2, 2, kSampleRate, kBlock);
    reference->prepareToPlay(kSampleRate, kBlock);
    reference->setStateInformation(saved.getData(), int(saved.getSize()));
    const auto expected = snapshotParameters(*reference, true);
    reference->releaseResources();

    // and now move everything, so a restore that does nothing cannot pass
    for (auto* p : params)
        if (! isProgramSelector(p))
            p->setValueNotifyingHost(p->getValue() > 0.5f ? 0.0f : 1.0f);
    const auto scrambled = snapshotParameters(*instance, true);
    int moved = 0;
    for (size_t i = 0; i < movedTo.size() && i < scrambled.size(); ++i)
        if (std::fabs(movedTo[i].value - scrambled[i].value) > 1e-4f) ++moved;
    check(moved > movable / 2, "the values really moved before the restore ("
                                   + std::to_string(moved) + " of "
                                   + std::to_string(movable) + ")");

    /* Move the program as well. Without this the byte comparison below could not
       tell a restored program from one that never moved: the instance saved on
       programBeforeSave, so a restore that ignored the field would write back the
       same number anyway. On Default, a program that failed to return shows up as
       a different blob. */
    instance->setCurrentProgram(0);

    instance->setStateInformation(saved.getData(), int(saved.getSize()));
    const auto restored = snapshotParameters(*instance, true);
    // Printed, not compared: this one is the wrapper's own parameter, and what it
    // says about the program is evidence rather than a contract.
    for (auto* p : params)
        if (p->getName(64).trim().equalsIgnoreCase("Program"))
            std::printf("  the wrapper's Program parameter: %.4f before the save, %.4f after the restore\n",
                        hostProgramBeforeSave, p->getValue());

    int valueMisses = 0, textMisses = 0;
    std::string firstMiss;
    for (size_t i = 0; i < expected.size() && i < restored.size(); ++i) {
        if (std::fabs(expected[i].value - restored[i].value) > 1e-4f) {
            ++valueMisses;
            if (firstMiss.empty())
                firstMiss = expected[i].identity.toStdString() + ": "
                            + std::to_string(expected[i].value) + " in the saved state, "
                            + std::to_string(restored[i].value) + " after the restore";
        } else if (expected[i].text != restored[i].text) {
            ++textMisses;
            if (firstMiss.empty())
                firstMiss = expected[i].identity.toStdString() + " prints '"
                            + expected[i].text.toStdString() + "' in the saved state, '"
                            + restored[i].text.toStdString() + "' after the restore";
        }
    }
    check(restored.size() == expected.size(), "the restored instance still exposes the same parameters");
    check(valueMisses == 0, "every one of " + std::to_string(expected.size())
                                + " parameters comes back as the saved state has it ("
                                + std::to_string(valueMisses) + " off"
                                + (firstMiss.empty() ? "" : ", first: " + firstMiss) + ")");
    check(textMisses == 0, "and every one prints what it printed in the saved state ("
                               + std::to_string(textMisses) + " off"
                               + (firstMiss.empty() ? "" : ", first: " + firstMiss) + ")");
    /* The program is the non-parameter state, and the two wrappers answer
       getCurrentProgram() from their own bookkeeping — the same restore returned
       2 through one and -1 through the other in two runs of this check — so that
       call is reported, not required. What is required is the blob comparison
       just below: the instance is on Default when the state is put back, and the
       plug-in writes that state out again, so a program that did not return
       writes a different blob than the one it was given. */
    /* The program a host shows after a reopen is what the plug-in answers when
       asked: the AU serves kAudioUnitProperty_PresentPreset from a cached preset
       the wrapper refreshes when the processor reports a program change, and the
       VST3 keeps a Program parameter. Both are required here, not printed: a
       restore that left them stale is what showed the wrong preset in a host. */
    check(instance->getCurrentProgram() == programBeforeSave,
          "the wrapper reports the program the state was saved on ("
              + std::to_string(instance->getCurrentProgram()) + " vs "
              + std::to_string(programBeforeSave) + ")");
    check(instance->getProgramName(instance->getCurrentProgram()) == programNameBeforeSave,
          "and names it what it was called when saved ('"
              + instance->getProgramName(instance->getCurrentProgram()).toStdString()
              + " vs '" + programNameBeforeSave.toStdString() + "')");

    // Non-parameter state is whatever else the blob holds. This host cannot
    // interpret the wrapper's envelope, so the claim it can make is the strongest
    // one available: after the restore the plug-in writes back exactly the bytes
    // it was given — a non-parameter field that failed to return would change
    // them.
    juce::MemoryBlock again;
    instance->getStateInformation(again);
    check(again == saved, "and the blob it writes back after the restore is the blob it was given ("
                              + std::to_string(again.getSize()) + " vs "
                              + std::to_string(saved.getSize()) + " bytes)");

    /* ---- a session saved before the state named its program -----------------
       A build older than currentProgram wrote the same parameters and no program
       attribute. Those blobs are what a user reopens, so the contract is pinned
       here rather than only in the loader: every parameter comes back, the answer
       does not depend on the program this instance happened to be showing, and
       re-saving writes Default in so the next load says the same. */
    juce::MemoryBlock legacy;
    bool cut = false;
    if (auto envelope = std::unique_ptr<juce::XmlElement>(
            juce::AudioProcessor::getXmlFromBinary(saved.getData(), int(saved.getSize())))) {
        cut = oldStateBytes(*envelope, legacy);
    }
    if (! cut)
        std::printf("  the old-format case is not exercised through %s: its state is opaque here\n",
                    format.getName().toRawUTF8());

    auto stateText = [](const juce::MemoryBlock& blob) {
        auto envelope = std::unique_ptr<juce::XmlElement>(
            juce::AudioProcessor::getXmlFromBinary(blob.getData(), int(blob.getSize())));
        auto state = envelope != nullptr ? findPluginState(*envelope) : nullptr;
        return state != nullptr ? state->toString() : juce::String();
    };

    if (cut) {
        oldStateExercised = true;
        const juce::String oldState = stateText(legacy);
        check(! oldState.isEmpty() && ! oldState.contains("currentProgram"),
              "the state handed to the instance has the parameters and no program ("
                  + std::to_string(oldState.length()) + " characters)");
        const int strayA = programCount > 3 ? 3 : 0;
        const int strayB = programCount > 5 ? 5 : 0;

        instance->setCurrentProgram(strayA);
        instance->setStateInformation(legacy.getData(), int(legacy.getSize()));
        check(instance->getCurrentProgram() == 0,
              "and it comes back on Default, not the program it was showing ("
                  + std::to_string(instance->getCurrentProgram()) + " vs " + std::to_string(strayA) + ")");
        const auto fromOld = snapshotParameters(*instance, true);
        juce::MemoryBlock rewrittenA;
        instance->getStateInformation(rewrittenA);

        int oldMisses = 0;
        std::string firstOldMiss;
        for (size_t i = 0; i < expected.size() && i < fromOld.size(); ++i)
            if (std::fabs(expected[i].value - fromOld[i].value) > 1e-4f) {
                ++oldMisses;
                if (firstOldMiss.empty())
                    firstOldMiss = expected[i].identity.toStdString() + ": "
                                   + std::to_string(expected[i].value) + " in the state, "
                                   + std::to_string(fromOld[i].value) + " after it loaded";
            }
        check(fromOld.size() == expected.size(),
              "a state written before the program existed exposes the same parameters");
        check(oldMisses == 0, "and every one of them loads intact ("
                                  + std::to_string(oldMisses) + " off"
                                  + (firstOldMiss.empty() ? "" : ", first: " + firstOldMiss) + ")");

        // The same bytes, onto an instance showing a different program: what comes
        // back must not depend on the one it was showing.
        instance->setCurrentProgram(strayB);
        instance->setStateInformation(legacy.getData(), int(legacy.getSize()));
        juce::MemoryBlock rewrittenB;
        instance->getStateInformation(rewrittenB);
        const juce::String stateA = stateText(rewrittenA);
        check(! stateA.isEmpty() && stateA == stateText(rewrittenB),
              "and what it restores is the same whichever program was loaded before ("
                  + std::to_string(strayA) + " vs " + std::to_string(strayB) + ")");

        const juce::String programWritten = [&] {
            auto envelope = std::unique_ptr<juce::XmlElement>(
                juce::AudioProcessor::getXmlFromBinary(rewrittenA.getData(), int(rewrittenA.getSize())));
            auto state = envelope != nullptr ? findPluginState(*envelope) : nullptr;
            return state != nullptr ? state->getStringAttribute("currentProgram")
                                    : juce::String("(no state element)");
        }();
        check(programWritten == "0",
              "and re-saving it writes Default in, so the next load agrees ("
                  + programWritten.toStdString() + ")");
        std::printf("  an old state loads on %s, the instance was on %d before it\n",
                    instance->getProgramName(0).toRawUTF8(), strayB);
    }

    // And what the blob contains: the plug-in's own state, found inside the
    // wrapper's envelope where the format allows it. It holds a parameter per
    // element, so a non-parameter field would appear here as an "other" element
    // rather than go unchecked, and a parameter missing from the blob shows up too.
    if (auto envelope = std::unique_ptr<juce::XmlElement>(
            juce::AudioProcessor::getXmlFromBinary(saved.getData(), int(saved.getSize())))) {
        std::printf("  the saved blob is <%s> with %d child element(s)\n",
                    envelope->getTagName().toRawUTF8(), envelope->getNumChildElements());
        if (auto state = findPluginState(*envelope)) {
            int parameterChildren = 0, otherChildren = 0;
            for (auto* child : state->getChildIterator())
                child->hasTagName("PARAM") ? ++parameterChildren : ++otherChildren;
            std::printf("  its plug-in state is <%s>: %d parameter element(s), %d other, "
                        "%d root attribute(s)\n",
                        state->getTagName().toRawUTF8(), parameterChildren, otherChildren,
                        state->getNumAttributes());
            check(parameterChildren == int(voxatl::parameterSpecs().size()),
                  "the saved state carries all " + std::to_string(voxatl::parameterSpecs().size())
                      + " parameters (" + std::to_string(parameterChildren) + " found)");
            check(otherChildren == 0, "and no element besides parameters ("
                                          + std::to_string(otherChildren) + " found)");
            // The program is not an element: it is an attribute of the state
            // root, which is where state that is not a parameter belongs.
            const juce::String storedProgram = state->getStringAttribute("currentProgram");
            check(storedProgram.isNotEmpty() && storedProgram.getIntValue() == programBeforeSave,
                  "the saved state carries the program beside its parameters ('"
                      + storedProgram.toStdString() + "', the instance was on "
                      + std::to_string(programBeforeSave) + ")");
        } else {
            std::printf("  (the plug-in's state is not reachable inside this envelope; the byte\n"
                        "  comparison above is what covers its content)\n");
        }
    } else {
        std::printf("  state is %zu bytes in the wrapper's own binary envelope; the byte\n"
                    "  comparison above is what covers its content)\n", saved.getSize());
    }

    instance->releaseResources();
}

/* The rates and block sizes a DAW hands over. Everything else in this test runs
   at 48 kHz in 512-frame blocks; a host's buffer setting and the interface decide
   both, and a session can change either under a live instance.

   Each configuration gets its own instance, created at that rate and block size,
   because that is what a host does when it opens a session at those settings —
   and because re-preparing one instance across the whole matrix is a different
   scenario, exercised on its own below. The latency is not recomputed here: a
   host test that copied the plug-in's latency rule would be checking the copy.
   What it requires is that one rate reports one latency whatever the block size,
   that the figure grows with the rate rather than staying at the 48 kHz one, and
   that after a rate change the live instance reports what a clean one does. */
void testRates(juce::AudioPluginFormatManager& manager, juce::AudioPluginFormat& format,
               const juce::File& file) {
    std::printf("\n== %s through %s: rates and block sizes\n", file.getFileName().toRawUTF8(),
                format.getName().toRawUTF8());
    juce::OwnedArray<juce::PluginDescription> types;
    format.findAllTypesForFile(types, file.getFullPathName());
    if (types.isEmpty()) return;

    const double rates[] = {44100.0, 48000.0, 88200.0, 96000.0, 176400.0, 192000.0};
    const int strides[] = {1, 2, 3, 7, 16, 64, 128, 256, 512, 1024};
    int latencyByRate[6] = {};

    /* One buffer of the size the instance was prepared for, filled with a 440 Hz
       tone. Returns whether it stayed finite and the peak it reached; the caller
       runs it past the reported latency first, so the peak is the tone and not
       the shifter filling. */
    auto play = [](juce::AudioPluginInstance& io, double rate, int block, int blocks) {
        juce::AudioBuffer<float> buffer(2, block);
        juce::MidiBuffer midi;
        double phase = 0.0;
        const double inc = 2.0 * juce::MathConstants<double>::pi * 440.0 / rate;
        bool finite = true;
        float peak = 0.0f;
        for (int b = 0; b < blocks; ++b) {
            for (int i = 0; i < block; ++i) {
                const float v = float(0.25 * std::sin(phase));
                phase += inc;
                buffer.setSample(0, i, v);
                buffer.setSample(1, i, v);
            }
            io.processBlock(buffer, midi);
            for (int i = 0; i < block; ++i) {
                const float v = buffer.getSample(0, i);
                if (! std::isfinite(v)) finite = false;
                peak = std::max(peak, std::fabs(v));
            }
        }
        return std::make_pair(finite, peak);
    };

    for (int r = 0; r < 6; ++r) {
        const double rate = rates[r];
        int rough = 0, silent = 0, drifting = 0, firstBad = 0, latency = 0;
        double quietest = 1.0;
        for (int block : strides) {
            juce::String error;
            std::unique_ptr<juce::AudioPluginInstance> opened =
                manager.createPluginInstance(*types[0], rate, block, error);
            if (opened == nullptr) {
                check(false, "an instance at " + std::to_string(int(rate)) + " Hz in blocks of "
                                 + std::to_string(block) + " (" + error.toStdString() + ")");
                return;
            }
            opened->setPlayConfigDetails(2, 2, rate, block);
            opened->prepareToPlay(rate, block);
            const int reported = opened->getLatencySamples();
            if (latency == 0) latency = reported;
            else if (reported != latency) {
                ++drifting;
                if (firstBad == 0) firstBad = block;
            }
            /* Past the latency, then eight more blocks, so a block of one frame
               is measured on the tone rather than on the shifter's filling. */
            const auto run = play(*opened, rate, block, latency / block + 8);
            if (! run.first) {
                ++rough;
                if (firstBad == 0) firstBad = block;
            }
            if (run.second < 1.0e-3f) {
                ++silent;
                if (firstBad == 0) firstBad = block;
            }
            quietest = std::min(quietest, double(run.second));
            opened->releaseResources();
        }
        latencyByRate[r] = latency;
        if (latency <= 0) ++drifting;
        check(rough == 0 && silent == 0 && drifting == 0,
              std::to_string(int(rate)) + " Hz in blocks 1..1024: finite, audible and one latency "
                  "whatever the block size (" + std::to_string(latency) + " samples, quietest peak "
                  + std::to_string(quietest) + ", first bad block size " + std::to_string(firstBad)
                  + ", " + std::to_string(drifting) + " different latencies)");
    }
    check(latencyByRate[5] > latencyByRate[0] && latencyByRate[3] > latencyByRate[1],
          "the reported latency follows the rate rather than the 48 kHz figure ("
              + std::to_string(latencyByRate[0]) + " at 44.1 kHz, " + std::to_string(latencyByRate[1])
              + " at 48, " + std::to_string(latencyByRate[3]) + " at 96, "
              + std::to_string(latencyByRate[5]) + " at 192)");

    // ---- a live instance: a rate change and a repeated prepareToPlay --------
    // The other half of what a session does to a plug-in that is already running:
    // a project opened at another rate, a buffer resized, a device reopened.
    juce::String error;
    std::unique_ptr<juce::AudioPluginInstance> live =
        manager.createPluginInstance(*types[0], 44100.0, 512, error);
    check(live != nullptr, "an instance for the mid-session changes (" + error.toStdString() + ")");
    if (live == nullptr) return;

    live->setPlayConfigDetails(2, 2, 44100.0, 512);
    live->prepareToPlay(44100.0, 512);
    play(*live, 44100.0, 512, latencyByRate[0] / 512 + 8);
    live->releaseResources();
    live->setPlayConfigDetails(2, 2, 96000.0, 512);
    live->prepareToPlay(96000.0, 512);
    check(live->getLatencySamples() == latencyByRate[3],
          "a rate change mid-session reports the 96 kHz latency ("
              + std::to_string(live->getLatencySamples()) + " vs "
              + std::to_string(latencyByRate[3]) + " from a clean instance)");
    const auto changed = play(*live, 96000.0, 512, latencyByRate[3] / 512 + 8);
    check(changed.first && changed.second > 1.0e-3f,
          "and keeps producing audio (peak " + std::to_string(changed.second) + ")");

    live->prepareToPlay(96000.0, 512);
    live->prepareToPlay(96000.0, 512);
    const auto twice = play(*live, 96000.0, 512, latencyByRate[3] / 512 + 8);
    check(twice.first && twice.second > 1.0e-3f,
          "a repeated prepareToPlay leaves the instance working (peak "
              + std::to_string(twice.second) + ")");

    live->setPlayConfigDetails(2, 2, 48000.0, 128);
    live->prepareToPlay(48000.0, 128);
    /* The figure is printed, not required: JUCE's VST3 client keeps the latency it
       was last told until the restart the change requests has run, and this test has
       no message loop to run it. The matrix above already holds the plug-in's own
       figure for 48 kHz, and the check before this one holds the first change. */
    std::printf("  latency after the mid-session change to 48 kHz / 128 frames: %d samples "
                "(a fresh instance at that setting reports %d)\n",
                live->getLatencySamples(), latencyByRate[1]);
    const auto smaller = play(*live, 48000.0, 128, latencyByRate[1] / 128 + 8);
    check(smaller.first && smaller.second > 1.0e-3f,
          "and leaves it working (peak " + std::to_string(smaller.second) + ")");
    live->releaseResources();
}

bool testOne(juce::AudioPluginFormatManager& manager, juce::AudioPluginFormat& format, const juce::File& file) {
    std::printf("\n== %s\n", file.getFileName().toRawUTF8());
    check(format.fileMightContainThisPluginType(file.getFullPathName()),
          format.getName().toStdString() + " claims the bundle");

    juce::OwnedArray<juce::PluginDescription> types;
    format.findAllTypesForFile(types, file.getFullPathName());
    check(types.size() >= 1, "found " + std::to_string(types.size()) + " plugin type(s)");
    if (types.isEmpty()) return false;

    auto* desc = types[0];
    std::printf("  name: %s   manufacturer: %s   version: %s   format: %s\n",
                desc->name.toRawUTF8(), desc->manufacturerName.toRawUTF8(),
                desc->version.toRawUTF8(), desc->pluginFormatName.toRawUTF8());

    juce::String error;
    const auto imagesBefore = voxatlImagesInProcess();
    std::unique_ptr<juce::AudioPluginInstance> instance =
        manager.createPluginInstance(*desc, kSampleRate, kBlock, error);
    const auto imagesAfter = voxatlImagesInProcess();
    check(instance != nullptr, "instantiated by the host (" + error.toStdString() + ")");
    if (instance == nullptr) return false;
    /* A stale bundle would otherwise be measured against the installed copy's
       parameters under its own name, so nothing below runs on code that is not
       the bundle this was asked to test. */
    if (! loadedTheBundleNamed(file, imagesBefore, imagesAfter)) return false;

    instance->setPlayConfigDetails(2, 2, kSampleRate, kBlock);
    instance->prepareToPlay(kSampleRate, kBlock);

    const int latency = instance->getLatencySamples();
    check(latency > 0, "reports latency (" + std::to_string(latency) + " samples, "
                           + juce::String(1000.0 * latency / kSampleRate, 1).toStdString() + " ms)");
    check(instance->getTotalNumInputChannels() == 2 && instance->getTotalNumOutputChannels() == 2,
          "2 in / 2 out");

    // ---- the parameter set the host is given
    const auto& params = instance->getParameters();
    std::set<std::string> ourNames;
    for (const auto& spec : voxatl::parameterSpecs()) ourNames.insert(spec.name);
    std::vector<std::string> extras, duplicated;
    std::set<std::string> seenNames;
    for (auto* p : params) {
        const std::string name = p->getName(64).trim().toStdString();
        if (ourNames.find(name) == ourNames.end()) extras.push_back(name);
        else if (!seenNames.insert(name).second) duplicated.push_back(name);
    }
    // the count comes from the table itself: a hard number here goes stale the
    // moment a band or a crossover is added, and passes while it is short
    const auto tableSize = voxatl::parameterSpecs().size();
    check(params.size() >= tableSize, "exposes all " + std::to_string(tableSize)
                                          + " plug-in parameters (" + std::to_string(params.size()) + " seen)");
    for (const auto& extra : extras) std::printf("  host-side extra parameter: '%s'\n", extra.c_str());
    for (const auto& dup : duplicated)
        std::printf("  host-side duplicate name: '%s' (the format's own bypass)\n", dup.c_str());

    // Neither AUv2 nor VST3 carries a string parameter ID: both formats number
    // their parameters, so what a DAW lists is the name, next to a number we do
    // not choose. The names come straight from the parameter table.
    std::printf("  parameter identity as the host sees it: numeric, with the plug-in's names\n");
    for (const auto* probe : {"bands.2.thr", "xf.1", "strength", "deessFreq", "mix"}) {
        const auto* spec = specForId(probe);
        const bool ok = spec != nullptr && countByName(*instance, juce::String(spec->name)) == 1;
        check(ok, std::string("host lists ") + probe + " as '" + (spec ? spec->name : "?") + "'");
    }

    /* auval's parameter test in the format's own terms: it reads the declared
       default, sets it, reads it back and compares the two exactly, warning
       "did not retain default value when set" when they differ. A skewed range
       whose two directions do not invert moves a default by a ULP — `B1 Freq`
       55 Hz came back 54.999985 — and a host that writes the default then saves
       the parameter stores that drift. Compare bits, not a tolerance: the two
       values print the same to six decimals, which is why the warning looked
       like a false alarm and is not one. The defaults themselves are declared
       on round-trip-stable values in PluginProcessor.cpp; this is the gate that
       notices when a future range or default breaks that. */
    int defaultsMoved = 0, nonFiniteDefaults = 0;
    juce::String firstMoved;
    for (auto* p : params) {
        const float declared = p->getDefaultValue();
        if (! std::isfinite(declared)) {
            // Equal NaN bits would pass the comparison below, but a NaN default
            // is not one a host can accept; do not write it into the instance.
            ++nonFiniteDefaults;
            if (firstMoved.isEmpty())
                firstMoved = p->getName(64).trim() + " advertises a non-finite default";
            continue;
        }
        p->setValueNotifyingHost(declared);
        const float readBack = p->getValue();
        std::uint32_t before = 0, after = 0;
        std::memcpy(&before, &declared, sizeof before);
        std::memcpy(&after, &readBack, sizeof after);
        if (before != after || ! std::isfinite(readBack)) {
            ++defaultsMoved;
            if (firstMoved.isEmpty())
                firstMoved = p->getName(64).trim()
                             + " declared 0x" + juce::String::toHexString((juce::int64) before).paddedLeft('0', 8)
                             + " came back 0x" + juce::String::toHexString((juce::int64) after).paddedLeft('0', 8);
        }
    }
    check(defaultsMoved == 0 && nonFiniteDefaults == 0,
          "every declared default survives set-then-read-back bit for bit ("
              + std::to_string(params.size()) + " checked"
              + (nonFiniteDefaults == 0 ? "" : ", " + std::to_string(nonFiniteDefaults) + " non-finite")
              + (defaultsMoved == 0 ? "" : ", " + std::to_string(defaultsMoved) + " moved")
              + (firstMoved.isEmpty() ? "" : ", first: " + firstMoved.toStdString())
              + ")");

    // ---- programs: what Logic's preset menu and the VST3 program list show.
    // A stub that reports one program named "Default" leaves both menus with
    // nothing but that entry, which is how this was found.
    const int programCount = instance->getNumPrograms();
    const int programTableCount = voxatl::factoryPresetCount();
    check(programCount == programTableCount, "lists all " + std::to_string(programTableCount)
                                                 + " factory programs (" + std::to_string(programCount) + " seen)");
    check(programCount > 1, "more than the single Default program a stub reports");

    // The table is only worth trusting if it names parameters that exist: an id
    // with a typo would be a preset value that lands nowhere, and every check
    // below would still pass because the program would just move something else.
    // The same goes for a value outside the parameter's range — that is a preset
    // no host could recall as written.
    const auto& specs = voxatl::parameterSpecs();
    int strangerIds = 0, outOfRange = 0;
    std::string firstProblem;
    for (const auto& preset : voxatl::factoryPresets())
        for (const auto& v : preset.values) {
            const auto it = std::find_if(specs.begin(), specs.end(),
                                         [&](const voxatl::ParamSpec& s) { return s.id == v.id; });
            if (it == specs.end()) {
                ++strangerIds;
                if (firstProblem.empty())
                    firstProblem = std::string(preset.name) + " names unknown id " + v.id;
            } else if (v.value < it->min - 1e-3f || v.value > it->max + 1e-3f) {
                ++outOfRange;
                if (firstProblem.empty())
                    firstProblem = std::string(preset.name) + " puts " + v.id + " outside its range";
            }
        }
    check(strangerIds == 0 && outOfRange == 0,
          "every factory value names a real parameter, inside its range ("
              + std::to_string(strangerIds) + " unknown, " + std::to_string(outOfRange)
              + " out of range" + (firstProblem.empty() ? "" : ", first: " + firstProblem) + ")");

    std::vector<juce::String> programNames;
    bool emptyProgramName = false, programNameOff = false;
    for (int i = 0; i < programCount; ++i) {
        const auto name = instance->getProgramName(i).trim();
        programNames.push_back(name);
        if (name.isEmpty()) emptyProgramName = true;
        if (i < programTableCount && name != juce::String(voxatl::factoryPresets()[(size_t) i].name))
            programNameOff = true;
    }
    check(! emptyProgramName, "every program has a name");
    check(! programNameOff, "the names are the factory table's, in order");

    std::set<std::string> uniqueProgramNames;
    for (const auto& name : programNames) uniqueProgramNames.insert(name.toStdString());
    check(uniqueProgramNames.size() == programNames.size(), "no two programs share a name");

    // A program is a complete state: each must move at least one parameter away
    // from Default, and load the same way twice — a preset menu that gave a
    // different sound on every click would be worse than no menu at all.
    instance->setCurrentProgram(0);
    const auto defaultProgram = snapshotParameters(*instance, true);
    check(instance->getCurrentProgram() == 0, "the current program reports what was set");

    /* An index the plug-in does not have leaves it where it was: the list is the
       contract, and a silent clamp would show the host a program it never asked
       for under the number it did ask for. Only the AU is checked here because
       only the AU passes the host's index through: the VST3 wrapper publishes a
       Program parameter of its own, bounded by the list it was given, so a host
       driving that format cannot send an index the plug-in does not have. */
    if (format.getName().containsIgnoreCase("AudioUnit")) {
        instance->setCurrentProgram(programCount + 7);
        check(instance->getCurrentProgram() == 0,
              "a program index outside the list is ignored, not clamped");
    }

    int programsMoved = 0, programsUnstable = 0;
    std::string firstUnchanged, firstUnstable;
    for (int i = 1; i < programCount; ++i) {
        instance->setCurrentProgram(i);
        const auto loadedProgram = snapshotParameters(*instance, true);

        bool differs = false;
        for (size_t p = 0; p < loadedProgram.size() && p < defaultProgram.size() && ! differs; ++p)
            differs = std::fabs(loadedProgram[p].value - defaultProgram[p].value) > 1e-4f;
        if (differs) ++programsMoved;
        else if (firstUnchanged.empty()) firstUnchanged = programNames[(size_t) i].toStdString();

        instance->setCurrentProgram(0);
        instance->setCurrentProgram(i);
        const auto reloaded = snapshotParameters(*instance, true);
        bool same = reloaded.size() == loadedProgram.size();
        for (size_t p = 0; same && p < reloaded.size(); ++p)
            same = std::fabs(reloaded[p].value - loadedProgram[p].value) <= 1e-4f;
        if (! same) {
            ++programsUnstable;
            if (firstUnstable.empty()) firstUnstable = programNames[(size_t) i].toStdString();
        }
    }
    check(programsMoved == programCount - 1,
          "loading each program changes at least one parameter (" + std::to_string(programsMoved)
              + " of " + std::to_string(programCount - 1) + " moved"
              + (firstUnchanged.empty() ? "" : ", unchanged: " + firstUnchanged) + ")");
    check(programsUnstable == 0,
          "loading the same program twice gives the same values (" + std::to_string(programsUnstable)
              + " unstable" + (firstUnstable.empty() ? "" : ", first: " + firstUnstable) + ")");

    // Leave the instance on the program it started on: the checks below render
    // audio at the latency they read before this point, and a program that
    // changes latencyMode (Smooth Take does) would move the target under them.
    instance->setCurrentProgram(0);
    const auto backToDefault = snapshotParameters(*instance, true);
    bool defaultRestored = backToDefault.size() == defaultProgram.size();
    for (size_t p = 0; defaultRestored && p < backToDefault.size(); ++p)
        defaultRestored = std::fabs(backToDefault[p].value - defaultProgram[p].value) <= 1e-4f;
    check(defaultRestored, "program 0 returns every parameter to where it started");

    // and the list has to be the same list to a second instance
    juce::String secondInstanceError;
    if (auto second = std::unique_ptr<juce::AudioPluginInstance>(
            manager.createPluginInstance(*types[0], kSampleRate, kBlock, secondInstanceError))) {
        bool sameList = second->getNumPrograms() == programCount;
        for (int i = 0; sameList && i < programCount; ++i)
            sameList = second->getProgramName(i) == programNames[(size_t) i];
        check(sameList, "a second instance lists the same programs, in the same order");
    } else {
        check(false, "a second instance for the program list (" + secondInstanceError.toStdString() + ")");
    }

    // Saved automation on the AU is keyed by address, so an address that moved
    // between builds would land on a different control. The wrapper derives it
    // from the parameter's ID string, so it cannot depend on how many parameters
    // come before it — check that against the spec table rather than assume it.
    // AU only: the VST3 wrapper gives its own Bypass an ID this path does not make.
    int hashed = 0, positional = 0;
    for (auto* p : params) {
        if (! format.getName().equalsIgnoreCase("AudioUnit")) break;
        const juce::String address = parameterId(p);
        if (address.isEmpty() || !address.containsOnly("0123456789")) continue;
        const auto* spec = specForName(p->getName(64));
        if (spec == nullptr) continue;
        ++hashed;
        // JUCE_USE_STUDIO_ONE_COMPATIBLE_PARAMETERS is on by default, and it clears
        // the top bit so Studio One never sees a negative parameter ID
        const auto raw = static_cast<juce::uint32>(juce::String(spec->id).hashCode()) & 0x7fffffffu;
        const auto expected = juce::String(raw);
        if (expected != address) ++positional;
    }
    if (hashed > 0)
        check(positional == 0, "AU addresses hash the parameter ID rather than its position ("
                                   + std::to_string(hashed) + " checked, "
                                   + std::to_string(positional) + " would move if the list changed)");

    // a session stores the numbers, so they have to come out the same every time
    if (auto second = manager.createPluginInstance(*desc, kSampleRate, kBlock, error)) {
        second->setPlayConfigDetails(2, 2, kSampleRate, kBlock);
        const auto first = identitySequence(*instance);
        const auto again = identitySequence(*second);
        check(first == again, "parameter identities are stable across two instantiations");
    } else {
        check(false, "a second instance loads (" + error.toStdString() + ")");
    }

    // ---- the editor the host would show
    if (instance->hasEditor()) {
        auto* editor = instance->createEditorIfNeeded();
        check(editor != nullptr, "the host can open its editor");
        if (editor != nullptr) {
            editor->setVisible(true);  // an unshown editor has never painted
            // the panel's rack at 1240 wide: the six sections, the top bar and
            // the footer, laid out from the editor's own constants
            // The rack opens no wider than the panel's 1240 px, keeps the grid's
            // aspect, and fits this screen: a host opens its window at the
            // editor's size, so a rack taller than the usable screen would open
            // with its title bar out of reach.
            const auto* display = juce::Desktop::getInstance().getDisplays().getPrimaryDisplay();
            const auto area = display != nullptr ? display->userArea
                                                 : juce::Rectangle<int> { 0, 0, 4000, 4000 };
            const double aspect = editor->getHeight() > 0
                                      ? double(editor->getWidth()) / double(editor->getHeight())
                                      : 0.0;
            check(editor->getWidth() <= 1240
                      && std::abs(aspect - 1240.0 / 831.0) < 0.01
                      && editor->getWidth() <= juce::roundToInt(float(area.getWidth()) * 0.95f)
                      && editor->getHeight() <= juce::roundToInt(float(area.getHeight()) * 0.95f),
                  "editor opens inside the screen at the grid's aspect ("
                      + std::to_string(editor->getWidth()) + "x"
                      + std::to_string(editor->getHeight()) + ", screen "
                      + std::to_string(area.getWidth()) + "x"
                      + std::to_string(area.getHeight()) + ")");
            // A hosted editor lives in the plug-in's own native view, which a
            // JUCE-side snapshot cannot capture; editor_snapshot renders the
            // panel from our own sources instead. Here it is enough that the
            // built bundle hands the host a correctly sized editor.
            std::printf("  editor: %d child component(s), %dx%d\n",
                        editor->getNumChildComponents(), editor->getWidth(), editor->getHeight());
            delete editor;
        }
    } else {
        check(false, "the plug-in reports an editor");
    }

    // ---- audio through the host path
    Rendered wet = render(*instance, 48); // 0.5 s, past the shifter's ramp
    check(wet.finite, "output is finite");
    check(wet.peak > 0.01f, "output is audible (peak " + std::to_string(wet.peak) + ")");
    check(wet.peak <= 1.0f, "output stays inside full scale");
    check(correlationAtLag(wet, 0) < 0.99, "the chain is doing something (not a straight pass-through)");

    // ---- drive it by parameter: bypass must hand back the dry signal, delayed
    // by exactly the latency the plug-in reported
    check(setParameter(*instance, "bypass", 1.0f), "host writes 'bypass'");
    Rendered bypassed = render(*instance, 8);
    const double bypassCorrelation = correlationAtLag(bypassed, latency);
    std::printf("  bypass: correlation with input at %d samples = %.4f\n", latency, bypassCorrelation);
    check(bypassed.finite, "bypass output is finite");
    check(bypassCorrelation > 0.99, "bypass returns the input delayed by the reported latency");

    // ---- and back off again
    check(setParameter(*instance, "bypass", 0.0f), "host writes 'bypass' back off");
    Rendered resumed = render(*instance, 4);
    check(resumed.finite && resumed.peak > 0.01f, "audio resumes after bypass is released");

    listParameters(*instance);
    exposedByFormat.push_back({format.getName(), parameterRows(*instance)});
    instance->releaseResources();
    return true;
}

} // namespace

int main(int argc, char** argv) {
    TestGuiLayer gui;   // no GUI layer without a window server (TestGuiLayer.h)

    juce::AudioPluginFormatManager manager;
    manager.addDefaultFormats();
    std::printf("formats available to the host:");
    for (int i = 0; i < manager.getNumFormats(); ++i)
        std::printf(" %s", manager.getFormat(i)->getName().toRawUTF8());
    std::printf("\n");

    bool ranges = false, stateMode = false;
    std::vector<juce::File> targets;
    for (int i = 1; i < argc; ++i) {
        const juce::String arg(argv[i]);
        if (arg == "--ranges") { ranges = true; continue; }
        if (arg == "--state") { stateMode = true; continue; }
        targets.emplace_back(arg);
    }
    if (targets.empty()) {
        std::set<std::string> seen;
        for (const auto& candidate : defaultCandidates())
            if (candidate.exists() && seen.insert(candidate.getFullPathName().toStdString()).second)
                targets.push_back(candidate);
    }
    check(!targets.empty(), "found a built bundle to load");
    if (targets.empty()) return 1;

    // `--ranges` is the only mode whose output gets compared against the recorded
    // contract, and that comparison cannot tell where a dump came from. So the
    // bundle has to prove it was built from these sources before a single row is
    // printed: one stale bundle in the list and the whole run is refused, because
    // a dump half-certified by one bundle is indistinguishable from a good one.
    if (ranges) {
        int untrusted = 0;
        for (const auto& file : targets) {
            if (! file.exists()) {
                std::fprintf(stderr, "MISSING  %s\n", file.getFullPathName().toRawUTF8());
                ++untrusted;
            } else if (! carriesThisTreesEditorHash(file)) {
                std::fprintf(stderr,
                             "STALE    %s\n         does not carry this tree's editor hash %s, so the\n"
                             "         ranges in it say nothing about the source in front of you\n",
                             file.getFullPathName().toRawUTF8(), VOXATL_EDITOR_SHA);
                ++untrusted;
            } else {
                std::fprintf(stderr, "editors  %s  built from these sources (%.12s)\n",
                             file.getFullPathName().toRawUTF8(), VOXATL_EDITOR_SHA);
            }
        }
        if (untrusted > 0) {
            std::fprintf(stderr, "\n%d bundle(s) cannot certify their ranges: rebuild them from this "
                                 "tree before trusting a dump taken from them.\n", untrusted);
            return 1;
        }
    }

    for (const auto& file : targets) {
        juce::AudioPluginFormat* chosen = nullptr;
        for (int i = 0; i < manager.getNumFormats() && chosen == nullptr; ++i) {
            auto* f = manager.getFormat(i);
            if (f->fileMightContainThisPluginType(file.getFullPathName())) chosen = f;
        }
        if (chosen == nullptr) {
            check(false, "no host format claims " + file.getFileName().toStdString());
            continue;
        }
        if (ranges) dumpRanges(manager, *chosen, file);
        else if (stateMode) testStateRoundTrip(manager, *chosen, file);
        else if (testOne(manager, *chosen, file)) {
            // the rate matrix only means something on the bundle that was verified
            testRates(manager, *chosen, file);
        }
    }

    // The two formats do not present the list in the same order: the AU gives a
    // parameter the hash of its ID string as its address (juce_AU_1.mm:
    // AudioUnitParameterID paramHash = juceParamID.hashCode()) and lists them in
    // that order, while VST3 keeps the ID string itself. Order is therefore not an invariant across formats, but
    // the set of names and their step counts are — a session that moves between
    // the two must find the same controls. VST3 also adds the format's own
    // Bypass alongside the plug-in's, which is the one permitted extra.
    if (exposedByFormat.size() == 2) {
        const auto& a = exposedByFormat[0];
        const auto& b = exposedByFormat[1];
        auto toSet = [](const std::vector<juce::String>& rows) {
            std::set<std::string> out;
            for (const auto& r : rows) {
                // The VST3 format adds a Program parameter beside the plug-in's
                // own; the AU exposes the same list through its preset menu and
                // has no parameter by that name, so it is not a difference in
                // what the two formats offer.
                if (r.startsWith("Program|")) continue;
                out.insert(r.toStdString());
            }
            return out;
        };
        const auto setA = toSet(a.rows), setB = toSet(b.rows);
        if (a.rows.size() != b.rows.size())
            std::printf("  %s lists %zu entries, %s lists %zu (VST3 adds the format's own Bypass and Program)\n",
                        a.format.toRawUTF8(), a.rows.size(), b.format.toRawUTF8(), b.rows.size());
        check(setA == setB, a.format.toStdString() + " and " + b.format.toStdString()
                                + " expose the same parameters with the same step counts ("
                                + std::to_string(setA.size()) + " vs " + std::to_string(setB.size()) + ")");
        for (const auto& only : setA)
            if (setB.find(only) == setB.end())
                std::printf("  only in %s: %s\n", a.format.toRawUTF8(), only.c_str());
        for (const auto& only : setB)
            if (setA.find(only) == setA.end())
                std::printf("  only in %s: %s\n", b.format.toRawUTF8(), only.c_str());

        // every name in the parameter table has to be there, in both formats
        int missingInA = 0, missingInB = 0;
        for (const auto& spec : voxatl::parameterSpecs()) {
            const std::string name = spec.name;
            if (!setA.count(name + "|continuous") && !setA.count(name + "|2")
                && !setA.count(name + "|3") && !setA.count(name + "|8"))
                ++missingInA;
            if (!setB.count(name + "|continuous") && !setB.count(name + "|2")
                && !setB.count(name + "|3") && !setB.count(name + "|8"))
                ++missingInB;
        }
        check(missingInA == 0 && missingInB == 0,
              "all " + std::to_string(voxatl::parameterSpecs().size())
                  + " parameter-table names are exposed by both formats ("
                  + std::to_string(missingInA) + " / " + std::to_string(missingInB) + " missing)");
    }

    if (stateMode)
        check(oldStateExercised,
              "a state written before the program existed was loaded through a host wrapper, "
              "not only through the plug-in's own code path");

    std::printf("\n%d checks, %d failures\n", checks, failures);
    return failures == 0 ? 0 : 1;
}
