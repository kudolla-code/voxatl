/* Two-window granular pitch shifter — the worklet's PitchShifter. Grain length
   comes from the latency mode (512/1024/2048 frames at 48 kHz, scaled by the
   running rate); the ratio glides so a new snap target never steps. */
#pragma once

#include "Biquad.h"

#include <array>

namespace voxatl {

class PitchShifter {
public:
    explicit PitchShifter(double sampleRate) : sr(sampleRate) { reset(); }

    /* the buffer holds 8192 frames, so the grain is clamped to a quarter of it;
       the host is told a delay from the same clamp, hence the shared helper */
    static double clampGrain(double frames) { return clampd(frames, 128.0, 2048.0); }

    void setGrain(double frames) { grainTarget = clampGrain(frames); }
    void setRatio(double r) { ratioTarget = r; }
    void snapToTargets() { grain = grainTarget; ratio = ratioTarget; }

    void process(float l, float r) {
        const int mask = size - 1;
        bufL[(size_t) (w & mask)] = l;
        bufR[(size_t) (w & mask)] = r;

        // the worklet does this arithmetic in doubles; keeping it in float lost
        // about 1.5e-4 against the browser render over two seconds
        grain += (grainTarget - grain) * 0.0006;
        // ~3.5 ms at 48 kHz: this removes most of the old 17 ms smear, but it
        // is still an extra fixed lag; the analysis hop sets the fast floor
        ratio += (ratioTarget - ratio) * 0.006;

        const double D = grain;
        const double p = phase;
        const double d1 = p * D;
        const double d2 = std::fmod(p + 0.5, 1.0) * D;
        const double w1 = std::sin(double(kPi) * p);
        const double w2 = std::cos(double(kPi) * p);
        const double g1 = w1 * w1, g2 = w2 * w2; // g1 + g2 == 1

        outL = float(g1 * read(bufL, d1) + g2 * read(bufL, d2));
        outR = float(g1 * read(bufR, d1) + g2 * read(bufR, d2));

        phase = p + (1.0 - ratio) / D;
        if (phase >= 1.0) phase -= 1.0;
        else if (phase < 0.0) phase += 1.0;

        ++w;
    }

    void reset() {
        bufL.fill(0.0f);
        bufR.fill(0.0f);
        phase = 0.0;
        w = 0;
    }

    float outL {0.0f}, outR {0.0f};
    double grain {1024.0};
    double grainTarget {1024.0};
    double ratio {1.0};
    double ratioTarget {1.0};
    double sr {48000.0};

private:
    static constexpr int size = 8192;
    /* the worklet wraps the fractional read position and only then floors it:
       truncating the delay first (int(d)) read one sample late, with the two
       interpolation weights exchanged */
    float read(const std::array<float, size>& buf, double d) const {
        const int mask = size - 1;
        double idx = std::fmod(double(w) - d, double(size));
        if (idx < 0.0) idx += double(size);
        const int i0 = int(std::floor(idx));
        const double fr = idx - double(i0);
        const double a = buf[(size_t) (i0 & mask)];
        const double b = buf[(size_t) ((i0 + 1) & mask)];
        return float(a + (b - a) * fr);
    }

    std::array<float, size> bufL {}, bufR {};
    int w {0};
    double phase {0.0};
};

} // namespace voxatl
