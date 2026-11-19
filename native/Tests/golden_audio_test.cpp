/* Golden audio for the factory programs.

   The property tests ask whether the chain is finite, audible, on pitch and
   clean. They do not notice when the same properties are reached by a different
   sound. This renders every factory program through the native chain at the
   rates and oversampling factors in FactoryPresetParams.h, then compares a
   fingerprint of the actual PCM with a checked-in reference. A DSP change that
   moves the sound fails until the reference is deliberately regenerated.

   The reference is text, one case per line:

     preset|rate|oversampling<TAB>16-hex pcm16-fnv1a fingerprint of L then R

   The fingerprint covers every sample, so nothing else has to be stored: a
   different length, a different level or one changed LSB all move it. That is
   the same kind of assertion as a golden file without adding megabytes of binary
   audio to every checkout. `--generate` rewrites it after a reviewed change:

     ./build/golden_audio_test --generate
     ./build/golden_audio_test

   The native-versus-Web-Audio parity check is the existing exact render
   comparison in Tests/render_compare.cpp and Tests/render_compare.sh. The
   golden_audio_guard target runs this test and then that comparison, and
   tools/build-dmg.sh's release gate does the same.
*/
#include "FactoryPresetParams.h"
#include "dsp/VoiceChain.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <map>
#include <string>
#include <vector>

namespace {

constexpr int kBlock = 128;

int failures = 0;

void report(bool ok, const std::string& what) {
    if (!ok) {
        ++failures;
        std::printf("FAIL  %s\n", what.c_str());
    } else {
        std::printf("ok    %s\n", what.c_str());
    }
}

struct Signal {
    std::vector<float> left, right;
};

/* The same kind of signal the Web Audio render uses: a sung vowel with vibrato,
   harmonics and a little noise, with short fades so the render does not start on
   a step. Making it from the rate means every case is a real host-rate signal,
   not a 48 kHz fixture interpreted at another rate. */
Signal makeInput(double sampleRate) {
    const int frames = int(sampleRate * voxatl::test::kRenderSeconds);
    Signal s;
    s.left.resize((size_t) frames);
    s.right.resize((size_t) frames);
    double phase = 0.0;
    uint32_t seed = 12345;
    const int fade = std::max(1, int(sampleRate * 0.05));
    for (int n = 0; n < frames; ++n) {
        const double f0 = 220.0 * (1.0 + 0.012 * std::sin(2.0 * voxatl::kPi * 5.5 * n / sampleRate));
        phase += 2.0 * voxatl::kPi * f0 / sampleRate;
        double v = 0.22 * std::sin(phase) + 0.08 * std::sin(2.0 * phase)
                 + 0.04 * std::sin(3.0 * phase) + 0.02 * std::sin(4.0 * phase);
        seed = (uint32_t) ((uint64_t(seed) * 1103515245u + 12345u) & 0x7fffffffu);
        v += ((seed / 0x3fffffffu) - 1.0) * 0.004;
        double env = std::min(1.0, double(n) / fade);
        env = std::min(env, double(frames - 1 - n) / fade);
        const float value = float(v * env);
        s.left[(size_t) n] = value;
        s.right[(size_t) n] = value * 0.98f;
    }
    return s;
}

uint64_t pcmFingerprint(const Signal& s) {
    // FNV-1a over signed 16-bit samples. One LSB is enough to be audible; this is
    // deliberately not an RMS or spectral proxy.
    uint64_t hash = 1469598103934665603ULL;
    for (const auto* channel : {&s.left, &s.right}) {
        for (float x : *channel) {
            const int q = int(std::lround(std::clamp(double(x), -1.0, 1.0) * 32767.0));
            const uint16_t bits = (uint16_t) (int16_t) q;
            hash ^= bits & 0xffu;
            hash *= 1099511628211ULL;
            hash ^= bits >> 8;
            hash *= 1099511628211ULL;
        }
    }
    return hash;
}

std::string hex64(uint64_t value) {
    char text[17];
    std::snprintf(text, sizeof text, "%016llx", (unsigned long long) value);
    return text;
}

std::string keyFor(const char* preset, double rate, int os) {
    return std::string(preset) + '|' + std::to_string(std::lround(rate)) + '|' + std::to_string(os);
}

struct Reference {
    uint64_t fingerprint {0};
};

bool parseReference(const std::string& line, std::string& key, Reference& ref) {
    const auto tab = line.find('\t');
    if (tab == std::string::npos) return false;
    key = line.substr(0, tab);
    try {
        ref.fingerprint = std::stoull(line.substr(tab + 1), nullptr, 16);
    } catch (...) {
        return false;
    }
    return true;
}

} // namespace

int main(int argc, char** argv) {
    std::string golden = VOXATL_GOLDEN_FILE;
    bool generate = false;
    for (int i = 1; i < argc; ++i) {
        if (std::string(argv[i]) == "--generate") generate = true;
        else {
            std::fprintf(stderr, "usage: golden_audio_test [--generate]\n");
            return 2;
        }
    }

    // Nothing here needs a window server: the chain renders offline and this links
    // no JUCE. Said in the same `gui:` shape the other tests use, so a packaging
    // log reads alike whichever test it came from, and build-dmg.sh can assert the
    // display-less path actually ran.
    std::printf("gui:   no GUI layer, and none to start: this test links no JUCE\n");

    std::map<std::string, Reference> references;
    if (!generate) {
        std::ifstream in(golden);
        if (!in) {
            std::fprintf(stderr, "golden_audio_test: cannot read %s\n", golden.c_str());
            return 2;
        }
        std::string line;
        while (std::getline(in, line)) {
            if (line.empty() || line[0] == '#') continue;
            std::string key;
            Reference ref;
            if (!parseReference(line, key, ref)) {
                std::fprintf(stderr, "golden_audio_test: bad reference line: %s\n", line.c_str());
                return 2;
            }
            references[key] = ref;
        }
    }

    std::vector<std::string> lines;
    std::map<std::string, bool> seen;
    size_t cases = 0;
    for (const auto& preset : voxatl::factoryPresets()) {
        for (double rate : voxatl::test::kRenderRates) {
            for (int os : voxatl::test::kRenderOversampling) {
                voxatl::ChainParams params;
                std::string error;
                if (!voxatl::test::factoryParamsFor(preset, params, error)) {
                    report(false, error);
                    continue;
                }
                params.oversample = os;

                voxatl::VoiceChain chain;
                chain.prepare(rate, kBlock);
                chain.setParams(params);
                Signal signal = makeInput(rate);
                for (int start = 0; start < int(signal.left.size()); start += kBlock) {
                    const int n = std::min(kBlock, int(signal.left.size()) - start);
                    chain.process(signal.left.data() + start, signal.right.data() + start, n);
                }

                const std::string key = keyFor(preset.name, rate, os);
                seen[key] = true;
                ++cases;
                double energy = 0.0, peak = 0.0;
                bool finite = true;
                for (int i = 0; i < int(signal.left.size()); ++i) {
                    for (float x : {signal.left[(size_t) i], signal.right[(size_t) i]}) {
                        finite = finite && std::isfinite(x);
                        peak = std::max(peak, double(std::abs(x)));
                        energy += double(x) * double(x);
                    }
                }
                const double rms = std::sqrt(energy / (2.0 * signal.left.size()));
                const uint64_t fingerprint = pcmFingerprint(signal);

                if (generate) {
                    lines.push_back(key + '\t' + hex64(fingerprint));
                    std::printf("wrote  %s  peak %.6f  rms %.6f  %s\n", key.c_str(), peak, rms,
                                hex64(fingerprint).c_str());
                    continue;
                }
                const auto it = references.find(key);
                if (it == references.end()) {
                    report(false, key + ": no golden reference");
                    continue;
                }
                if (!finite) {
                    report(false, key + ": the chain produced a non-finite sample");
                    continue;
                }
                if (it->second.fingerprint != fingerprint) {
                    report(false, key + ": PCM changed (fingerprint " + hex64(fingerprint)
                                   + ", reference " + hex64(it->second.fingerprint)
                                   + "; peak " + std::to_string(peak) + ", rms "
                                   + std::to_string(rms) + ")");
                    continue;
                }
                report(true, key);
            }
        }
    }

    for (const auto& [key, ref] : references)
        if (!seen[key]) report(false, key + ": golden reference has no case");

    if (generate) {
        std::ofstream out(golden);
        if (!out) {
            std::fprintf(stderr, "golden_audio_test: cannot write %s\n", golden.c_str());
            return 2;
        }
        out << "# VoxAtl golden audio: preset|sample-rate|oversampling<TAB>pcm16-fnv1a\n";
        for (const auto& line : lines) out << line << '\n';
        std::printf("%zu case(s) written to %s\n", lines.size(), golden.c_str());
        return 0;
    }

    std::printf("\n%zu golden case(s), %d failure(s)\n", cases, failures);
    return failures == 0 ? 0 : 1;
}
