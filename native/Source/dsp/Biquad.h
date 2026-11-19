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

/* Coefficients and state are kept at the precision the instantiation asks for.
   The chain's filters run in float; the multiband's crossover split runs in
   double, because at the 384 kHz an oversampled 96 kHz host reaches its 80 Hz
   band edges sit close enough to 1 that float rounds them, and six bands that
   no longer sum back to the input leave a few 1e-4 of it in the output. */
template <typename Real>
class BiquadT {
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
        const Real in = Real(x);
        const Real y = b0 * in + z1;
        z1 = b1 * in - a1 * y + z2;
        z2 = b2 * in - a2 * y;
        return float(y);
    }
    void reset() { z1 = z2 = Real(0); }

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
        b0 = Real(nb0 / na0); b1 = Real(nb1 / na0); b2 = Real(nb2 / na0);
        a1 = Real(na1 / na0); a2 = Real(na2 / na0);
    }

    Real b0 {1}, b1 {0}, b2 {0}, a1 {0}, a2 {0};
    Real z1 {0}, z2 {0};
    double lastF {-1.0}, lastSr {-1.0}, lastQ {-1.0}, lastGain {0.0};
    int lastType {0};
    bool primed {false};
};

using Biquad = BiquadT<float>;
using BiquadD = BiquadT<double>;

} // namespace voxatl
