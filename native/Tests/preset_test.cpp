/* "Presets survive" as a test: take a preset in the shape the browser panel
   saves (src/app.js `params`, nested bands/floats/xf), load it through the
   plugin's bridge, and assert the host parameters hold those exact values in
   the panel's units. Then write it back out and check the round trip. */
#include "TestGuiLayer.h"
#include "../Source/PluginProcessor.h"

#include <cmath>
#include <cstdio>
#include <string>

namespace {

int failures = 0;

void check(bool ok, const std::string& what) {
    std::printf("%s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) ++failures;
}

bool near(float a, float b, float tol = 0.001f) { return std::fabs(a - b) <= tol; }

float value(VoxAtlAudioProcessor& p, const char* id) {
    auto* v = p.state().getRawParameterValue(id);
    return v == nullptr ? -9999.0f : v->load();
}

} // namespace

int main() {
    TestGuiLayer gui;   // no GUI layer without a window server (TestGuiLayer.h)
    VoxAtlAudioProcessor proc;
    proc.prepareToPlay(48000.0, 512);

    // a preset as the panel would save it: C minor, strong retune, formants
    // dropped 2.5 st, de-esser wide, one band flattened by hand
    const juce::String preset = R"({
      "pitchOn": true, "key": 3, "scale": "minor", "strength": 0.8, "retuneMs": 35,
      "formantOn": false, "formantSemis": -2.5, "latencyMode": "high",
      "deessOn": false, "deessFreq": 8200, "deessThr": -22, "deessRange": 3.5, "deessListen": true,
      "mbOn": true, "xf": [70, 300, 1500, 5000, 9000],
      "bands": [
        {"freq": 60, "q": 0.9, "gain": 3.5, "thr": -20, "ratio": 4, "atk": 4, "rel": 90, "makeup": 1, "on": false},
        {"freq": 400, "q": 1.2, "gain": -2, "thr": -24, "ratio": 2.2, "atk": 9, "rel": 150, "makeup": 0, "on": true},
        {"freq": 900, "q": 1.0, "gain": 0.5, "thr": -29, "ratio": 2.0, "atk": 7, "rel": 140, "makeup": 0, "on": true},
        {"freq": 2500, "q": 1.1, "gain": 0, "thr": -31, "ratio": 2.5, "atk": 6, "rel": 130, "makeup": -1, "on": true},
        {"freq": 7000, "q": 0.8, "gain": -1, "thr": -32, "ratio": 3.0, "atk": 4, "rel": 110, "makeup": 0.5, "on": true},
        {"freq": 11000, "q": 0.6, "gain": 1.5, "thr": -33, "ratio": 3.5, "atk": 2, "rel": 80, "makeup": 0.5, "on": true}
      ],
      "oversample": 4, "solo": 2, "inGain": -3, "outGain": 2.5, "mix": 60,
      "bypass": true, "limiter": false,
      "mask": [1, 0, 1, 1, 0, 1, 0, 1, 1, 0, 1, 0], "cueOn": true, "monitor": 80
    })";

    juce::String error;
    check(proc.loadBrowserPreset(preset, error), "a browser preset loads (" + error.toStdString() + ")");

    check(near(value(proc, "key"), 3.0f), "key 3 (E-flat)");
    check(near(value(proc, "scale"), 1.0f), "scale index 1 = minor");
    check(near(value(proc, "strength"), 0.8f), "strength stays 0..1 (0.8)");
    check(near(value(proc, "retuneMs"), 35.0f), "retune 35 ms");
    check(near(value(proc, "formantOn"), 0.0f), "formant preservation off");
    check(near(value(proc, "formantSemis"), -2.5f), "formant -2.5 st");
    check(near(value(proc, "latencyMode"), 2.0f), "latency 'high' -> index 2");
    check(near(value(proc, "deessFreq"), 8200.0f), "de-ess 8.2 kHz");
    check(near(value(proc, "deessRange"), 3.5f), "de-ess range 3.5 dB");
    check(near(value(proc, "deessListen"), 1.0f), "de-ess listen on");
    check(near(value(proc, "xf.2"), 1500.0f), "third crossover 1.5 kHz");
    check(near(value(proc, "bands.0.gain"), 3.5f), "band 1 gain 3.5 dB");
    check(near(value(proc, "bands.0.on"), 0.0f), "band 1 off");
    check(near(value(proc, "xf.4"), 9000.0f), "fifth crossover 9 kHz");
    check(near(value(proc, "bands.4.freq"), 7000.0f), "band 5 sits at 7 kHz");
    check(near(value(proc, "bands.5.freq"), 11000.0f), "band 6 sits at 11 kHz");
    check(near(value(proc, "bands.5.makeup"), 0.5f), "band 6 makeup 0.5 dB");
    check(near(value(proc, "oversample"), 2.0f), "oversample 4x -> index 2");
    check(near(value(proc, "solo"), 2.0f), "solo band 3");
    check(near(value(proc, "inGain"), -3.0f), "input -3 dB");
    check(near(value(proc, "mix"), 60.0f), "mix 60 %");
    check(near(value(proc, "bypass"), 1.0f), "bypass on");
    check(near(value(proc, "limiter"), 0.0f), "limiter off");

    // ---- round trip back to the panel's shape
    const juce::String out = proc.browserPresetJson();
    const juce::var parsed = juce::JSON::parse(out);
    auto* root = parsed.getDynamicObject();
    check(root != nullptr, "the exported preset parses as an object");
    if (root != nullptr) {
        check(near(float(double(root->getProperty("strength"))), 0.8f), "export keeps strength 0.8");
        check(int(root->getProperty("oversample")) == 4, "export writes oversample back as 4");
        check(root->getProperty("scale").toString() == "minor", "export writes the scale by name");
        const juce::String latencyOut = root->getProperty("latencyMode").toString();
        check(latencyOut == "high", "export writes the latency by name (got '" + latencyOut.toStdString() + "')");
        auto band0 = root->getProperty("bands").getDynamicObject()->getProperty("0");
        check(band0.getDynamicObject() != nullptr, "export re-nests bands.0");
        if (band0.getDynamicObject() != nullptr)
            check(near(float(double(band0.getDynamicObject()->getProperty("gain"))), 3.5f),
                  "export returns band 1 gain");

        // and the exported JSON loads back to the same values
        VoxAtlAudioProcessor second;
        second.prepareToPlay(48000.0, 512);
        juce::String secondError;
        check(second.loadBrowserPreset(out, secondError), "the exported preset loads again (" + secondError.toStdString() + ")");
        check(near(value(second, "bands.5.freq"), 11000.0f), "second load keeps band 6 frequency");
        check(near(value(second, "deessThr"), -22.0f), "second load keeps the de-esser threshold");
    }

    // ---- the panel's derived/monitoring keys are ignored, not fatal
    VoxAtlAudioProcessor third;
    juce::String thirdError;
    check(third.loadBrowserPreset(R"({"mask":[1,0,0,0,0,0,0,0,0,0,0,0],"cueOn":true,"monitor":40,"mix":30})", thirdError),
          "keys the plugin has no parameter for are skipped");
    check(near(value(third, "mix"), 30.0f), "the keys it does have still apply");

    // ---- a preset from another plugin is refused rather than half-applied
    VoxAtlAudioProcessor fourth;
    juce::String fourthError;
    check(!fourth.loadBrowserPreset(R"({"notVoxAtl":"hello"})", fourthError),
          "an unrelated preset is refused");

    // ---- typed text round-trips: what the host prints, it also accepts
    {
        int typed = 0;
        for (const auto& spec : voxatl::parameterSpecs()) {
            const auto labels = voxatl::displayChoices(spec);
            if (labels.empty()) continue;
            auto* param = dynamic_cast<juce::RangedAudioParameter*>(
                proc.state().getParameter(juce::String(spec.id)));
            if (param == nullptr) continue;
            for (size_t i = 0; i < labels.size(); ++i) {
                const juce::String label(labels[i]);
                const float back = param->convertFrom0to1(param->getValueForText(label));
                check(near(back, spec.min + float(i)),
                      "typing '" + label.toStdString() + "' sets " + spec.id + " to "
                          + std::to_string(spec.min + float(i)) + " (got " + std::to_string(back) + ")");
                ++typed;
            }
        }
        check(typed >= 30, "every label of every named parameter was tried (" + std::to_string(typed) + ")");
        // the two that used to be read as numbers
        if (auto* key = dynamic_cast<juce::RangedAudioParameter*>(proc.state().getParameter("key")))
            check(near(key->convertFrom0to1(key->getValueForText("C#")), 1.0f),
                  "typing C# sets the key to C# (1)");
        if (auto* solo = dynamic_cast<juce::RangedAudioParameter*>(proc.state().getParameter("solo")))
            check(near(solo->convertFrom0to1(solo->getValueForText("B2")), 1.0f),
                  "typing B2 solos band 2 (1)");
        if (auto* key = dynamic_cast<juce::RangedAudioParameter*>(proc.state().getParameter("key")))
            check(near(key->convertFrom0to1(key->getValueForText("7")), 7.0f),
                  "a plain number still works where a label does not match");
        // the choice parameters read labels of their own, so they get their own
        // cases: typed the way a person types them, not the way the list is cased
        // indices that are neither the first nor the last: an unrecognised label
        // is what a mismatch produces, and it clamps to one end, so a case typed
        // for a label at an end would pass whether or not the match worked
        const std::pair<const char*, std::pair<const char*, float>> choices[] = {
            {"scale", {"MINOR", 1.0f}}, {"scale", {"Chromatic", 2.0f}},
            {"scale", {" penta Major ", 6.0f}},
            {"latencyMode", {"Normal", 1.0f}}, {"oversample", {"2X", 1.0f}},
            {"oversample", {"4x", 2.0f}},
            // a host with a number field sends the index instead of the label,
            // and means the same entry a key typed as "7" means note 7
            {"scale", {"2", 2.0f}}, {"latencyMode", {" 1 ", 1.0f}},
            {"oversample", {"1", 1.0f}}, {"scale", {"99", 7.0f}},
        };
        for (const auto& [id, probe] : choices) {
            auto* param = dynamic_cast<juce::RangedAudioParameter*>(proc.state().getParameter(id));
            if (param == nullptr) { check(false, std::string("no parameter ") + id); continue; }
            const float back = param->convertFrom0to1(param->getValueForText(probe.first));
            check(near(back, probe.second),
                  std::string("typing '") + probe.first + "' sets " + id + " to "
                      + std::to_string(probe.second) + " (got " + std::to_string(back) + ")");
        }
        // switches and numbers read typed text too, and the README promises what
        // they accept, so each family is pinned here rather than described from
        // memory: the words JUCE's own parser takes, the units after a number, and
        // the fallback a spelling that matches nothing lands on
        const std::pair<const char*, std::pair<const char*, float>> others[] = {
            {"pitchOn", {"ON", 1.0f}}, {"pitchOn", {"yes", 1.0f}},
            {"deessOn", {"NO", 0.0f}}, {"bypass", {"true", 1.0f}},
            {"limiter", {"banana", 0.0f}},         // nothing matches: off
            {"deessThr", {"-34 dB", -34.0f}},      // the number, not the unit
            {"retuneMs", {" 12 ms ", 12.0f}},
            {"deessThr", {"-999", -60.0f}},        // clamped to the range
            {"deessThr", {"1e999", -60.0f}},        // overflow is not a value: the minimum
            {"deessThr", {"nan", -60.0f}},          // ...nor is NaN text
            {"scale", {"banana", 0.0f}},           // nothing matches: first entry
            {"key", {"banana", 0.0f}},             // unreadable text is the minimum
            {"solo", {"banana", -1.0f}},           // ...which is "off" here
            {"formantSemis", {"banana", -12.0f}},  // ...and the bottom of its range
            {"deessThr", {"banana", -60.0f}},      // not 0 dB, the top of that one
        };
        for (const auto& [id, probe] : others) {
            auto* param = dynamic_cast<juce::RangedAudioParameter*>(proc.state().getParameter(id));
            if (param == nullptr) { check(false, std::string("no parameter ") + id); continue; }
            const float back = param->convertFrom0to1(param->getValueForText(probe.first));
            check(near(back, probe.second),
                  std::string("typing '") + probe.first + "' sets " + id + " to "
                      + std::to_string(probe.second) + " (got " + std::to_string(back) + ")");
        }
    }

    // ---- an option name that names nothing reports itself, and stays the first
    // entry: the report is the new part, the fallback is what it always did
    {
        struct Capture final : juce::Logger {
            juce::StringArray lines;
            void logMessage(const juce::String& m) override { lines.add(m); }
        };

        std::string scaleFirst, osFirst;
        for (const auto& spec : voxatl::parameterSpecs()) {
            if (spec.id == "scale") scaleFirst = voxatl::displayChoices(spec).front();
            if (spec.id == "oversample") osFirst = voxatl::displayChoices(spec).front();
        }

        auto typedValue = [&proc](const char* id, const char* text) {
            auto* param = dynamic_cast<juce::RangedAudioParameter*>(proc.state().getParameter(id));
            return param == nullptr ? -9999.0f : param->convertFrom0to1(param->getValueForText(text));
        };

        Capture capture;
        auto* previous = juce::Logger::getCurrentLogger();
        juce::Logger::setCurrentLogger(&capture);
        const float scaleTypo = typedValue("scale", "mynor");
        const float osTypo = typedValue("oversample", "8X");
        const float realLabel = typedValue("scale", "minor");
        juce::Logger::setCurrentLogger(previous);

        check(near(scaleTypo, 0.0f), "a mistyped scale still falls to the first entry");
        check(near(osTypo, 0.0f), "a mistyped oversample still falls to 1x");
        check(near(realLabel, 1.0f), "a label that matches is unaffected");
        check(capture.lines.size() == 2,
              "two typos report two lines, a matched label none (" + std::to_string(capture.lines.size()) + ")");
        const juce::String joined = capture.lines.joinIntoString("\n");
        check(joined.contains("scale") && joined.contains("mynor") && joined.contains(scaleFirst),
              "the line names the parameter, the typo and the entry used instead: " + joined.toStdString());
        check(joined.contains("oversample") && joined.contains("8X") && joined.contains(osFirst),
              "and does the same for oversample");

        // a host that asks repeatedly must not be able to fill a log
        Capture again;
        juce::Logger::setCurrentLogger(&again);
        typedValue("scale", "mynor");
        juce::Logger::setCurrentLogger(previous);
        check(again.lines.isEmpty(), "the same typo is reported once, not per request");
    }

    // ---- and the preset loader hands the word back to whoever wrote it
    {
        VoxAtlAudioProcessor fifth;
        juce::String fifthError;
        check(fifth.loadBrowserPreset(R"({"scale":"mynor2","oversample":"8x","mix":40})", fifthError),
              "a preset with a mistyped option name still loads");
        check(near(value(fifth, "scale"), 0.0f), "the mistyped scale is the first entry");
        check(near(value(fifth, "mix"), 40.0f), "the rest of the preset applies");
        check(fifthError.contains("unknown option") && fifthError.contains("scale=\"mynor2\"")
                  && fifthError.contains("oversample=\"8x\""),
              "the loader names both mistyped options: " + fifthError.toStdString());
    }

    // ---- the panel's own shape loads as it always has: the keys it derives
    // (mask) and keeps for its own monitoring (cue, cueOn, monitor) sit beside
    // the values, and oversample is 1 / 2 / 4 rather than a choice index
    {
        VoxAtlAudioProcessor old;
        old.prepareToPlay(48000.0, 512);
        // the keys the panel derives and monitors with beside the values, and
        // oversample in the panel's 1 / 2 / 4 rather than as a choice index
        const juce::String oldJson = R"({"key":3,"scale":"minor","strength":0.45,"mix":35,
            "bands":[{"freq":60,"gain":2,"thr":-20,"on":true},{"freq":400,"gain":0}],
            "xf":[70,300,1500,5000,9000],"oversample":2,
            "mask":[1,0,1],"cueOn":true,"cue":0.5,"monitor":70})";
        juce::String oldReport;
        check(old.loadBrowserPreset(oldJson, oldReport),
              "a preset in the panel's own shape loads (" + oldReport.toStdString() + ")");
        check(near(value(old, "strength"), 0.45f), "it keeps its strength");
        check(near(value(old, "oversample"), 1.0f), "its oversample 2x reads as choice 1");
        check(near(value(old, "bands.0.gain"), 2.0f) && near(value(old, "bands.1.freq"), 400.0f),
              "and its bands land where they say");
        check(oldReport.isEmpty(),
              "nothing about it is reported as unknown: " + oldReport.toStdString());

        // saving it back and loading that file holds the same values
        const juce::String upgraded = old.browserPresetJson();

        VoxAtlAudioProcessor reloaded;
        reloaded.prepareToPlay(48000.0, 512);
        juce::String reloadReport;
        check(reloaded.loadBrowserPreset(upgraded, reloadReport),
              "the re-saved preset loads (" + reloadReport.toStdString() + ")");
        check(near(value(reloaded, "strength"), 0.45f) && near(value(reloaded, "oversample"), 1.0f)
                  && near(value(reloaded, "mix"), 35.0f),
              "and holds the values the old file set");
        check(reloadReport.isEmpty(), "and reports nothing: " + reloadReport.toStdString());

    }

    // ---- mono hosts: a single-channel block is run through both sides of the
    // stereo-linked chain. That copy used to be built inside processBlock, which
    // allocated on the audio thread; the buffer now lives in prepareToPlay. This
    // walks the mono path and checks what comes out, and that the latency the
    // host is told is the one the chain settles at.
    {
        VoxAtlAudioProcessor mono;
        mono.setPlayConfigDetails(1, 1, 44100.0, 256);
        mono.prepareToPlay(44100.0, 256);

        // the chain reports ~1966 samples here, so a single block is still inside
        // the delay line: run past it before asking whether anything came out
        juce::AudioBuffer<float> block(1, 256);
        juce::MidiBuffer midi;
        float phase = 0.0f, peak = 0.0f;
        bool finite = true;
        for (int b = 0; b < 12; ++b) {
            for (int i = 0; i < 256; ++i) {
                block.getWritePointer(0)[i] = 0.25f * std::sin(phase);
                phase += juce::MathConstants<float>::twoPi * 220.0f / 44100.0f;
            }
            mono.processBlock(block, midi);
            for (int i = 0; i < 256; ++i) {
                const float v = block.getReadPointer(0)[i];
                if (!std::isfinite(v)) finite = false;
                peak = std::max(peak, std::fabs(v));
            }
        }
        check(finite, "a mono block comes back finite");
        check(peak > 0.001f && peak <= 1.0f, "and audible past the delay line, inside full scale (peak "
                                                + std::to_string(peak) + ")");

        const int expected = voxatl::VoiceChain::targetLatency(
            44100.0, int(std::lround(value(mono, "latencyMode"))), value(mono, "formantOn") > 0.5f);
        check(mono.getLatencySamples() == expected,
              "mono reports the latency the chain settles at (" + std::to_string(mono.getLatencySamples())
                  + " vs " + std::to_string(expected) + ")");

        // larger than prepared for: the scratch has to grow, not read past its end
        juce::AudioBuffer<float> big(1, 512);
        bool bigFinite = true;
        for (int b = 0; b < 8; ++b) {
            big.clear();
            for (int i = 0; i < 512; ++i) {
                big.getWritePointer(0)[i] = 0.25f * std::sin(phase);
                phase += juce::MathConstants<float>::twoPi * 220.0f / 44100.0f;
            }
            mono.processBlock(big, midi);
            for (int i = 0; i < 512; ++i) if (!std::isfinite(big.getReadPointer(0)[i])) bigFinite = false;
        }
        check(bigFinite, "a mono block longer than the one prepared for is handled");
    }

    std::printf("\n%d failures\n", failures);
    return failures == 0 ? 0 : 1;
}
