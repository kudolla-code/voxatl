/* Golden audio for the factory programs.

   The property tests ask whether the chain is finite, audible, on pitch and
   clean. They do not notice when the same properties are reached by a different
   sound. This renders every factory program through the native chain at the
   rates and oversampling factors in FactoryPresetParams.h, then compares a
   fingerprint of the actual PCM with a checked-in reference. A DSP change that
   moves the sound fails until the reference is deliberately regenerated.

   The reference is text, one case per machine per line:

     preset|rate|oversampling<TAB>arch<TAB>16-hex pcm16-fnv1a fingerprint of L then R

   The fingerprint covers every sample, so nothing else has to be stored: a
   different length, a different level or one changed LSB all move it. That is
   the same kind of assertion as a golden file without adding megabytes of binary
   audio to every checkout.

   Why an arch column: the chain's arithmetic is not bit-identical between
   x86_64 and arm64 — a different one of the two is chosen for a rounding step —
   so all 72 cases moved when the packaging job first ran on a macos-15 arm64
   runner, and an exact reference recorded on one architecture called the other
   one wrong. Recording per architecture keeps the exact fingerprint (a sound
   change still moves every arch's line) and says which machine a line came from;
   a tolerance would have given up the one-LSB promise to paper over a difference
   that is not one. A machine whose arch has no line fails with one message that
   names the arch, not 72 failures that look like a sound change.

   `--generate` rewrites the current machine's lines after a reviewed change and
   leaves every other architecture's lines as they were:

     ./build/golden_audio_test --generate
     ./build/golden_audio_test

   Two environment variables exist for the tests that have only one machine:
   `VOXATL_GOLDEN_ARCH` asks the binary about another architecture's lines, and
   `VOXATL_GOLDEN_FILE` points it at a copy of the file.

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
#include <cstdlib>
#include <fstream>
#include <map>
#include <set>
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

/* The architecture this binary was built for. It is the machine the arithmetic
   runs on, which is what the fingerprint depends on; a forced value is for the
   tests, which have to ask about an architecture they do not have. */
std::string buildArch() {
#if defined(__aarch64__) || defined(__arm64__)
    return "arm64";
#elif defined(__x86_64__)
    return "x86_64";
#else
    return "unknown";
#endif
}

std::string currentArch() {
    const char* forced = std::getenv("VOXATL_GOLDEN_ARCH");
    return forced != nullptr && *forced != '\0' ? std::string(forced) : buildArch();
}

std::string goldenPath() {
    const char* override = std::getenv("VOXATL_GOLDEN_FILE");
    return override != nullptr && *override != '\0' ? std::string(override) : std::string(VOXATL_GOLDEN_FILE);
}

bool parseReference(const std::string& line, std::string& key, std::string& arch, Reference& ref) {
    const auto first = line.find('\t');
    if (first == std::string::npos) return false;
    const auto second = line.find('\t', first + 1);
    if (second == std::string::npos) return false;
    key = line.substr(0, first);
    arch = line.substr(first + 1, second - first - 1);
    if (arch.empty() || key.empty()) return false;
    try {
        ref.fingerprint = std::stoull(line.substr(second + 1), nullptr, 16);
    } catch (...) {
        return false;
    }
    return true;
}

std::string joinArches(const std::set<std::string>& arches) {
    std::string text;
    for (const auto& arch : arches) text += (text.empty() ? "" : ", ") + arch;
    return text.empty() ? "none" : text;
}

} // namespace

int main(int argc, char** argv) {
    const std::string golden = goldenPath();
    const std::string arch = currentArch();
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

    // Read whatever the file holds, in both modes: --generate keeps the lines of
    // every other architecture, so generating on one machine cannot delete the
    // reference another one was held to.
    std::map<std::string, std::map<std::string, Reference>> references;
    std::set<std::string> arches;
    {
        std::ifstream in(golden);
        if (!in && !generate) {
            std::fprintf(stderr, "golden_audio_test: cannot read %s\n", golden.c_str());
            return 2;
        }
        std::string line;
        while (in && std::getline(in, line)) {
            if (line.empty() || line[0] == '#') continue;
            std::string key, lineArch;
            Reference ref;
            if (!parseReference(line, key, lineArch, ref)) {
                std::fprintf(stderr, "golden_audio_test: bad reference line: %s\n", line.c_str());
                return 2;
            }
            references[key][lineArch] = ref;
            arches.insert(lineArch);
        }
    }
    // A machine with no line of its own has nothing to compare, so this is a
    // failure — but the render is still worth doing: the lines it would record are
    // printed, which is how the first arm64 reference was taken from a runner
    // that could not write to the checkout.
    const bool missingArch = !generate && arches.count(arch) == 0;
    if (missingArch) {
        std::fprintf(stderr,
                     "golden_audio_test: %s holds no reference for arch '%s' (it has %s), so "
                     "nothing can be compared; the lines this machine would record follow\n",
                     golden.c_str(), arch.c_str(), joinArches(arches).c_str());
    }
    std::vector<std::string> wouldRecord;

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
                    references[key][arch].fingerprint = fingerprint;
                    std::printf("wrote  %s  %s  peak %.6f  rms %.6f  %s\n", key.c_str(),
                                arch.c_str(), peak, rms, hex64(fingerprint).c_str());
                    continue;
                }
                if (missingArch) {
                    if (!finite) {
                        report(false, key + ": the chain produced a non-finite sample");
                        continue;
                    }
                    wouldRecord.push_back(key + '\t' + arch + '\t' + hex64(fingerprint));
                    continue;
                }
                const auto it = references.find(key);
                if (it == references.end() || it->second.count(arch) == 0) {
                    report(false, key + ": no golden reference for arch " + arch);
                    continue;
                }
                const uint64_t reference = it->second.at(arch).fingerprint;
                if (!finite) {
                    report(false, key + ": the chain produced a non-finite sample");
                    continue;
                }
                if (reference != fingerprint) {
                    report(false, key + ": PCM changed on " + arch + " (fingerprint "
                                   + hex64(fingerprint) + ", reference " + hex64(reference)
                                   + "; peak " + std::to_string(peak) + ", rms "
                                   + std::to_string(rms) + ")");
                    continue;
                }
                report(true, key);
            }
        }
    }

    if (missingArch) {
        std::printf("\nno reference for arch %s: %zu case(s) rendered, none compared\n",
                    arch.c_str(), wouldRecord.size());
        for (const auto& line : wouldRecord) std::printf("%s\n", line.c_str());
        return 1;
    }

    for (const auto& [key, perArch] : references)
        if (perArch.count(arch) != 0 && !seen[key])
            report(false, key + ": golden reference has no case");

    if (generate) {
        std::ofstream out(golden);
        if (!out) {
            std::fprintf(stderr, "golden_audio_test: cannot write %s\n", golden.c_str());
            return 2;
        }
        out << "# VoxAtl golden audio: preset|sample-rate|oversampling<TAB>arch<TAB>pcm16-fnv1a\n";
        for (const auto& [key, perArch] : references)
            for (const auto& [lineArch, ref] : perArch)
                out << key << '\t' << lineArch << '\t' << hex64(ref.fingerprint) << '\n';
        std::printf("%zu case(s) for %s written to %s\n", cases, arch.c_str(), golden.c_str());
        return 0;
    }

    std::printf("\n%zu golden case(s), %d failure(s)\n", cases, failures);
    return failures == 0 ? 0 : 1;
}
