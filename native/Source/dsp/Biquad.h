/* Biquad — RBJ cookbook sections, ported from src/dsp/chain-worklet.js.
   Coefficients are recomputed only when a section or its settings actually
   change: the stamp records the section type as well as f / sr / q / gain, so
   reusing one object for a different section at the same frequency still
   recomputes. */
#pragma once

#include "SameValue.h"

#include <cmath>

namespace voxatl {

constexpr double kPi = 3.14159265358979323846;
constexpr double kTwoPi = kPi * 2.0;
constexpr double kQButterworth = 0.7071067811865476; // -> LR4 when cascaded

inline float clampf(float v, float a, float b) { return v < a ? a : (v > b ? b : v); }
inline double clampd(double v, double a, double b) { return v < a ? a : (v > b ? b : v); }
inline double dbToGain(double db) { return std::pow(10.0, db * 0.05); }
inline double gainToDb(double g) { return 20.0 * std::log10(g > 1e-9 ? g : 1e-9); }

class Biquad {
public:
    void setLowpass(double f, double sr, double q = kQButterworth) {
        if (!changed(f, sr, q, 0.0, kindLowpass)) return;
        const double w = kTwoPi * clampd(f, 10.0, sr * 0.49) / sr;
        const double cw = std::cos(w), sw = std::sin(w);
        const double al = sw / (2.0 * q);
        store((1.0 - cw) / 2.0, 1.0 - cw, (1.0 - cw) / 2.0, 1.0 + al, -2.0 * cw, 1.0 - al);
    }
    void setHighpass(double f, double sr, double q = kQButterworth) {
        if (!changed(f, sr, q, 0.0, kindHighpass)) return;
        const double w = kTwoPi * clampd(f, 10.0, sr * 0.49) / sr;
        const double cw = std::cos(w), sw = std::sin(w);
        const double al = sw / (2.0 * q);
        store((1.0 + cw) / 2.0, -(1.0 + cw), (1.0 + cw) / 2.0, 1.0 + al, -2.0 * cw, 1.0 - al);
    }
    void setBandpass(double f, double sr, double q) {
        if (!changed(f, sr, q, 0.0, kindBandpass)) return;
        const double w = kTwoPi * clampd(f, 10.0, sr * 0.49) / sr;
        const double cw = std::cos(w), sw = std::sin(w);
        const double al = sw / (2.0 * clampd(q, 0.1, 20.0));
        store(al, 0.0, -al, 1.0 + al, -2.0 * cw, 1.0 - al);
    }
    void setHighShelf(double f, double sr, double gainDb, double q) {
        if (!changed(f, sr, q, gainDb, kindHighShelf)) return;
        const double w = kTwoPi * clampd(f, 10.0, sr * 0.49) / sr;
        const double cw = std::cos(w), sw = std::sin(w);
        const double A = std::pow(10.0, clampd(gainDb, -24.0, 24.0) / 40.0);
        const double al = sw / (2.0 * clampd(q, 0.1, 20.0));
        const double sq = 2.0 * std::sqrt(A) * al;
        store(A * ((A + 1.0) + (A - 1.0) * cw + sq),
              -2.0 * A * ((A - 1.0) + (A + 1.0) * cw),
              A * ((A + 1.0) + (A - 1.0) * cw - sq),
              (A + 1.0) - (A - 1.0) * cw + sq,
              2.0 * ((A - 1.0) - (A + 1.0) * cw),
              (A + 1.0) - (A - 1.0) * cw - sq);
    }
    /* RBJ peaking; at 0 dB this is exactly unity, so the chain skips a flat
       bell instead of running it for its phase */
    void setPeaking(double f, double sr, double q, double gainDb) {
        if (!changed(f, sr, q, gainDb, kindPeaking)) return;
        const double w = kTwoPi * clampd(f, 10.0, sr * 0.49) / sr;
        const double cw = std::cos(w), sw = std::sin(w);
        const double A = std::pow(10.0, clampd(gainDb, -24.0, 24.0) / 40.0);
        const double al = sw / (2.0 * clampd(q, 0.1, 20.0));
        store(1.0 + al * A, -2.0 * cw, 1.0 - al * A, 1.0 + al / A, -2.0 * cw, 1.0 - al / A);
    }

    inline float process(float x) {
        const float y = b0 * x + z1;
        z1 = b1 * x - a1 * y + z2;
        z2 = b2 * x - a2 * y;
        return y;
    }
    void reset() { z1 = z2 = 0.0f; }

private:
    enum Section { kindLowpass = 1, kindHighpass, kindBandpass, kindHighShelf, kindPeaking };

    bool changed(double f, double sr, double q, double gain, int type) {
        if (primed && type == lastType && sameValue(f, lastF) && sameValue(sr, lastSr)
            && sameValue(q, lastQ) && sameValue(gain, lastGain))
            return false;
        primed = true;
        lastType = type;
        lastF = f;
        lastSr = sr;
        lastQ = q;
        lastGain = gain;
        return true;
    }
    void store(double nb0, double nb1, double nb2, double na0, double na1, double na2) {
        b0 = float(nb0 / na0); b1 = float(nb1 / na0); b2 = float(nb2 / na0);
        a1 = float(na1 / na0); a2 = float(na2 / na0);
    }

    float b0 {1.0f}, b1 {0.0f}, b2 {0.0f}, a1 {0.0f}, a2 {0.0f};
    float z1 {0.0f}, z2 {0.0f};
    double lastF {-1.0}, lastSr {-1.0}, lastQ {-1.0}, lastGain {0.0};
    int lastType {0};
    bool primed {false};
};

} // namespace voxatl
