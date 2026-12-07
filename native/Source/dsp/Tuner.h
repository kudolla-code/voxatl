/* Nearest-note snapping with a retune time constant — the worklet's Tuner,
   unchanged in behaviour. The key/scale breaks an exact tie and nothing more. */
#pragma once

#include "Biquad.h"

#include <array>

namespace voxatl {

/* the same eight scales as src/ui/key.js */
enum class Scale { major = 0, minor, chromatic, dorian, mixolydian, harmonicMinor, pentaMajor, pentaMinor };

inline const char* scaleName(Scale s) {
    switch (s) {
        case Scale::major: return "major";
        case Scale::minor: return "minor";
        case Scale::chromatic: return "chromatic";
        case Scale::dorian: return "dorian";
        case Scale::mixolydian: return "mixolydian";
        case Scale::harmonicMinor: return "harmonic minor";
        case Scale::pentaMajor: return "penta major";
        case Scale::pentaMinor: return "penta minor";
    }
    return "major";
}

inline std::array<int, 12> scaleMask(int root, Scale scale) {
    static const int major[] = {0, 2, 4, 5, 7, 9, 11};
    static const int minor[] = {0, 2, 3, 5, 7, 8, 10};
    static const int chromatic[] = {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11};
    static const int dorian[] = {0, 2, 3, 5, 7, 9, 10};
    static const int mixolydian[] = {0, 2, 4, 5, 7, 9, 10};
    static const int harmonic[] = {0, 2, 3, 5, 7, 8, 11};
    static const int pentaMajor[] = {0, 2, 4, 7, 9};
    static const int pentaMinor[] = {0, 3, 5, 7, 10};

    const int* steps = major;
    int count = 7;
    switch (scale) {
        case Scale::major: break;
        case Scale::minor: steps = minor; break;
        case Scale::chromatic: steps = chromatic; count = 12; break;
        case Scale::dorian: steps = dorian; break;
        case Scale::mixolydian: steps = mixolydian; break;
        case Scale::harmonicMinor: steps = harmonic; break;
        case Scale::pentaMajor: steps = pentaMajor; count = 5; break;
        case Scale::pentaMinor: steps = pentaMinor; count = 5; break;
    }
    std::array<int, 12> mask {};
    for (int i = 0; i < count; ++i) mask[(size_t) (((root + steps[i]) % 12 + 12) % 12)] = 1;
    return mask;
}

class Tuner {
public:
    void reset() {
        corrCents = 0.0;
        ratio = 1.0;
        noteFloat = 0.0;
        target = 0.0;
        cents = 0.0;
        active = false;
    }

    void snap(double f0, const std::array<int, 12>& mask, double strength, double retuneMs, double hopSec) {
        if (!(f0 > 0.0)) { active = false; return; }
        const double nf = 69.0 + 12.0 * std::log2(f0 / 440.0);
        noteFloat = nf;
        // The target is the nearest actual semitone; the key only decides an
        // exact tie. A note outside the scale is followed where it was sung.
        const int lower = int(std::floor(nf));
        const int upper = lower + 1;
        const double below = nf - lower;
        const double above = upper - nf;
        int targetNote = below < above ? lower : upper;
        // 0.001 semitone = a tenth of a cent, so only an exact midpoint lets
        // the key choose between the two notes the voice sits between.
        if (std::fabs(below - above) <= 0.001) {
            const bool lowerIn = mask[(size_t) (((lower % 12) + 12) % 12)] > 0;
            const bool upperIn = mask[(size_t) (((upper % 12) + 12) % 12)] > 0;
            if (lowerIn != upperIn) targetNote = lowerIn ? lower : upper;
        }
        target = targetNote;
        const double c = (nf - targetNote) * 100.0;
        cents = c;
        const double wanted = -c * clampd(strength, 0.0, 1.0);
        const double tau = std::max(retuneMs, 0.35) * 0.001;
        const double k = 1.0 - std::exp(-hopSec / tau);
        corrCents += (wanted - corrCents) * k;
        active = std::fabs(corrCents) > 0.5;
    }

    void release(double hopSec) {
        const double k = 1.0 - std::exp(-hopSec / 0.12);
        corrCents += (0.0 - corrCents) * k;
        active = false;
    }

    double currentRatio() const { return std::pow(2.0, corrCents / 1200.0); }

    double corrCents {0.0};
    double ratio {1.0};
    double noteFloat {0.0};
    double target {0.0};
    double cents {0.0};
    bool active {false};
};

} // namespace voxatl
