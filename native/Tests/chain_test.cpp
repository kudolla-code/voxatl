/* Headless checks for the ported chain. No JUCE, no audio device: the chain is
   driven block by block with generated signals and its own telemetry is read
   back. Exit status is non-zero if any check fails, so it can gate a build.

   Most of these check how much happens; the spectrum checks at the end ask how
   cleanly. A swept control is rendered and the image its steps leave at the
   block rate measured, a driven tone is rendered at each oversampling factor so
   the alias floor is a measurement rather than an assumption, the band under
   that floor is read on the same render, and a harmonic comb is run through the
   formant stage so its spectral envelope can be seen moving — once with the
   shifter stopped, to check the semitone control, and once with the tuner moving
   the note under it, to check that the formants stay where they were. They are
   spectra, so this file carries its own FFT (it links no JUCE). */
#include "../Source/dsp/VoiceChain.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <functional>
#include <set>
#include <string>
#include <vector>

namespace {

int failures = 0;
int checks = 0;

void check(bool ok, const std::string& what) {
    ++checks;
    if (!ok) {
        ++failures;
        std::printf("FAIL  %s\n", what.c_str());
    } else {
        std::printf("ok    %s\n", what.c_str());
    }
}

struct Signal {
    std::vector<float> l, r;
};

Signal sine(double sr, double seconds, double freq, double amp) {
    const int n = int(sr * seconds);
    Signal s;
    s.l.resize((size_t) n);
    s.r.resize((size_t) n);
    for (int i = 0; i < n; ++i) {
        const float v = float(amp * std::sin(2.0 * voxatl::kPi * freq * i / sr));
        s.l[(size_t) i] = v;
        s.r[(size_t) i] = v;
    }
    return s;
}

void run(voxatl::VoiceChain& chain, Signal& sig, int block) {
    for (int i = 0; i < int(sig.l.size()); i += block) {
        const int n = std::min(block, int(sig.l.size()) - i);
        chain.process(sig.l.data() + i, sig.r.data() + i, n);
    }
}

double peakOf(const std::vector<float>& v, int from = 0) {
    double p = 0.0;
    for (int i = from; i < int(v.size()); ++i) p = std::max(p, std::fabs(double(v[(size_t) i])));
    return p;
}

bool allFinite(const std::vector<float>& v) {
    for (float x : v)
        if (!std::isfinite(x)) return false;
    return true;
}

voxatl::ChainParams baseParams() {
    voxatl::ChainParams p;
    p.limiter = true;
    return p;
}

/* The six rates a host can open a session at. The stages that derive an
   envelope time, a crossover or a frame from the rate are asked at every one. */
constexpr double kHostRates[] = {44100.0, 48000.0, 88200.0, 96000.0, 176400.0, 192000.0};

/* ------------------------------------------------------------------ spectrum
   A radix-2 FFT and a four-term Blackman-Harris window, because this test links
   no JUCE. The window is the point: a Hann window's sidelobes start at -31 dB,
   and a measurement of a -90 dB noise floor would be measuring the window.
   Blackman-Harris puts them at -92 dB, which is below anything measured here. */

constexpr int kFftSize = 16384;

void fftInPlace(std::vector<double>& re, std::vector<double>& im) {
    const int n = int(re.size());
    for (int i = 1, j = 0; i < n; ++i) {
        int bit = n >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) {
            std::swap(re[(size_t) i], re[(size_t) j]);
            std::swap(im[(size_t) i], im[(size_t) j]);
        }
    }
    for (int len = 2; len <= n; len <<= 1) {
        const double step = -2.0 * voxatl::kPi / double(len);
        for (int i = 0; i < n; i += len) {
            for (int k = 0; k < len / 2; ++k) {
                const double wr = std::cos(step * k), wi = std::sin(step * k);
                const int a = i + k, b = i + k + len / 2;
                const double br = re[(size_t) b], bi = im[(size_t) b];
                const double xr = br * wr - bi * wi;
                const double xi = br * wi + bi * wr;
                re[(size_t) b] = re[(size_t) a] - xr;
                im[(size_t) b] = im[(size_t) a] - xi;
                re[(size_t) a] += xr;
                im[(size_t) a] += xi;
            }
        }
    }
}

std::vector<double> magnitudeSpectrum(const std::vector<float>& x, int from) {
    std::vector<double> re((size_t) kFftSize), im((size_t) kFftSize, 0.0);
    double windowSum = 0.0;
    for (int i = 0; i < kFftSize; ++i) {
        const double t = 2.0 * voxatl::kPi * i / double(kFftSize - 1);
        const double w = 0.35875 - 0.48829 * std::cos(t) + 0.14128 * std::cos(2.0 * t)
                         - 0.01168 * std::cos(3.0 * t);
        windowSum += w;
        re[(size_t) i] = double(x[(size_t) (from + i)]) * w;
    }
    fftInPlace(re, im);
    // scaled so a sine of amplitude A reads A on its bins, which puts the tone
    // in dBFS and makes every relative figure below unaffected either way
    std::vector<double> mag((size_t) kFftSize / 2);
    for (size_t i = 0; i < mag.size(); ++i) mag[i] = 2.0 * std::hypot(re[i], im[i]) / windowSum;
    return mag;
}

/* Where the alias measurement begins. Below it sit the products the driven
   band's envelope throws down — its rectification, folded back — which are
   not alias images of the tone: the alias figure starts above
   kSplatterFloorHz and lowResidueDb reads the band below it on its own. */
constexpr double kSplatterFloorHz = 5000.0;

/* Everything the tone should not have produced.

   A chain handed a sine puts out the sine and, if it is driven, its harmonics.
   Everything else in the spectrum is splatter: zipper noise from a control that
   moved in steps, or aliases folded back from above Nyquist. It is reported in
   dB below the tone, so "clean" reads as a large negative number.

   `skirtHz` sets how far around the tone is still treated as the tone: a swept
   control's own sidebands sit within a few multiples of the sweep rate, and are
   the modulation the sweep is for, not noise. Zipper noise from a control
   updated once per block lands at the block rate instead (93.75 Hz at 48 kHz;
   it moves with the rate), outside the skirt and inside the measurement. */
struct Splatter {
    double carrierDb {-200.0}; // the tone itself, in dBFS
    double otherDb {-200.0};   // splatter, dB below the tone
    double loudestHz {0.0};    // where the worst of it sits
};

Splatter measureSplatter(const std::vector<float>& y, int from, double sr, double toneHz,
                         double skirtHz = 60.0, double lowestHz = 40.0) {
    const auto mag = magnitudeSpectrum(y, from);
    const double binHz = sr / double(kFftSize);
    const int guard = 10;   // the window's main lobe, in bins
    double carrier = 0.0, other = 0.0, loudest = 0.0, loudestHz = 0.0;
    for (int bin = 1; bin < int(mag.size()); ++bin) {
        const double hz = bin * binHz;
        if (hz < lowestHz) continue;                        // DC, and the chain's own rumble
        const double power = mag[(size_t) bin] * mag[(size_t) bin];
        if (std::fabs(hz - toneHz) <= std::max(skirtHz, guard * binHz)) {
            carrier += power;                                // the tone, and its own skirt
            continue;
        }
        // a harmonic of the tone is the drive, not splatter
        const double nearest = std::round(hz / toneHz) * toneHz;
        if (nearest >= toneHz * 0.5 && std::fabs(hz - nearest) <= guard * binHz) continue;
        other += power;
        if (power > loudest) {
            loudest = power;
            loudestHz = hz;
        }
    }
    Splatter s;
    s.carrierDb = 10.0 * std::log10(std::max(carrier, 1e-30));
    s.otherDb = 10.0 * std::log10(std::max(other, 1e-30)) - s.carrierDb;
    s.loudestHz = loudestHz;
    return s;
}

/* Power in the bands one block rate either side of the tone, in dB below it.

   A control the host writes once per block modulates the signal at the block
   rate, so a staircase leaves an image one block rate either side of the tone.
   This reads that band and nothing else: the tone's own skirt is excused, and so
   is anything a harmonic explains. The sweep's own sidebands are multiples of
   its 7 Hz, well inside the skirt. */
double sidebandImageDb(const std::vector<float>& y, int from, double sr, double toneHz,
                       double offsetHz) {
    const auto mag = magnitudeSpectrum(y, from);
    const double binHz = sr / double(kFftSize);
    const double guard = 10.0 * binHz;      // the window's main lobe
    double carrier = 0.0, image = 0.0;
    for (int bin = 1; bin < int(mag.size()); ++bin) {
        const double hz = bin * binHz;
        const double power = mag[(size_t) bin] * mag[(size_t) bin];
        if (std::fabs(hz - toneHz) <= 60.0) { carrier += power; continue; }
        if (std::fabs(std::fabs(hz - toneHz) - offsetHz) <= guard) image += power;
    }
    return 10.0 * std::log10(std::max(image, 1e-30))
         - 10.0 * std::log10(std::max(carrier, 1e-30));
}

/* Everything under kSplatterFloorHz relative to the tone, in dB.

   measureSplatter folds everything above that floor into one figure. This is the
   band it starts above, which a floor measured from 5 kHz up cannot see at all.
   DC is left out; the tone's own bins are excluded so the figure does not depend
   on where the tone is. */
double lowResidueDb(const std::vector<float>& y, int from, double sr, double toneHz) {
    const auto mag = magnitudeSpectrum(y, from);
    const double binHz = sr / double(kFftSize);
    double carrier = 0.0, low = 0.0;
    for (int bin = 1; bin < int(mag.size()); ++bin) {
        const double hz = bin * binHz;
        const double power = mag[(size_t) bin] * mag[(size_t) bin];
        if (std::fabs(hz - toneHz) <= std::max(60.0, 10.0 * binHz)) {
            carrier += power;
            continue;
        }
        if (hz < kSplatterFloorHz) low += power;
    }
    return 10.0 * std::log10(std::max(low, 1e-30))
         - 10.0 * std::log10(std::max(carrier, 1e-30));
}

/* The loudest few splatter bins, for when a figure is surprising: a floor made
   of one line is a different problem from a floor made of everything. */
std::vector<std::pair<double, double>> loudestBins(const std::vector<float>& y, int from,
                                                   double sr, double toneHz, double skirtHz,
                                                   double lowestHz, int count) {
    const auto mag = magnitudeSpectrum(y, from);
    const double binHz = sr / double(kFftSize);
    const int guard = 10;
    std::vector<std::pair<double, double>> peaks;
    for (int bin = 1; bin < int(mag.size()); ++bin) {
        const double hz = bin * binHz;
        if (hz < lowestHz) continue;
        if (std::fabs(hz - toneHz) <= std::max(skirtHz, guard * binHz)) continue;
        const double nearest = std::round(hz / toneHz) * toneHz;
        if (nearest >= toneHz * 0.5 && std::fabs(hz - nearest) <= guard * binHz) continue;
        peaks.emplace_back(mag[(size_t) bin], hz);
    }
    std::sort(peaks.begin(), peaks.end(), [](const auto& a, const auto& b) { return a.first > b.first; });
    if (int(peaks.size()) > count) peaks.resize((size_t) count);
    return peaks;
}

/* Centre of mass of the magnitude spectrum over a band, in Hz. A harmonic comb
   has many peaks, so where its energy sits as a whole is a steadier reading of
   a moving spectral envelope than the loudest bin is. */
double spectralCentroid(const std::vector<float>& y, int from, double sr,
                        double loHz, double hiHz) {
    const auto mag = magnitudeSpectrum(y, from);
    const double binHz = sr / double(kFftSize);
    double num = 0.0, den = 0.0;
    for (int bin = 1; bin < int(mag.size()); ++bin) {
        const double hz = bin * binHz;
        if (hz < loHz || hz > hiHz) continue;
        const double power = mag[(size_t) bin] * mag[(size_t) bin];
        num += hz * power;
        den += power;
    }
    return den > 0.0 ? num / den : 0.0;
}

/* How far a render's spectral envelope has moved, as a frequency scale: for
   each candidate scale s the source's envelope is read at f / s and compared
   with the render's envelope at f, sampled at the render's own harmonic
   frequencies (a comb samples its envelope, so the harmonics are the
   measurement). The scale with the smallest error, after removing the level
   difference, is how much the formants moved: 1 is where they were, 1.07 is
   along with a pitch moved 7 % up. This is steadier than a centroid, which
   also follows shifter artifacts and the level of the low skirt. */
double envelopeScale(const std::vector<float>& src, int srcFrom, double sr, double srcF0,
                     const std::vector<float>& got, int gotFrom, double gotF0) {
    const auto sm = magnitudeSpectrum(src, srcFrom);
    const auto gm = magnitudeSpectrum(got, gotFrom);
    const double binHz = sr / double(kFftSize);
    auto peakDb = [&](const std::vector<double>& m, double hz) {
        const int i = int(std::lround(hz / binHz));
        double best = 0.0;
        for (int j = std::max(1, i - 2); j <= std::min(int(m.size()) - 1, i + 2); ++j)
            best = std::max(best, m[(size_t) j]);
        return 20.0 * std::log10(std::max(best, 1e-30));
    };

    // the source's envelope, sampled at its harmonics and interpolated in log f
    std::vector<double> sf, sd;
    for (int k = 1; k * srcF0 <= 4000.0; ++k) {
        sf.push_back(k * srcF0);
        sd.push_back(peakDb(sm, k * srcF0));
    }
    auto srcAt = [&](double hz) {
        if (hz <= sf.front()) return sd.front();
        for (size_t i = 1; i < sf.size(); ++i)
            if (hz <= sf[i]) {
                const double t = (std::log(hz) - std::log(sf[i - 1]))
                               / (std::log(sf[i]) - std::log(sf[i - 1]));
                return sd[i - 1] + (sd[i] - sd[i - 1]) * t;
            }
        return sd.back();
    };

    double bestErr = 1e9, bestScale = 1.0;
    for (int step = 850; step <= 1150; ++step) {
        const double s = step / 1000.0;
        std::vector<double> diff;
        for (int k = 1; k * gotF0 <= 3500.0; ++k)
            if (k * gotF0 >= 400.0) diff.push_back(peakDb(gm, k * gotF0) - srcAt(k * gotF0 / s));
        if (diff.size() < 4) continue;
        double mean = 0.0;
        for (double v : diff) mean += v;
        mean /= double(diff.size());
        double err = 0.0;
        for (double v : diff) err += (v - mean) * (v - mean);
        err = std::sqrt(err / double(diff.size()));
        if (err < bestErr) { bestErr = err; bestScale = s; }
    }
    return bestScale;
}

/* A harmonic comb whose harmonics follow one broad resonance at 1.5 kHz, built
   by tiling a single period; the period is rounded to whole samples, so the comb
   sits    within a few cents of the asked f0 (all host rates are a whole number of
   samples per 100 Hz, and within a third of a sample per 180 Hz). It gives the
   formant stage a spectral envelope with a shape, so moving that envelope is
   visible as a change in where the energy sits. `width` is the resonance's
   half-width: broad is what a vowel looks like, narrower is what a 7 % move is
   still readable on. */
Signal formantVoice(double sr, double seconds, double f0 = 100.0, double width = 900.0) {
    const int period = int(std::lround(sr / f0));
    std::vector<double> one((size_t) period, 0.0);
    for (int h = 1; h <= 80; ++h) {
        const double f = f0 * h;
        if (f > sr * 0.45) break;
        const double env = 1.0 / (1.0 + std::pow((f - 1500.0) / width, 2.0));
        for (int i = 0; i < period; ++i)
            one[(size_t) i] += env * std::sin(2.0 * voxatl::kPi * h * i / period + 0.7 * h);
    }
    double peak = 0.0;
    for (double v : one) peak = std::max(peak, std::fabs(v));
    const double g = peak > 0.0 ? 0.25 / peak : 0.0;
    const int n = int(sr * seconds);
    Signal s;
    s.l.resize((size_t) n);
    s.r.resize((size_t) n);
    for (int i = 0; i < n; ++i) {
        const float v = float(one[(size_t) (i % period)] * g);
        s.l[(size_t) i] = v;
        s.r[(size_t) i] = v;
    }
    return s;
}

/* Render `seconds` of a tone, calling setParams once per block the way a host
   does — what a swept control arrives as is a staircase at the block rate, and
   whether that is smoothed is exactly what the measurements below ask. */
using ParamUpdate = std::function<void(voxatl::ChainParams&, double time)>;

Signal renderWith(voxatl::VoiceChain& chain, double sr, int block, double seconds,
                  const voxatl::ChainParams& base, const ParamUpdate& update,
                  double toneHz, double amp) {
    const int n = int(sr * seconds);
    Signal s;
    s.l.resize((size_t) n);
    s.r.resize((size_t) n);
    for (int i = 0; i < n; i += block) {
        const int m = std::min(block, n - i);
        voxatl::ChainParams p = base;
        if (update) update(p, double(i) / sr);
        chain.setParams(p);
        for (int j = 0; j < m; ++j) {
            const float v = float(amp * std::sin(2.0 * voxatl::kPi * toneHz * double(i + j) / sr));
            s.l[(size_t) (i + j)] = v;
            s.r[(size_t) (i + j)] = v;
        }
        chain.process(s.l.data() + i, s.r.data() + i, m);
    }
    return s;
}

} // namespace

/* One rate, the assertions that depend on it: the detector's window and hop,
   the delay the host is told about (with and without the formant stage), the
   bypass null that proves that delay, and each oversampling factor. The formant
   frame changes size at 88.2 kHz and the shifter's grain scales with the rate,
   so a suite that only ever prepares 48 kHz cannot see arithmetic that is wrong
   at 96 — a bug of exactly that shape has shipped here before. */
void checkRate(double rate, int block) {
    const std::string hz = std::to_string(int(rate)) + " Hz";

    {
        voxatl::VoiceChain chain;
        voxatl::ChainParams p = baseParams();
        p.formantOn = false;
        p.oversample = 1;
        chain.prepare(rate, block);
        chain.setParams(p);
        Signal s = sine(rate, 1.5, 440.0, 0.25);
        run(chain, s, block);
        const auto t = chain.telemetry();
        const double err = std::fabs(double(t.f0) - 440.0) / 440.0;
        check(err < 0.02, hz + ": detects 440 Hz within 2% (f0 " + std::to_string(t.f0) + ")");
        check(t.conf > 0.5f, hz + ": confidence is high on a clean tone ("
                                  + std::to_string(t.conf) + ")");
        check(allFinite(s.l) && allFinite(s.r), hz + ": 440 Hz run stays finite");
    }

    {
        voxatl::ChainParams p = baseParams();
        p.bypass = true;
        p.formantOn = true;
        p.oversample = 2;
        p.limiter = false;
        voxatl::VoiceChain chain;
        chain.prepare(rate, block);
        chain.setParams(p);
        const int lat = int(std::lround(chain.latencySamples()));
        const int target = voxatl::VoiceChain::targetLatency(rate, p.latencyMode, true);
        const int dry = voxatl::VoiceChain::targetLatency(rate, p.latencyMode, false);
        check(lat == target, hz + ": reports the target latency (" + std::to_string(lat)
                                  + " samples, target " + std::to_string(target) + ")");
        check(target > dry, hz + ": the formant stage adds its frame to the latency ("
                                 + std::to_string(target - dry) + " samples)");

        const int n = std::max(8192, lat + 2048);
        std::vector<float> inL((size_t) n, 0.0f), inR((size_t) n, 0.0f);
        for (int i = 0; i < n; ++i) inL[(size_t) i] = inR[(size_t) i] = float(0.1 * std::sin(0.01 * i));
        std::vector<float> outL = inL, outR = inR;
        for (int i = 0; i < n; i += block)
            chain.process(outL.data() + i, outR.data() + i, std::min(block, n - i));
        double worst = 0.0;
        for (int i = lat + 8; i < n; ++i)
            worst = std::max(worst, double(std::fabs(outL[(size_t) i] - inL[(size_t) (i - lat)])));
        check(worst < 1e-4, hz + ": bypass equals the input delayed by the reported latency "
                                 "(max err " + std::to_string(worst) + ")");
    }

    for (int osN : {1, 2, 4}) {
        voxatl::VoiceChain chain;
        voxatl::ChainParams p = baseParams();
        p.oversample = osN;
        chain.prepare(rate, block);
        chain.setParams(p);
        Signal s = sine(rate, 0.5, 300.0, 0.5);
        run(chain, s, block);
        check(allFinite(s.l) && allFinite(s.r) && peakOf(s.l) > 0.001,
              hz + ": oversample " + std::to_string(osN) + "x is stable and audible (peak "
                  + std::to_string(peakOf(s.l)) + ")");
        check(int(std::lround(chain.latencySamples()))
                  == voxatl::VoiceChain::targetLatency(rate, p.latencyMode, p.formantOn),
              hz + ": oversample " + std::to_string(osN) + "x keeps the latency ("
                  + std::to_string(int(std::lround(chain.latencySamples()))) + " samples)");
    }
}

/* ---------------------------------------------------------------------------
   The stages after the detector used to be measured only at 48 kHz. An envelope
   time multiplied by the wrong rate, a crossover handed the wrong one or a frame
   size read from a constant all look right there, so each check is a function of
   the rate and main() asks it at every rate a host can open. */

void checkDeEsser(double rate, int block) {
    const std::string hz = std::to_string(int(rate)) + " Hz";
    voxatl::VoiceChain chain;
    voxatl::ChainParams p = baseParams();
    p.pitchOn = false;
    p.formantOn = false;
    p.mbOn = false;
    p.oversample = 1;
    p.deessOn = true;
    p.deessFreq = 6500.0f;
    p.deessThr = -40.0f;
    p.deessRange = 12.0f;
    chain.prepare(rate, block);
    chain.setParams(p);

    Signal s = sine(rate, 1.0, 7500.0, 0.5);
    run(chain, s, block);
    const auto t = chain.telemetry();
    check(t.deessGr > 1.0f, hz + ": de-esser reduces 7.5 kHz above threshold (gr "
                                + std::to_string(t.deessGr) + " dB)");
    check(t.biteHz > 6000.0f, hz + ": sibilance readout lands in the bite band ("
                                  + std::to_string(t.biteHz) + " Hz)");
}

void checkLimiter(double rate, int block) {
    const std::string hz = std::to_string(int(rate)) + " Hz";
    voxatl::VoiceChain chain;
    voxatl::ChainParams p = baseParams();
    p.pitchOn = false;
    p.formantOn = false;
    p.mbOn = false;
    p.oversample = 1;
    p.inGain = 12.0f;
    p.limiter = true;
    chain.prepare(rate, block);
    chain.setParams(p);

    Signal s = sine(rate, 0.5, 220.0, 0.9);
    run(chain, s, block);
    const double pk = peakOf(s.l, int(s.l.size()) / 2);
    // the ceiling is 0.891; the 0.0007 upward release drift lets a sample
    // through at up to ~1% above it before the hard clamp, as in the JS
    check(pk <= 0.9, hz + ": limiter holds its 0.891 ceiling within 1% at +12 dB input (peak "
                         + std::to_string(pk) + ")");
    check(chain.telemetry().limGr < -1.0f, hz + ": limiter reports gain reduction ("
                                               + std::to_string(chain.telemetry().limGr) + " dB)");
}

void checkMultiband(double rate, int block) {
    const std::string hz = std::to_string(int(rate)) + " Hz";
    voxatl::ChainParams p = baseParams();
    p.pitchOn = false;
    p.formantOn = false;
    p.deessOn = false;
    p.oversample = 1;
    p.bands[0].thr = -40.0f;
    p.bands[0].ratio = 4.0f;
    p.bands[5].thr = -40.0f;
    p.bands[5].ratio = 4.0f;

    voxatl::VoiceChain chain;
    chain.prepare(rate, block);
    chain.setParams(p);
    Signal low = sine(rate, 1.0, 60.0, 0.4);
    run(chain, low, block);
    auto t = chain.telemetry();
    check(t.gr[0] > 1.0f, hz + ": band 1 (below 80 Hz) compresses a loud 60 Hz tone (gr "
                              + std::to_string(t.gr[0]) + " dB)");
    check(t.gr[5] < 0.5f, hz + ": the top band is not driven by a 60 Hz tone (gr "
                              + std::to_string(t.gr[5]) + " dB)");

    voxatl::VoiceChain hiChain;
    hiChain.prepare(rate, block);
    hiChain.setParams(p);
    Signal high = sine(rate, 1.0, 11000.0, 0.4);
    run(hiChain, high, block);
    t = hiChain.telemetry();
    check(t.gr[5] > 1.0f, hz + ": band 6 (above 9 kHz) compresses an 11 kHz tone (gr "
                              + std::to_string(t.gr[5]) + " dB)");
    check(t.gr[0] < 0.5f, hz + ": band 1 is not driven by an 11 kHz tone (gr "
                              + std::to_string(t.gr[0]) + " dB)");
}

/* A host writes a parameter once per block, so a swept control reaches the
   chain as a staircase. A 1 kHz tone whose trim or threshold is swept must come
   out as that tone and the sweep's own sidebands, and nothing at the rate the
   steps arrive at: a chain that applies each step as a step puts an image of
   the staircase one block rate either side of the tone, and that block rate is
   sr/512, not always 93.75 Hz. */
void checkZipper(double rate, int block) {
    const std::string hz = std::to_string(int(rate)) + " Hz";
    const double tone = 1000.0;
    const double sweepHz = 7.0;
    const int analysisAt = int(rate * 1.5);
    const double seconds = 2.5;
    const double blockHz = rate / double(block);

    voxatl::ChainParams still = baseParams();
    still.pitchOn = false;
    still.formantOn = false;
    still.deessOn = false;
    still.mbOn = false;     // the trim on its own, so nothing else moves
    still.limiter = false;
    still.oversample = 2;
    still.mix = 100.0f;

    voxatl::VoiceChain quiet;
    quiet.prepare(rate, block);
    quiet.setParams(still);
    const auto held = renderWith(quiet, rate, block, seconds, still, {}, tone, 0.25);

    voxatl::VoiceChain gainSwept;
    gainSwept.prepare(rate, block);
    gainSwept.setParams(still);
    const auto swept = renderWith(gainSwept, rate, block, seconds, still,
        [sweepHz](voxatl::ChainParams& q, double t) {
            q.inGain = float(6.0 * std::sin(2.0 * voxatl::kPi * sweepHz * t));
        }, tone, 0.25);

    // the same tone, with a threshold swept across it: the tone sits inside
    // band 3's slice (320 Hz - 1.2 kHz), so the compressor's gain moves
    voxatl::ChainParams comp = still;
    comp.mbOn = true;
    comp.bands[2].ratio = 6.0f;
    comp.bands[2].atk = 2.0f;
    comp.bands[2].rel = 40.0f;
    voxatl::VoiceChain thresholdSwept;
    thresholdSwept.prepare(rate, block);
    thresholdSwept.setParams(comp);
    const auto thrSwept = renderWith(thresholdSwept, rate, block, seconds, comp,
        [sweepHz](voxatl::ChainParams& q, double t) {
            q.bands[2].thr = float(-30.0 + 20.0 * std::sin(2.0 * voxatl::kPi * sweepHz * t));
        }, tone, 0.25);

    const auto heldImage = sidebandImageDb(held.l, analysisAt, rate, tone, blockHz);
    const auto gainImage = sidebandImageDb(swept.l, analysisAt, rate, tone, blockHz);
    const auto thrImage = sidebandImageDb(thrSwept.l, analysisAt, rate, tone, blockHz);

    std::printf("      zipper at %s: block-rate image held %.1f dB, gain swept %.1f dB, "
                "threshold swept %.1f dB below the tone\n",
                hz.c_str(), heldImage, gainImage, thrImage);

    check(allFinite(swept.l) && allFinite(thrSwept.l),
          hz + ": the swept runs stay finite");
    check(heldImage < -90.0,
          hz + ": a held control leaves nothing at the block rate ("
              + std::to_string(heldImage) + " dB)");

    // The bound is measured against this same band with the smoothing off: the
    // staircase of these two sweeps puts its image at -25.9 dB (trim) and
    // -23.6 dB (threshold) when every constant is applied as a step, and at
    // -39.8 and -37.5 with the 8 ms one-pole. -32 dB is 6 dB under the
    // unsmoothed figures and 5-8 dB over the smoothed ones, and 4 ms of
    // smoothing still clears it (-34.2 and -33.2), so this asks for the
    // mechanism rather than for one particular time constant.
    check(gainImage < -32.0,
          hz + ": sweeping the trim holds its block-rate image 32 dB under the tone ("
              + std::to_string(gainImage) + " dB)");
    check(thrImage < -32.0,
          hz + ": sweeping the threshold holds its block-rate image 32 dB under the tone ("
              + std::to_string(thrImage) + " dB)");
}

/* The alias test's drive: a tone in the top band with a 0.1 ms attack, so the
   envelope follows the tone's own rectification and the gain modulation at twice
   the tone is what runs past Nyquist at 1x. Named so the control below is
   literally the same drive with the split switched out. */
voxatl::ChainParams aliasDrive(int factor) {
    voxatl::ChainParams p = baseParams();
    p.pitchOn = false;
    p.formantOn = false;
    p.deessOn = false;
    p.limiter = false;
    p.oversample = factor;
    p.inGain = 0.0f;
    p.outGain = 0.0f;
    p.mix = 100.0f;
    for (auto& b : p.bands) {
        b.on = true;
        b.makeup = 0.0f;
        b.thr = 0.0f;        // quiet bands: no compression, no distortion
        b.ratio = 8.0f;
        b.atk = 0.1f;
        b.rel = 20.0f;
    }
    // the tone falls in band 6 (>9 kHz), so only that band works on it, and
    // a 0.1 ms attack lets its envelope follow the tone's own rectification —
    // gain modulation at twice the tone, whose products are the energy that
    // runs past Nyquist at 1x and folds back
    p.bands[5].thr = -30.0f;
    return p;
}

/* 10 kHz at high drive, so the compressor's own harmonics run past Nyquist and
   fold back. The tone keeps the same place relative to Nyquist at every rate
   (10 kHz at 48 kHz); a fixed 10 kHz tone would have no harmonics left to fold
   at 192 kHz, and its three factors would be three measurements of nothing.
   Nothing of ours is up there to help but the halfband pair around the
   multiband, so the alias floor of each factor is the measurement: the tone's
   harmonics are excluded and everything else is aliasing. The one band that
   figure does not cover — under kSplatterFloorHz, where the driven band's
   own envelope products land at the low rates — is read on the same render
   and bounded separately: with 1x at the host rate the envelope runs at
   44.1 to 96 kHz, and that is where the residue is largest (about 78 dB
   under the tone). */
void checkAliasFloor(double rate, int block) {
    const std::string hz = std::to_string(int(rate)) + " Hz";
    const double tone = rate * (10000.0 / 48000.0);
    const int analysisAt = int(rate * 1.5);
    const double lowest = kSplatterFloorHz;
    const int factors[3] = {1, 2, 4};
    Splatter floors[3];
    double residue[3];
    for (int i = 0; i < 3; ++i) {
        const voxatl::ChainParams p = aliasDrive(factors[i]);
        voxatl::VoiceChain chain;
        chain.prepare(rate, block);
        chain.setParams(p);
        const auto y = renderWith(chain, rate, block, 2.5, p, {}, tone, 0.25);
        // above 1 kHz: the carrier's own low-frequency pumping is not what this
        // measures, and alias images fold down from above Nyquist
        floors[(size_t) i] = measureSplatter(y.l, analysisAt, rate, tone, 60.0, lowest);
        residue[(size_t) i] = lowResidueDb(y.l, analysisAt, rate, tone);
        std::printf("      %dx at %s: tone %.0f Hz at %.1f dBFS, peak %.2f, alias floor %.1f dB "
                    "below it, residue %.1f dB under 5 kHz, loudest at %.0f Hz\n",
                    factors[i], hz.c_str(), tone, floors[(size_t) i].carrierDb,
                    peakOf(y.l, analysisAt), floors[(size_t) i].otherDb,
                    residue[(size_t) i], floors[(size_t) i].loudestHz);
        // VoiceChain clamps its output at full scale (VoiceChain.cpp:340), and a
        // clipped tone has its own folded harmonics: a run that hit that clamp
        // would be measuring the clamp, not the oversampling
        check(peakOf(y.l, analysisAt) < 0.99,
              hz + ": " + std::to_string(factors[i]) + "x stays below the output clamp");
    }

    // The control: the same drive with the multiband out of the path. Nothing in
    // the chain can produce energy above Nyquist then, and nothing under 5 kHz
    // either, so a reading that found some would be measuring the window rather
    // than the compressor.
    {
        voxatl::ChainParams p = aliasDrive(1);
        p.mbOn = false;
        voxatl::VoiceChain chain;
        chain.prepare(rate, block);
        chain.setParams(p);
        const auto y = renderWith(chain, rate, block, 2.5, p, {}, tone, 0.25);
        const auto control = measureSplatter(y.l, analysisAt, rate, tone, 60.0, lowest);
        const double controlResidue = lowResidueDb(y.l, analysisAt, rate, tone);
        std::printf("      no split at %s: %.1f dB below the tone, %.1f dB under 5 kHz, "
                    "tone at %.1f dBFS\n",
                    hz.c_str(), control.otherDb, controlResidue, control.carrierDb);
        for (const auto& peak : loudestBins(y.l, analysisAt, rate, tone, 60.0, lowest, 4))
            std::printf("        loudest at %.0f Hz: %.1f dBFS\n", peak.second,
                        20.0 * std::log10(std::max(peak.first, 1e-30)));
        check(control.otherDb < -95.0,
              hz + ": with nothing driven the chain adds no splatter of its own ("
                  + std::to_string(control.otherDb) + " dB)");
        check(controlResidue < -110.0,
              hz + ": with the split out of the path nothing sits under the alias floor ("
                  + std::to_string(controlResidue) + " dB)");
    }

    // the drive has to be producing aliases before comparing them, or the three
    // numbers below would be three measurements of nothing
    check(floors[0].otherDb > -110.0,
          hz + ": 1x driven this hard produces aliases to compare ("
              + std::to_string(floors[0].otherDb) + " dB below the tone)");
    check(floors[1].otherDb < floors[0].otherDb,
          hz + ": 2x lowers the alias floor below 1x (" + std::to_string(floors[1].otherDb)
              + " vs " + std::to_string(floors[0].otherDb) + " dB)");
    check(floors[2].otherDb < floors[1].otherDb,
          hz + ": and 4x lowers it below 2x (" + std::to_string(floors[2].otherDb)
              + " vs " + std::to_string(floors[1].otherDb) + " dB)");
    check(floors[2].otherDb < floors[0].otherDb - 12.0,
          hz + ": 4x is at least 12 dB cleaner than 1x ("
              + std::to_string(floors[0].otherDb - floors[2].otherDb) + " dB)");

    // The band the alias floor steps over: where the driven band's envelope
    // products land. Freezing that gain (band 6's threshold at 0 dB, so the
    // split is linear again) moves the band from -80.4 to -123.4 dB at
    // 44.1 kHz and from -80.9 to -120.8 at 48 (-78.0 to -127.6 at 96), so
    // what the drive puts there is the envelope's, not the crossover's. At
    // 176.4 and 192 kHz the two agree to a tenth of a dB (-127.1, -127.6):
    // the products sit at 7.35 and 8 kHz, above the floor, and the band is
    // only float noise. It is bounded anyway so a split that starts leaking
    // cannot pass as a clean alias floor; the worst factor is the figure,
    // each is printed above, and the control is the floor it is read
    // against. Measured: -78.0 dB at 96 kHz / 1x (-80.4 at 44.1, -80.9 at
    // 48, -78.9 at 88.2), -127.1 and -127.6 at 176.4 and 192 kHz / 1x, and
    // -97 to -137 at the higher factors. -70 dB sits 8 dB above the worst,
    // so a regression has to be real to fail this and a few dB of float
    // noise does not.
    const double worstResidue = std::max({residue[0], residue[1], residue[2]});
    check(worstResidue < -70.0,
          hz + ": the band under the alias floor stays 70 dB under the tone ("
              + std::to_string(worstResidue) + " dB)");
}

/* The formant stage re-reads the spectral envelope at f / 2^(semis/12), so a
   source with a shaped envelope comes out with that shape moved: +12 semitones
   doubles every formant, -12 halves it. The frame is 1024 points below 88.2 kHz
   and 2048 above, so this is one of the things a 48 kHz-only suite cannot see. */
void checkFormantSpectrum(double rate, int block) {
    const std::string hz = std::to_string(int(rate)) + " Hz";
    voxatl::ChainParams p = baseParams();
    p.pitchOn = false;      // the shifter would move the harmonics as well
    p.formantOn = true;
    p.deessOn = false;
    p.mbOn = false;
    p.limiter = false;
    p.oversample = 1;
    p.mix = 100.0f;

    const double seconds = 2.5;
    const int analysisAt = int(rate * 1.5);
    const float semis[3] = {0.0f, 12.0f, -12.0f}; // neutral, up, down
    double centroid[3] = {0.0, 0.0, 0.0};
    bool finite = true;
    for (int i = 0; i < 3; ++i) {
        voxatl::ChainParams q = p;
        q.formantSemis = semis[i];
        voxatl::VoiceChain chain;
        chain.prepare(rate, block);
        chain.setParams(q);
        Signal s = formantVoice(rate, seconds);
        run(chain, s, block);
        centroid[i] = spectralCentroid(s.l, analysisAt, rate, 300.0, 6000.0);
        finite = finite && allFinite(s.l) && peakOf(s.l, analysisAt) > 1e-3;
    }

    std::printf("      formant at %s: centroid neutral %.0f Hz, +12 st %.0f Hz, "
                "-12 st %.0f Hz\n",
                hz.c_str(), centroid[0], centroid[1], centroid[2]);
    check(finite, hz + ": the formant sweeps stay finite and audible");
    check(centroid[1] > centroid[0] * 1.15,
          hz + ": +12 semitones moves the formant envelope up ("
              + std::to_string(centroid[0]) + " -> " + std::to_string(centroid[1]) + " Hz)");
    check(centroid[2] < centroid[0] * 0.85,
          hz + ": -12 semitones moves it down ("
              + std::to_string(centroid[0]) + " -> " + std::to_string(centroid[2]) + " Hz)");
    check(centroid[1] > centroid[2] * 2.0,
          hz + ": the two shifts sit more than an octave apart ("
              + std::to_string(centroid[1] / std::max(1.0, centroid[2])) + "x)");
}

/* The stage's other job, and the one the run above cannot ask: the shifter moves
   the harmonics, so it also drags the envelope with them, and KEEP has to put
   the envelope back where the voice put it. The comb is 127.2 Hz, 49 cents below
   C3, so the nearest note is C3 and the tuner moves the voice by that 49 cents;
   the shifter would carry the 1.5 kHz resonance up by the same 1.029x if nothing
   cancelled it. So the envelope's displacement is measured twice, on the same
   pitched render with KEEP on and with it off, against the source's envelope; the
   output's own f0 is detected from the render, so "the pitch moved" is a
   measurement and not an assumption. The resonance is 600 Hz half-wide here
   rather than the vowel's 900: a 3 % move of a broader hump is hard to read on a
   comb that only samples it every 127 Hz. */
void checkFormantPreservation(double rate, int block) {
    const std::string hz = std::to_string(int(rate)) + " Hz";
    const double source = 127.2;
    const double target = 130.81; // C3, the nearest note to 127.2 Hz

    voxatl::ChainParams p = baseParams();
    p.pitchOn = true;
    p.key = 0; // C
    p.scale = voxatl::Scale::major;
    p.strength = 1.0f;
    p.retuneMs = 12.0f;
    p.deessOn = false;
    p.mbOn = false;
    p.limiter = false;
    p.oversample = 1;
    p.mix = 100.0f;

    const double seconds = 2.5;
    const int analysisAt = int(rate * 1.5);
    const double inF0 = rate / std::round(rate / source); // the period formantVoice tiles
    const Signal in = formantVoice(rate, seconds, source, 600.0);
    double scale[2] = {0.0, 0.0}; // 0 = KEEP on, 1 = off
    double outF0[2] = {0.0, 0.0};
    bool finite = true;
    for (int i = 0; i < 2; ++i) {
        voxatl::ChainParams q = p;
        q.formantOn = i == 0;
        voxatl::VoiceChain chain;
        chain.prepare(rate, block);
        chain.setParams(q);
        Signal s = formantVoice(rate, seconds, source, 600.0);
        run(chain, s, block);
        voxatl::PitchDetector probe(rate);
        voxatl::PitchResult res {};
        for (int n = analysisAt; n < int(s.l.size()); ++n) {
            probe.push(s.l[(size_t) n]);
            if ((n - analysisAt) % 128 == 0) res = probe.analyse();
        }
        outF0[i] = double(res.f0);
        scale[i] = envelopeScale(in.l, analysisAt, rate, inF0, s.l, analysisAt, outF0[i]);
        finite = finite && allFinite(s.l) && peakOf(s.l, analysisAt) > 1e-3;
    }

    const double movedCents = 1200.0 * std::log2(std::max(1.0, outF0[0]) / inF0);
    std::printf("      formant preservation at %s: %.0f Hz in, %.0f Hz out (%.0f cents), "
                "envelope scale keep %.3f, off %.3f\n",
                hz.c_str(), inF0, outF0[0], movedCents, scale[0], scale[1]);
    check(finite, hz + ": the pitched formant runs stay finite and audible");
    check(movedCents > 40.0,
          hz + ": the shifter really moves the note (" + std::to_string(int(movedCents))
              + " cents, " + std::to_string(int(inF0)) + " -> " + std::to_string(int(outF0[0]))
              + " Hz)");
    check(std::fabs(outF0[0] - target) / target < 0.02,
          hz + ": and lands on the nearest note C3 (" + std::to_string(outF0[0]) + " Hz)");
    check(std::fabs(scale[0] - 1.0) < 0.03,
          hz + ": KEEP leaves the formants where the voice put them (envelope scale "
              + std::to_string(scale[0]) + ")");
    check(scale[1] > 1.015 && scale[1] > scale[0] + 0.01,
          hz + ": without KEEP the shifter carries them with the pitch ("
              + std::to_string(scale[0]) + " -> " + std::to_string(scale[1])
              + ", the pitch moves by " + std::to_string(outF0[0] / inF0) + "x)");
}

int main() {
    // This test links no JUCE, so there is no GUI layer to start and no window
    // server to reach: a desk and a build machine run it identically. It says so in
    // the same `gui:` shape the other tests use (TestGuiLayer.h), so a packaging log
    // reads alike whichever test it came from, and the build can assert it.
    std::printf("gui:   no GUI layer, and none to start: this test links no JUCE\n");
    const double sr = 48000.0;
    const int block = 512;

    // ---- the parameter table -------------------------------------------------
    const auto specs = voxatl::parameterSpecs();
    check(specs.size() >= 70, "parameter table has every band/float face (" + std::to_string(specs.size()) + ")");
    std::set<std::string> ids;
    bool dupes = false;
    for (const auto& s : specs)
        if (!ids.insert(s.id).second) {
            dupes = true;
            std::printf("      duplicate id: %s\n", s.id.c_str());
        }
    check(!dupes, "parameter ids are unique");
    bool ranged = true;
    for (const auto& s : specs)
        if (!(s.def >= s.min && s.def <= s.max)) {
            ranged = false;
            std::printf("      default out of range: %s\n", s.id.c_str());
        }
    check(ranged, "every default sits inside its range");
    bool choicesOk = true;
    for (const auto& s : specs)
        if (s.kind == voxatl::ParamKind::choice && s.choices.empty()) choicesOk = false;
    check(choicesOk, "choice parameters carry their labels");
    check(ids.count("bands.5.thr") == 1 && ids.count("xf.4") == 1
              && ids.count("xf.5") == 0 && ids.count("floats.0.freq") == 0,
          "six bands on five crossovers, and no floats left in the contract");
    check(ids.count("key") == 1 && ids.count("scale") == 1 && ids.count("strength") == 1,
          "pitch parameters keep the panel's names");

    // ---- the detector, latency, formant and oversampling at every rate --------
    // A session is not always opened at 48 kHz. Pitch, the delay the host is told
    // about, the formant stage's frame and the oversampling path are all derived
    // from the rate, and the detector has already shipped a 96 kHz-only bug that
    // a one-rate suite could not see; each of the five rates gets the full set.
    for (double rate : {44100.0, 48000.0, 88200.0, 96000.0, 192000.0})
        checkRate(rate, block);

    // ---- nearest note, with the key only breaking an exact tie --------------
    {
        voxatl::Tuner tuner;
        const auto major = voxatl::scaleMask(0, voxatl::Scale::major);
        const auto dSharpMajor = voxatl::scaleMask(3, voxatl::Scale::major);
        const auto at = [](double cents) { return 440.0 * std::pow(2.0, cents / 1200.0); };
        const auto targetFor = [&](double cents, const std::array<int, 12>& mask) {
            tuner.snap(at(cents), mask, 1.0, 12.0, 0.0106);
            return int(std::lround(tuner.target));
        };
        check(targetFor(0.0, major) == 69, "nearest note: A4 stays A4");
        check(targetFor(40.0, major) == 69, "a sharp A4 follows A4, not the key");
        check(targetFor(-40.0, major) == 69, "a flat A4 follows A4, not the key");
        check(targetFor(60.0, major) == 70, "A#4 outside C major is still followed");
        check(targetFor(50.0, major) == 69, "an exact A4/A#4 tie goes to the key's A4");
        check(targetFor(50.0, dSharpMajor) == 70, "the same tie goes to A#4 in D# major");
        check(targetFor(49.9, major) == 69, "just below the midpoint is A4");
        check(targetFor(50.1, major) == 70, "just above the midpoint is A#4");

        // C#4 is a whole semitone outside C major; the old scale walk pulled it
        // to C4 or D4, while the nearest-note tuner leaves it where it was sung.
        tuner.reset();
        const double cSharp4 = 261.6255653 * std::pow(2.0, 1.0 / 12.0);
        tuner.snap(cSharp4, major, 1.0, 12.0, 0.0106);
        check(int(std::lround(tuner.target)) == 61,
              "C#4 in C major stays C#4, not C4 or D4");
    }

    // ---- auto-tune follows the nearest note, not the key ----------------------
    {
        voxatl::VoiceChain chain;
        voxatl::ChainParams p = baseParams();
        p.formantOn = false;
        p.oversample = 1;
        p.key = 0; // C
        p.scale = voxatl::Scale::major;
        p.strength = 1.0f;
        p.retuneMs = 12.0f;
        chain.prepare(sr, block);
        chain.setParams(p);

        Signal s = sine(sr, 3.0, 455.0, 0.25); // 58.7 cents sharp of A4, nearest A#4
        run(chain, s, block);

        // measure the tail with a second detector, away from the attack
        voxatl::PitchDetector probe(sr);
        voxatl::PitchResult res {};
        for (int i = int(s.l.size()) / 2; i < int(s.l.size()); ++i) {
            probe.push(s.l[(size_t) i]);
            res = probe.analyse();
        }
        const double aSharp4 = 440.0 * std::pow(2.0, 1.0 / 12.0);
        const double f0 = double(res.f0 > 0 ? res.f0 : 455.0f);
        const double dOut = std::fabs(1200.0 * std::log2(f0 / aSharp4));
        check(dOut < 10.0, "455 Hz is pulled to A#4, its nearest note ("
                               + std::to_string(dOut) + " cents off)");
        check(std::fabs(f0 - 440.0) / 440.0 > 0.02,
              "455 Hz is not pulled down to A4 by the key (" + std::to_string(f0) + " Hz)");
        check(allFinite(s.l), "tuned run stays finite");
    }

    // ---- a swept tone crosses the A4/A#4 boundary ----------------------------
    // A held note cannot tell "nearest note" from "hold until the next note is
    // clearly closer": both end on A#4. Sweep through the boundary instead. The
    // far side is A#4, and D# major makes A#4 the in-key side of the exact tie,
    // so a held note would still be caught at 50 cents; the 40-cent check also
    // catches a return to scale-walking, because A4 is outside D# major. The
    // output then has to follow the new target rather than staying on the old
    // note.
    {
        const int sweepBlock = 1024;
        const double sweepSeconds = 3.2;
        const double midpoint = 1.0;       // 0 -> 50 cents, then hold the boundary
        const double holdUntil = 1.3;     // long enough for the detector to see 50 cents
        const double newNoteAt = 2.3;     // 50 -> 100 cents, then hold A#4
        // the detector looks back over its window, so let the midpoint plateau
        // fill that window before asking which note it has committed to
        const double commitAfter = midpoint + 0.15;
        const int n = int(sr * sweepSeconds);
        Signal s;
        s.l.resize((size_t) n);
        s.r.resize((size_t) n);
        double phase = 0.0;
        for (int i = 0; i < n; ++i) {
            const double t = double(i) / sr;
            double cents = 100.0;
            if (t < midpoint) cents = 50.0 * t / midpoint;
            else if (t < holdUntil) cents = 50.0;
            else if (t < newNoteAt) cents = 50.0 + 50.0 * (t - holdUntil) / (newNoteAt - holdUntil);
            const double f = 440.0 * std::pow(2.0, cents / 1200.0);
            phase += 2.0 * voxatl::kPi * f / sr;
            const float v = float(0.25 * std::sin(phase));
            s.l[(size_t) i] = v;
            s.r[(size_t) i] = v;
        }

        voxatl::ChainParams p = baseParams();
        p.limiter = false;
        p.pitchOn = true;
        p.formantOn = false;
        p.deessOn = false;
        p.mbOn = false;
        p.oversample = 1;
        p.key = 3; // D# major: A#4 is the in-key side of the tie
        p.scale = voxatl::Scale::major;
        p.strength = 1.0f;
        p.retuneMs = 12.0f;
        voxatl::VoiceChain chain;
        chain.prepare(sr, sweepBlock);
        chain.setParams(p);

        int targetBeforeCrossing = -1;
        int targetAtCrossing = -1;
        for (int start = 0; start < n; start += sweepBlock) {
            const int count = std::min(sweepBlock, n - start);
            chain.process(s.l.data() + start, s.r.data() + start, count);
            const double end = double(start + count) / sr;
            if (targetBeforeCrossing < 0 && end >= 0.8 && end < midpoint)
                targetBeforeCrossing = int(std::lround(chain.telemetry().note));
            if (targetAtCrossing < 0 && end >= commitAfter)
                targetAtCrossing = int(std::lround(chain.telemetry().note));
        }
        check(targetBeforeCrossing == 69,
              "the sweep starts on A4 before the boundary ("
                  + std::to_string(targetBeforeCrossing) + ")");
        check(targetAtCrossing == 70,
              "a tone sweeping across A4/A#4 names A#4 once the detector window clears the midpoint ("
                  + std::to_string(targetAtCrossing) + ")");

        // Not just the eventual tail: ask shortly after the crossing, so a
        // glide that keeps the old note for a while before arriving also fails.
        voxatl::PitchDetector probe(sr);
        for (int i = int(1.45 * sr); i < int(1.8 * sr); ++i) probe.push(s.l[(size_t) i]);
        const voxatl::PitchResult res = probe.analyse();
        const double aSharp4 = 440.0 * std::pow(2.0, 1.0 / 12.0);
        const double outCents = res.f0 > 0.0f
            ? std::fabs(1200.0 * std::log2(double(res.f0) / aSharp4)) : 999.0;
        check(outCents < 20.0,
              "the swept tone's output reaches A#4 shortly after the midpoint ("
                  + std::to_string(outCents) + " cents off)");
        check(allFinite(s.l), "the swept tuning run stays finite");
    }


    // ---- the rates and block sizes a host hands over -------------------------
    // The stage checks above ask every rate but keep the block at 512 frames.
    // This one varies the block at each rate: a host hands over what its
    // interface and its buffer setting say: 44.1 through 192 kHz, and blocks
    // from a single frame to a thousand. The grain, the hop, the crossovers and every envelope time are
    // derived from the rate, so arithmetic that is wrong there is invisible at
    // 48 kHz — and a one-frame block is the case where anything that assumes
    // "at least a grain" of input shows up.
    {
        const int strides[] = {1, 2, 3, 7, 16, 64, 128, 256, 512, 1024};
        for (double rate : kHostRates) {
            voxatl::ChainParams p = baseParams();
            double worstF0 = 0.0, quietest = 1.0;
            int rough = 0, silent = 0, staleLatency = 0, firstBad = 0;
            const int latencyAtRate = voxatl::VoiceChain::targetLatency(rate, p.latencyMode, p.formantOn);
            for (int block : strides) {
                voxatl::VoiceChain chain;
                chain.prepare(rate, block);
                chain.setParams(p);
                if (int(std::lround(chain.latencySamples())) != latencyAtRate) {
                    ++staleLatency;
                    if (firstBad == 0) firstBad = block;
                }
                Signal s = sine(rate, 0.4, 440.0, 0.25);
                run(chain, s, block);
                const double f0 = double(chain.telemetry().f0);
                const double err = f0 > 0.0 ? std::fabs(f0 - 440.0) / 440.0 : 1.0;
                const double peak = peakOf(s.l);
                if (!allFinite(s.l) || !allFinite(s.r) || !(err < 0.05)) {
                    ++rough;
                    if (firstBad == 0) firstBad = block;
                }
                if (peak < 1e-3) {
                    ++silent;
                    if (firstBad == 0) firstBad = block;
                }
                worstF0 = std::max(worstF0, err);
                quietest = std::min(quietest, peak);
            }
            check(rough == 0 && silent == 0 && staleLatency == 0,
                  std::to_string(int(rate)) + " Hz in blocks 1..1024: finite, audible, on pitch and "
                      "reporting its own latency (worst f0 error "
                      + std::to_string(worstF0 * 100.0) + "%, quietest peak "
                      + std::to_string(quietest) + ", first bad block size "
                      + std::to_string(firstBad) + ", " + std::to_string(staleLatency)
                      + " stale latency, latency " + std::to_string(latencyAtRate) + ")");
        }
    }

    // ---- a host changes the rate, and prepares twice -----------------------
    {
        // An interface change or a project opened at another rate: the same chain
        // is prepared again while its buffers, filters and detector hold the old
        // rate's state, and the latency it reports has to move with it.
        voxatl::ChainParams p = baseParams();
        voxatl::VoiceChain chain;
        chain.prepare(44100.0, 128);
        chain.setParams(p);
        Signal before = sine(44100.0, 0.3, 440.0, 0.25);
        run(chain, before, 128);

        chain.prepare(96000.0, 256);
        chain.setParams(p);
        Signal after = sine(96000.0, 0.4, 440.0, 0.25);
        run(chain, after, 256);
        check(allFinite(after.l) && peakOf(after.l) > 1e-3,
              "44.1 -> 96 kHz mid-session keeps producing audio (peak "
                  + std::to_string(peakOf(after.l)) + ")");
        const int expected = voxatl::VoiceChain::targetLatency(96000.0, p.latencyMode, p.formantOn);
        check(int(std::lround(chain.latencySamples())) == expected,
              "and the latency it reports is the 96 kHz one ("
                  + std::to_string(int(std::lround(chain.latencySamples()))) + " vs "
                  + std::to_string(expected) + ")");
        const double f0 = double(chain.telemetry().f0);
        check(f0 > 0.0 && std::fabs(f0 - 440.0) / 440.0 < 0.05,
              "with the detector retuned to the new rate (f0 " + std::to_string(f0) + ")");
    }
    {
        // A host that prepares twice — the same call made again — and one that
        // prepares again at a smaller block size when the user shrinks the buffer.
        voxatl::ChainParams p = baseParams();
        voxatl::VoiceChain chain;
        chain.prepare(48000.0, 1024);
        chain.setParams(p);
        chain.prepare(48000.0, 1024);
        chain.setParams(p);
        Signal s = sine(48000.0, 0.4, 440.0, 0.25);
        run(chain, s, 1024);
        check(allFinite(s.l) && peakOf(s.l) > 1e-3,
              "a repeated prepare at the same block size leaves the chain working (peak "
                  + std::to_string(peakOf(s.l)) + ")");

        chain.prepare(48000.0, 64);
        chain.setParams(p);
        Signal t = sine(48000.0, 0.4, 440.0, 0.25);
        run(chain, t, 64);
        check(allFinite(t.l) && peakOf(t.l) > 1e-3,
              "and a prepare at a different block size mid-session does too (peak "
                  + std::to_string(peakOf(t.l)) + ")");
        check(int(std::lround(chain.latencySamples()))
                  == voxatl::VoiceChain::targetLatency(48000.0, p.latencyMode, p.formantOn),
              "reporting 48 kHz latency again after both ("
                  + std::to_string(int(std::lround(chain.latencySamples()))) + " samples)");
    }

    // ---- de-esser, limiter and multiband at every host rate -----------------
    for (double rate : kHostRates) {
        checkDeEsser(rate, block);
        checkLimiter(rate, block);
        checkMultiband(rate, block);
    }

    // ---- silence and denormals ----------------------------------------------
    {
        voxatl::VoiceChain chain;
        chain.prepare(sr, block);
        chain.setParams(baseParams());
        Signal s;
        s.l.assign((size_t) 4096, 0.0f);
        s.r.assign((size_t) 4096, 0.0f);
        run(chain, s, block);
        check(allFinite(s.l) && peakOf(s.l) == 0.0, "silence in, silence out");
    }

    // ---- stereo moves through untouched channels ----------------------------
    {
        voxatl::VoiceChain chain;
        chain.prepare(sr, block);
        voxatl::ChainParams p = baseParams();
        p.bypass = true;
        chain.setParams(p);
        Signal s = sine(sr, 0.5, 500.0, 0.2);
        for (auto& v : s.r) v = 0.0f;
        run(chain, s, block);
        check(allFinite(s.r) && peakOf(s.r) < 1e-6, "a silent right channel stays silent");
    }

    // ---- how cleanly a control moves, at every host rate ---------------------
    for (double rate : kHostRates) checkZipper(rate, block);

    // ---- aliasing and the formant stage's spectral envelope, every rate ------
    for (double rate : kHostRates) {
        checkAliasFloor(rate, block);
        checkFormantSpectrum(rate, block);
        checkFormantPreservation(rate, block);
    }


    std::printf("\n%d checks, %d failures\n", checks, failures);
    return failures == 0 ? 0 : 1;
}
