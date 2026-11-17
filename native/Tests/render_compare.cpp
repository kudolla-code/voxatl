/* Renders the plug-in's chain through the same recording the browser chain was
   given and compares the two outputs sample for sample.

   The reference is written by tools/render-web-chain.js (the AudioWorklet
   processor running under JavaScriptCore); this test never re-implements the
   web side, it only reads what it produced.

   Usage: render_compare <dir-with-input.txt-and-web.txt> */
#include "dsp/VoiceChain.h"

#include <cmath>
#include <cstdio>
#include <fstream>
#include <string>
#include <vector>

namespace {

struct Recording {
    std::vector<float> left, right;
    bool ok {false};
};

Recording load(const std::string& path) {
    Recording rec;
    std::ifstream in(path);
    if (!in) { std::printf("cannot open %s\n", path.c_str()); return rec; }
    // parsed as double: a chain may legitimately output float32 subnormals
    // (the web chain decays to ~1e-43 in places), and >> on a float stops at
    // the first one, silently truncating the reference
    double l = 0.0, r = 0.0;
    while (in >> l >> r) {
        rec.left.push_back(float(l));
        rec.right.push_back(float(r));
    }
    rec.ok = !rec.left.empty() && rec.left.size() == rec.right.size();
    return rec;
}

} // namespace

int main(int argc, char** argv) {
    const std::string dir = argc > 1 ? argv[1] : "/tmp/vx-render";
    const std::string profile = argc > 2 ? argv[2] : "default";
    const auto input = load(dir + "/input.txt");
    const auto web = load(dir + "/web.txt");
    if (!input.ok || !web.ok) { std::printf("missing or empty render files in %s\n", dir.c_str()); return 1; }
    if (input.left.size() != web.left.size()) {
        std::printf("input has %.0f frames but the web render has %.0f\n",
                    double(input.left.size()), double(web.left.size()));
        return 1;
    }

    constexpr int block = 128;               // the worklet's render quantum
    constexpr double sr = 48000.0;
    const int frames = int(input.left.size());

    voxatl::VoiceChain chain;
    chain.prepare(sr, block);
    auto params = voxatl::ChainParams{};      // the panel's defaults
    if (profile == "bypass") params.bypass = true;
    else if (profile == "nopitch") params.pitchOn = false;
    else if (profile == "nodeess") { params.pitchOn = false; params.deessOn = false; }
    else if (profile == "noformant") params.formantOn = false;
    else if (profile == "nostrength") params.strength = 0.0f;
    else if (profile == "nobands") { params.pitchOn = false; for (auto& b : params.bands) b.on = false; }
    else if (profile == "nomb") { params.pitchOn = false; params.mbOn = false; }
    else if (profile == "bare") { params.pitchOn = false; params.deessOn = false; params.mbOn = false; }
    chain.setParams(params);

    std::vector<float> outL(input.left), outR(input.right);
    for (int start = 0; start < frames; start += block) {
        const int n = start + block <= frames ? block : frames - start;
        chain.process(outL.data() + start, outR.data() + start, n);
    }

    double webEnergy = 0.0, pluginEnergy = 0.0, pluginPeak = 0.0, peak = 0.0;
    for (int i = 0; i < frames; ++i) {
        webEnergy += double(web.left[(size_t) i]) * web.left[(size_t) i]
                   + double(web.right[(size_t) i]) * web.right[(size_t) i];
        pluginEnergy += double(outL[(size_t) i]) * outL[(size_t) i]
                      + double(outR[(size_t) i]) * outR[(size_t) i];
        pluginPeak = std::max(pluginPeak, double(std::max(std::abs(outL[(size_t) i]),
                                                         std::abs(outR[(size_t) i]))));
        peak = std::max(peak, double(std::max(std::abs(web.left[(size_t) i]),
                                             std::abs(web.right[(size_t) i]))));
    }
    std::printf("[%s] rms: web %.6f, plug-in %.6f (%.2f dB)  peaks: %.4f / %.4f\n",
                profile.c_str(), std::sqrt(webEnergy / (2.0 * frames)),
                std::sqrt(pluginEnergy / (2.0 * frames)),
                20.0 * std::log10(std::max(1e-12, std::sqrt(pluginEnergy / std::max(1e-12, webEnergy)))),
                peak, pluginPeak);

    double maxDiff = 0.0, sumSq = 0.0;
    size_t maxAt = 0;
    size_t over = 0;
    // 1e-4 is float32 rounding noise on a signal of this size (peak 0.27 gives
    // -68 dB relative); anything above it is a real difference in the maths,
    // not the arithmetic
    constexpr double tolerance = 1.0e-4;

    for (int i = 0; i < frames; ++i) {
        for (int c = 0; c < 2; ++c) {
            const double ref = c == 0 ? web.left[(size_t) i] : web.right[(size_t) i];
            const double got = c == 0 ? outL[(size_t) i] : outR[(size_t) i];
            const double d = std::abs(got - ref);
            sumSq += d * d;
            if (d > maxDiff) { maxDiff = d; maxAt = (size_t) i; }
            if (d > tolerance) ++over;
        }
    }

    const double rms = std::sqrt(sumSq / (2.0 * frames));
    std::printf("[%s] frames %d, web peak %.4f\n", profile.c_str(), frames, peak);
    std::printf("max |plug-in - web| %.3e at frame %zu, rms %.3e, samples over %.0e: %zu\n",
                maxDiff, maxAt, rms, tolerance, over);

    // if the two drifted apart, say whether a timing offset explains it
    if (maxDiff > tolerance) {
        long bestLag = 0;
        double bestCorr = -2.0;
        for (long lag = -1024; lag <= 1024; lag += 1) {
            double xy = 0.0, xx = 0.0, yy = 0.0;
            for (int i = 2048; i < frames - 2048; ++i, (void) 0) {
                const long j = i + lag;
                if (j < 0 || j >= frames) continue;
                const double x = outL[(size_t) i], y = web.left[(size_t) j];
                xy += x * y; xx += x * x; yy += y * y;
            }
            if (xx <= 0.0 || yy <= 0.0) continue;
            const double corr = xy / std::sqrt(xx * yy);
            if (corr > bestCorr) { bestCorr = corr; bestLag = lag; }
        }
        std::printf("best alignment: plug-in lags the web render by %ld samples (correlation %.6f)\n",
                    bestLag, bestCorr);
        std::printf("first mismatches:\n");
        int shown = 0;
        for (int i = 0; i < frames && shown < 8; ++i) {
            const double d0 = std::abs(outL[(size_t) i] - web.left[(size_t) i]);
            const double d1 = std::abs(outR[(size_t) i] - web.right[(size_t) i]);
            if (std::max(d0, d1) > tolerance) {
                std::printf("  frame %d  L %.9g vs %.9g   R %.9g vs %.9g\n", i,
                            outL[(size_t) i], web.left[(size_t) i],
                            outR[(size_t) i], web.right[(size_t) i]);
                ++shown;
            }
        }
    }

    {   // keep the plug-in's render beside the reference so both can be heard
        std::ofstream outFile(dir + "/plugin.txt");
        for (int i = 0; i < frames; ++i)
            outFile << outL[(size_t) i] << " " << outR[(size_t) i] << "\n";
    }

    if (over == 0) {
        std::printf("PASS: every sample is within %.0e of the browser chain\n", tolerance);
        return 0;
    }
    std::printf("FAIL: %zu of %d samples differ from the browser chain\n", over, frames * 2);
    return 1;
}
