/* The whole chain, ported from VocalChainProcessor in
   src/dsp/chain-worklet.js:

     input trim ─▶ dry delay ─▶ pitch detect ─▶ auto-tune shifter ─▶ de-esser
               ─▶ formant warp ─▶ 6 static bells ─▶ [oversampled] 6-band compressor
       ─▶ safety ─▶ bypass/mix ─▶ output trim ─▶ limiter ─▶ K-weighted LUFS

   No allocation in process(); prepare() sizes everything. The dry path is
   delayed by the shifter + formant latency, so mix and bypass stay aligned with
   the wet path instead of comb-filtering it. */
#pragma once

#include "ChainParams.h"
#include "DeEsser.h"
#include "FormantStage.h"
#include "Halfband.h"
#include "Multiband.h"
#include "PitchDetector.h"
#include "PitchShifter.h"
#include "Tuner.h"

#include <array>
#include <atomic>
#include <vector>

namespace voxatl {

struct Telemetry {
    float f0 {0.0f};
    float conf {0.0f};
    float midi {0.0f};
    float note {0.0f};
    float cents {0.0f};
    float corr {0.0f};
    float ratio {1.0f};
    std::array<float, 6> gr {};

    float deessGr {0.0f};
    float biteHz {0.0f};
    std::array<float, 4> sib {};
    float inPeak {0.0f};
    float outPeak {0.0f};
    float limGr {0.0f};
    float lufs {-70.0f};
    float latencyMs {0.0f};
    int oversample {2};
};

class VoiceChain {
public:
    void prepare(double sampleRate, int maxBlockSize);
    void reset();
    void setParams(const ChainParams& p);
    const ChainParams& params() const { return current; }

    void process(float* left, float* right, int numSamples);
    const Telemetry& telemetry() const { return telem; }
    /* The delay the chain settles at for these settings — the shifter's grain
       plus its one-frame head, plus the formant frame when that stage runs. The
       host is told this from another thread, so it is computed from the settings
       rather than read out of the smoothed state process() is moving. */
    static int targetLatency(double sampleRate, int latencyMode, bool formantOn);
    float latencySamples() const { return float(latencyOut.load(std::memory_order_relaxed)); }
    double sampleRate() const { return sr; }

private:
    void runMultiband(float l, float r);
    void updateTelemetry();
    void configureOversampling(int os);

    double sr {48000.0};
    int maxBlock {512};
    ChainParams current {};
    bool prepared {false};

    PitchDetector detector {48000.0};
    Tuner tuner;
    PitchShifter shifter {48000.0};
    DeEsser deesser;
    FormantStage formant;
    Multiband multiband;

    std::array<std::array<Biquad, 4>, 2> peq {};
    std::array<bool, 4> peqOn {false, false, false, false};

    // movement detector, so a still control costs no coefficient work
    int cachedLatencyMode {-1};
    // a latency-mode change before anything has been rendered is a starting
    // configuration, not a live move: the shifter snaps instead of gliding to it
    bool hasRendered {false};
    int cachedOversample {0};
    bool cachedFormantOn {true};

    int os {2};
    std::array<std::array<HalfbandUp, 2>, 3> up {};
    std::array<std::array<HalfbandDown, 2>, 3> down {};

    static constexpr int drySize = 8192;
    std::vector<float> dryL, dryR;
    int dryIdx {0};

    float osL {0.0f}, osR {0.0f};
    std::array<float, 4> li {}, ri {}, oL {}, oR {};

    std::atomic<int> latencyOut {1025};
    int hop {512};
    int sinceAnal {0};
    float f0 {0.0f};
    float conf {0.0f};
    std::array<float, 12> chroma {};
    int dropHops {0};

    std::array<Biquad, 2> kStage1 {}, kStage2 {};
    std::array<float, 1200> kRing {}, kRingN {};
    int kPos {0};
    float kEnergy {0.0f};
    int kCount {0};
    float kBlock {0.0f};
    float lufs {-70.0f};

    float inPeak {0.0f}, outPeak {0.0f};
    float limGain {1.0f}, limGr {0.0f};
    // where the trims and mix are heading, and where they are this sample: a
    // host writes them once per block, and applying that as a step is the
    // zipper noise chain_test measures
    float inGainT {1.0f}, outGainT {1.0f}, mixT {1.0f};
    float gainSmooth {1.0f};
    bool gainSnapped {false};
    float inGainLin {1.0f}, outGainLin {1.0f}, mixW {1.0f};
    bool formantActive {true};
    float formantSemis {0.0f};

    long long sinceTelemetry {0};
    Telemetry telem;
};

} // namespace voxatl
