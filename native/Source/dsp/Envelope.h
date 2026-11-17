/* One-pole attack/release envelope follower — ported from the worklet's Env. */
#pragma once

#include <cmath>

namespace voxatl {

class Envelope {
public:
    void setTimes(double attackMs, double releaseMs, double sr) {
        const double a = std::max(0.05, attackMs) * 0.001 * sr;
        const double r = std::max(1.0, releaseMs) * 0.001 * sr;
        att = float(std::exp(-1.0 / std::max(1.0, a)));
        rel = float(std::exp(-1.0 / std::max(1.0, r)));
    }
    inline float process(float x) {
        const float a = std::fabs(x);
        env = a > env ? att * env + (1.0f - att) * a
                      : rel * env + (1.0f - rel) * a;
        if (env < 1.0e-12f) env = 0.0f;
        return env;
    }
    void reset() { env = 0.0f; }
    float value() const { return env; }

private:
    float env {0.0f};
    float att {0.9f};
    float rel {0.999f};
};

} // namespace voxatl
