/* The programs a host lists: Logic's preset menu, the VST3 program list, and
   anything else that asks AudioProcessor::getNumPrograms.

   Each program is a complete state, not a patch on whatever is loaded: the
   processor resets every parameter to its default and then applies the values
   here, so the same program always sounds the same no matter what preceded it.

   Values are in the panel's units — the same ones loadBrowserPreset takes — and
   the ids are the parameter table's ids, so a program cannot drift away from the
   parameter contract. An id the table does not know is ignored by the setter,
   which is what keeps `bands.7.thr` from silently doing nothing at runtime: the
   tests compare the table against parameterSpecs() and fail on a stranger.
*/
#pragma once

#include <string>
#include <vector>

namespace voxatl {

struct FactoryPresetValue {
    const char* id;
    float value;
};

struct FactoryPreset {
    const char* name;
    std::vector<FactoryPresetValue> values; // unlisted parameters keep their default
};

inline const std::vector<FactoryPreset>& factoryPresets() {
    static const std::vector<FactoryPreset> table = {
        {"Default", {}},

        {"Lead Vocal",
         {{"retuneMs", 12.0f}, {"strength", 1.0f}, {"formantOn", 1.0f},
          {"deessThr", -36.0f}, {"deessRange", 12.0f},
          {"bands.3.thr", -34.0f}, {"bands.4.thr", -36.0f},
          {"outGain", 1.0f}}},

        {"Backing Vocal",
         {{"strength", 0.85f}, {"retuneMs", 18.0f}, {"formantSemis", 1.0f},
          {"deessThr", -32.0f}, {"deessRange", 12.0f},
          {"mix", 90.0f}, {"outGain", -1.0f}}},

        {"Spoken Word",
         {{"pitchOn", 0.0f}, {"deessFreq", 7000.0f}, {"deessThr", -38.0f},
          {"deessRange", 14.0f}, {"bands.1.gain", 1.5f}, {"outGain", 1.0f}}},

        {"Podcast Warm",
         {{"pitchOn", 0.0f}, {"inGain", 1.0f}, {"bands.0.gain", 2.0f},
          {"bands.1.gain", 1.0f}, {"bands.5.thr", -40.0f}}},

        {"Bright Air",
         {{"deessFreq", 7500.0f}, {"deessThr", -40.0f},
          {"bands.5.thr", -42.0f}, {"bands.5.makeup", 2.0f}}},

        {"Tight Radio",
         {{"retuneMs", 8.0f}, {"bands.3.thr", -36.0f}, {"bands.4.thr", -40.0f},
          {"outGain", 2.0f}, {"limiter", 1.0f}}},

        {"Smooth Take",
         {{"latencyMode", 2.0f}, {"retuneMs", 25.0f}, {"strength", 1.0f},
          {"deessRange", 8.0f}}},
    };
    return table;
}

inline int factoryPresetCount() { return int(factoryPresets().size()); }

} // namespace voxatl
