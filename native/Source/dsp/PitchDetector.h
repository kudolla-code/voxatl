/* Pitch detection by NSDF, autocorrelation through two FFTs — the worklet's
   PitchDetector, with one deliberate fix: the lag scratch buffer is sized for
   the whole window instead of the JS 520 entries, which silently dropped every
   lag above 519 and so could not track below ~92 Hz at 96 kHz. */
#pragma once

#include "FFT.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <vector>

namespace voxatl {

struct PitchResult {
    float f0 {0.0f};
    float conf {0.0f};
};

class PitchDetector {
public:
    explicit PitchDetector(double sampleRate)
        : sr(sampleRate), nsdf((size_t) win), fft(fftN) {
        ring.fill(0.0f);
        x.resize((size_t) win);
        sq.resize((size_t) win + 1);
        fre.resize((size_t) fftN);
        fim.resize((size_t) fftN);
    }

    void reset() {
        ring.fill(0.0f);
        w = 0;
        filled = 0;
        f0 = 0.0f;
        conf = 0.0f;
    }

    void push(float mono) {
        ring[(size_t) (w & (size - 1))] = mono;
        ++w;
        if (filled < size) ++filled;
    }

    PitchResult analyse() {
        const int nd = win, d = dec, mask = size - 1;
        const long long start = (long long) w - 64 - (long long) nd * d;
        if (start < 0) return {f0, 0.0f};

        for (int i = 0; i < nd; ++i) {
            const long long idx = start + (long long) i * d;
            x[(size_t) i] = 0.5f * (ring[(size_t) (idx & mask)] + ring[(size_t) ((idx + 1) & mask)]);
        }
        float mean = 0.0f;
        for (int i = 0; i < nd; ++i) mean += x[(size_t) i];
        mean /= float(nd);
        float energy = 0.0f;
        for (int i = 0; i < nd; ++i) {
            x[(size_t) i] -= mean;
            energy += x[(size_t) i] * x[(size_t) i];
        }
        if (energy < 1.0e-9f) { conf = 0.0f; return {f0, 0.0f}; }

        const double srD = sr / d;
        const int minLag = (int) std::max(2.0, std::floor(srD / maxF));
        const int maxLag = (int) std::min<double>(nd - 2, std::ceil(srD / minF));

        sq[0] = 0.0;
        for (int i = 0; i < nd; ++i) sq[(size_t) (i + 1)] = sq[(size_t) i] + (double) x[(size_t) i] * x[(size_t) i];
        const double total = sq[(size_t) nd];

        for (int i = 0; i < nd; ++i) { fre[(size_t) i] = x[(size_t) i]; fim[(size_t) i] = 0.0f; }
        std::fill(fre.begin() + nd, fre.end(), 0.0f);
        std::fill(fim.begin() + nd, fim.end(), 0.0f);
        fft.transform(fre.data(), fim.data(), false);
        for (int i = 0; i < fftN; ++i) {
            const float a = fre[(size_t) i], b = fim[(size_t) i];
            fre[(size_t) i] = a * a + b * b;
            fim[(size_t) i] = 0.0f;
        }
        fft.transform(fre.data(), fim.data(), true); // inverse is normalised by 1/N

        const int hi = std::min(maxLag, nd - 2);
        for (int lag = minLag; lag <= hi; ++lag) {
            const int lim = nd - lag;
            const double acf = fre[(size_t) lag];
            const double m = sq[(size_t) lim] + total - sq[(size_t) lag];
            nsdf[(size_t) lag] = float(m > 1e-12 ? (2.0 * acf) / m : 0.0);
        }

        float best = 0.0f;
        int bestLag = 0;
        nPeaks = 0;
        for (int lag = minLag + 1; lag < hi; ++lag) {
            const float v = nsdf[(size_t) lag];
            if (v > nsdf[(size_t) (lag - 1)] && v >= nsdf[(size_t) (lag + 1)]) {
                if (v > best) { best = v; bestLag = lag; }
                if (nPeaks < int(peaks.size() / 2)) {
                    peaks[(size_t) (nPeaks * 2)] = (float) lag;
                    peaks[(size_t) (nPeaks * 2 + 1)] = v;
                    ++nPeaks;
                }
            }
        }
        if (best < 0.45f) { conf = 0.0f; return {f0, 0.0f}; }

        int chosen = bestLag;
        for (int i = 0; i < nPeaks; ++i) {
            const int lag = (int) peaks[(size_t) (i * 2)];
            const float v = peaks[(size_t) (i * 2 + 1)];
            if (v >= best * 0.9f) { chosen = lag; break; }
        }

        const float y0 = nsdf[(size_t) (chosen - 1)];
        const float y1 = nsdf[(size_t) chosen];
        const float y2 = nsdf[(size_t) (chosen + 1)];
        const float den = y0 - 2.0f * y1 + y2;
        float shift = den != 0.0f ? (0.5f * (y0 - y2)) / den : 0.0f;
        shift = clampf(shift, -0.5f, 0.5f);
        const double lagF = chosen + shift;
        const double f0New = srD / lagF;

        if (f0New < minF * 0.9 || f0New > maxF * 1.15) { conf = 0.0f; return {f0, 0.0f}; }

        // light smoothing: jitter under ~1 cent is inaudible but stabler snaps
        if (f0 > 0.0f && std::fabs(12.0 * std::log2(f0New / f0)) < 2.0)
            f0 = f0 * 0.6f + float(f0New) * 0.4f;
        else
            f0 = float(f0New);
        conf = clampf(best, 0.0f, 1.0f);
        return {f0, conf};
    }

private:
    static constexpr int size = 8192;
    static constexpr int win = 1024;
    static constexpr int dec = 2;
    static constexpr int fftN = 2048;
    static constexpr double minF = 65.0;
    static constexpr double maxF = 1050.0;

    double sr {48000.0};
    std::array<float, size> ring {};
    int w {0};
    int filled {0};
    std::vector<float> x;
    std::vector<double> sq;
    std::vector<float> nsdf;
    FFT fft;
    std::vector<float> fre, fim;
    std::array<float, 128> peaks {};
    int nPeaks {0};
    float f0 {0.0f};
    float conf {0.0f};
};

} // namespace voxatl
