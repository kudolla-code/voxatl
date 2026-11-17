#pragma once

#include <juce_audio_processors/juce_audio_processors.h>

#include "dsp/VoiceChain.h"

#include <array>
#include <atomic>
#include <unordered_map>

/* The AU and the VST3 are the same object: this processor, driven by the one
   parameter table in dsp/ChainParams.h. Parameter IDs are the browser panel's
   key paths, and units are the panel's units, so a preset saved by the web
   panel can be applied verbatim (see loadBrowserPreset). */
class VoxAtlAudioProcessor : public juce::AudioProcessor,
                             private juce::AudioProcessorValueTreeState::Listener,
                             private juce::AsyncUpdater {
public:
    VoxAtlAudioProcessor();
    ~VoxAtlAudioProcessor() override = default;

    void prepareToPlay(double sampleRate, int samplesPerBlock) override;
    void releaseResources() override;
    bool isBusesLayoutSupported(const BusesLayout& layouts) const override;
    void processBlock(juce::AudioBuffer<float>&, juce::MidiBuffer&) override;

    juce::AudioProcessorEditor* createEditor() override;
    bool hasEditor() const override { return true; }

    const juce::String getName() const override { return "VoxAtl"; }
    bool acceptsMidi() const override { return false; }
    bool producesMidi() const override { return false; }
    bool isMidiEffect() const override { return false; }
    double getTailLengthSeconds() const override { return 0.1; }

    /* The programs a host lists. A stub that returns one program named Default
       leaves Logic's preset menu and the VST3 program list empty, so these read
       the factory table in Source/FactoryPresets.h: each program resets every
       parameter and then applies its own values, which makes it a complete
       state rather than a patch on whatever preceded it. */
    int getNumPrograms() override;
    int getCurrentProgram() override;
    void setCurrentProgram(int) override;
    const juce::String getProgramName(int) override;
    void changeProgramName(int, const juce::String&) override;

    void getStateInformation(juce::MemoryBlock& destData) override;
    void setStateInformation(const void* data, int sizeInBytes) override;

    /* The browser panel's preset JSON (src/app.js `params`) maps onto this
       plugin's parameters one-for-one: nested objects become dotted IDs, and
       `mask`, `cue`, `cueOn` and `monitor` are ignored because they are derived
       or belong to the panel's monitoring aids.

       The shape is versioned: `formatVersion` says which one a file was written
       in. A file without the field predates it and is version 1 — the shape the
       panel has always written, which the loader reads with the same rules. A
       file from a newer shape is refused before a value is applied, because a
       name it does not know may mean something else by a value it does. */
    static constexpr int presetFormatVersion = 2;

    /* A parsed preset brought up to the shape this build reads, before any value
       is applied, so the loader reads one shape rather than a history of them.
       Version 1 is what the panel writes: no `formatVersion` field, and the keys
       it derives (mask) or keeps for its own monitoring (cue, cueOn, monitor)
       stored beside the values. Upgrading drops those and stamps the version;
       it does not touch a value, because a migration that guessed at what a
       number meant is where a preset would change sound between builds without
       anyone noticing. Versions newer than this build are refused before this
       is called, not migrated down. */
    static juce::var migratePreset(const juce::var& document, int fromVersion);
    bool loadBrowserPreset(const juce::String& json, juce::String& error);
    juce::String browserPresetJson() const;

    juce::AudioProcessorValueTreeState& state() { return apvts; }
    void resetToDefaults();

    /* A copy the caller owns: the audio thread writes the meters while an editor
       reads them, so handing out a reference would be a race. The writer only
       takes the lock when it is free — the audio thread must never wait — and
       the reader takes a consistent copy. */
    voxatl::Telemetry telemetry() const;

    /* The most recent output samples, for the editor's analyser. The audio
       thread overwrites a power-of-two ring without locking, and a reader takes
       the newest window; a display needs recent samples, not a consistent
       snapshot of one instant. */
    static constexpr int scopeSize = 4096;
    void copyScope(float* dest, int count) const;

    /* The rate prepareToPlay was given. AudioProcessor::getSampleRate() only
       answers once the host has told it, which some hosts do not before the
       editor is opened; this one is set whenever the chain is prepared. */
    double sampleRateNow() const { return currentSampleRate.load(std::memory_order_relaxed); }

    static juce::StringArray parameterIds();

private:
    void parameterChanged(const juce::String& id, float newValue) override;
    void handleAsyncUpdate() override;
    void publishTelemetry();
    void updateLatency();
    void pullParams();
    float raw(const char* id) const;
    bool rawBool(const char* id) const;

    /* pullParams() runs once a block. It used to reach each value by building
       the ID — `bands.3.thr` — and finding it in the hash map, which cost a
       juce::String and a std::string per band per block: 72 allocations a
       callback, each one a malloc that can wait behind another thread and be
       heard as a dropout. The pointers are resolved once, in the constructor;
       from then on the audio thread only loads them. */
    struct RtParams {
        std::atomic<float>* pitchOn {};
        std::atomic<float>* key {};
        std::atomic<float>* scale {};
        std::atomic<float>* strength {};
        std::atomic<float>* retuneMs {};
        std::atomic<float>* formantOn {};
        std::atomic<float>* formantSemis {};
        std::atomic<float>* latencyMode {};
        std::atomic<float>* deessOn {};
        std::atomic<float>* deessFreq {};
        std::atomic<float>* deessThr {};
        std::atomic<float>* deessRange {};
        std::atomic<float>* deessListen {};
        std::atomic<float>* mbOn {};
        std::atomic<float>* solo {};
        std::array<std::atomic<float>*, voxatl::kCrossoverCount> xf {};
        struct Band {
            std::atomic<float>* freq {};
            std::atomic<float>* q {};
            std::atomic<float>* gain {};
            std::atomic<float>* thr {};
            std::atomic<float>* ratio {};
            std::atomic<float>* atk {};
            std::atomic<float>* rel {};
            std::atomic<float>* makeup {};
            std::atomic<float>* on {};
        };
        std::array<Band, voxatl::kBandCount> bands {};
        std::atomic<float>* oversample {};
        std::atomic<float>* inGain {};
        std::atomic<float>* outGain {};
        std::atomic<float>* mix {};
        std::atomic<float>* bypass {};
        std::atomic<float>* limiter {};
    };
    void cacheRtParams();
    /* One load, no allocation, and a pointer that was not found reads as zero
       exactly as the map lookup did before. */
    static float valueOf(const std::atomic<float>* p) {
        return p != nullptr ? p->load(std::memory_order_relaxed) : 0.0f;
    }
    void setParameterValue(const juce::String& id, float value);
    void flattenVar(const juce::var& v, const juce::String& prefix,
                    std::vector<std::pair<juce::String, juce::var>>& out) const;

    juce::AudioProcessorValueTreeState apvts;
    std::unordered_map<std::string, std::atomic<float>*> pointers;
    RtParams rt;
    int currentProgram {0};

    voxatl::VoiceChain chain;
    voxatl::ChainParams pending {};
    std::atomic<bool> paramsDirty {true};
    std::atomic<double> currentSampleRate {0.0};
    /* mono hosts get the chain run on both sides; this is the copy, sized once
       in prepareToPlay so processBlock never allocates */
    juce::AudioBuffer<float> monoScratch;
    std::array<std::atomic<float>, scopeSize> scopeRing {};
    std::atomic<int> scopePos {0};
    mutable juce::SpinLock telemLock;
    voxatl::Telemetry telemSnapshot {};

    JUCE_DECLARE_NON_COPYABLE_WITH_LEAK_DETECTOR(VoxAtlAudioProcessor)
};
