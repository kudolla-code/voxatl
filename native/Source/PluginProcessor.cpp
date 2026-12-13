#include "PluginProcessor.h"
#include "PluginEditor.h"
#include "FactoryPresets.h"
#include "CodeStamp.h"
#include "dsp/SameValue.h"

#include <algorithm>
#include <cmath>
#include <mutex>
#include <set>
#include <string>

/* The hash of every source this plug-in compiled (`Tools/code_stamp.py` writes
   CodeStamp.h). `used` keeps it in the binary: a bundle has to be able to say
   which sources it was linked from, because CMake can leave one format built from
   older shared code than the other and nothing in the running plug-in would say
   so. Sixty-four hex characters are not worth folding into immediates. */
extern "C" __attribute__((used)) const char voxatl_code_stamp[] = VOXATL_CODE_SHA;

namespace {

juce::NormalisableRange<float> rangeFor(const voxatl::ParamSpec& s) {
    juce::NormalisableRange<float> r(s.min, s.max, s.interval > 0.0f ? s.interval : 0.0f);
    if (s.logarithmic && s.min > 0.0f) r.setSkewForCentre(std::sqrt(s.min * s.max));
    return r;
}

/* A host sends a parameter normalised, and AudioParameterFloat maps it through
   the range's float pow()/exp() pair; on a skewed range that pair does not
   always invert. `B1 Freq`'s 55 Hz came back 54.999985 after a set, so anything
   that wrote the parameter left the default it advertises — auval's "did not
   retain default value when set". Declaring the default on a fixed point of the
   pair makes set-then-read return the same bits. Sixteen passes is far more than
   any default needs; if one ever fails to settle, host_test's declared-default
   check fails on the value the loop stopped at. */
float roundTripStable(const juce::NormalisableRange<float>& range, float value) {
    float v = range.snapToLegalValue(value);
    for (int pass = 0; pass < 16; ++pass) {
        const float back = range.snapToLegalValue(range.convertFrom0to1(range.convertTo0to1(v)));
        if (voxatl::sameValue(back, v)) return v;
        v = back;
    }
    return v;
}

juce::String valueToText(const voxatl::ParamSpec& s, float v) {
    const auto labels = voxatl::displayChoices(s);
    if (!labels.empty()) {
        const int index = juce::jlimit(0, int(labels.size()) - 1, int(std::lround(v - s.min)));
        return juce::String(labels[(size_t) index]);
    }
    if (s.id == "strength") return juce::String(v * 100.0f, 1) + "%";
    juce::String text(v, s.interval >= 1.0f ? 0 : 2);
    if (!s.unit.empty()) {
        // "2.50:1" and "100%" are written tight, as the panel writes them;
        // word-like units keep their space: "0.00 dB", "12.00 ms"
        const bool tight = s.unit.front() == ':' || s.unit.front() == '%';
        text += (tight ? juce::String() : juce::String(" ")) + juce::String(s.unit);
    }
    return text;
}

/* Typed text has to come back as the value it was printed from. A host shows
   `key` as "C#" and `solo` as "B2", so parsing those as numbers reads both as 0
   and silently sets the wrong note; the labels the host is shown are the ones it
   can accept, matched without case so "c#" works too. Anything that is not a
   label falls through to the number, which keeps plain values working. */
/* A host lets you type into a choice parameter, and JUCE matches those labels
   exactly, so "Minor" typed where the list says "minor" is not recognised and
   neither is "4X". The labels are matched the way key and solo match theirs —
   trimmed, without case — and a plain index is accepted for hosts that send the
   number instead of the name. Anything else is the first entry, which is what
   JUCE's own indexOf-based parser does with text it does not know. */
/* Which entry `text` names, or -1 when it names none. Trimmed and compared
   without case, the way key and solo compare theirs; a plain number is the index,
   the way a plain note number is key's, so a host with a number field sends what
   it means. Both parsers below ask this one question rather than each deciding
   for itself what counts as recognised. */
int optionIndexFromText(const std::vector<std::string>& labels, const juce::String& text) {
    const juce::String typed = text.trim();
    for (size_t i = 0; i < labels.size(); ++i)
        if (typed.equalsIgnoreCase(juce::String(labels[i]))) return int(i);
    if (!labels.empty() && typed.isNotEmpty() && typed.containsOnly("0123456789"))
        return juce::jlimit(0, int(labels.size()) - 1, typed.getIntValue());
    return -1;
}

/* An option name that names nothing is a typo, not a value, and both parsers
   used to answer the first entry without a word: a preset saying "miner" became
   chromatic and a host typing "4X" became 1x, with nothing saying why the take
   sounded wrong. The line names the parameter, the text and what was used
   instead. Reported once per distinct line, because a host that asks for a
   parameter's text repeatedly must not be able to fill a log with one typo. */
void reportUnknownOption(const std::string& id, const juce::String& typed,
                         const std::string& fallback) {
    static std::mutex lock;
    static std::set<std::string> seen;
    const std::string line = "VoxAtl: " + id + ": \"" + typed.trim().toStdString()
                             + "\" is not an option; using \"" + fallback + "\"";
    const std::lock_guard<std::mutex> guard(lock);
    if (!seen.insert(line).second) return;
    juce::Logger::writeToLog(juce::String(line));
}

int choiceFromText(const std::string& id, const std::vector<std::string>& labels,
                   const juce::String& text) {
    const int index = optionIndexFromText(labels, text);
    if (index >= 0) return index;
    if (!labels.empty() && text.trim().isNotEmpty())
        reportUnknownOption(id, text, labels.front());
    return 0;  // not a label, not a number: the first entry, not one past the end
}

/* True when the text actually begins with a number, so "12 ms" and "-34 dB" are
   numbers and "banana" is not. getFloatValue() answers 0 for both. */
bool startsWithNumber(const juce::String& text) {
    int i = 0;
    if (text.startsWithChar('+') || text.startsWithChar('-')) i = 1;
    if (i >= text.length()) return false;
    const juce::juce_wchar first = text[i];
    return juce::CharacterFunctions::isDigit(first) || first == '.';
}

float textToValue(const voxatl::ParamSpec& s, const juce::String& text) {
    const juce::String typed = text.trim();
    const auto labels = voxatl::displayChoices(s);
    for (size_t i = 0; i < labels.size(); ++i)
        if (typed.equalsIgnoreCase(juce::String(labels[i]))) return s.min + float(i);
    // an option that names nothing falls to the first entry like any other
    // unreadable text, and says so: this is the path a mistyped preset takes.
    // A plain number is an index here too, so it is left to the number below.
    if (!labels.empty() && typed.isNotEmpty() && !startsWithNumber(typed)) {
        reportUnknownOption(s.id, typed, labels.front());
        return s.min;
    }
    // Text with no number in front of it is the minimum, not zero: getFloatValue()
    // reads "banana" as 0 and the clamp then put a typo in the middle of the range
    // (deessThr became 0 dB, its loudest setting). The minimum is where the
    // parameter starts, and it is what a host's read-out then shows.
    if (!startsWithNumber(typed)) return s.min;
    const float parsed = typed.getFloatValue();
    /* jlimit passes NaN straight through — both of its comparisons are false —
       so a text value that parses as NaN would reach the parameter and silence
       the chain. An exponent overflow such as "1e999" arrives as infinity.
       Neither is a number this parameter can hold, so both take the same route
       as any other unreadable text: the minimum, which is where the parameter
       starts and what a host's read-out then shows. */
    if (!std::isfinite(parsed)) return s.min;
    return juce::jlimit(s.min, s.max, parsed);
}

} // namespace

juce::StringArray VoxAtlAudioProcessor::parameterIds() {
    juce::StringArray ids;
    for (const auto& s : voxatl::parameterSpecs()) ids.add(s.id);
    return ids;
}

VoxAtlAudioProcessor::VoxAtlAudioProcessor()
    : AudioProcessor(BusesProperties()
                         .withInput("Input", juce::AudioChannelSet::stereo(), true)
                         .withOutput("Output", juce::AudioChannelSet::stereo(), true)),
      apvts(*this, nullptr, "VoxAtl", [] {
          juce::AudioProcessorValueTreeState::ParameterLayout layout;
          for (const auto& s : voxatl::parameterSpecs()) {
              const juce::ParameterID pid(s.id, 1);
              const juce::String name(s.name);
              switch (s.kind) {
                  case voxatl::ParamKind::boolean:
                      layout.add(std::make_unique<juce::AudioParameterBool>(pid, name, s.def > 0.5f));
                      break;
                  case voxatl::ParamKind::choice: {
                      juce::StringArray choices;
                      for (const auto& c : s.choices) choices.add(c);
                      auto attributes = juce::AudioParameterChoiceAttributes()
                                            .withValueFromStringFunction([s](const juce::String& t) {
                                                return choiceFromText(s.id, s.choices, t);
                                            });
                      layout.add(std::make_unique<juce::AudioParameterChoice>(
                          pid, name, choices, int(std::lround(s.def)), attributes));
                      break;
                  }
                  case voxatl::ParamKind::continuous: {
                      auto attributes = juce::AudioParameterFloatAttributes()
                                            .withStringFromValueFunction([s](float v, int) { return valueToText(s, v); })
                                            .withValueFromStringFunction([s](const juce::String& t) { return textToValue(s, t); });
                      const auto range = rangeFor(s);
                      layout.add(std::make_unique<juce::AudioParameterFloat>(
                          pid, name, range, roundTripStable(range, s.def), attributes));
                      break;
                  }
              }
          }
          return layout;
      }()) {
    for (const auto& s : voxatl::parameterSpecs()) {
        auto* p = apvts.getRawParameterValue(s.id);
        if (p != nullptr) pointers[s.id] = p;
    }
    // only the two switches that move the reported latency need a listener
    apvts.addParameterListener("formantOn", this);
    apvts.addParameterListener("latencyMode", this);
    cacheRtParams();
    pullParams();
}

void VoxAtlAudioProcessor::cacheRtParams() {
    // The strings are built here, once, and not in the callback: this runs on the
    // constructor's thread, where an allocation is not a defect.
    auto ptr = [this](const std::string& id) -> std::atomic<float>* {
        const auto it = pointers.find(id);
        return it == pointers.end() ? nullptr : it->second;
    };

    rt.pitchOn = ptr("pitchOn");
    rt.key = ptr("key");
    rt.scale = ptr("scale");
    rt.strength = ptr("strength");
    rt.retuneMs = ptr("retuneMs");
    rt.formantOn = ptr("formantOn");
    rt.formantSemis = ptr("formantSemis");
    rt.latencyMode = ptr("latencyMode");

    rt.deessOn = ptr("deessOn");
    rt.deessFreq = ptr("deessFreq");
    rt.deessThr = ptr("deessThr");
    rt.deessRange = ptr("deessRange");
    rt.deessListen = ptr("deessListen");

    rt.mbOn = ptr("mbOn");
    rt.solo = ptr("solo");
    for (int i = 0; i < voxatl::kCrossoverCount; ++i)
        rt.xf[(size_t) i] = ptr("xf." + std::to_string(i));

    for (int b = 0; b < voxatl::kBandCount; ++b) {
        const std::string pre = "bands." + std::to_string(b) + ".";
        auto& band = rt.bands[(size_t) b];
        band.freq = ptr(pre + "freq");
        band.q = ptr(pre + "q");
        band.gain = ptr(pre + "gain");
        band.thr = ptr(pre + "thr");
        band.ratio = ptr(pre + "ratio");
        band.atk = ptr(pre + "atk");
        band.rel = ptr(pre + "rel");
        band.makeup = ptr(pre + "makeup");
        band.on = ptr(pre + "on");
    }

    rt.oversample = ptr("oversample");
    rt.inGain = ptr("inGain");
    rt.outGain = ptr("outGain");
    rt.mix = ptr("mix");
    rt.bypass = ptr("bypass");
    rt.limiter = ptr("limiter");
}

void VoxAtlAudioProcessor::prepareToPlay(double sampleRate, int samplesPerBlock) {
    currentSampleRate.store(sampleRate);
    // sized here, not in processBlock: a mono block is run through both sides of
    // a stereo-linked chain, and building that buffer per block allocated on the
    // audio thread
    monoScratch.setSize(2, juce::jmax(1, samplesPerBlock), false, true, true);
    chain.prepare(sampleRate, samplesPerBlock);
    pullParams();
    chain.setParams(pending);
    cancelPendingUpdate();
    updateLatency();
}

void VoxAtlAudioProcessor::releaseResources() {}

bool VoxAtlAudioProcessor::isBusesLayoutSupported(const BusesLayout& layouts) const {
    const auto& out = layouts.getMainOutputChannelSet();
    const auto& in = layouts.getMainInputChannelSet();
    return (out == juce::AudioChannelSet::mono() || out == juce::AudioChannelSet::stereo())
        && in == out;
}

float VoxAtlAudioProcessor::raw(const char* id) const {
    const auto it = pointers.find(id);
    return it == pointers.end() ? 0.0f : it->second->load(std::memory_order_relaxed);
}

bool VoxAtlAudioProcessor::rawBool(const char* id) const { return raw(id) > 0.5f; }

/* Called from the audio thread once a block, so nothing here may allocate: every
   value comes from a pointer resolved in the constructor (see cacheRtParams). */
void VoxAtlAudioProcessor::pullParams() {
    const auto on = [](const std::atomic<float>* p) { return valueOf(p) > 0.5f; };

    pending.pitchOn = on(rt.pitchOn);
    pending.key = int(std::lround(valueOf(rt.key)));
    pending.scale = voxatl::Scale(juce::jlimit(0, 7, int(std::lround(valueOf(rt.scale)))));
    pending.strength = valueOf(rt.strength);
    pending.retuneMs = valueOf(rt.retuneMs);
    pending.formantOn = on(rt.formantOn);
    pending.formantSemis = valueOf(rt.formantSemis);
    pending.latencyMode = juce::jlimit(0, 2, int(std::lround(valueOf(rt.latencyMode))));

    pending.deessOn = on(rt.deessOn);
    pending.deessFreq = valueOf(rt.deessFreq);
    pending.deessThr = valueOf(rt.deessThr);
    pending.deessRange = valueOf(rt.deessRange);
    pending.deessListen = on(rt.deessListen);

    pending.mbOn = on(rt.mbOn);
    pending.solo = juce::jlimit(-1, voxatl::kBandCount - 1, int(std::lround(valueOf(rt.solo))));
    for (int i = 0; i < voxatl::kCrossoverCount; ++i)
        pending.xf[(size_t) i] = valueOf(rt.xf[(size_t) i]);

    for (int b = 0; b < voxatl::kBandCount; ++b) {
        const auto& cached = rt.bands[(size_t) b];
        auto& band = pending.bands[(size_t) b];
        band.freq = valueOf(cached.freq);
        band.q = valueOf(cached.q);
        band.gain = valueOf(cached.gain);
        band.thr = valueOf(cached.thr);
        band.ratio = valueOf(cached.ratio);
        band.atk = valueOf(cached.atk);
        band.rel = valueOf(cached.rel);
        band.makeup = valueOf(cached.makeup);
        band.on = on(cached.on);
    }
    // the stored value is the panel's number (1, 2 or 4) not the choice index
    static const int oversampleValues[3] = {1, 2, 4};
    pending.oversample = oversampleValues[juce::jlimit(0, 2, int(std::lround(valueOf(rt.oversample))))];
    pending.inGain = valueOf(rt.inGain);
    pending.outGain = valueOf(rt.outGain);
    pending.mix = valueOf(rt.mix);
    pending.bypass = on(rt.bypass);
    pending.limiter = on(rt.limiter);
}

void VoxAtlAudioProcessor::parameterChanged(const juce::String&, float) {
    paramsDirty.store(true);
    // A host automating either switch calls this on its own thread — often the
    // audio thread — and setLatencySamples must not be called mid-block. Hand the
    // work to the message thread and let it ask the parameter values.
    triggerAsyncUpdate();
}

void VoxAtlAudioProcessor::handleAsyncUpdate() { updateLatency(); }

void VoxAtlAudioProcessor::updateLatency() {
    // latency follows the formant stage and the shifter grain; both are
    // switches, so it is enough to recompute when one of them moves. Computed
    // from the settings rather than from the chain, which the audio thread owns.
    const double sr = currentSampleRate.load();
    if (sr <= 0.0) return;
    setLatencySamples(voxatl::VoiceChain::targetLatency(sr, juce::jlimit(0, 2, int(std::lround(raw("latencyMode")))),
                                                        rawBool("formantOn")));
}

void VoxAtlAudioProcessor::publishTelemetry() {
    const juce::SpinLock::ScopedTryLockType lock(telemLock);
    if (lock.isLocked()) telemSnapshot = chain.telemetry();
}

voxatl::Telemetry VoxAtlAudioProcessor::telemetry() const {
    const juce::SpinLock::ScopedLockType lock(telemLock);
    return telemSnapshot;
}

void VoxAtlAudioProcessor::processBlock(juce::AudioBuffer<float>& buffer, juce::MidiBuffer&) {
    juce::ScopedNoDenormals noDenormals;
    const int n = buffer.getNumSamples();
    if (n <= 0) return;

    pullParams();
    chain.setParams(pending);
    paramsDirty.store(false);

    if (buffer.getNumChannels() >= 2) {
        chain.process(buffer.getWritePointer(0), buffer.getWritePointer(1), n);
    } else if (buffer.getNumChannels() == 1) {
        // mono in: the chain is stereo-linked, so run a copy and keep the left.
        // A host may hand over more than it prepared for; grow the scratch then,
        // which is the one case that has to allocate.
        if (monoScratch.getNumSamples() < n) monoScratch.setSize(2, n, false, true, true);
        monoScratch.copyFrom(0, 0, buffer, 0, 0, n);
        monoScratch.copyFrom(1, 0, buffer, 0, 0, n);
        chain.process(monoScratch.getWritePointer(0), monoScratch.getWritePointer(1), n);
        buffer.copyFrom(0, 0, monoScratch, 0, 0, n);
    }
    // the analyser's window: what leaves the chain, after mix and limiter
    if (buffer.getNumChannels() > 0) {
        const float* left = buffer.getReadPointer(0);
        const float* right = buffer.getNumChannels() > 1 ? buffer.getReadPointer(1) : nullptr;
        int pos = scopePos.load(std::memory_order_relaxed);
        for (int i = 0; i < n; ++i) {
            const float mono = right != nullptr ? 0.5f * (left[i] + right[i]) : left[i];
            scopeRing[(size_t) (pos & (scopeSize - 1))].store(mono, std::memory_order_relaxed);
            ++pos;
        }
        scopePos.store(pos, std::memory_order_release);
    }

    publishTelemetry();
}

void VoxAtlAudioProcessor::copyScope(float* dest, int count) const {
    count = juce::jlimit(0, scopeSize, count);
    const int pos = scopePos.load(std::memory_order_acquire);
    const int start = pos - count;
    for (int i = 0; i < count; ++i)
        dest[i] = scopeRing[(size_t) ((start + i) & (scopeSize - 1))].load(std::memory_order_relaxed);
}

void VoxAtlAudioProcessor::getStateInformation(juce::MemoryBlock& destData) {
    /* Which factory program is loaded is state the host does not hold as a
       parameter: it is the name the preset menu shows beside the values, and a
       session that came back with the values but not the program would name the
       wrong one. It is written beside the parameter children rather than as one
       of them, because it is not a value a host automates. */
    auto state = apvts.copyState();
    state.setProperty("currentProgram", currentProgram, nullptr);
    if (auto xml = state.createXml())
        copyXmlToBinary(*xml, destData);
}

void VoxAtlAudioProcessor::setStateInformation(const void* data, int sizeInBytes) {
    if (auto xml = getXmlFromBinary(data, sizeInBytes)) {
        if (xml->hasTagName(apvts.state.getType())) {
            auto tree = juce::ValueTree::fromXml(*xml);
            // Read before the replace, which overwrites the root it lives on.
            const juce::var stored = tree.getProperty("currentProgram");
            apvts.replaceState(tree);
            /* An attribute arrives as text and a property written onto the tree as
               a number, so both are read as an index. A state that names no usable
               program — written before the field existed, or naming an index this
               build does not have — loads as Default: the values did not come from
               the program the instance was showing, and the same bytes have to
               give the same answer, so the fallback is a value. */
            const juce::String text = stored.toString().trim();
            const int index = text.getIntValue();
            const bool usable = text.isNotEmpty() && text.containsOnly("0123456789")
                                && index < voxatl::factoryPresetCount();
            currentProgram = usable ? index : 0;
            /* The AU refreshes its cached AUPreset only when the processor reports
               a program change (juce_audio_plugin_client_AU_1.mm:
               programChangedFlag → refreshCurrentPreset); without this it kept
               answering -1/"Untitled" to kAudioUnitProperty_PresentPreset after a
               reopen. The VST3 wrapper's Program parameter follows the same call. */
            updateHostDisplay (juce::AudioProcessorListener::ChangeDetails().withProgramChanged (true));
        }
    }
}

void VoxAtlAudioProcessor::setParameterValue(const juce::String& id, float value) {
    const auto it = pointers.find(id.toStdString());
    if (it == pointers.end()) return;
    if (auto* param = apvts.getParameter(id)) {
        const float range01 = param->convertTo0to1(value);
        param->setValueNotifyingHost(range01);
    }
}

void VoxAtlAudioProcessor::flattenVar(const juce::var& v, const juce::String& prefix,
                                      std::vector<std::pair<juce::String, juce::var>>& out) const {
    if (auto* obj = v.getDynamicObject()) {
        for (const auto& prop : obj->getProperties())
            flattenVar(prop.value, prefix.isEmpty() ? prop.name.toString()
                                                    : prefix + "." + prop.name.toString(), out);
    } else if (auto* arr = v.getArray()) {
        // the panel stores xf / bands as arrays, so an index becomes
        // the next path element: bands[2].thr -> bands.2.thr
        for (int i = 0; i < arr->size(); ++i)
            flattenVar(arr->getReference(i), prefix + "." + juce::String(i), out);
    } else {
        out.emplace_back(prefix, v);
    }
}

bool VoxAtlAudioProcessor::loadBrowserPreset(const juce::String& json, juce::String& error) {
    juce::var parsed;
    const auto result = juce::JSON::parse(json, parsed);
    if (result.failed() || !parsed.getDynamicObject()) {
        error = "not a JSON object: " + result.getErrorMessage();
        return false;
    }

    std::vector<std::pair<juce::String, juce::var>> leaves;
    flattenVar(parsed, {}, leaves);

    int applied = 0;
    juce::StringArray skipped;
    juce::StringArray mistyped;
    for (const auto& [path, value] : leaves) {
        if (path.startsWith("mask") || path == "cueOn" || path == "monitor" || path == "cue"
            || path.startsWith("cue."))
            continue; // derived, or the panel's cue speed and monitoring aids
        const auto it = pointers.find(path.toStdString());
        if (it == pointers.end()) {
            skipped.add(path);
            continue;
        }
        float numeric = 0.0f;
        if (value.isBool()) numeric = bool(value) ? 1.0f : 0.0f;
        else if (value.isInt() || value.isDouble()) numeric = float(double(value));
        else if (value.isString()) {
            const juce::String text = value.toString();
            const auto specs = voxatl::parameterSpecs();
            for (const auto& s : specs) {
                if (s.id != path.toStdString()) continue;
                // an option name that names none of its entries is a typo in the
                // preset, and the loader is the one place that can hand the word
                // back to whoever wrote it rather than leave the first entry in
                const auto labels = voxatl::displayChoices(s);
                if (!labels.empty() && text.trim().isNotEmpty()
                    && optionIndexFromText(labels, text) < 0
                    && !text.trim().containsOnly("0123456789"))
                    mistyped.add(path + "=\"" + text + "\"");
                numeric = textToValue(s, text);
                break;
            }
        }
        // oversample lives in the panel as a number, in the host as a choice
        if (path == "oversample" && value.isInt())
            numeric = float(int(double(value)) == 4 ? 2 : (int(double(value)) == 2 ? 1 : 0));
        setParameterValue(path, numeric);
        ++applied;
    }

    if (applied == 0) {
        error = "no parameter of this plugin matched the preset";
        return false;
    }
    juce::StringArray warnings;
    if (!mistyped.isEmpty())
        warnings.add("unknown option: " + mistyped.joinIntoString(", ") + " (kept the first entry)");
    if (!skipped.isEmpty()) warnings.add("ignored: " + skipped.joinIntoString(", "));
    if (!warnings.isEmpty())
        error = "applied " + juce::String(applied) + " parameter(s); " + warnings.joinIntoString("; ");
    return true;
}

juce::String VoxAtlAudioProcessor::browserPresetJson() const {
    juce::DynamicObject::Ptr root(new juce::DynamicObject());
    const auto specs = voxatl::parameterSpecs();
    for (const auto& s : specs) {
        const float v = raw(s.id.c_str());
        juce::var value;
        if (s.kind == voxatl::ParamKind::boolean) value = v > 0.5f;
        else if (s.kind == voxatl::ParamKind::choice) value = juce::String(s.choices[(size_t) juce::jlimit(0, int(s.choices.size()) - 1, int(std::lround(v)))]);
        else if (s.id == "key" || s.id == "solo") value = int(std::lround(v));
        else value = double(v);

        // rebuild the panel's nesting: bands.2.thr -> { "bands": { "2": { "thr": v } } }
        juce::StringArray parts;
        parts.addTokens(s.id, ".", "");
        juce::DynamicObject* target = root.get();
        for (int i = 0; i < parts.size() - 1; ++i) {
            const juce::Identifier key(parts[i]);
            juce::var child = target->getProperty(key);
            if (!child.getDynamicObject()) {
                juce::DynamicObject::Ptr fresh(new juce::DynamicObject());
                child = juce::var(fresh.get());
                target->setProperty(key, child);
            }
            target = child.getDynamicObject();
        }
        target->setProperty(juce::Identifier(parts[parts.size() - 1]), value);
    }
    // the panel stores oversample as 1 / 2 / 4, not as a choice index; the
    // scale mask is derived from key + scale and never written out
    static const int oversampleValues[3] = {1, 2, 4};
    root->setProperty("oversample",
                      oversampleValues[juce::jlimit(0, 2, int(std::lround(raw("oversample"))))]);
    return juce::JSON::toString(juce::var(root.get()), true);
}

void VoxAtlAudioProcessor::resetToDefaults() {
    for (const auto& s : voxatl::parameterSpecs()) setParameterValue(s.id, s.def);
}

int VoxAtlAudioProcessor::getNumPrograms() { return voxatl::factoryPresetCount(); }

int VoxAtlAudioProcessor::getCurrentProgram() { return currentProgram; }

/* A program is a complete state: every parameter goes back to its default, then
   the program's own values are applied. Resetting first is what makes the same
   program mean the same sound whatever was loaded before it — and what stops a
   parameter the program does not mention from carrying a previous preset's
   value into it. Out-of-range indexes are ignored rather than clamped: a host
   asking for program 99 is telling us its list and ours disagree, and silently
   loading program 7 would hide that. */
void VoxAtlAudioProcessor::setCurrentProgram(int index) {
    const auto& presets = voxatl::factoryPresets();
    if (index < 0 || index >= int(presets.size())) return;

    currentProgram = index;
    resetToDefaults();
    for (const auto& value : presets[(size_t) index].values)
        setParameterValue(value.id, value.value);
    // So the host's own preset display (Logic's menu, the AU's PresentPreset)
    // follows a program chosen inside the editor rather than the one it last set.
    updateHostDisplay (juce::AudioProcessorListener::ChangeDetails().withProgramChanged (true));
}

const juce::String VoxAtlAudioProcessor::getProgramName(int index) {
    const auto& presets = voxatl::factoryPresets();
    if (index < 0 || index >= int(presets.size())) return {};
    return presets[(size_t) index].name;
}

/* Factory programs are fixed in the source, so a rename cannot be honoured —
   the next getProgramName would return the table's name again. The override is
   silent rather than asserting because hosts call this on their own preset
   menus, where a crash would be the host's problem, not the user's. */
void VoxAtlAudioProcessor::changeProgramName(int, const juce::String&) {}

juce::AudioProcessorEditor* VoxAtlAudioProcessor::createEditor() {
    return new VoxAtlAudioProcessorEditor(*this);
}

juce::AudioProcessor* JUCE_CALLTYPE createPluginFilter() {
    return new VoxAtlAudioProcessor();
}
