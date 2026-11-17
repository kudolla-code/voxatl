/* Formant preservation / shift — the worklet's FormantStage. The granular
   shifter drags formants along with the pitch, so the cepstrally-smooth
   spectral envelope is re-read at f / factor and applied as a phase-preserving
   real gain. factor = 2^(semis/12) / ratio, so 1/ratio cancels the shifter's own
   formant movement (preservation) and the semitone setting moves them
   independently. Adds `latency()` frames of delay. */
#pragma once

#include "DeEsser.h"
#include "FFT.h"

#include <vector>

namespace voxatl {

class FormantStage {
public:
    /* the frame the stage runs at, and therefore the delay it adds: below 88.2 k
       a 1024-point frame, above it 2048. One rule, asked by both prepare() and
       the latency the host is told about. */
    static int frameFor(double sampleRate) { return sampleRate >= 88200.0 ? 2048 : 1024; }

    void prepare(double sampleRate) {
        sr = sampleRate;
        n = frameFor(sr);
        mask = n - 1;
        hop = n >> 2;
        half = (n >> 1) + 1;
        fft = std::make_unique<FFT>(n);
        win.resize((size_t) n);
        for (int i = 0; i < n; ++i) win[(size_t) i] = float(0.5 - 0.5 * std::cos((kTwoPi * i) / n));
        frameL.assign((size_t) n, 0.0f);
        frameR.assign((size_t) n, 0.0f);
        accL.assign((size_t) n, 0.0f);
        accR.assign((size_t) n, 0.0f);
        reM.assign((size_t) n, 0.0f); imM.assign((size_t) n, 0.0f);
        reL.assign((size_t) n, 0.0f); imL.assign((size_t) n, 0.0f);
        reR.assign((size_t) n, 0.0f); imR.assign((size_t) n, 0.0f);
        mag.assign((size_t) half, 0.0f);
        logMag.assign((size_t) half, 0.0f);
        envSpec.assign((size_t) half, 0.0f);
        envTmp.assign((size_t) half, 0.0f);
        gain.assign((size_t) half, 1.0f);
        w = 0;
        fill = 0;
    }

    void setSink(SpectrumSink* s) { sink = s; }
    void setFactor(float f) { factor = f; }
    int latency() const { return n; }
    float getFactor() const { return factor; }

    void reset() {
        std::fill(frameL.begin(), frameL.end(), 0.0f);
        std::fill(frameR.begin(), frameR.end(), 0.0f);
        std::fill(accL.begin(), accL.end(), 0.0f);
        std::fill(accR.begin(), accR.end(), 0.0f);
        std::fill(gain.begin(), gain.end(), 1.0f);
        w = 0;
        fill = 0;
    }

    void step(float l, float r) {
        frameL[(size_t) fill] = l;
        frameR[(size_t) fill] = r;
        ++fill;
        ++w;

        if (fill == n) {
            frame();
            std::copy(frameL.begin() + hop, frameL.end(), frameL.begin());
            std::copy(frameR.begin() + hop, frameR.end(), frameR.begin());
            fill = n - hop;
        }
        const int idx = (w - n) & mask;
        outL = accL[(size_t) idx];
        outR = accR[(size_t) idx];
        accL[(size_t) idx] = 0.0f;
        accR[(size_t) idx] = 0.0f;
    }

    float outL {0.0f}, outR {0.0f};

private:
    void frame() {
        // one forward transform per channel; the mono spectrum the envelope
        // reads is their mean, and the same two spectra feed the de-esser
        for (int i = 0; i < n; ++i) {
            reL[(size_t) i] = frameL[(size_t) i] * win[(size_t) i];
            imL[(size_t) i] = 0.0f;
            reR[(size_t) i] = frameR[(size_t) i] * win[(size_t) i];
            imR[(size_t) i] = 0.0f;
        }
        fft->transform(reL.data(), imL.data(), false);
        fft->transform(reR.data(), imR.data(), false);
        for (int k = 0; k < half; ++k) {
            reM[(size_t) k] = 0.5f * (reL[(size_t) k] + reR[(size_t) k]);
            imM[(size_t) k] = 0.5f * (imL[(size_t) k] + imR[(size_t) k]);
            mag[(size_t) k] = std::sqrt(reM[(size_t) k] * reM[(size_t) k] + imM[(size_t) k] * imM[(size_t) k]);
        }
        if (sink) sink->readSpectrum(reL.data(), imL.data(), reR.data(), imR.data(), n, hop, sr);

        // spectral envelope by peak picking: a sliding maximum follows the
        // formant peaks whether or not a harmonic lands on them
        const int W = 5;
        for (int k = 0; k < half; ++k) logMag[(size_t) k] = std::log(mag[(size_t) k] + 1.0e-9f);
        for (int k = 0; k < half; ++k) {
            const int a = k > W ? k - W : 0;
            const int b = k + W < half - 1 ? k + W : half - 1;
            float m = -30.0f;
            for (int j = a; j <= b; ++j) m = std::max(m, logMag[(size_t) j]);
            envSpec[(size_t) k] = m;
        }
        for (int pass = 0; pass < 2; ++pass) {
            for (int k = 0; k < half; ++k) {
                const float left = envSpec[(size_t) std::max(0, k - 1)];
                const float centre = envSpec[(size_t) k];
                const float right = envSpec[(size_t) std::min(half - 1, k + 1)];
                envTmp[(size_t) k] = 0.25f * left + 0.5f * centre + 0.25f * right;
            }
            std::copy(envTmp.begin(), envTmp.end(), envSpec.begin());
        }

        // re-read the envelope at f / factor (formants move opposite the warp)
        const float F = clampf(factor, 0.25f, 4.0f);
        for (int k = 1; k < half; ++k) {
            const float src = float(k) / F;
            const int i0 = int(src);
            float v;
            if (i0 < 1) v = envSpec[1];
            else if (i0 >= half - 1) v = envSpec[(size_t) (half - 1)];
            else v = envSpec[(size_t) i0] + (envSpec[(size_t) (i0 + 1)] - envSpec[(size_t) i0]) * (src - float(i0));
            const float g = std::exp(clampf(v - envSpec[(size_t) k], -2.5f, 2.5f));
            gain[(size_t) k] = gain[(size_t) k] * 0.4f + g * 0.6f;
        }
        gain[0] = gain[1];
        gain[(size_t) (half - 1)] = gain[(size_t) (half - 2)];

        apply(reL.data(), imL.data(), accL.data());
        apply(reR.data(), imR.data(), accR.data());
    }

    void apply(float* re, float* im, float* acc) {
        for (int k = 0; k < half; ++k) {
            re[k] *= gain[(size_t) k];
            im[k] *= gain[(size_t) k];
        }
        for (int k = 1; k < half; ++k) {
            re[n - k] = re[k];
            im[n - k] = -im[k];
        }
        fft->transform(re, im, true);
        const int base = (w - n) & mask;
        for (int i = 0; i < n; ++i)
            acc[(base + i) & mask] += re[i] * win[(size_t) i] * olaScale;
    }

    double sr {48000.0};
    int n {1024};
    int mask {1023};
    int hop {256};
    int half {513};
    std::unique_ptr<FFT> fft;
    std::vector<float> win, frameL, frameR, accL, accR;
    std::vector<float> reM, imM, reL, imL, reR, imR;
    std::vector<float> mag, logMag, envSpec, envTmp, gain;
    SpectrumSink* sink {nullptr};
    float factor {1.0f};
    float olaScale {1.0f / 1.5f};
    int w {0};
    int fill {0};
};

} // namespace voxatl
