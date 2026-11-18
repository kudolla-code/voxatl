/* The parameter contract — one table, used by the DSP defaults, the JUCE
   AudioProcessorValueTreeState and the tests.

   IDs are the browser panel's own key paths (src/app.js DEFAULTS), dotted one
   level deeper where the panel nests objects: `bands.2.thr`, `xf.4`,
   `xf.1`. A saved browser preset is a nested object whose leaf keys are these
   IDs, in the panel's own units — strength 0..1, retuneMs in ms,
   formantSemis in semitones, gains in dB, deessFreq in Hz, mix in percent.
   Nothing is rescaled on the way in, so a recalled preset means the same thing.

   `mask` is derived from `key` + `scale` and is not a parameter; `cue`,
   `cueOn` and `monitor` are the panel's monitoring aids, not audio settings,
   and are not exposed either. */
#pragma once

#include "Tuner.h"

#include <array>
#include <string>
#include <vector>

namespace voxatl {

struct BandParams {
    float freq {1000.0f}, q {1.0f}, gain {0.0f}, thr {-30.0f}, ratio {2.0f};
    float atk {8.0f}, rel {120.0f}, makeup {0.0f};
    bool on {true};
};

/* Six bands, split by five LR4 crossovers: nothing rides the summed signal, so
   every compressor owns a fixed slice of the spectrum. */
constexpr int kBandCount = 6;
constexpr int kCrossoverCount = 5;

struct ChainParams {
    // pitch
    bool pitchOn {true};
    int key {0};
    Scale scale {Scale::major};
    float strength {1.0f};
    float retuneMs {12.0f};
    bool formantOn {true};
    float formantSemis {0.0f};
    int latencyMode {1}; // 0 low · 1 normal · 2 smooth: shifter grains of 512/1024/2048
                          // frames at 48 kHz; the chain reports grain+1 plus the
                          // formant stage, so 2049 at 48 kHz in normal with KEEP on
                          // (VoiceChain::targetLatency has the whole rule)

    // de-esser
    bool deessOn {true};
    float deessFreq {6500.0f};
    float deessThr {-34.0f};
    float deessRange {10.0f};
    bool deessListen {false};

    // multiband compressor
    bool mbOn {true};
    std::array<float, kCrossoverCount> xf {80.0f, 320.0f, 1200.0f, 5200.0f, 9000.0f};
    std::array<BandParams, kBandCount> bands {{
        {55.0f, 0.7f, 0.0f, -26.0f, 2.5f, 12.0f, 180.0f, 0.0f, true},
        {220.0f, 1.0f, 0.0f, -28.0f, 2.0f, 8.0f, 140.0f, 0.0f, true},
        {700.0f, 1.0f, 0.0f, -30.0f, 2.2f, 7.0f, 130.0f, 0.0f, true},
        {2200.0f, 1.0f, 0.0f, -30.0f, 2.5f, 5.0f, 120.0f, 0.0f, true},
        {6000.0f, 0.8f, 0.0f, -32.0f, 3.0f, 3.0f, 95.0f, 0.0f, true},
        {12000.0f, 0.7f, 0.0f, -34.0f, 3.0f, 3.0f, 90.0f, 0.0f, true},
    }};
    int solo {-1}; // -1 = off, 0..5 = solo one compressor band

    // io / master
    int oversample {2}; // 1, 2 or 4
    float inGain {0.0f};
    float outGain {0.0f};
    float mix {100.0f}; // %
    bool bypass {false};
    bool limiter {true};

    std::array<int, 12> mask() const { return scaleMask(key, scale); }
};

/* --------------------------------------------------------------- the table */

enum class ParamKind { continuous, boolean, choice };

struct ParamSpec {
    std::string id;          // the panel's key path — this is the host parameter ID
    std::string name;        // short, host-visible
    ParamKind kind {ParamKind::continuous};
    float min {0.0f}, max {1.0f}, def {0.0f}, interval {0.0f};
    std::string unit;
    std::vector<std::string> choices; // ParamKind::choice only; index = value
    bool logarithmic {false};
};

/* The text a host shows for a parameter, one label per step. A choice carries
   its own; the note, solo and on/off parameters are numbered in the table but
   named on screen, and those names live here so the host text, the panel and the
   recorded contract cannot drift apart. Empty for a continuous parameter. */
inline std::vector<std::string> displayChoices(const ParamSpec& spec) {
    if (spec.kind == ParamKind::choice) return spec.choices;
    if (spec.kind == ParamKind::boolean) return {"Off", "On"}; // JUCE's own words
    if (spec.id == "key")
        return {"C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"};
    if (spec.id == "solo") return {"off", "B1", "B2", "B3", "B4", "B5", "B6"};
    return {};
}

inline std::vector<std::string> scaleChoices() {
    return {"major", "minor", "chromatic", "dorian", "mixolydian",
            "harmonic minor", "penta major", "penta minor"};
}
/* the panel stores 'high' for the smooth mode (its label is SMOOTH); the IDs
   follow what it stores, not what it shows, so presets round-trip */
inline std::vector<std::string> latencyChoices() { return {"low", "normal", "high"}; }
inline std::vector<std::string> oversampleChoices() { return {"1x", "2x", "4x"}; }
inline std::vector<std::string> onOffChoices() { return {"off", "on"}; }

/* the eight band faces, in the panel's ranges */
struct FaceSpec {
    const char* id;
    const char* name;
    float min, max, interval;
    const char* unit;
    bool log;
};
inline const FaceSpec kBandFaces[8] = {
    {"freq", "Freq", 20.0f, 20000.0f, 0.0f, "Hz", true},
    {"q", "Q", 0.3f, 6.0f, 0.05f, "", false},
    {"gain", "Gain", -18.0f, 18.0f, 0.1f, "dB", false},
    {"thr", "Thresh", -60.0f, 0.0f, 0.5f, "dB", false},
    {"ratio", "Ratio", 1.0f, 20.0f, 0.1f, ":1", false},
    {"atk", "Attack", 0.1f, 120.0f, 0.1f, "ms", false},
    {"rel", "Release", 5.0f, 1200.0f, 1.0f, "ms", false},
    {"makeup", "Makeup", -12.0f, 18.0f, 0.5f, "dB", false},
};


/* Every parameter in a stable order: the wrapper builds its state and editor
   from this list, so the AU and the VST3 cannot drift apart. */
inline std::vector<ParamSpec> parameterSpecs() {
    const ChainParams d {};
    std::vector<ParamSpec> s;

    s.push_back({"pitchOn", "Pitch On", ParamKind::boolean, 0.0f, 1.0f, 1.0f, 1.0f, "", onOffChoices(), false});
    s.push_back({"key", "Key", ParamKind::continuous, 0.0f, 11.0f, 0.0f, 1.0f, "", {}, false});
    s.push_back({"scale", "Scale", ParamKind::choice, 0.0f, 7.0f, 0.0f, 1.0f, "", scaleChoices(), false});
    s.push_back({"strength", "Strength", ParamKind::continuous, 0.0f, 1.0f, d.strength, 0.001f, "%", {}, false});
    s.push_back({"retuneMs", "Retune", ParamKind::continuous, 0.35f, 200.0f, d.retuneMs, 0.01f, "ms", {}, true});
    s.push_back({"formantOn", "Keep Formants", ParamKind::boolean, 0.0f, 1.0f, 1.0f, 1.0f, "", onOffChoices(), false});
    s.push_back({"formantSemis", "Formant", ParamKind::continuous, -12.0f, 12.0f, d.formantSemis, 0.1f, "st", {}, false});
    s.push_back({"latencyMode", "Latency", ParamKind::choice, 0.0f, 2.0f, float(d.latencyMode), 1.0f, "", latencyChoices(), false});

    s.push_back({"deessOn", "De-ess On", ParamKind::boolean, 0.0f, 1.0f, 1.0f, 1.0f, "", onOffChoices(), false});
    s.push_back({"deessFreq", "De-ess Freq", ParamKind::continuous, 2500.0f, 12000.0f, d.deessFreq, 10.0f, "Hz", {}, true});
    s.push_back({"deessThr", "De-ess Thresh", ParamKind::continuous, -60.0f, 0.0f, d.deessThr, 0.5f, "dB", {}, false});
    s.push_back({"deessRange", "De-ess Range", ParamKind::continuous, 0.0f, 24.0f, d.deessRange, 0.5f, "dB", {}, false});
    s.push_back({"deessListen", "Listen", ParamKind::boolean, 0.0f, 1.0f, 0.0f, 1.0f, "", onOffChoices(), false});

    s.push_back({"mbOn", "Comp On", ParamKind::boolean, 0.0f, 1.0f, 1.0f, 1.0f, "", onOffChoices(), false});
    s.push_back({"solo", "Solo", ParamKind::continuous, -1.0f, float(kBandCount - 1), -1.0f, 1.0f, "", {}, false});
    const char* xfNames[kCrossoverCount] = {"Crossover 1", "Crossover 2", "Crossover 3",
                                          "Crossover 4", "Crossover 5"};
    for (int i = 0; i < kCrossoverCount; ++i) {
        s.push_back({std::string("xf.") + std::to_string(i), xfNames[i], ParamKind::continuous,
                     40.0f, 16000.0f, d.xf[(size_t) i], 1.0f, "Hz", {}, true});
    }

    const char* bandNames[kBandCount] = {"B1", "B2", "B3", "B4", "B5", "B6"};
    for (int b = 0; b < kBandCount; ++b) {
        for (const auto& face : kBandFaces) {
            float def = 0.0f;
            const BandParams& bp = d.bands[(size_t) b];
            if (std::string(face.id) == "freq") def = bp.freq;
            else if (std::string(face.id) == "q") def = bp.q;
            else if (std::string(face.id) == "gain") def = bp.gain;
            else if (std::string(face.id) == "thr") def = bp.thr;
            else if (std::string(face.id) == "ratio") def = bp.ratio;
            else if (std::string(face.id) == "atk") def = bp.atk;
            else if (std::string(face.id) == "rel") def = bp.rel;
            else if (std::string(face.id) == "makeup") def = bp.makeup;
            s.push_back({"bands." + std::to_string(b) + "." + face.id,
                         std::string(bandNames[b]) + " " + face.name,
                         ParamKind::continuous, face.min, face.max, def, face.interval,
                         face.unit, {}, face.log});
        }
        s.push_back({"bands." + std::to_string(b) + ".on",
                     std::string(bandNames[b]) + " On", ParamKind::boolean,
                     0.0f, 1.0f, 1.0f, 1.0f, "", onOffChoices(), false});
    }

    s.push_back({"oversample", "Oversample", ParamKind::choice, 0.0f, 2.0f, 1.0f, 1.0f, "", oversampleChoices(), false});
    s.push_back({"inGain", "Input", ParamKind::continuous, -24.0f, 24.0f, d.inGain, 0.1f, "dB", {}, false});
    s.push_back({"outGain", "Output", ParamKind::continuous, -24.0f, 24.0f, d.outGain, 0.1f, "dB", {}, false});
    s.push_back({"mix", "Mix", ParamKind::continuous, 0.0f, 100.0f, d.mix, 0.5f, "%", {}, false});
    s.push_back({"bypass", "Bypass", ParamKind::boolean, 0.0f, 1.0f, 0.0f, 1.0f, "", onOffChoices(), false});
    s.push_back({"limiter", "Limiter", ParamKind::boolean, 0.0f, 1.0f, 1.0f, 1.0f, "", onOffChoices(), false});
    return s;
}

} // namespace voxatl
