/* Headless checks for the ported chain. No JUCE, no audio device: the chain is
   driven block by block with generated signals and its own telemetry is read
   back. Exit status is non-zero if any check fails, so it can gate a build.

   Most of these check how much happens; the last two check how cleanly. A swept
   control is rendered and its splatter measured, and a driven 10 kHz tone is
   rendered at each oversampling factor so the alias floor is a measurement
   rather than an assumption. Both are spectra, so this file carries its own FFT
   (it links no JUCE). */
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

/* Everything the tone should not have produced.

   A chain handed a sine puts out the sine and, if it is driven, its harmonics.
   Everything else in the spectrum is splatter: zipper noise from a control that
   moved in steps, or aliases folded back from above Nyquist. It is reported in
   dB below the tone, so "clean" reads as a large negative number.

   `skirtHz` sets how far around the tone is still treated as the tone: a swept
   control's own sidebands sit within a few multiples of the sweep rate, and are
   the modulation the sweep is for, not noise. Zipper noise from a control
   updated once per block lands at the block rate instead (48000/512 = 93.75 Hz
   here), outside the skirt and inside the measurement. */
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

    // ---- pitch detection -----------------------------------------------------
    {
        voxatl::VoiceChain chain;
        voxatl::ChainParams p = baseParams();
        p.formantOn = false;
        p.oversample = 1;
        chain.prepare(sr, block);
        chain.setParams(p);
        Signal s = sine(sr, 1.5, 440.0, 0.25);
        run(chain, s, block);
        const auto t = chain.telemetry();
        const double err = std::fabs(t.f0 - 440.0) / 440.0;
        check(err < 0.02, "detects 440 Hz within 2% (f0 " + std::to_string(t.f0) + ")");
        check(t.conf > 0.5f, "confidence is high on a clean tone");
        check(allFinite(s.l) && allFinite(s.r), "440 Hz run stays finite");
    }

    // ---- auto-tune pulls a sharp note onto the scale -------------------------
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

        Signal s = sine(sr, 3.0, 455.0, 0.25); // ~0.58 semitones sharp of A4
        run(chain, s, block);

        // measure the tail with a second detector, away from the attack
        voxatl::PitchDetector probe(sr);
        voxatl::PitchResult res {};
        for (int i = int(s.l.size()) / 2; i < int(s.l.size()); ++i) {
            probe.push(s.l[(size_t) i]);
            res = probe.analyse();
        }
        const double dIn = std::fabs(1200.0 * std::log2(455.0 / 440.0));
        const double dOut = std::fabs(1200.0 * std::log2(double(res.f0 > 0 ? res.f0 : 455.0f) / 440.0));
        check(dOut < dIn * 0.5, "455 Hz is pulled towards A4 (" + std::to_string(dIn) + " -> "
                                   + std::to_string(dOut) + " cents)");
        check(allFinite(s.l), "tuned run stays finite");
    }

    // ---- dry path alignment: bypass returns the input, delayed ---------------
    {
        voxatl::VoiceChain chain;
        voxatl::ChainParams p = baseParams();
        p.bypass = true;
        p.formantOn = true;
        p.oversample = 2;
        p.limiter = false;
        chain.prepare(sr, block);
        chain.setParams(p);
        const int lat = int(chain.latencySamples());
        check(lat > 0, "chain reports its own latency (" + std::to_string(lat) + " samples)");

        const int n = 8192;
        std::vector<float> inL((size_t) n, 0.0f), inR((size_t) n, 0.0f);
        for (int i = 0; i < n; ++i) inL[(size_t) i] = inR[(size_t) i] = float(0.1 * std::sin(0.01 * i));
        std::vector<float> outL = inL, outR = inR;
        for (int i = 0; i < n; i += block)
            chain.process(outL.data() + i, outR.data() + i, std::min(block, n - i));
        double worst = 0.0;
        for (int i = lat + 8; i < n; ++i)
            worst = std::max(worst, double(std::fabs(outL[(size_t) i] - inL[(size_t) (i - lat)])));
        check(worst < 1e-4, "bypass equals the input delayed by the reported latency (max err "
                                + std::to_string(worst) + ")");
    }

    // ---- de-esser bites on sibilance ----------------------------------------
    {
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
        chain.prepare(sr, block);
        chain.setParams(p);

        Signal s = sine(sr, 1.0, 7500.0, 0.5);
        run(chain, s, block);
        const auto t = chain.telemetry();
        check(t.deessGr > 1.0f, "de-esser reduces 7.5 kHz above threshold (gr "
                                    + std::to_string(t.deessGr) + " dB)");
        check(t.biteHz > 6000.0f, "sibilance readout lands in the bite band ("
                                      + std::to_string(t.biteHz) + " Hz)");
    }

    // ---- limiter holds the ceiling ------------------------------------------
    {
        voxatl::VoiceChain chain;
        voxatl::ChainParams p = baseParams();
        p.pitchOn = false;
        p.formantOn = false;
        p.mbOn = false;
        p.oversample = 1;
        p.inGain = 12.0f;
        p.limiter = true;
        chain.prepare(sr, block);
        chain.setParams(p);

        Signal s = sine(sr, 0.5, 220.0, 0.9);
        run(chain, s, block);
        const double pk = peakOf(s.l, int(s.l.size()) / 2);
        // the ceiling is 0.891; the 0.0007 upward release drift lets a sample
        // through at up to ~1% above it before the hard clamp, as in the JS
        check(pk <= 0.9, "limiter holds its 0.891 ceiling within 1% at +12 dB input (peak "
                             + std::to_string(pk) + ")");
        check(chain.telemetry().limGr < -1.0f, "limiter reports gain reduction ("
                                               + std::to_string(chain.telemetry().limGr) + " dB)");
    }

    // ---- the six bands are each fed by the five-way split -------------------
    {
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
        chain.prepare(sr, block);
        chain.setParams(p);
        Signal low = sine(sr, 1.0, 60.0, 0.4);
        run(chain, low, block);
        auto t = chain.telemetry();
        check(t.gr[0] > 1.0f, "band 1 (below 80 Hz) compresses a loud 60 Hz tone (gr "
                                  + std::to_string(t.gr[0]) + " dB)");
        check(t.gr[5] < 0.5f, "the top band is not driven by a 60 Hz tone (gr "
                                  + std::to_string(t.gr[5]) + " dB)");

        voxatl::VoiceChain hiChain;
        hiChain.prepare(sr, block);
        hiChain.setParams(p);
        Signal high = sine(sr, 1.0, 11000.0, 0.4);
        run(hiChain, high, block);
        t = hiChain.telemetry();
        check(t.gr[5] > 1.0f, "band 6 (above 9 kHz) compresses an 11 kHz tone (gr "
                                  + std::to_string(t.gr[5]) + " dB)");
        check(t.gr[0] < 0.5f, "band 1 is not driven by an 11 kHz tone (gr "
                                  + std::to_string(t.gr[0]) + " dB)");
    }

    // ---- every oversampling setting is stable --------------------------------
    for (int osN : {1, 2, 4}) {
        voxatl::VoiceChain chain;
        voxatl::ChainParams p = baseParams();
        p.oversample = osN;
        chain.prepare(sr, block);
        chain.setParams(p);
        Signal s = sine(sr, 0.5, 300.0, 0.5);
        run(chain, s, block);
        check(allFinite(s.l) && allFinite(s.r) && peakOf(s.l) > 0.001, "oversample " + std::to_string(osN) + "x is stable");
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

    // ---- how cleanly a control moves: zipper noise ---------------------------
    // A host writes a parameter once per block, so a swept control reaches the
    // chain as a staircase. A 1 kHz tone whose gain or threshold is swept must
    // come out as that tone with the sweep's own sidebands on it (a few multiples
    // of 7 Hz, inside the skirt) and nothing else. A chain that applies each step
    // as a step puts the staircase's sidebands at the block rate instead, which
    // is the splatter measured here.
    {
        const double tone = 1000.0;
        const double sweepHz = 7.0;
        const int analysisAt = int(sr * 1.5);
        const double seconds = 2.5;

        voxatl::ChainParams still = baseParams();
        still.pitchOn = false;
        still.formantOn = false;
        still.deessOn = false;
        still.mbOn = false;     // the trim on its own, so nothing else moves
        still.limiter = false;
        still.oversample = 2;
        still.mix = 100.0f;

        voxatl::VoiceChain quiet;
        quiet.prepare(sr, block);
        quiet.setParams(still);
        const auto held = renderWith(quiet, sr, block, seconds, still, {}, tone, 0.25);
        const auto heldSplatter = measureSplatter(held.l, analysisAt, sr, tone);

        voxatl::VoiceChain gainSwept;
        gainSwept.prepare(sr, block);
        gainSwept.setParams(still);
        const auto swept = renderWith(gainSwept, sr, block, seconds, still,
            [sweepHz](voxatl::ChainParams& q, double t) {
                q.inGain = float(6.0 * std::sin(2.0 * voxatl::kPi * sweepHz * t));
            }, tone, 0.25);
        const auto gainSplatter = measureSplatter(swept.l, analysisAt, sr, tone);

        // the same tone, with a threshold swept across it: the tone sits inside
        // band 3's slice (320 Hz - 1.2 kHz), so the compressor's gain moves
        voxatl::ChainParams comp = still;
        comp.mbOn = true;
        comp.bands[2].ratio = 6.0f;
        comp.bands[2].atk = 2.0f;
        comp.bands[2].rel = 40.0f;
        voxatl::VoiceChain thresholdSwept;
        thresholdSwept.prepare(sr, block);
        thresholdSwept.setParams(comp);
        const auto thrSwept = renderWith(thresholdSwept, sr, block, seconds, comp,
            [sweepHz](voxatl::ChainParams& q, double t) {
                q.bands[2].thr = float(-30.0 + 20.0 * std::sin(2.0 * voxatl::kPi * sweepHz * t));
            }, tone, 0.25);
        const auto thrSplatter = measureSplatter(thrSwept.l, analysisAt, sr, tone);

        std::printf("      zipper: held %.1f dB, gain swept %.1f dB, threshold swept %.1f dB "
                    "below the tone\n", heldSplatter.otherDb, gainSplatter.otherDb,
                    thrSplatter.otherDb);
        std::printf("      worst of the swept gain sits at %.0f Hz, threshold at %.0f Hz "
                    "(block rate is %.2f Hz)\n", gainSplatter.loudestHz, thrSplatter.loudestHz,
                    sr / double(block));

        check(allFinite(swept.l) && allFinite(thrSwept.l), "the swept runs stay finite");
        check(heldSplatter.otherDb < -80.0,
              "a held control is clean (" + std::to_string(heldSplatter.otherDb) + " dB)");

        // Where the splatter sits says what it is. A host hands the chain one
        // value per block, so the residual image of any moved control is at the
        // block rate or a multiple of it; splatter anywhere else would be a
        // different fault and should not be excused by these bounds.
        const double blockHz = sr / double(block);
        for (const auto& [label, s] : {std::pair<std::string, Splatter> {"gain", gainSplatter},
                                       std::pair<std::string, Splatter> {"threshold", thrSplatter}}) {
            const double offset = std::fabs(s.loudestHz - tone);
            check(std::fabs(offset - blockHz) < 0.35 * blockHz,
                  "the " + label + " sweep's worst splatter is at the block rate ("
                      + std::to_string(s.loudestHz) + " Hz, block rate "
                      + std::to_string(blockHz) + " Hz)");
        }

        // The bound is what per-sample smoothing of a per-block parameter is
        // worth, not zero: the target only ever arrives once per block, so the
        // image cannot be filtered out entirely unless the control is slowed
        // until it lags. Chain and worklet both applied each block as a step
        // until this smoothing went in, which measured -21 dB here (threshold)
        // and -24 dB (gain); these bounds sit below that and above what the
        // smoother gives, so removing it is caught.
        check(gainSplatter.otherDb < -30.0,
              "sweeping the gain holds the block-rate image 30 dB below the tone ("
                  + std::to_string(gainSplatter.otherDb) + " dB)");
        check(thrSplatter.otherDb < -30.0,
              "sweeping the threshold holds the block-rate image 30 dB below the tone ("
                  + std::to_string(thrSplatter.otherDb) + " dB)");
    }

    // ---- aliasing: what the oversampling factor is worth ---------------------
    // 10 kHz at high drive, so the compressor's own harmonics run past Nyquist and
    // fold back. Nothing of ours is up there to help but the halfband pair around
    // the multiband, so the alias floor of each factor is the measurement: the
    // tone's harmonics are excluded and everything else is aliasing.
    {
        const double tone = 10000.0;
        const int analysisAt = int(sr * 1.5);
        const int factors[3] = {1, 2, 4};
        Splatter floors[3];
        for (int i = 0; i < 3; ++i) {
            voxatl::ChainParams p = baseParams();
            p.pitchOn = false;
            p.formantOn = false;
            p.deessOn = false;
            p.limiter = false;
            p.oversample = factors[i];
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
            // 10 kHz falls in band 6 (>9 kHz), so only that band works on the
            // tone, and a 0.1 ms attack lets its envelope follow the tone's own
            // rectification — gain modulation at 20 kHz, whose products are the
            // energy that runs past Nyquist at 1x and folds back
            p.bands[5].thr = -30.0f;
            voxatl::VoiceChain chain;
            chain.prepare(sr, block);
            chain.setParams(p);
            const auto y = renderWith(chain, sr, block, 2.5, p, {}, tone, 0.25);
            // above 1 kHz: the carrier's own low-frequency pumping is not what
            // this measures, and alias images fold down from above Nyquist
            floors[(size_t) i] = measureSplatter(y.l, analysisAt, sr, tone, 60.0, 1000.0);
            std::printf("      %dx: tone at %.1f dBFS, peak %.2f, alias floor %.1f dB "
                        "below it, loudest at %.0f Hz\n",
                        factors[i], floors[(size_t) i].carrierDb, peakOf(y.l, analysisAt),
                        floors[(size_t) i].otherDb, floors[(size_t) i].loudestHz);
            // VoiceChain clamps its output at full scale (VoiceChain.cpp:340),
            // and a clipped tone has its own folded harmonics: a run that hit
            // that clamp would be measuring the clamp, not the oversampling
            check(peakOf(y.l, analysisAt) < 0.99,
                  std::to_string(factors[i]) + "x stays below the output clamp");
        }

        // The control: the same tone and the same trim with the multiband out of
        // the path, which leaves nothing in the chain that can produce energy
        // above Nyquist. If this were not clean, the three numbers above would be
        // measuring something other than the compressor's aliasing.
        {
            voxatl::ChainParams p = baseParams();
            p.pitchOn = false;
            p.formantOn = false;
            p.deessOn = false;
            p.limiter = false;
            p.mbOn = false;
            p.oversample = 1;
            p.inGain = 0.0f;
            p.mix = 100.0f;
            for (auto& b : p.bands) b.thr = 0.0f;
            voxatl::VoiceChain chain;
            chain.prepare(sr, block);
            chain.setParams(p);
            const auto y = renderWith(chain, sr, block, 2.5, p, {}, tone, 0.25);
            const auto control = measureSplatter(y.l, analysisAt, sr, tone, 60.0, 1000.0);
            std::printf("      no compression: %.1f dB below the tone, tone at %.1f dBFS\n",
                        control.otherDb, control.carrierDb);
            for (const auto& peak : loudestBins(y.l, analysisAt, sr, tone, 60.0, 1000.0, 4))
                std::printf("        loudest at %.0f Hz: %.1f dBFS\n", peak.second,
                            20.0 * std::log10(std::max(peak.first, 1e-30)));
            check(control.otherDb < -95.0,
                  "with nothing driven the chain adds no splatter of its own ("
                      + std::to_string(control.otherDb) + " dB)");
        }

        // the drive has to be producing aliases before comparing them, or the
        // three numbers below would be three measurements of nothing
        check(floors[0].otherDb > -110.0,
              "1x driven this hard produces aliases to compare ("
                  + std::to_string(floors[0].otherDb) + " dB below the tone)");
        check(floors[1].otherDb < floors[0].otherDb,
              "2x lowers the alias floor below 1x (" + std::to_string(floors[1].otherDb)
                  + " vs " + std::to_string(floors[0].otherDb) + " dB)");
        check(floors[2].otherDb < floors[1].otherDb,
              "and 4x lowers it below 2x (" + std::to_string(floors[2].otherDb)
                  + " vs " + std::to_string(floors[1].otherDb) + " dB)");
        check(floors[2].otherDb < floors[0].otherDb - 12.0,
              "4x is at least 12 dB cleaner than 1x ("
                  + std::to_string(floors[0].otherDb - floors[2].otherDb) + " dB)");
    }

    std::printf("\n%d checks, %d failures\n", checks, failures);
    return failures == 0 ? 0 : 1;
}
