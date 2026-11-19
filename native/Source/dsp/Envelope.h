/* One-pole attack/release envelope follower — ported from the worklet's Env.

   The coefficients and the state are doubles, as in the browser: at 4x
   oversampling of a 96 kHz host this follower runs at 384 kHz, where a float
   release coefficient rounds enough to shift the decay per sample and leave a
   ~1e-4 gain difference against the worklet. */
#pragma once

#include <cmath>

namespace voxatl {

class Envelope {
public:
    void setTimes(double attackMs, double releaseMs, double sr) {
        const double a = std::max(0.05, attackMs) * 0.001 * sr;
        const double r = std::max(1.0, releaseMs) * 0.001 * sr;
        att = std::exp(-1.0 / std::max(1.0, a));
        rel = std::exp(-1.0 / std::max(1.0, r));
    }
    inline float process(float x) {
        const double a = std::fabs(double(x));
        env = a > env ? att * env + (1.0 - att) * a
                      : rel * env + (1.0 - rel) * a;
        if (env < 1.0e-12) env = 0.0;
        return float(env);
    }
    void reset() { env = 0.0; }
    float value() const { return float(env); }

private:
    double env {0.0};
    double att {0.9};
    double rel {0.999};
};

} // namespace voxatl
