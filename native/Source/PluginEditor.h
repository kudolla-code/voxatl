#pragma once

#include <juce_gui_extra/juce_gui_extra.h>

#include "PluginProcessor.h"
#include "dsp/FFT.h"

#include <array>
#include <atomic>
#include <memory>
#include <vector>

/* The plug-in editor is the web panel. Same top bar, same six sections in the
   panel's order and proportions, and the same three live displays — spectrum
   analyser, EQ response, pitch roll — fed from the chain instead of from a Web
   Audio graph. Palette, gradients and axis ranges come from the panel's own
   sources (styles/app.css and the displays in src/ui), so the two read as one
   product. */
class VoxAtlAudioProcessorEditor : public juce::AudioProcessorEditor,
                                   private juce::Timer {
public:
    explicit VoxAtlAudioProcessorEditor(VoxAtlAudioProcessor&);
    ~VoxAtlAudioProcessorEditor() override;

    void paint(juce::Graphics&) override;
    void resized() override;

    /* the EQ display's last spectrum frame: bin columns taken, points drawn —
       so a test can tell a smooth spectrum from a jagged one */
    juce::Point<int> eqSpectrumGeometry() const;
    /* what the last spectrum frame's simplification cost and what the stroke it
       feeds cost, in ms */
    juce::Point<float> eqSpectrumCosts() const;
    /* what the LOG chip writes out, built without touching a clipboard so it can
       be read in a session that has no pasteboard */
    juce::String clipboardReport(int* logLines = nullptr) const;
    /* The screen the window is fitted to. A build machine has no display at all,
       and the audit still has to check the fitting, so it can stand one in: the
       arithmetic that picks the opening size is the same code either way. */
    static void setStandInScreen(juce::Rectangle<int> userArea,
                                 juce::Rectangle<int> totalArea, double scale);
    static void clearStandInScreen();
    /* the usable area the editor would fit itself to, empty when there is none */
    static juce::Rectangle<int> fittingScreen();
    /* the wordmark's microcopy, version included — the exact string the header
       draws — the width it needs in the header's own font, and the box it is
       drawn into (grid coordinates, so a test can look at those pixels) */
    static juce::String headerMicrocopy();
    static int headerMicrocopyWidth();
    static juce::Rectangle<int> headerMicrocopyBox();
    /* the VOCAL SUITE caption the microcopy sits under, in the same coordinates */
    static juce::Rectangle<int> headerSuiteBox();
    /* the ink the microcopy is set in, so a test can hold the tint on the plate
       as well as the words: readable text in the wrong colour is still wrong */
    static juce::Colour headerMicrocopyColour();
    /* the gold the VOCAL SUITE caption is set in, held to the palette the same way */
    static juce::Colour headerSuiteColour();
    /* the ink the SR / OS / latency badges are set in, and the box each sits in
       (grid coordinates), so the audit can hold all three to the palette */
    static juce::Colour headerChipColour();
    /* the hairline that frames those badges, held to the palette as well: it is a
       1 px stroke at 40%, so the text reading steps straight over it */
    static juce::Colour headerChipBorderColour();
    static juce::Rectangle<int> headerChipBox(int index);
    /* the EQ window's grab points in the editor's own coordinates, the six band
       nodes and the five crossover ticks, with the drags the mouse itself makes */
    static constexpr int kEqHandles = 6;
    juce::Point<float> eqHandlePoint(int index) const;
    juce::Point<float> eqCrossoverPoint(int index) const;
    /* the calls the mouse makes: a press takes a node, each drag step moves it,
       and the release closes the gesture the first step opened. A press with no
       step between it and the release moves nothing, so it tells the host
       nothing — a click that only picks a band sends no empty begin/end pair. */
    /* the one way the band is chosen: the chips and the curve's nodes both come
       through here, so the face, the readout and the SOLO switch agree */
    void selectEqBand(int index);
    void eqPressHandle(int index);
    void eqPressCrossover(int index);
    void eqDragHandle(int index, juce::Point<float> to);
    void eqDragCrossover(int index, juce::Point<float> to);
    void eqNudgeQ(int index, int direction);
    void eqDoubleClickHandle(int index);
    void eqEndDrag();
    int eqSelection() const;
    /* the distance-test budget that frame was given, and what it spent */
    juce::Point<int> eqSpectrumTests() const;
    /* One turn of the editor's timer: the analyser's FFT and its per-turn
       smoothing, the meters and the readouts. A snapshot of a driven analyser
       needs a known number of turns; waiting on the timer thread gave a loaded
       machine fewer than an idle one, and the trace is eased per turn. */
    void tickNow();

private:
    /* SPECTRUM / ANALYSER: a 1024-point FFT of the chain's output on the
       panel's log frequency axis, with its four band zones and the crossover
       lines the multiband splits fall on. */
    struct Scope : juce::Component {
        explicit Scope(VoxAtlAudioProcessor& p);
        void tick();
        void paint(juce::Graphics&) override;
        /* the bin's level in dB at a frequency, for the EQ's spectrum overlay */
        float levelAt(double hz) const;

        VoxAtlAudioProcessor& proc;
        voxatl::FFT fft { 1024 };
        std::array<float, 1024> window {};
        std::vector<float> re, im;
        std::array<float, 512> bins {};
        float sampleRate {48000.0f};
        bool silent {true};
    };

    /* DYNAMIC EQ: the summed response of the six band bells over the analyser's
       bins, with a node per band and the five crossover ticks. */
    struct EqCurve : juce::Component {
        EqCurve(VoxAtlAudioProcessor& p, Scope& s);
        void paint(juce::Graphics&) override;
        /* the frame, the dB rows and the frequency ticks never change between
           frames: they are painted once into an image at the display's density
           and blitted, leaving only the spectrum, curve, bells and nodes live */
        void resized() override { gridCache = {}; spectrumSr = -1.0f; }
        void paintGrid(juce::Graphics&);
        void refreshGrid();
        /* the spectrum's bins sit on fixed log-frequency columns: their x and
           whether they are in range depend only on the size and sample rate, so
           they are worked out once and the path is rebuilt from them, reusing
           its storage, with only the level of each bin changing per frame */
        void refreshSpectrumColumns(float sr);
        /* Ramer-Douglas-Peucker with a work budget: returns the distance tests
           it actually spent, so the caller can price the simplification */
        static int simplifyPolyline(const juce::Point<float>* points, int count, float tolerance,
                                    char* keep, int budget);
        /* what the simplification may cost this frame: half the previous frame's
           stroke, converted into distance tests at the measured price per test */
        int spectrumBudget(int count) const;
        double responseAt(double hz) const;

        /* The curve is redrawn thirty times a second, and looking a parameter up
           by name built four juce::Strings per band per resample point — some
           thousands of allocations a frame. The pointers are bound once here and
           the paint path only loads them. */
        struct BandPointers {
            const std::atomic<float>* on {nullptr};
            const std::atomic<float>* gain {nullptr};
            const std::atomic<float>* freq {nullptr};
            const std::atomic<float>* q {nullptr};
        };
        void bindParameters();

        /* ---- direct manipulation. The six band nodes and the five crossover
           ticks are grabbed in the window, and the face follows whatever is
           grabbed instead of having to be picked first. These are the calls the
           mouse makes, so the audit can drive a drag without synthesising
           events — what it exercises is the path a hand takes. */
        juce::Point<float> handlePoint(int index) const;      // 0..5 bands
        juce::Point<float> crossoverPoint(int index) const;   // 0..4 splits
        void dragHandle(int index, juce::Point<float> to);
        void dragCrossover(int index, juce::Point<float> to);
        void nudgeQ(int index, int direction);
        void pick(int selection);
        int hitHandle(juce::Point<float>) const;
        int hitCrossover(juce::Point<float>) const;
        void mouseDown(const juce::MouseEvent&) override;
        void mouseDrag(const juce::MouseEvent&) override;
        void mouseUp(const juce::MouseEvent&) override;
        void mouseMove(const juce::MouseEvent&) override;
        void mouseDoubleClick(const juce::MouseEvent&) override;
        void doubleClickHandle(int index);
        void mouseWheelMove(const juce::MouseEvent&, const juce::MouseWheelDetails&) override;
        void setParamValue(const juce::String& id, float value);

        /* A drag of a band node or a crossover tick is one edit as far as the host
           is concerned. The gesture opens on the first step that moves the values
           and closes when the hand lets go, so undo, automation and a control
           surface record one move rather than one entry per mouse step — the
           sliders get this from JUCE's SliderAttachment, and this face writes its
           parameters directly and so has to say it itself. Opening on the move
           rather than on the press leaves a click that only picks a band with
           nothing to report. */
        void openGesture(const juce::String& id);
        void beginBandGesture(int index);
        void beginCrossoverGesture(int index);
        void endDragGesture();
        /* one complete change, as a wheel notch or a double-click makes */
        void setOnce(const juce::String& id, float value);
        /* the mouse's own split: a press records what the hand holds, a drag step
           opens the gesture and moves the values, the release closes it */
        void takeHandle(int index);
        void takeCrossover(int index);
        void dragFrom(int index, juce::Point<float> to);
        void crossoverFrom(int index, juce::Point<float> to);
        ~EqCurve() override;

        /* the editor's face follows this: the selection is the band's index */
        std::function<void(int)> onPick;
        int dragKind {-1};   // 0 = a band node, 2 = a crossover tick
        int dragIndex {-1};
        /* the parameters this drag has opened a gesture on, so mouseUp closes
           exactly those and nothing else */
        std::vector<juce::RangedAudioParameter*> dragging;

        VoxAtlAudioProcessor& proc;
        Scope& scope;
        std::array<BandPointers, 6> band {};
        std::array<const std::atomic<float>*, 5> crossover {};
        juce::Image gridCache;
        static constexpr int kSpectrumBins = 512;
        std::array<float, (size_t) kSpectrumBins> spectrumX {};
        std::array<bool, (size_t) kSpectrumBins> spectrumIn {};
        /* last frame's spectrum geometry: how many columns the analyser gave
           and how many the simplifier kept, so a test can check that a jagged
           frame is drawn from more points than a smooth one */
        int spectrumColumns { 0 };
        int spectrumKept { 0 };
        int spectrumBudgetGiven { 0 };
        int spectrumTestsSpent { 0 };
        /* moving averages of the two costs this decision is made from, in ms */
        double spectrumSimplifyMs { 0.0 };
        double spectrumStrokeMs { 0.0 };
        std::array<juce::Point<float>, (size_t) kSpectrumBins> spectrumPoints {};
        std::array<char, (size_t) kSpectrumBins> spectrumKeep {};
        float spectrumSr { -1.0f };
        juce::Path spectrum;
        int selected {0};   // 0..5 bands
        float sampleRate {48000.0f};
    };

    /* The six band chips from the panel's `.eq-chips`: a dot in the band's colour
       and its name, the selected one ringed in that colour. They stand in for the
       BAND menu — one click names the band, and the face and the curve's readout
       follow it. */
    struct BandChips : juce::Component {
        BandChips();
        void setSelection(int index);
        int selection() const { return selected; }
        int rowWidth() const;
        std::function<void(int)> onPick;
        void paint(juce::Graphics&) override;
        void mouseDown(const juce::MouseEvent&) override;
        juce::Rectangle<int> chipAt(int index) const;
        int selected {0};
    };

    /* PITCH ROLL: the sung pitch and the chain's target over the last 12 s. */
    struct PitchRoll : juce::Component {
        explicit PitchRoll(VoxAtlAudioProcessor& p);
        void push(const voxatl::Telemetry& t);
        void paint(juce::Graphics&) override;

        VoxAtlAudioProcessor& proc;
        static constexpr int ticks = 360;   // 30 Hz for 12 s
        std::array<float, ticks> sung {};
        std::array<float, ticks> target {};
        int pos {0}, filled {0};
    };

    /* LOCK LOG: the panel's dialog. Every new target the chain settles on is
       one row — when it happened, the note, the correction at that moment and
       the interval it moved. */
    struct LockRow {
        juce::String time, note, cents, interval;
    };

    struct LockLog : juce::Component {
        void paint(juce::Graphics&) override;
        void add(const LockRow& row);
        void clear();
        juce::TextButton clearButton {"CLEAR"}, closeButton {"CLOSE"};
        std::vector<LockRow> rows;
    };

    void timerCallback() override;
    void addKnob(const juce::String& id, const juce::String& label,
                 juce::Rectangle<int> area);
    /* the panel's vertical fader: 18px track, glowing fill, chrome handle */
    void addFader(const juce::String& id, const juce::String& label,
                  juce::Rectangle<int> area, juce::Colour colour, bool face = false);
    void addToggle(const juce::String& id, const juce::String& label,
                   juce::Rectangle<int> area);
    void addChoice(const juce::String& id, const juce::String& label,
                   juce::Rectangle<int> area);
    /* Rewrites the LATENCY menu when the sample rate or KEEP moves, so each mode
       is named by the figure the host is told. */
    void updateChoiceLabels();
    double labelSampleRate {-1.0};
    bool labelFormantOn {true};
    void rebuildFace();
    void setFaceOpen(bool open);
    /* one step on the zoom ladder: the same grid at another size, clamped to the
       resize limits, so the buttons and the grip drive one path */
    void zoomBy(float factor);
    /* The width the rack was left at, kept as a preference rather than session
       state: a host that opens the editor at its default size should still show
       the size this user chose, in any project. */
    void rememberWidth();
    /* The widest rack this screen can show with its title bar still reachable.
       Logic opens the window at the editor's size, and a rack taller than the
       usable screen opens with its top above the menu bar, where it cannot be
       grabbed and moved. */
    int widestOnScreen() const;
    int defaultWidth() const;
    /* One line per size the editor is given, with the window bounds the host
       handed us, so a window that opens somewhere unusable can be reported
       exactly instead of guessed at. */
    void logSize();
    /* One line into the same log, keeping the last 400. */
    void logLine(const juce::String& body);
    /* The last few log lines onto the clipboard, so a report does not need
       Terminal. The chip says COPIED for a moment afterwards. */
    void copyLog();
    /* The static half of the rack is painted once into `chrome` and blitted, and
       only the readouts are repainted on the timer: painting every plate with
       its drop shadow live cost ~88 ms a frame, which a 30 Hz timer cannot
       afford. `paintLive` is the half that moves. */
    void paintChrome(juce::Graphics&);
    void paintLive(juce::Graphics&);
    void refreshChrome();
    void repaintLive();
    juce::Rectangle<int> liveRect(juce::Rectangle<int> design) const;
    /* The layout is written on one grid, 1240x831. Children keep those
       coordinates and this transform is what makes the rack follow the
       editor's size, so a resize is the panel at another size, not a reflow. */
    void applyUiScale();
    void loadBrowserPreset();
    void saveBrowserPreset();
    void logLock(const voxatl::Telemetry& t);
    bool boolValue(const char* id) const;
    void setBool(const char* id, bool on);
    float value(const char* id) const;
    void syncSoloButton();

    class Look;

    VoxAtlAudioProcessor& proc;
    std::unique_ptr<Look> look;
    juce::String lastSizeBody;
    bool sizeLogPending {false};
    int tickCount {0};
    double openedAt {0.0};
    double lastHeartbeat {0.0};

    std::vector<std::unique_ptr<juce::Slider>> sliders;
    std::vector<std::unique_ptr<juce::Label>> sliderLabels;
    /* the attachments own the host gesture as well as the value: SliderAttachment
       opens one on drag start and closes it on release, so dragging a knob or a
       fader reaches the host as one edit rather than a stream of changes */
    std::vector<std::unique_ptr<juce::AudioProcessorValueTreeState::SliderAttachment>> sliderAttachments;
    std::vector<std::unique_ptr<juce::ToggleButton>> toggles;
    std::vector<std::unique_ptr<juce::AudioProcessorValueTreeState::ButtonAttachment>> toggleAttachments;
    std::vector<std::unique_ptr<juce::ComboBox>> combos;
    std::vector<std::unique_ptr<juce::AudioProcessorValueTreeState::ComboBoxAttachment>> comboAttachments;

    // the EQ face is rebuilt whenever the selected band changes
    BandChips chips;
    std::vector<std::unique_ptr<juce::Slider>> faceSliders;
    std::vector<std::unique_ptr<juce::Label>> faceLabels;
    std::vector<std::unique_ptr<juce::AudioProcessorValueTreeState::SliderAttachment>> faceAttachments;
    std::unique_ptr<juce::ToggleButton> faceOn;
    std::unique_ptr<juce::AudioProcessorValueTreeState::ButtonAttachment> faceOnAttachment;
    /* the compressor's own switches live in the EQ header with the band face,
       not in ENGINE: the multiband is part of the EQ section */
    std::unique_ptr<juce::ToggleButton> mbOn;
    std::unique_ptr<juce::AudioProcessorValueTreeState::ButtonAttachment> mbOnAttachment;
    juce::TextButton soloButton {"SOLO"};

    juce::TextButton loadButton {"LOAD"}, saveButton {"SAVE"}, resetButton {"RESET"};
    juce::TextButton engageButton {"ENGAGE"}, stopButton {"STOP"};
    /* the fallback for a host that hides the corner grip */
    juce::TextButton zoomOutButton {"-"}, zoomInButton {"+"}, resetZoomButton {"1x"};
    juce::TextButton copyLogButton {"LOG"};
    juce::TooltipWindow tooltips { this };
    juce::TextButton locksButton {"LOCKS"}, faceToggleButton {"FACE"};
    std::unique_ptr<juce::ToggleButton> limiterToggle;
    std::unique_ptr<juce::AudioProcessorValueTreeState::ButtonAttachment> limiterAttachment;
    juce::TextButton autoKeyButton {"AUTO KEY"};

    Scope scope;
    EqCurve curve;
    PitchRoll roll;
    LockLog lockLog;

    // drawn readouts: the header's badges, the note plate, the footer's meters
    juce::String srText, osText, latText, keyText, statusText, statusDetail;
    juce::String noteText, targetText, centsText, lufsText, pkText, limText, metaText;
    float centsNow {0.0f}, inDb {-100.0f}, outDb {-100.0f}, lufsDb {-70.0f}, limGr {0.0f};
    float deessGr {0.0f}, deessBite {0.0f};
    std::array<float, 6> gr {};

    float lastNote {0.0f};
    bool live {false};
    bool faceOpen {true};
    float uiScale {1.0f};
    /* the rack sits in the middle of a window whose shape is not the grid's */
    juce::Point<int> uiOffset {};
    juce::Image chrome;
    juce::Rectangle<int> chromeBounds {};
    float chromeScale {0.0f};

    JUCE_DECLARE_NON_COPYABLE_WITH_LEAK_DETECTOR(VoxAtlAudioProcessorEditor)
};
