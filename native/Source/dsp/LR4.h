/* Linkwitz-Riley 4th order (two cascaded Butterworth biquads) — as used by the
   worklet's crossovers. */
#pragma once

#include "Biquad.h"

namespace voxatl {

class LR4 {
public:
    void set(double f, double sr) {
        h1.setHighpass(f, sr);
        h2.setHighpass(f, sr);
        l1.setLowpass(f, sr);
        l2.setLowpass(f, sr);
    }
    inline float hp(float x) { return h2.process(h1.process(x)); }
    inline float lp(float x) { return l2.process(l1.process(x)); }
    void reset() { h1.reset(); h2.reset(); l1.reset(); l2.reset(); }

private:
    // double, because a low crossover at an oversampled rate needs its poles
    // closer to 1 than a float holds, and the worklet computes in doubles
    BiquadD h1, h2, l1, l2;
};

} // namespace voxatl
