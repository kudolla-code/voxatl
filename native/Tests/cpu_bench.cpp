/* What the chain costs, per sample rate, oversampling factor and latency mode.

   rt_safety_test answers whether the callback may run in real time at all: no
   allocation, no lock, no file call. It says nothing about whether it finishes
   inside the block. This measures that: one stereo instance is rendered through
   the full chain (pitch, formant, de-esser, six bands, limiter; parameters
   written once per block as a host does) and the wall time compared with the
   audio's own length. Two readings come out of it:

     - `core %`: the share of one core one instance needs (100 % = real time);
     - `instances/core`: how many such instances one core can carry
       (audio seconds / processing seconds).

   Every rate a host can open is measured, against every oversampling factor and
   every latency mode — 6 × 3 × 3 = 54 configurations — because the three move
   independent parts of the path: the rate rebuilds every time constant and the
   shifter grain, oversampling multiplies the multiband's internal rate, and the
   latency mode changes the grain. 4x is a known cost, not a failure; the table
   is how much it costs on this machine and build.

   `Tests/cpu_baseline.txt` holds the instance counts this machine recorded,
   together with a reading from a small fixed arithmetic workload. A laptop's
   clock moves with heat and load: two back-to-back runs here differed by 20 %
   across every configuration at once. Comparing raw numbers would report that
   as a chain regression, so each run's instance counts are scaled by how much
   slower or faster the calibration workload ran against the baseline's. A
   change in the chain does not move the calibration and still fails. The
   default run fails when a calibrated configuration drops more than 25 % below
   its baseline — a bound set by what this machine's run-to-run noise allows
   (about 18 % between two best-of-five runs) and still wide enough to catch a
   third more work. The baseline is specific to the machine and the build flags;
   after a reviewed change — or on another machine — regenerate it deliberately:

     ./build/cpu_bench --update

   Best-of-five is reported, because scheduling and thermal noise only ever
   make a run slower; the fastest run is the closest reading of what the code
   costs. The rendered signal is consumed (peak and finite checks) so the work
   cannot be optimised away. */

#include "dsp/VoiceChain.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <map>
#include <sstream>
#include <string>
#include <tuple>
#include <vector>

namespace {

constexpr int kBlock = 512;
constexpr double kSeconds = 1.0;
constexpr int kReps = 5;
constexpr double kWarmSeconds = 0.25;
constexpr double kRegressionTolerance = 0.25;

constexpr double kRates[] = {44100.0, 48000.0, 88200.0, 96000.0, 176400.0, 192000.0};
constexpr int kOversampling[] = {1, 2, 4};
constexpr int kLatencyModes[] = {0, 1, 2};

using Clock = std::chrono::steady_clock;

double secondsSince(Clock::time_point start) {
    return std::chrono::duration<double>(Clock::now() - start).count();
}

struct Signal {
    std::vector<float> l, r;
};

/* A sung vowel rather than a bare sine: pitch tracking, the shifter, the
   de-esser and the compressor all see the kind of signal they are for, at every
   rate, from a generator that costs nothing once the run starts. */
Signal makeInput(double rate) {
    const int n = int(rate * kSeconds);
    Signal s;
    s.l.resize((size_t) n);
    s.r.resize((size_t) n);
    double phase = 0.0;
    uint32_t seed = 12345;
    for (int i = 0; i < n; ++i) {
        const double f0 = 220.0 * (1.0 + 0.012 * std::sin(2.0 * voxatl::kPi * 5.5 * i / rate));
        phase += 2.0 * voxatl::kPi * f0 / rate;
        double v = 0.22 * std::sin(phase) + 0.08 * std::sin(2.0 * phase)
                 + 0.04 * std::sin(3.0 * phase) + 0.02 * std::sin(4.0 * phase);
        seed = (uint32_t) ((uint64_t(seed) * 1103515245u + 12345u) & 0x7fffffffu);
        v += ((seed / 0x3fffffffu) - 1.0) * 0.004;
        s.l[(size_t) i] = float(v);
        s.r[(size_t) i] = float(v * 0.98);
    }
    return s;
}

volatile double g_sink = 0.0;

/* A fixed arithmetic load, the same in every run and independent of the matrix.
   It exists to read the machine's speed, not the chain's: the ratio of this
   run's reading to the baseline's scales the instance counts, so a slower
   clock is not reported as slower code. */
void calibrationPass() {
    constexpr int n = 120000;
    double x = 0.37, acc = 0.0;
    for (int i = 0; i < n; ++i) {
        x = std::sin(x * 1.0000001 + 0.11) * 0.5 + 0.25;
        acc += x * x;
    }
    g_sink = acc;
}

double calibration() {
    double best = 1.0e9;
    for (int i = 0; i < 3; ++i) {
        const auto start = Clock::now();
        calibrationPass();
        best = std::min(best, secondsSince(start));
    }
    return best;
}

double median(std::vector<double> values) {
    std::sort(values.begin(), values.end());
    return values.empty() ? 0.0 : values[values.size() / 2];
}

struct Key {
    int rate;
    int os;
    int latency;
    bool operator<(const Key& other) const {
        return std::tie(rate, os, latency) < std::tie(other.rate, other.os, other.latency);
    }
};

struct Result {
    double instances {0.0};
    double msPerBlock {0.0};
    bool audible {false};
};

/* The chain is rebuilt for every repetition so each timed pass starts from the
   same state; prepare() is outside the timer, as a host's prepare is. The input
   is copied into the working block each time, so the chain always sees the same
   signal and the copy is the same work a host's buffer hand-off would be. */
Result measure(double rate, int os, int latency, const Signal& in) {
    voxatl::ChainParams params;   // the defaults: every stage on, limiter on
    params.oversample = os;
    params.latencyMode = latency;

    const int total = int(in.l.size());
    const int blocks = (total + kBlock - 1) / kBlock;
    std::vector<float> workL((size_t) kBlock), workR((size_t) kBlock);
    const int warm = int(rate * kWarmSeconds);
    double best = 1.0e9;
    double peak = 0.0;
    bool finite = true;

    for (int rep = 0; rep < kReps; ++rep) {
        voxatl::VoiceChain chain;
        chain.prepare(rate, kBlock);
        chain.setParams(params);

        for (int done = 0; done < warm; done += kBlock) {
            const int n = std::min(kBlock, warm - done);
            std::copy(in.l.begin() + done, in.l.begin() + done + n, workL.begin());
            std::copy(in.r.begin() + done, in.r.begin() + done + n, workR.begin());
            chain.process(workL.data(), workR.data(), n);
        }

        const auto start = Clock::now();
        for (int done = 0; done < total; done += kBlock) {
            const int n = std::min(kBlock, total - done);
            std::copy(in.l.begin() + done, in.l.begin() + done + n, workL.begin());
            std::copy(in.r.begin() + done, in.r.begin() + done + n, workR.begin());
            chain.setParams(params);   // a host writes its parameters every block
            chain.process(workL.data(), workR.data(), n);
        }
        best = std::min(best, secondsSince(start));

        for (int i = 0; i < std::min(kBlock, total); ++i) {
            peak = std::max(peak, double(std::fabs(workL[(size_t) i])));
            finite = finite && std::isfinite(workL[(size_t) i]);
        }
        finite = finite && std::isfinite(chain.telemetry().f0);
    }

    Result r;
    r.msPerBlock = best / double(blocks) * 1000.0;
    r.instances = best > 0.0 ? (double(total) / rate) / best : 0.0;
    r.audible = finite && peak >= 1.0e-3;
    if (!r.audible) r.instances = 0.0;   // a silent pass measures nothing
    return r;
}

std::string keyName(const Key& key) {
    return std::to_string(key.rate) + " Hz, " + std::to_string(key.os) + "x, latency "
         + std::to_string(key.latency);
}

struct Baseline {
    double calibration {0.0};
    std::map<Key, double> instances;
};

bool parseBaseline(const std::string& path, Baseline& baseline) {
    std::ifstream in(path);
    if (!in) return false;
    std::string line;
    while (std::getline(in, line)) {
        if (line.empty() || line[0] == '#') continue;
        std::istringstream row(line);
        std::string first;
        if (!(row >> first)) continue;
        if (first == "calibration") {
            if (!(row >> baseline.calibration) || baseline.calibration <= 0.0) {
                std::fprintf(stderr, "cpu_bench: bad calibration line: %s\n", line.c_str());
                return false;
            }
            continue;
        }
        Key key {std::atoi(first.c_str()), 0, 0};
        double instances = 0.0;
        if (!(row >> key.os >> key.latency >> instances) || instances <= 0.0) {
            std::fprintf(stderr, "cpu_bench: bad baseline line: %s\n", line.c_str());
            return false;
        }
        baseline.instances[key] = instances;
    }
    if (baseline.instances.empty() || baseline.calibration <= 0.0) return false;
    return true;
}

} // namespace

int main(int argc, char** argv) {
    std::string baselinePath = VOXATL_CPU_BASELINE;
    bool update = false;
    double tolerance = kRegressionTolerance;

    for (int i = 1; i < argc; ++i) {
        const std::string arg = argv[i];
        if (arg == "--update") update = true;
        else if (arg == "--baseline" && i + 1 < argc) baselinePath = argv[++i];
        else if (arg == "--tolerance" && i + 1 < argc) tolerance = std::atof(argv[++i]);
        else {
            std::fprintf(stderr,
                         "usage: cpu_bench [--baseline FILE] [--update] [--tolerance 0.25]\n");
            return 2;
        }
    }

    Baseline baseline;
    if (!update && !parseBaseline(baselinePath, baseline)) {
        std::fprintf(stderr, "cpu_bench: cannot read %s (run --update to record it)\n",
                     baselinePath.c_str());
        return 2;
    }

    std::map<Key, Result> results;
    std::vector<double> calibrationNow;
    calibrationNow.push_back(calibration());
    for (double rate : kRates) {
        const Signal input = makeInput(rate);
        for (int os : kOversampling)
            for (int latency : kLatencyModes)
                results[Key {int(rate), os, latency}] = measure(rate, os, latency, input);
        calibrationNow.push_back(calibration());
    }
    const double calibrationRun = median(calibrationNow);

    /* Scaling instance counts by this brings them to the baseline's machine
       speed: slower now -> more instances were measured, so scale them up. */
    const double speed = update ? 1.0 : calibrationRun / baseline.calibration;

    std::printf("VoxAtl chain CPU: %d-frame stereo blocks, full chain, setParams once per block\n",
                kBlock);
    std::printf("rate Hz   os  lat   ms/block   core %%   instances/core   baseline   change\n");

    std::vector<Key> failures;
    double worst = 1.0e9;
    Key worstKey {0, 0, 0};
    double defaultInstances = 0.0, fourX = 0.0;

    for (const auto& [key, r] : results) {
        if (r.instances <= 0.0) {
            std::printf("%7d %4d %5d %10.3f %7s %16s %10s %8s\n", key.rate, key.os, key.latency,
                        r.msPerBlock, "--", "silent", "-", "-");
            failures.push_back(key);
            continue;
        }

        if (r.instances > 0.0 && r.instances < worst) {
            worst = r.instances;
            worstKey = key;
        }
        if (key.rate == 48000 && key.os == 2 && key.latency == 1) defaultInstances = r.instances;
        if (key.rate == 48000 && key.os == 4 && key.latency == 1) fourX = r.instances;

        if (update) {
            std::printf("%7d %4d %5d %10.3f %7.1f %16.2f %10s %8s\n", key.rate, key.os,
                        key.latency, r.msPerBlock, 100.0 / r.instances, r.instances, "-", "-");
            continue;
        }

        const auto it = baseline.instances.find(key);
        if (it == baseline.instances.end()) {
            std::printf("%7d %4d %5d %10.3f %7.1f %16.2f %10s %8s\n", key.rate, key.os,
                        key.latency, r.msPerBlock, 100.0 / r.instances, r.instances, "missing",
                        "!!");
            failures.push_back(key);
            continue;
        }

        const double want = it->second;
        const double adjusted = r.instances * speed;
        const double change = adjusted / want - 1.0;
        const bool regressed = adjusted < want * (1.0 - tolerance) || r.instances <= 0.0;
        std::printf("%7d %4d %5d %10.3f %7.1f %16.2f %10.2f %+7.1f%%%s\n", key.rate, key.os,
                    key.latency, r.msPerBlock, 100.0 / r.instances, r.instances, want,
                    change * 100.0, regressed ? "  !!" : "");
        if (regressed) failures.push_back(key);
    }

    if (!update)
        for (const auto& [key, want] : baseline.instances)
            if (!results.count(key)) {
                std::printf("cpu_bench: baseline has %s, which this matrix does not measure\n",
                            keyName(key).c_str());
                failures.push_back(key);
            }

    if (update) {
        std::printf("\ncalibration: %.3f ms per pass\n", calibrationRun * 1000.0);
    } else {
        std::printf("\ncalibration: %.3f ms per pass (baseline %.3f ms, this run %+.0f %%)\n",
                    calibrationRun * 1000.0, baseline.calibration * 1000.0,
                    (calibrationRun / baseline.calibration - 1.0) * 100.0);
    }
    if (defaultInstances > 0.0)
        std::printf("default 48 kHz / 2x / normal: %.2f instances per core (%.1f %% of one core)\n",
                    defaultInstances, 100.0 / defaultInstances);
    if (fourX > 0.0 && defaultInstances > 0.0)
        std::printf("4x at the same rate and latency costs %.2fx the 2x load, as known\n",
                    defaultInstances / fourX);
    if (worst < 1.0e9)
        std::printf("slowest configuration: %s at %.2f instances per core\n",
                    keyName(worstKey).c_str(), worst);

    if (update) {
        if (!failures.empty()) {
            std::fprintf(stderr, "\ncpu_bench: %zu configuration(s) produced no audio; baseline "
                                 "not written\n", failures.size());
            return 1;
        }
        std::ofstream out(baselinePath);
        if (!out) {
            std::fprintf(stderr, "cpu_bench: cannot write %s\n", baselinePath.c_str());
            return 2;
        }
        out << "# VoxAtl chain CPU baseline: rate_hz os latency_mode instances_per_core\n"
            << "# 512-frame stereo blocks, full chain, setParams once per block, best of 5.\n"
            << "# `calibration` is the fixed arithmetic workload used to scale for machine speed.\n"
            << "# Machine- and build-specific: regenerate deliberately with `cpu_bench --update`\n"
            << "# after a reviewed change, or on another machine.\n";
        out << "calibration\t" << calibrationRun << '\n';
        for (const auto& [key, r] : results)
            out << key.rate << '\t' << key.os << '\t' << key.latency << '\t' << r.instances
                << '\n';
        std::printf("\n%zu configuration(s) written to %s\n", results.size(),
                    baselinePath.c_str());
        return 0;
    }

    if (!failures.empty()) {
        std::printf("\nFAIL  %zu configuration(s) below baseline - %.0f %%:\n", failures.size(),
                    tolerance * 100.0);
        for (const Key& key : failures) {
            const auto it = baseline.instances.find(key);
            if (it == baseline.instances.end()) {
                std::printf("      %s: no baseline\n", keyName(key).c_str());
            } else {
                const auto& r = results[key];
                std::printf("      %s: %.2f instances/core (%.2f at baseline speed) vs baseline "
                            "%.2f\n",
                            keyName(key).c_str(), r.instances, r.instances * speed, it->second);
            }
        }
    }

    std::printf("\n%zu configuration(s), %zu failure(s), tolerance %.0f %%\n", results.size(),
                failures.size(), tolerance * 100.0);
    return failures.empty() ? 0 : 1;
}
