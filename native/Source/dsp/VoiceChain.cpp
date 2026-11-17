#include "VoiceChain.h"

#include <algorithm>
#include <cmath>

namespace voxatl {

void VoiceChain::prepare(double sampleRate, int maxBlockSize) {
    sr = sampleRate;
    maxBlock = std::max(1, maxBlockSize);

    detector = PitchDetector(sr);
    shifter = PitchShifter(sr);
    deesser.prepare(sr);
    formant.prepare(sr);
    multiband.prepare(sr);
    tuner.reset();

    dryL.assign(drySize, 0.0f);
    dryR.assign(drySize, 0.0f);
    dryIdx = 0;

    // K-weighting for the short-term loudness readout (BS.1770), derived at the
    // running sample rate instead of a hard-coded 48 kHz table
    for (int c = 0; c < 2; ++c) {
        kStage1[(size_t) c].setHighShelf(1681.974450955533, sr, 3.999843853973347, 0.7071752369554196);
        kStage2[(size_t) c].setHighpass(38.13547087602444, sr, 0.5003270373238773);
    }
    kRing.fill(0.0f);
    kRingN.fill(0.0f);
    kPos = 0;
    kEnergy = 0.0f;
    kCount = 0;
    kBlock = 0.0f;
    lufs = -70.0f;

    // force every configure path to run on the next setParams()
    cachedPitchOn = -1;
    cachedLatencyMode = -1;
    cachedInGain = 999.0f;
    cachedOutGain = 999.0f;
    cachedMix = -1.0f;
    cachedOversample = 0;
    cachedFormantOn = true;

    gainSmooth = float(1.0 - std::exp(-1.0 / (0.008 * sr)));
    gainSnapped = false;

    prepared = true;
    configureOversampling(current.oversample);
    setParams(current);
    reset();
}

void VoiceChain::reset() {
    detector.reset();
    shifter.reset();
    shifter.snapToTargets();
    deesser.reset();
    deesser.resetTracking();
    formant.reset();
    multiband.reset();
    for (auto& pair : peq)
        for (auto& b : pair) b.reset();
    tuner.reset();
    chroma.fill(0.0f);
    for (auto& s : kStage1) s.reset();
    for (auto& s : kStage2) s.reset();
    kRing.fill(0.0f);
    kRingN.fill(0.0f);
    kEnergy = 0.0f;
    kCount = 0;
    kBlock = 0.0f;
    lufs = -70.0f;
    for (auto& ring : up)
        for (auto& u : ring) u.reset();
    for (auto& ring : down)
        for (auto& d : ring) d.reset();
    if (!dryL.empty()) {
        std::fill(dryL.begin(), dryL.end(), 0.0f);
        std::fill(dryR.begin(), dryR.end(), 0.0f);
    }
    dryIdx = 0;
    limGain = 1.0f;
    limGr = 0.0f;
    inGainLin = inGainT;
    outGainLin = outGainT;
    mixW = mixT;
    gainSnapped = true;
    inPeak = outPeak = 0.0f;
    f0 = 0.0f;
    conf = 0.0f;
    sinceAnal = 0;
    dropHops = 0;
    sinceTelemetry = 0;
    telem = Telemetry {};
}

void VoiceChain::configureOversampling(int newOs) {
    os = newOs >= 4 ? 4 : (newOs >= 2 ? 2 : 1);
    for (auto& ring : up)
        for (auto& u : ring) u.reset();
    for (auto& ring : down)
        for (auto& d : ring) d.reset();
    // the compressor runs at the oversampled rate, so its crossovers and its
    // envelope times have to be derived from it — the worklet configures it with
    // sr * os. Preparing it at the base rate made every band sit at half the
    // intended frequency and every attack/release twice as fast, which is 5 dB
    // of gain reduction the plug-in never applied.
    multiband.prepare(sr * double(os));
    multiband.configure(current);
}

void VoiceChain::setParams(const ChainParams& p) {
    current = p;

    deesser.configure(p.deessFreq, p.deessThr, p.deessRange, 0.4, 55.0, p.deessOn, p.deessListen);

    if (p.oversample != cachedOversample) {
        cachedOversample = p.oversample;
        configureOversampling(p.oversample);
    }

    multiband.configure(p);

    // static parametric bells, before the compressor; a 0 dB bell is skipped
    for (int i = 0; i < 4; ++i) {
        const BandParams& b = p.bands[(size_t) i];
        peq[0][(size_t) i].setPeaking(b.freq, sr, b.q, b.gain);
        peq[1][(size_t) i].setPeaking(b.freq, sr, b.q, b.gain);
        peqOn[(size_t) i] = b.on && std::fabs(b.gain) > 0.01f;
    }

    formantActive = p.formantOn;
    formantSemis = clampf(p.formantSemis, -12.0f, 12.0f);
    // the de-esser's sibilance bands ride the formant stage's frame spectrum
    // while it runs, and fall back to its own biquads when it does not
    deesser.setShared(formantActive);
    formant.setSink(formantActive ? &deesser : nullptr);
    if (!formantActive && cachedFormantOn != formantActive) formant.reset();
    cachedFormantOn = formantActive;

    inGainT = float(dbToGain(clampd(p.inGain, -24.0, 24.0)));
    outGainT = float(dbToGain(clampd(p.outGain, -24.0, 24.0)));
    mixT = clampf(p.mix / 100.0f, 0.0f, 1.0f);
    // the first setting after prepare()/reset() is where the chain starts; every
    // later one is a target the sample loop slides towards (8 ms, as in Multiband)
    if (!gainSnapped) {
        inGainLin = inGainT;
        outGainLin = outGainT;
        mixW = mixT;
        gainSnapped = true;
    }

    const int lat = p.latencyMode == 0 ? 512 : (p.latencyMode == 2 ? 2048 : 1024);
    shifter.setGrain(std::round(lat * (sr / 48000.0)));
    latencyOut.store(targetLatency(sr, p.latencyMode, formantActive), std::memory_order_relaxed);
    hop = int(std::round(512.0 * (sr / 48000.0)));
    if (cachedLatencyMode == -1) shifter.snapToTargets();
    cachedLatencyMode = p.latencyMode;
    cachedPitchOn = p.pitchOn ? 1 : 0;
    cachedInGain = p.inGain;
    cachedOutGain = p.outGain;
    cachedMix = p.mix;

    telem.oversample = os;
}

int VoiceChain::targetLatency(double sampleRate, int latencyMode, bool formantOn) {
    const double frames = latencyMode == 0 ? 512.0 : (latencyMode == 2 ? 2048.0 : 1024.0);
    const double grain = PitchShifter::clampGrain(std::round(frames * (sampleRate / 48000.0)));
    return int(std::lround(grain + 1.0 + (formantOn ? FormantStage::frameFor(sampleRate) : 0.0)));
}

void VoiceChain::runMultiband(float l, float r) {
    if (os == 1) {
        multiband.processFrame(l, r);
        osL = multiband.outL;
        osR = multiband.outR;
        return;
    }
    auto& uL = up[0];
    auto& uR = up[1];
    if (os == 2) {
        uL[0].process(l);
        uR[0].process(r);
        const float l0 = uL[0].o0, l1 = uL[0].o1;
        const float r0 = uR[0].o0, r1 = uR[0].o1;
        multiband.processFrame(l0, r0);
        const float aL = multiband.outL, aR = multiband.outR;
        multiband.processFrame(l1, r1);
        const float bL = multiband.outL, bR = multiband.outR;
        osL = down[0][0].process(aL, bL);
        osR = down[1][0].process(aR, bR);
        return;
    }
    // 4x
    uL[0].process(l);
    uR[0].process(r);
    const float p0 = uL[0].o0, p1 = uL[0].o1;
    const float q0 = uR[0].o0, q1 = uR[0].o1;
    uL[1].process(p0);
    const float l0 = uL[1].o0, l1 = uL[1].o1;
    uL[1].process(p1);
    const float l2 = uL[1].o0, l3 = uL[1].o1;
    uR[1].process(q0);
    const float r0 = uR[1].o0, r1 = uR[1].o1;
    uR[1].process(q1);
    const float r2 = uR[1].o0, r3 = uR[1].o1;
    li = {l0, l1, l2, l3};
    ri = {r0, r1, r2, r3};
    for (int i = 0; i < 4; ++i) {
        multiband.processFrame(li[(size_t) i], ri[(size_t) i]);
        oL[(size_t) i] = multiband.outL;
        oR[(size_t) i] = multiband.outR;
    }
    const float tL0 = down[0][1].process(oL[0], oL[1]);
    const float tL1 = down[0][1].process(oL[2], oL[3]);
    const float tR0 = down[1][1].process(oR[0], oR[1]);
    const float tR1 = down[1][1].process(oR[2], oR[3]);
    osL = down[0][0].process(tL0, tL1);
    osR = down[1][0].process(tR0, tR1);
}

void VoiceChain::process(float* left, float* right, int numSamples) {
    if (!prepared) return;
    const ChainParams& p = current;
    const double hopSec = hop / sr;
    const int dryMask = drySize - 1;
    const bool pitchOn = p.pitchOn;
    const auto mask = p.mask();

    for (int i = 0; i < numSamples; ++i) {
        float l = left[i];
        float r = right[i];
        if (!std::isfinite(l)) l = 0.0f;
        if (!std::isfinite(r)) r = 0.0f;

        inGainLin += gainSmooth * (inGainT - inGainLin);
        outGainLin += gainSmooth * (outGainT - outGainLin);
        mixW += gainSmooth * (mixT - mixW);

        l *= inGainLin;
        r *= inGainLin;
        const float inAbs = std::max(std::fabs(l), std::fabs(r));
        if (inAbs > inPeak) inPeak = inAbs;

        // dry path, delayed by the shifter (+ formant) latency so mix and
        // bypass stay aligned with the wet path
        dryL[(size_t) (dryIdx & dryMask)] = l;
        dryR[(size_t) (dryIdx & dryMask)] = r;
        const double di = double(dryIdx)
                        - (shifter.grain + 1.0 + (formantActive ? formant.latency() : 0.0));
        const int di0 = int(std::floor(di));
        const double dfr = di - double(di0);
        const double l0 = dryL[(size_t) (di0 & dryMask)], l1 = dryL[(size_t) ((di0 + 1) & dryMask)];
        const double r0 = dryR[(size_t) (di0 & dryMask)], r1 = dryR[(size_t) ((di0 + 1) & dryMask)];
        const float dL = float(l0 + (l1 - l0) * dfr);
        const float dR = float(r0 + (r1 - r0) * dfr);
        ++dryIdx;

        // ---- pitch analysis at the analysis hop
        detector.push(0.5f * (l + r));
        ++sinceAnal;
        if (sinceAnal >= hop) {
            sinceAnal = 0;
            const PitchResult res = detector.analyse();
            f0 = res.f0;
            conf = res.conf;
            if (res.conf > 0.58f && pitchOn) {
                dropHops = 0;
                tuner.snap(res.f0, mask, p.strength, p.retuneMs, hopSec);
                shifter.setRatio(tuner.currentRatio());
                if (res.conf > 0.7f) {
                    const int pc = ((int(std::lround(tuner.noteFloat)) % 12) + 12) % 12;
                    for (int k = 0; k < 12; ++k) chroma[(size_t) k] *= 0.995f;
                    chroma[(size_t) pc] += res.conf;
                }
            } else if (res.conf > 0.58f) {
                shifter.setRatio(1.0);
                tuner.release(hopSec);
            } else if (dropHops < 7) {
                // brief unvoiced moment inside a note: hold the correction
                // instead of releasing it and gliding back in
                ++dropHops;
            } else {
                tuner.release(hopSec);
                shifter.setRatio(1.0);
            }
            if (!pitchOn) shifter.setRatio(1.0);
        }

        // ---- auto-tune
        if (pitchOn) {
            shifter.process(l, r);
            l = shifter.outL;
            r = shifter.outR;
        }

        // ---- de-esser
        deesser.processFrame(l, r);
        l = deesser.outL;
        r = deesser.outR;

        // ---- formant preservation / shift
        if (formantActive) {
            formant.setFactor(float(std::pow(2.0, formantSemis / 12.0)
                                    / std::max(0.3, pitchOn ? double(shifter.ratio) : 1.0)));
            formant.step(l, r);
            l = formant.outL;
            r = formant.outR;
        }

        // ---- static bells (a 0 dB band is exactly unity: skipped)
        for (int k = 0; k < 4; ++k) {
            if (!peqOn[(size_t) k]) continue;
            l = peq[0][(size_t) k].process(l);
            r = peq[1][(size_t) k].process(r);
        }

        // ---- multiband, oversampled
        runMultiband(l, r);
        l = osL;
        r = osR;

        // ---- safety
        if (!std::isfinite(l) || !std::isfinite(r)) {
            l = r = 0.0f;
            deesser.reset();
            multiband.reset();
        }

        // ---- dry/wet, bypass, output trim, limiter
        if (p.bypass) {
            l = dL;
            r = dR;
        }
        if (mixW < 1.0f) {
            l = l * mixW + dL * (1.0f - mixW);
            r = r * mixW + dR * (1.0f - mixW);
        }
        l *= outGainLin;
        r *= outGainLin;

        if (p.limiter) {
            const float peak = std::max(std::fabs(l), std::fabs(r));
            if (peak > 1.0e-6f) {
                const float tgt = peak > 0.891f ? 0.891f / peak : 1.0f;
                if (tgt < limGain) limGain = tgt;
                else limGain += (1.0f - limGain) * 0.0007f;
            }
            l *= limGain;
            r *= limGain;
            limGr = float(gainToDb(limGain));
        } else {
            limGr = 0.0f;
        }

        l = clampf(l, -1.0f, 1.0f);
        r = clampf(r, -1.0f, 1.0f);

        // K-weighted energy for the short-term loudness reading
        const float kl = kStage2[0].process(kStage1[0].process(l));
        const float kr = kStage2[1].process(kStage1[1].process(r));
        kBlock += kl * kl + kr * kr;

        const float oAbs = std::max(std::fabs(l), std::fabs(r));
        if (oAbs > outPeak) outPeak = oAbs;

        left[i] = l;
        right[i] = r;
    }

    // 3 s short-term loudness over a ring of per-block energies
    const int slot = kPos % int(kRing.size());
    kEnergy += kBlock - kRing[(size_t) slot];
    kRing[(size_t) slot] = kBlock;
    kCount += numSamples - int(kRingN[(size_t) slot]);
    kRingN[(size_t) slot] = float(numSamples);
    ++kPos;
    kBlock = 0.0f;
    const double meanSq = kCount > int(sr * 0.1) ? double(kEnergy) / (double(kCount) * 2.0) : 0.0;
    lufs = meanSq > 1e-12 ? float(std::max(-70.0, -0.691 + 10.0 * std::log10(meanSq))) : -70.0f;

    sinceTelemetry += numSamples;
    if (sinceTelemetry >= 1024) {
        sinceTelemetry = 0;
        updateTelemetry();
    }
}

void VoiceChain::updateTelemetry() {
    deesser.updateBite();
    telem.f0 = f0;
    telem.conf = conf;
    telem.midi = float(tuner.noteFloat);
    telem.note = float(tuner.target);
    telem.cents = float(tuner.cents);
    telem.corr = float(tuner.corrCents);
    telem.ratio = float(shifter.ratio);
    telem.gr = multiband.grDb;
    telem.deessGr = deesser.grDb;
    telem.biteHz = deesser.biteHz;
    telem.sib = deesser.sib;
    telem.inPeak = inPeak;
    telem.outPeak = outPeak;
    telem.limGr = limGr;
    telem.lufs = lufs;
    telem.latencyMs = latencySamples() / float(sr) * 1000.0f;
    telem.oversample = os;

    inPeak *= 0.6f;
    outPeak *= 0.6f;
    for (int k = 0; k < 12; ++k) chroma[(size_t) k] *= 0.94f;
}

} // namespace voxatl
