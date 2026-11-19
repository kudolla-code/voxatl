/* A factory program as ChainParams, and one value applied by its parameter id.

   FactoryPresets.h is the source of truth for the programs; this is the one
   mapping from its ids to the chain's fields. The golden audio test and the
   native half of the render parity check both include this file, so the two
   halves of the sound regression render the same configuration from the same
   code rather than from two mappings that can drift apart. */
#pragma once

#include "FactoryPresets.h"

#include "dsp/ChainParams.h"

#include <cmath>
#include <string>

namespace voxatl::test {

/* The configurations the sound regression renders: golden_audio_test.cpp
   fingerprints them natively and render_compare writes the same list for the
   browser, so a rate or factor added to one half cannot be left behind by the
   other. 0.40 s is long enough for every stage to settle and short enough that
   the whole matrix runs in seconds. */
constexpr double kRenderRates[] = {44100.0, 48000.0, 96000.0};
constexpr int kRenderOversampling[] = {1, 2, 4};
constexpr double kRenderSeconds = 0.40;

inline bool startsWith(const std::string& s, const char* prefix) {
    return s.rfind(prefix, 0) == 0;
}

/* Apply one factory value by its panel/host id. Returns false for an id this
   mapping does not know, so a program cannot be silently ignored just because
   the renderer is missing a newly added parameter. */
inline bool applyFactoryValue(ChainParams& p, const std::string& id, float value) {
    if (id == "pitchOn") p.pitchOn = value > 0.5f;
    else if (id == "key") p.key = int(std::lround(value));
    else if (id == "scale") p.scale = Scale(int(std::lround(value)));
    else if (id == "strength") p.strength = value;
    else if (id == "retuneMs") p.retuneMs = value;
    else if (id == "formantOn") p.formantOn = value > 0.5f;
    else if (id == "formantSemis") p.formantSemis = value;
    else if (id == "latencyMode") p.latencyMode = int(std::lround(value));
    else if (id == "deessOn") p.deessOn = value > 0.5f;
    else if (id == "deessFreq") p.deessFreq = value;
    else if (id == "deessThr") p.deessThr = value;
    else if (id == "deessRange") p.deessRange = value;
    else if (id == "deessListen") p.deessListen = value > 0.5f;
    else if (id == "mbOn") p.mbOn = value > 0.5f;
    else if (id == "solo") p.solo = int(std::lround(value));
    else if (id == "oversample") p.oversample = int(std::lround(value));
    else if (id == "inGain") p.inGain = value;
    else if (id == "outGain") p.outGain = value;
    else if (id == "mix") p.mix = value;
    else if (id == "bypass") p.bypass = value > 0.5f;
    else if (id == "limiter") p.limiter = value > 0.5f;
    else if (startsWith(id, "xf.")) {
        const int index = std::stoi(id.substr(3));
        if (index < 0 || index >= kCrossoverCount) return false;
        p.xf[(size_t) index] = value;
    } else if (startsWith(id, "bands.")) {
        const std::string rest = id.substr(6);
        const auto dot = rest.find('.');
        if (dot == std::string::npos) return false;
        const int index = std::stoi(rest.substr(0, dot));
        if (index < 0 || index >= kBandCount) return false;
        const std::string face = rest.substr(dot + 1);
        auto& b = p.bands[(size_t) index];
        if (face == "freq") b.freq = value;
        else if (face == "q") b.q = value;
        else if (face == "gain") b.gain = value;
        else if (face == "thr") b.thr = value;
        else if (face == "ratio") b.ratio = value;
        else if (face == "atk") b.atk = value;
        else if (face == "rel") b.rel = value;
        else if (face == "makeup") b.makeup = value;
        else if (face == "on") b.on = value > 0.5f;
        else return false;
    } else {
        return false;
    }
    return true;
}

/* The complete state a factory program stands for: the chain's defaults with the
   program's own values applied, so the same program sounds the same no matter
   what preceded it. */
inline bool factoryParamsFor(const FactoryPreset& preset, ChainParams& p, std::string& error) {
    p = ChainParams{};
    for (const auto& value : preset.values) {
        if (!applyFactoryValue(p, value.id, value.value)) {
            error = std::string("factory program '") + preset.name
                  + "' names a parameter the renderer does not know: " + value.id;
            return false;
        }
    }
    return true;
}

} // namespace voxatl::test
