/* 6-band compressor, split by five LR4 crossovers — the worklet's Multiband.
   Every band is a fixed slice of the spectrum (lo | b2 | b3 | b4 | b5 | hi):
   the splits run in series and nothing rides the summed signal. */
#pragma once

#include "SameValue.h"

#include "ChainParams.h"
#include "Envelope.h"
#include "LR4.h"

#include <array>

namespace voxatl {

class Multiband {
public:
    void prepare(double sampleRate) {
        sr = sampleRate;
        for (auto& pair : split)
            for (auto& s : pair) s.reset();
        for (auto& e : env) e.reset();
        xf.fill(-1.0f);
        ready = false;
        configure(ChainParams {});
    }

    void configure(const ChainParams& p) {
        const bool first = !ready;
        const bool srChanged = !ready || p.xf != xf;
        if (srChanged) {
            xf = p.xf;
            for (int i = 0; i < kCrossoverCount; ++i)
                for (int c = 0; c < 2; ++c) split[(size_t) i][(size_t) c].set(double(xf[(size_t) i]), sr);
        }
        ready = true;
        on = p.mbOn;
        solo = (p.solo >= 0 && p.solo < kBandCount) ? p.solo : -1;
        // 8 ms. chain_test reads the block-rate image of a swept threshold:
        // -33.2 dB with 4 ms of this smoothing, -37.5 with 8 and -40.5 with 15,
        // so each doubling of the lag buys 3-4 dB there. 8 ms is where the
        // staircase stops being one without the control lagging behind the
        // host's writes.
        smooth = float(1.0 - std::exp(-1.0 / (0.008 * sr)));
        for (int i = 0; i < kBandCount; ++i) {
            const BandParams& b = p.bands[(size_t) i];
            Band& band = bands[(size_t) i];
            const float ratio = std::max(1.0f, b.ratio);
            band.thr = b.thr;
            band.ratio = ratio;
            band.atk = b.atk;
            band.rel = b.rel;
            band.makeup = b.makeup;
            band.on = b.on;
            band.thrLinT = float(std::pow(10.0, double(b.thr) * 0.05));
            band.makeupLinT = float(dbToGain(b.makeup));
            band.kT = 1.0f - 1.0f / ratio;
            env[(size_t) i].setTimes(b.atk, b.rel, sr);
        }
        // A fresh instance starts where its parameters are, not sliding towards
        // them: the first block after prepare() should be the one asked for.
        if (first) snapTargets();
    }

    void processFrame(float l, float r) {
        // The constants move once per sample instead of jumping once per block.
        // A host writes a parameter per block, so the target arrives as a
        // staircase; applying it as one puts that staircase on the gain, and its
        // images sit at the block rate — the zipper noise chain_test measures.
        for (int i = 0; i < kBandCount; ++i) {
            Band& band = bands[(size_t) i];
            band.thrLin += smooth * (band.thrLinT - band.thrLin);
            band.makeupLin += smooth * (band.makeupLinT - band.makeupLin);
            band.k += smooth * (band.kT - band.k);
        }

        if (!on && solo < 0) {
            outL = l;
            outR = r;
            for (float& g : grDb) g = 0.0f;
            return;
        }

        // five LR4 splits in series: each stage takes its low half as a band and
        // hands the high half to the next; the last split's high half is the top
        std::array<float, kBandCount> bl {}, br {};
        float restL = l, restR = r;
        for (int i = 0; i < kCrossoverCount; ++i) {
            bl[(size_t) i] = split[(size_t) i][0].lp(restL);
            br[(size_t) i] = split[(size_t) i][1].lp(restR);
            restL = split[(size_t) i][0].hp(restL);
            restR = split[(size_t) i][1].hp(restR);
        }
        bl[(size_t) (kBandCount - 1)] = restL;
        br[(size_t) (kBandCount - 1)] = restR;

        float outLeft = 0.0f, outRight = 0.0f;
        for (int i = 0; i < kBandCount; ++i) {
            const Band& b = bands[(size_t) i];
            const bool pass = solo < 0 || solo == i;
            if (!b.on) {
                grDb[(size_t) i] *= 0.85f;
                if (pass) {
                    outLeft += bl[(size_t) i];
                    outRight += br[(size_t) i];
                }
                continue;
            }
            const float e = env[(size_t) i].process(std::max(std::fabs(bl[(size_t) i]), std::fabs(br[(size_t) i])));
            float gr = 0.0f;
            if (e > b.thrLin) gr = float(8.685889638065035 * std::log(e / b.thrLin) * b.k);
            grDb[(size_t) i] = gr;
            const float g = gr > 0.0f ? b.makeupLin * std::exp(-0.11512925464970229f * gr) : b.makeupLin;
            if (pass) {
                outLeft += bl[(size_t) i] * g;
                outRight += br[(size_t) i] * g;
            }
        }

        outL = outLeft;
        outR = outRight;
    }

    void reset() {
        for (auto& pair : split)
            for (auto& s : pair) s.reset();
        for (auto& e : env) e.reset();
        snapTargets();
    }

    float outL {0.0f}, outR {0.0f};
    std::array<float, kBandCount> grDb {};

private:
    /* Jump every smoothed constant to the value just configured. */
    void snapTargets() {
        for (int i = 0; i < kBandCount; ++i) {
            Band& band = bands[(size_t) i];
            band.thrLin = band.thrLinT;
            band.makeupLin = band.makeupLinT;
            band.k = band.kT;
        }
    }

    struct Band {
        float thr {-30.0f}, ratio {2.0f}, atk {8.0f}, rel {120.0f}, makeup {0.0f};
        bool on {true};
        // where the constants are heading, and where they are this frame
        float thrLinT {0.0316f}, makeupLinT {1.0f}, kT {0.5f};
        float thrLin {0.0316f}, makeupLin {1.0f}, k {0.5f};
    };

    double sr {48000.0};
    bool on {true};
    bool ready {false};
    int solo {-1};
    std::array<std::array<LR4, 2>, kCrossoverCount> split {};
    std::array<Envelope, kBandCount> env {};
    std::array<Band, kBandCount> bands {};
    float smooth {1.0f};
    std::array<float, kCrossoverCount> xf {};
};

} // namespace voxatl
