/* Split-band de-esser — the worklet's DeEsser. The sibilance bands are read
   either from its own biquad bank or from the formant stage's frame spectrum,
   which is why it exposes a small spectrum-sink interface. */
#pragma once

#include "SameValue.h"

#include "Envelope.h"
#include "LR4.h"

#include <algorithm>
#include <array>
#include <cmath>

namespace voxatl {

class SpectrumSink {
public:
    virtual ~SpectrumSink() = default;
    virtual void readSpectrum(const float* reL, const float* imL,
                              const float* reR, const float* imR,
                              int n, int hop, double sr) = 0;
};

class DeEsser : public SpectrumSink {
public:
    void prepare(double sampleRate) {
        sr = sampleRate;
        configured = false;
        configure(6500.0, -34.0, 12.0, 0.4, 55.0, true, false);
    }

    void configure(double freqHz, double thrDb, double rangeDb, double atkMs, double relMs,
                   bool enabled, bool listenMode) {
        const bool freqChanged = !configured || !sameValue(freqHz, lastFreq) || !sameValue(sr, lastSr);
        lastFreq = freqHz;
        lastSr = sr;
        configured = true;

        if (freqChanged) {
            for (auto& s : split) s.set(freqHz, sr);
        }
        env.setTimes(atkMs, relMs, sr);

        on = enabled;
        listen = listenMode;
        freq = freqHz;
        thr = thrDb;
        range = rangeDb;

        const double top = sr * 0.45;
        static const double rel[4] = {1.15, 1.6, 2.2, 3.0};
        for (int i = 0; i < 4; ++i) {
            bandC[(size_t) i] = float(std::min(top, freq * rel[i]));
            if (freqChanged)
                for (int c = 0; c < 2; ++c) band[(size_t) i][(size_t) c].setBandpass(bandC[(size_t) i], sr, 2.6);
        }
        bandBeta = float(1.0 - std::exp(-1.0 / (0.07 * sr)));
        if (freqChanged) {
            bandE.fill(0.0f);
            biteHz = 0.0f;
            sib.fill(0.0f);
        }
    }

    /* switch the sub-band tracking between the biquad bank and a borrowed
       spectrum; zeroing on the way keeps the two from mixing scale or history */
    void setShared(bool sharedNow) {
        if (sharedNow == shared) return;
        shared = sharedNow;
        bandE.fill(0.0f);
        for (auto& pair : band)
            for (auto& b : pair) b.reset();
        biteHz = 0.0f;
        sib.fill(0.0f);
    }

    /* sibilance bands from a frame spectrum: four centres at ×1.15, ×1.6, ×2.2
       and ×3.0 of the crossover, one half-octave window each */
    void readSpectrum(const float* reL, const float* imL,
                      const float* reR, const float* imR,
                      int n, int hop, double sampleRate) override {
        if (!on) return;
        const int half = (n >> 1) + 1;
        const double binHz = sampleRate / n;
        const float beta = float(1.0 - std::exp(-hop / (0.07 * sampleRate)));
        for (int i = 0; i < 4; ++i) {
            const double f = bandC[(size_t) i];
            const int k0 = (int) std::max(1.0, std::min<double>(half - 1, std::lround(f / binHz)));
            const int lo = (int) std::max(1.0, double(std::lround(f * 0.7071 / binHz)));
            const int hi = (int) std::min<double>(half - 1, double(std::lround(f * 1.4142 / binHz)));
            const int span = std::max(1, hi - lo + 1);
            float sum = 0.0f;
            for (int k = lo; k <= hi; ++k) {
                const float wgt = 1.0f - std::fabs(float(k - k0)) / float(span);
                sum += wgt * (reL[k] * reL[k] + imL[k] * imL[k] + reR[k] * reR[k] + imR[k] * imR[k]);
            }
            bandE[(size_t) i] += (sum - bandE[(size_t) i]) * beta;
        }
    }

    /* weighted centre of the energy inside the split band, plus its spread */
    void updateBite() {
        float sum = 0.0f;
        for (float e : bandE) sum += e;
        if (sum < 1.0e-12f) {
            biteHz = 0.0f;
            sib.fill(0.0f);
            return;
        }
        float wl = 0.0f;
        for (int i = 0; i < 4; ++i) {
            sib[(size_t) i] = bandE[(size_t) i] / sum;
            wl += sib[(size_t) i] * std::log(bandC[(size_t) i]);
        }
        biteHz = std::exp(wl);
    }

    void processFrame(float l, float r) {
        if (!on) {
            outL = l;
            outR = r;
            grDb *= 0.9f;
            return;
        }
        const float hpL = split[0].hp(l), hpR = split[1].hp(r);
        const float lpL = split[0].lp(l), lpR = split[1].lp(r);

        if (!shared) {
            for (int i = 0; i < 4; ++i) {
                const float bl = band[(size_t) i][0].process(hpL);
                const float br = band[(size_t) i][1].process(hpR);
                bandE[(size_t) i] += (bl * bl + br * br - bandE[(size_t) i]) * bandBeta;
            }
        }
        const float e = env.process(std::max(std::fabs(hpL), std::fabs(hpR)));
        const double level = gainToDb(e);
        float gr = 0.0f;
        if (level > thr) gr = float(std::min((level - thr) * (1.0 - 1.0 / 8.0), double(range)));
        grDb = gr;
        const float g = float(dbToGain(-gr));
        if (listen) {
            outL = hpL * g * 2.0f;
            outR = hpR * g * 2.0f;
            return;
        }
        outL = lpL + hpL * g;
        outR = lpR + hpR * g;
    }

    void reset() {
        for (auto& s : split) s.reset();
        env.reset();
    }

    void resetTracking() {
        bandE.fill(0.0f);
        biteHz = 0.0f;
        sib.fill(0.0f);
    }

    float outL {0.0f}, outR {0.0f};
    float grDb {0.0f};
    float biteHz {0.0f};
    std::array<float, 4> sib {};

private:
    double sr {48000.0};
    std::array<LR4, 2> split {};
    Envelope env;
    bool on {true};
    bool listen {false};
    bool shared {false};
    bool configured {false};
    double freq {6500.0};
    double lastFreq {-1.0};
    double lastSr {-1.0};
    double thr {-34.0};
    double range {10.0};
    std::array<std::array<Biquad, 2>, 4> band {};
    std::array<float, 4> bandC {6500.0f, 6500.0f, 6500.0f, 6500.0f};
    std::array<float, 4> bandE {};
    float bandBeta {0.01f};
};

} // namespace voxatl
