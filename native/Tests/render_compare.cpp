/* Renders the plug-in's chain through the same recording the browser chain was
   given and compares the two outputs sample for sample.

   The reference is written by tools/render-web-chain.js (the AudioWorklet
   processor running under JavaScriptCore); this test never re-implements the
   web side, it only reads what it produced.

   Usage:
     render_compare <dir>                                   # the default profile at 48 kHz
     render_compare <dir> <profile>                         # one diagnostic profile
     render_compare <dir> --preset <name> <rate> <os>       # a factory program
     render_compare --write-cases <file>                    # programs and matrix, for the web side

   The factory programs are read from FactoryPresets.h through
   FactoryPresetParams.h — the same mapping the golden audio test uses — and
   `--write-cases` writes them in the worklet's parameter shape so the web render
   of a program is the same program, not a second transcription of it. It also
   prints the matrix (program, rate, oversampling) one case per line, so the
   runner iterates the configurations from that header instead of keeping a
   second table of them.
*/
#include "FactoryPresetParams.h"

#include "dsp/VoiceChain.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iomanip>
#include <sstream>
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

const char* latencyName(int mode) {
    // the worklet names the three settings in words; the chain keeps indices
    return mode <= 0 ? "low" : mode >= 2 ? "high" : "normal";
}

std::string jsonEscape(const std::string& text) {
    std::string out;
    for (const char c : text) {
        if (c == '"' || c == '\\') out += '\\';
        out += c;
    }
    return out;
}

/* One factory program in the shape the worklet's setParams reads. Every field is
   written, including the ones a program leaves at its default, so the web render
   cannot inherit a different default from its own table. */
std::string paramsJson(const voxatl::ChainParams& p) {
    std::ostringstream o;
    o << std::setprecision(9);
    o << '{';
    o << "\"pitchOn\":" << (p.pitchOn ? "true" : "false") << ',';
    o << "\"strength\":" << p.strength << ',';
    o << "\"retuneMs\":" << p.retuneMs << ',';
    o << "\"latencyMode\":\"" << latencyName(p.latencyMode) << "\",";
    o << "\"formantOn\":" << (p.formantOn ? "true" : "false") << ',';
    o << "\"formantSemis\":" << p.formantSemis << ',';
    o << "\"deessOn\":" << (p.deessOn ? "true" : "false") << ',';
    o << "\"deessFreq\":" << p.deessFreq << ',';
    o << "\"deessThr\":" << p.deessThr << ',';
    o << "\"deessRange\":" << p.deessRange << ',';
    o << "\"deessListen\":" << (p.deessListen ? "true" : "false") << ',';
    o << "\"mbOn\":" << (p.mbOn ? "true" : "false") << ',';
    o << "\"xf\":[";
    for (int i = 0; i < voxatl::kCrossoverCount; ++i)
        o << (i ? "," : "") << p.xf[(size_t) i];
    o << "],\"bands\":[";
    for (int i = 0; i < voxatl::kBandCount; ++i) {
        const auto& b = p.bands[(size_t) i];
        o << (i ? "," : "")
          << "{\"freq\":" << b.freq << ",\"q\":" << b.q << ",\"gain\":" << b.gain
          << ",\"thr\":" << b.thr << ",\"ratio\":" << b.ratio << ",\"atk\":" << b.atk
          << ",\"rel\":" << b.rel << ",\"makeup\":" << b.makeup
          << ",\"on\":" << (b.on ? "true" : "false") << '}';
    }
    o << "],";
    o << "\"solo\":" << p.solo << ',';
    o << "\"oversample\":" << p.oversample << ',';
    o << "\"inGain\":" << p.inGain << ',';
    o << "\"outGain\":" << p.outGain << ',';
    o << "\"mix\":" << p.mix << ',';
    o << "\"bypass\":" << (p.bypass ? "true" : "false") << ',';
    o << "\"limiter\":" << (p.limiter ? "true" : "false");
    o << '}';
    return o.str();
}

/* Writes the programs in the shape the worklet's setParams reads, with the
   render length, and prints one case per line: program<TAB>rate<TAB>oversampling.
   The runner iterates that list, so the rates and factors are in
   FactoryPresetParams.h once rather than in this file and the shell separately. */
int writeCases(const char* path) {
    std::ofstream out(path);
    if (!out) { std::fprintf(stderr, "cannot write %s\n", path); return 2; }
    out << "{\n  \"seconds\": " << voxatl::test::kRenderSeconds << ",\n  \"programs\": {";
    bool first = true;
    for (const auto& preset : voxatl::factoryPresets()) {
        voxatl::ChainParams p;
        std::string error;
        if (!voxatl::test::factoryParamsFor(preset, p, error)) {
            std::fprintf(stderr, "%s\n", error.c_str());
            return 2;
        }
        out << (first ? "\n    " : ",\n    ") << '"' << jsonEscape(preset.name) << "\": "
            << paramsJson(p);
        first = false;
        // the same loop prints the matrix the runner iterates: one listing, so a
        // program cannot be in the file and missing from the cases, or the reverse
        for (double rate : voxatl::test::kRenderRates)
            for (int os : voxatl::test::kRenderOversampling)
                std::printf("%s\t%ld\t%d\n", preset.name, std::lround(rate), os);
    }
    out << "\n  }\n}\n";
    return 0;
}

} // namespace

int main(int argc, char** argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: render_compare <dir> [profile]\n"
                             "       render_compare <dir> --preset <name> <rate> <os>\n"
                             "       render_compare --write-cases <file>\n");
        return 2;
    }
    if (std::string(argv[1]) == "--write-cases") {
        if (argc < 3) { std::fprintf(stderr, "render_compare: --write-cases needs a file\n"); return 2; }
        return writeCases(argv[2]);
    }

    const std::string dir = argv[1];
    std::string profile = "default";
    std::string preset;
    double sr = 48000.0;
    int oversampling = 0;

    for (int i = 2; i < argc; ++i) {
        const std::string arg = argv[i];
        if (arg == "--preset") {
            if (i + 3 >= argc) {
                std::fprintf(stderr, "render_compare: --preset needs a name, a rate and an oversampling factor\n");
                return 2;
            }
            preset = argv[++i];
            sr = std::atof(argv[++i]);
            oversampling = std::atoi(argv[++i]);
        } else {
            profile = arg;
        }
    }

    const auto input = load(dir + "/input.txt");
    const auto web = load(dir + "/web.txt");
    if (!input.ok || !web.ok) { std::printf("missing or empty render files in %s\n", dir.c_str()); return 1; }
    if (input.left.size() != web.left.size()) {
        std::printf("input has %.0f frames but the web render has %.0f\n",
                    double(input.left.size()), double(web.left.size()));
        return 1;
    }

    constexpr int block = 128;               // the worklet's render quantum
    const int frames = int(input.left.size());

    voxatl::ChainParams params;               // the panel's defaults
    std::string label = profile;
    if (!preset.empty()) {
        if (sr <= 0.0 || (oversampling != 1 && oversampling != 2 && oversampling != 4)) {
            std::fprintf(stderr, "render_compare: a rate and 1, 2 or 4 for the oversampling factor\n");
            return 2;
        }
        const auto& presets = voxatl::factoryPresets();
        const auto it = std::find_if(presets.begin(), presets.end(),
                                     [&](const auto& p) { return preset == p.name; });
        if (it == presets.end()) {
            std::fprintf(stderr, "render_compare: no factory program named '%s'\n", preset.c_str());
            return 2;
        }
        std::string error;
        if (!voxatl::test::factoryParamsFor(*it, params, error)) {
            std::fprintf(stderr, "%s\n", error.c_str());
            return 2;
        }
        params.oversample = oversampling;

        label = preset + " @" + std::to_string(int(std::lround(sr))) + " Hz, "
              + std::to_string(oversampling) + "x";
    } else {
        // One stage at a time, so a mismatch points at it rather than at the
        // chain. An unknown name is an error: falling back to the defaults would
        // compare the panel with itself and pass without testing the profile the
        // runner asked for.
        if (profile == "bypass") params.bypass = true;
        else if (profile == "nopitch") params.pitchOn = false;
        else if (profile == "noformant") params.formantOn = false;
        else if (profile == "nostrength") params.strength = 0.0f;
        else if (profile == "nobands") { params.pitchOn = false; for (auto& b : params.bands) b.on = false; }
        else if (profile == "nomb") { params.pitchOn = false; params.mbOn = false; }
        else if (profile == "bare") { params.pitchOn = false; params.deessOn = false; params.mbOn = false; }
        else if (profile != "default") {
            std::fprintf(stderr, "render_compare: no diagnostic profile named '%s'\n", profile.c_str());
            return 2;
        }
    }

    voxatl::VoiceChain chain;
    chain.prepare(sr, block);
    chain.setParams(params);

    std::vector<float> outL(input.left), outR(input.right);
    for (int start = 0; start < frames; start += block) {
        const int n = start + block <= frames ? block : frames - start;
        chain.process(outL.data() + start, outR.data() + start, n);
    }

    // The two implementations use different libm and JS double/float rounding;
    // 2e-4 is -74 dBFS — around 63 dB below the 0.27 peak these programs render —
    // and keeps the comparison honest without making a last-bit difference a
    // release failure.
    constexpr double tolerance = 2.0e-4;

    double maxDiff = 0.0, sumSq = 0.0;
    double webEnergy = 0.0, pluginEnergy = 0.0, webPeak = 0.0, pluginPeak = 0.0;
    size_t maxAt = 0, over = 0;
    for (int i = 0; i < frames; ++i) {
        for (int c = 0; c < 2; ++c) {
            const double ref = c == 0 ? web.left[(size_t) i] : web.right[(size_t) i];
            const double got = c == 0 ? outL[(size_t) i] : outR[(size_t) i];
            const double d = std::abs(got - ref);
            sumSq += d * d;
            if (d > maxDiff) { maxDiff = d; maxAt = (size_t) i; }
            if (d > tolerance) ++over;
        }
        webEnergy += double(web.left[(size_t) i]) * web.left[(size_t) i]
                   + double(web.right[(size_t) i]) * web.right[(size_t) i];
        pluginEnergy += double(outL[(size_t) i]) * outL[(size_t) i]
                      + double(outR[(size_t) i]) * outR[(size_t) i];
        webPeak = std::max(webPeak, double(std::max(std::abs(web.left[(size_t) i]),
                                                   std::abs(web.right[(size_t) i]))));
        pluginPeak = std::max(pluginPeak, double(std::max(std::abs(outL[(size_t) i]),
                                                         std::abs(outR[(size_t) i]))));
    }

    // One line per case, so the runner needs nothing else to decide whether the
    // two chains still agree. Everything below it exists only for a mismatch.
    if (over == 0) {
        std::printf("PASS %s: %d frames, max |plug-in - web| %.3e\n",
                    label.c_str(), frames, maxDiff);
        return 0;
    }

    std::printf("FAIL %s: %zu of %d samples over %.0e, max |plug-in - web| %.3e at frame %zu\n",
                label.c_str(), over, frames * 2, tolerance, maxDiff, maxAt);
    std::printf("  rms: web %.6f, plug-in %.6f (%.2f dB)  peaks: %.4f / %.4f  difference rms %.3e\n",
                std::sqrt(webEnergy / (2.0 * frames)),
                std::sqrt(pluginEnergy / (2.0 * frames)),
                20.0 * std::log10(std::max(1e-12, std::sqrt(pluginEnergy / std::max(1e-12, webEnergy)))),
                webPeak, pluginPeak, std::sqrt(sumSq / (2.0 * frames)));

    // say whether a timing offset explains the difference
    long bestLag = 0;
    double bestCorr = -2.0;
    for (long lag = -1024; lag <= 1024; lag += 1) {
        double xy = 0.0, xx = 0.0, yy = 0.0;
        for (int i = 2048; i < frames - 2048; ++i) {
            const long j = i + lag;
            if (j < 0 || j >= frames) continue;
            const double x = outL[(size_t) i], y = web.left[(size_t) j];
            xy += x * y; xx += x * x; yy += y * y;
        }
        if (xx <= 0.0 || yy <= 0.0) continue;
        const double corr = xy / std::sqrt(xx * yy);
        if (corr > bestCorr) { bestCorr = corr; bestLag = lag; }
    }
    std::printf("  best alignment: plug-in lags the web render by %ld samples (correlation %.6f)\n",
                bestLag, bestCorr);
    std::printf("  first mismatches:\n");
    int shown = 0;
    for (int i = 0; i < frames && shown < 8; ++i) {
        const double d0 = std::abs(outL[(size_t) i] - web.left[(size_t) i]);
        const double d1 = std::abs(outR[(size_t) i] - web.right[(size_t) i]);
        if (std::max(d0, d1) > tolerance) {
            std::printf("    frame %d  L %.9g vs %.9g   R %.9g vs %.9g\n", i,
                        outL[(size_t) i], web.left[(size_t) i],
                        outR[(size_t) i], web.right[(size_t) i]);
            ++shown;
        }
    }

    {   // the plug-in's render beside the reference, so both can be heard
        std::ofstream outFile(dir + "/plugin.txt");
        for (int i = 0; i < frames; ++i)
            outFile << outL[(size_t) i] << " " << outR[(size_t) i] << "\n";
    }
    return 1;
}
