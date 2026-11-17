/* 31-tap halfband FIR up/down sampling, 2× per pair — ported from the worklet.
   The kernel is sample-rate independent (cutoff fs/4 of the 2× rate), so it is
   designed once. */
#pragma once

#include "Biquad.h"

#include <array>

namespace voxatl {

struct HalfbandKernel {
    static constexpr int N = 31;
    std::array<double, N> h {};
    HalfbandKernel() {
        const double c = (N - 1) / 2.0;
        double sum = 0.0;
        for (int k = 0; k < N; ++k) {
            const double x = k - c;
            const double sinc = x == 0.0 ? 0.5 : std::sin(kPi * 0.5 * x) / (kPi * x);
            const double w = 0.42 - 0.5 * std::cos(kTwoPi * k / (N - 1))
                           + 0.08 * std::cos(2.0 * kTwoPi * k / (N - 1)); // Blackman
            h[(size_t) k] = sinc * w;
            sum += h[(size_t) k];
        }
        for (auto& v : h) v /= sum; // unity DC gain on both paths
    }
};

inline const HalfbandKernel& halfbandKernel() {
    static const HalfbandKernel k;
    return k;
}

class HalfbandUp {
public:
    HalfbandUp() { h = halfbandKernel().h; }
    void process(float x) {
        hist[(size_t) (i & 63)] = x;
        double e = 0.0, o = 0.0;
        for (int m = 0; m < 16; ++m) e += h[(size_t) (2 * m)] * hist[(size_t) ((i - m) & 63)];
        for (int m = 0; m < 15; ++m) o += h[(size_t) (2 * m + 1)] * hist[(size_t) ((i - m) & 63)];
        ++i;
        o0 = float(e * 2.0); // zero-stuffing halves the level
        o1 = float(o * 2.0);
    }
    void reset() { hist.fill(0.0); i = 0; o0 = o1 = 0.0f; }
    float o0 {0.0f}, o1 {0.0f};

private:
    std::array<double, HalfbandKernel::N> h {};
    std::array<double, 64> hist {};
    int i {0};
};

class HalfbandDown {
public:
    HalfbandDown() { h = halfbandKernel().h; }
    float process(float v0, float v1) {
        hist[(size_t) (i & 63)] = v0; ++i;
        hist[(size_t) (i & 63)] = v1; ++i;
        const int base = i - 2; // the even-phase sample of this pair
        double y = 0.0;
        for (int k = 0; k < HalfbandKernel::N; ++k) y += h[(size_t) k] * hist[(size_t) ((base - k) & 63)];
        return float(y);
    }
    void reset() { hist.fill(0.0); i = 0; }

private:
    std::array<double, HalfbandKernel::N> h {};
    std::array<double, 64> hist {};
    int i {0};
};

} // namespace voxatl
