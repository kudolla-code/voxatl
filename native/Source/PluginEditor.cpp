#include "PluginEditor.h"

#include "BinaryData.h"
#include "EditorStamp.h" /* generated: the editor sources' SHA-256 */
#include "dsp/VoiceChain.h" /* targetLatency: the figure the host is told */

#include <cstdio>  /* sscanf, for the stood-in screen and resize hook sizes */
#include <cstdlib> /* getenv, for the test-only settings and resize hooks */
#include <ctime>   /* thread CPU time, for the spectrum cost measurements */
#include <fstream> /* the size log is written in binary, so no line-ending translation */

namespace {

/* The spectrum compares the cost of simplifying its points with the cost of
   stroking the result. Measure the thread's own CPU time so time taken by
   other processes on a loaded machine does not count as cost. */
double threadCpuSeconds() {
#if defined(CLOCK_THREAD_CPUTIME_ID)
    struct timespec ts {};
    if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) == 0)
        return double(ts.tv_sec) + double(ts.tv_nsec) * 1.0e-9;
#endif
    return juce::Time::getMillisecondCounterHiRes() * 0.001;
}

/* The web panel's palette, read straight out of styles/app.css: the chassis is a
   deep-sea gradient with two blue glows, plates are #061a28 under a top-light
   gradient with a #12415c hairline and a 12px radius, ink is the panel's cool
   #cfe3ef rather than a warm cream. */
const juce::Colour kInk { 0xffcfe3ef };
const juce::Colour kInkSoft { 0xff8fb0c4 };
const juce::Colour kGold { 0xffffd23d };
const juce::Colour kGoldHigh { 0xffffe98a };
const juce::Colour kGoldDeep { 0xffd9a612 };
const juce::Colour kEmber { 0xffff7a4a };
const juce::Colour kCool { 0xff3a7bf5 };
const juce::Colour kTeal { 0xff25cfc4 };
const juce::Colour kPanel { 0xff061a28 };

/* `.panel`'s own background: #061a28 under `linear-gradient(180deg,
   rgba(16,52,76,.5), rgba(4,17,26,.94) 34%)`. Flattened over that base, the two
   stops are these, and the colour is constant below the 34% mark — so a plate is
   kPlateTop at the top, kPlateDeep from 34% down. */
const juce::Colour kPlateTop { 0xff0b273a };
const juce::Colour kPlateDeep { 0xff04121b };
const juce::Colour kDim { 0xff5c7f97 };
const juce::Colour kLine { 0xff12415c };
const juce::Colour kBtnTop { 0xff0e3147 };
const juce::Colour kBtnBottom { 0xff071c29 };
const juce::Colour kField { 0xff051926 };

/* The six compressor zones, from BAND_DEFS in src/app.js — the analyser, the EQ
   curve and the nodes all use the same list the panel does. */
const juce::Colour kBand[6] { juce::Colour(0xff3a7bf5), juce::Colour(0xff25cfc4),
                              juce::Colour(0xffffd23d), juce::Colour(0xffff7a4a),
                              juce::Colour(0xffa78bfa), juce::Colour(0xffff5ea8) };

/* The chassis: the same three-stop vertical gradient as <body> plus its two
   radial glows, one blue above the top-left corner, one deep below the right. */
void paintChassis(juce::Graphics& g, juce::Rectangle<int> area) {
    const auto b = area.toFloat();
    juce::ColourGradient body(juce::Colour(0xff061925), b.getX(), b.getY(),
                              juce::Colour(0xff02090f), b.getX(), b.getBottom(), false);
    body.addColour(0.46, juce::Colour(0xff03101a));
    g.setGradientFill(body);
    g.fillRect(b);

    // a radial gradient runs from its first point to its second, so the second
    // point is the centre pushed out by the radius
    const juce::Point<float> glow(b.getX() + b.getWidth() * 0.18f,
                                  b.getY() - b.getHeight() * 0.12f);
    juce::ColourGradient topGlow(juce::Colour(0x521c6ea0), glow,
                                 juce::Colours::transparentBlack,
                                 glow.translated(b.getWidth() * 0.78f, 0.0f), true);
    g.setGradientFill(topGlow);
    g.fillRect(b);

    const juce::Point<float> deep(b.getRight() - b.getWidth() * 0.08f,
                                  b.getBottom() + b.getHeight() * 0.08f);
    juce::ColourGradient bottomGlow(juce::Colour(0x80103a58), deep,
                                    juce::Colours::transparentBlack,
                                    deep.translated(b.getWidth() * 0.72f, 0.0f), true);
    g.setGradientFill(bottomGlow);
    g.fillRect(b);
}

/* One `.panel` from the web panel: 12px radius, a soft drop shadow, #061a28
   under a top-light gradient that fades out by a third of the height, a 1px
   #12415c border, a lit top edge and a shadow gathering at the bottom. */
void paintPlate(juce::Graphics& g, juce::Rectangle<float> area) {
    juce::Path shape;
    shape.addRoundedRectangle(area.reduced(0.5f), 12.0f);

    juce::DropShadow(juce::Colour(0x57000000), 12, { 0, 5 }).drawForPath(g, shape);

    juce::ColourGradient fill(kPlateTop, area.getX(), area.getY(),
                              kPlateDeep, area.getX(), area.getBottom(), false);
    fill.addColour(0.34, kPlateDeep); // the CSS gradient ends at 34%; the rest is flat
    g.setGradientFill(fill);
    g.fillPath(shape);

    {
        juce::Graphics::ScopedSaveState save(g);
        g.reduceClipRegion(shape);
        juce::ColourGradient shade(juce::Colours::transparentBlack, area.getX(),
                                   area.getBottom() - area.getHeight() * 0.34f,
                                   // `.panel`'s `inset 0 -30px 44px rgba(0,0,0,.32)`: 82/255
                                   juce::Colour(0x52000000), area.getX(), area.getBottom(), false);
        g.setGradientFill(shade);
        g.fillRect(area);
    }

    g.setColour(kLine);
    g.strokePath(shape, juce::PathStrokeType(1.0f));
    g.setColour(juce::Colour(0x14a0d7f5));
    g.fillRect(area.getX() + 13.0f, area.getY() + 1.0f, area.getWidth() - 26.0f, 1.0f);
}

/* The panel's display face, compiled into the plug-in. */
juce::Typeface::Ptr handTypeface() {
    static juce::Typeface::Ptr face = juce::Typeface::createSystemTypefaceFor(
        BinaryData::PermanentMarkerRegular_ttf, BinaryData::PermanentMarkerRegular_ttfSize);
    return face;
}

juce::Font handFont(float height) { return juce::Font(juce::FontOptions(handTypeface()).withHeight(height)); }

juce::Font monoFont(float height, bool bold = false) {
    return juce::Font(juce::FontOptions(juce::Font::getDefaultMonospacedFontName(), height,
                                        bold ? juce::Font::bold : juce::Font::plain));
}

/* A display face's ink does not sit where drawText assumes: its ascenders reach
   above the reported ascent, so drawText clips the tops. Measuring the glyphs and
   placing the baseline from the ink box keeps the line whole at any size. */
void drawDisplayLine(juce::Graphics& g, const juce::Font& font, const juce::String& text,
                     juce::Rectangle<int> area) {
    juce::GlyphArrangement measure;
    measure.addLineOfText(font, text, 0.0f, 0.0f);
    juce::Path inkPath;
    measure.createPath(inkPath);
    const auto ink = inkPath.getBounds();
    const float baseline = float(area.getY())
                         + (float(area.getHeight()) - ink.getHeight()) * 0.5f - ink.getY();
    // A hand face swings ink to the left of its pen position; starting the run
    // there would put it over the plate's accent bar, so the ink box is what gets
    // placed when the bearing is negative.
    const float left = float(area.getX()) - std::min(0.0f, ink.getX());
    juce::GlyphArrangement placed;
    placed.addLineOfText(font, text, left, baseline);
    placed.draw(g);
}

/* Glyph-level measurement: a display face has no reliable advance metrics to
   borrow, so the wordmark is spaced from the glyphs themselves. */
float glyphRunWidth(const juce::Font& font, const juce::String& text) {
    if (text.isEmpty()) return 0.0f;
    juce::GlyphArrangement run;
    run.addLineOfText(font, text, 0.0f, 0.0f);
    return run.getBoundingBox(0, run.getNumGlyphs(), true).getRight();
}

/* Captions are set in the hand face. It is wider than the display face was, so
   they come down to 11px to stay inside a 78px knob (OVERSAMPLE measures 74px
   there; at 13px it would be 87), and the marker's weight keeps them legible at
   that size — the band above a knob is 14px tall rather than 12 for the same
   reason. VOXATL_CAPTIONS=sans puts the old bold sans back for comparison. */
bool displayCaptions() {
    static const bool on = juce::SystemStats::getEnvironmentVariable("VOXATL_CAPTIONS", {}) != "sans";
    return on;
}

juce::Font knobCaptionFont() {
    return displayCaptions() ? handFont(11.0f)
                             : juce::Font(juce::FontOptions(9.5f, juce::Font::bold));
}

/* Label draws on drawText's baseline, which cuts the display face's ascenders
   off (the reason the plate titles go through drawDisplayLine). Painting the
   caption the same way keeps its ink whole, while the Label's text and font
   still drive measuring and the layout audit. */
class Caption : public juce::Label {
public:
    void paint(juce::Graphics& g) override {
        if (!displayCaptions()) { juce::Label::paint(g); return; }
        g.setColour(findColour(juce::Label::textColourId));
        const int ink = int(glyphRunWidth(getFont(), getText()) + 1.0f);
        auto area = getLocalBounds();
        area = area.withX(area.getX() + (area.getWidth() - ink) / 2).withWidth(ink + 2);
        drawDisplayLine(g, getFont(), getText(), area);
    }
};

/* The whole panel is laid out from these numbers, taken from the panel's own
   rack: at 1560px its grid is 296 | 1fr | 296 with 10px gaps and its rack pads
   11/14; this window is those proportions at 1240 wide, so the sections land in
   the same places and the two surfaces read as one design. */
constexpr int kEditorW = 1240;
constexpr int kEditorH = 831;
constexpr int kPad = 14;
constexpr int kTopY = 11;
constexpr int kTopH = 56;
constexpr int kGridY = 75;
constexpr int kGridH = 280;
constexpr int kSideW = 236;
constexpr int kColGap = 10;
constexpr int kMidX = kPad + kSideW + kColGap;      // 260
constexpr int kMidW = 720;
constexpr int kSideX = kMidX + kMidW + kColGap;     // 990
constexpr int kEqY = 363;
constexpr int kEqH = 252;
constexpr int kRollY = 623;
constexpr int kRollH = 126;
constexpr int kFootY = 757;
constexpr int kFootH = 62;
constexpr int kRowH = 18;
constexpr int kKnobW = 68;
constexpr int kKnobStep = 72;
constexpr int kFaderW = 52;     // an 18px track inside the panel's 50px column
constexpr int kFaderH = 76;     // 61px track + 15px value box
/* The EQ face's strip, taken from the panel's `.eq-face`: a 58px row of cells —
   STATE, the eight band values, GAIN REDUCTION — each a plate of its own with the
   caption inside it and the rack's fader under the caption. The two fixed widths
   are `.face-cell.is-state` and `.face-cell.is-gr`; the eight band cells share
   what is left. */
constexpr int kFaceH = 60;
constexpr int kFaceGap = 6;
constexpr int kFaceStateW = 74;
constexpr int kFaceGrW = 118;
constexpr int kChipH = 18;
constexpr int kChipGap = 5;
/* the panel's band names, in its order: the chips and the readout use them */
const char* const kBandNames[6] = { "LOW", "LO-MID", "HI-MID", "HIGH", "TOP", "AIR" };
/* `.eq-face`'s order — FREQ, GAIN, Q, THRESH, RATIO, ATTACK, RELEASE, MAKEUP — as
   indices into kBandFaces, which stays in the registration order the specs are
   built from */
constexpr int kFaceOrder[8] = { 0, 2, 1, 3, 4, 5, 6, 7 };

struct PanelSpec {
    const char* title;
    juce::Rectangle<int> area;
    juce::Colour colour;
};

const PanelSpec kPanels[] = {
    { "AUTO-PITCH", { kPad, kGridY, kSideW, kGridH }, kGold },
    { "SPECTRUM / ANALYSER", { kMidX, kGridY, kMidW, kGridH }, kTeal },
    { "DE-ESSER", { kSideX, kGridY, kSideW, 156 }, kTeal },
    { "ENGINE", { kSideX, kGridY + 164, kSideW, 116 }, kCool },
    { "DYNAMIC EQ", { kPad, kEqY, kEditorW - 2 * kPad, kEqH }, kEmber },
    { "PITCH ROLL", { kPad, kRollY, kEditorW - 2 * kPad, kRollH }, kGold },
};

const PanelSpec& panelAt(size_t index) { return kPanels[index]; }

juce::Rectangle<int> panelInner(juce::Rectangle<int> area) {
    return area.reduced(11, 9).withTrimmedBottom(1);
}

/* `.eq-face`'s row: STATE, eight value cells, GAIN REDUCTION, on the same 6px
   gaps the web strip uses. One function so the cell plates, the faders and the
   live gain-reduction readout cannot disagree about where a cell is. */
struct EqFaceRow {
    juce::Rectangle<int> state;
    std::array<juce::Rectangle<int>, 8> cells {};
    juce::Rectangle<int> gr;
};

EqFaceRow eqFaceRow(juce::Rectangle<int> inner) {
    EqFaceRow row;
    const int width = (inner.getWidth() - kFaceStateW - kFaceGrW - 9 * kFaceGap) / 8;
    const int top = inner.getBottom() - kFaceH;
    row.state = { inner.getX(), top, kFaceStateW, kFaceH };
    int x = row.state.getRight() + kFaceGap;
    for (auto& cell : row.cells) {
        cell = { x, top, width, kFaceH };
        x += width + kFaceGap;
    }
    // the last cell shares the rounding, so the GR plate meets the inner edge
    row.gr = { inner.getRight() - kFaceGrW, top, kFaceGrW, kFaceH };
    return row;
}

/* A panel's head: the title in the hand face beside the panel's accent bar,
   with a hairline under it, as `.panel-head` does. */
void paintPanelHead(juce::Graphics& g, const PanelSpec& panel) {
    const auto inner = panelInner(panel.area);
    drawDisplayLine(g, handFont(17.0f), panel.title,
                    { inner.getX(), inner.getY() - 2, inner.getWidth() - 4, 22 });
    g.setColour(juce::Colour(0x8c1b4f6d));
    g.fillRect(inner.getX(), panel.area.getY() + 30, inner.getWidth(), 1);
}

/* `.badge` / `.status-pill`: a mono chip on a dark field with a hairline. */
void paintChip(juce::Graphics& g, juce::Rectangle<int> area, const juce::String& text,
               juce::Colour ink, bool lit = false) {
    juce::Path chip;
    chip.addRoundedRectangle(area.toFloat(), 5.0f);
    g.setColour(lit ? juce::Colour(0x3325cfc4) : juce::Colour(0x6610293a));
    g.fillPath(chip);
    g.setColour(lit ? kTeal.withAlpha(0.8f) : VoxAtlAudioProcessorEditor::headerChipBorderColour());
    g.strokePath(chip, juce::PathStrokeType(1.0f));
    g.setColour(ink);
    g.setFont(monoFont(10.5f));
    g.drawText(text, area, juce::Justification::centred, false);
}

juce::NormalisableRange<double> rangeFor(const voxatl::ParamSpec& s) {
    juce::NormalisableRange<double> r(double(s.min), double(s.max),
                                      s.interval > 0.0f ? double(s.interval) : 0.0);
    if (s.logarithmic && s.min > 0.0f) r.setSkewForCentre(std::sqrt(double(s.min) * double(s.max)));
    return r;
}

const voxatl::ParamSpec* specFor(const juce::String& id) {
    static const auto specs = voxatl::parameterSpecs();
    for (const auto& s : specs)
        if (juce::String(s.id) == id) return &s;
    return nullptr;
}

int textWidth(const juce::Font& font, const juce::String& text) {
    if (text.isEmpty()) return 0;
    juce::TextLayout layout;
    juce::AttributedString as(text);
    as.setFont(font);
    layout.createLayout(as, 2000.0f);
    return int(std::ceil(layout.getWidth()));
}

/* The LATENCY menu names each mode by the figure the host is told, not by the
   shifter's grain alone. With KEEP on the formant stage adds its own 1024 frames
   (2048 from 88.2 kHz up), so NORMAL at 48 kHz is 2049 samples -- 42.7 ms. The
   label used to print 21.3 ms, which is the chain with KEEP off, so it disagreed
   with the chip beside it. The figure is computed by VoiceChain::targetLatency,
   the same call that sets the latency reported to the host, so they cannot
   drift apart again. */
juce::String displayChoice(const juce::String& id, const juce::String& value, int index,
                           double sampleRate, bool formantOn) {
    if (id == "latencyMode") {
        const double sr = sampleRate > 0.0 ? sampleRate : 48000.0;
        const int samples = voxatl::VoiceChain::targetLatency(sr, index, formantOn);
        const juce::String name = value == "low" ? juce::String("LOW")
                               : value == "normal" ? juce::String("NORMAL")
                                                   : juce::String("SMOOTH");
        return name + " (" + juce::String(double(samples) / sr * 1000.0, 1) + " ms)";
    }
    // the choice text is already "1x"/"2x"/"4x": appending another x showed "2xx"
    if (id == "oversample") return value.endsWithIgnoreCase("x") ? value : value + "x";
    return value.toUpperCase();
}

/* The wordmark's O, ported from the panel's inline SVG (viewBox 0 0 23 34) so
   the two marks are one drawing: a cavity ellipse with a thin upper lip and a
   heavier lower one meeting in round ends, a faint teeth arc, and a small ember
   tongue resting low. The SVG's numbers are used verbatim, scaled into the O's
   ink box, and the whole mark carries the CSS drop-shadow's gold glow. */
void drawMouthGlyph(juce::Graphics& g, juce::Rectangle<float> box, juce::Colour lip,
                    juce::Colour cavity) {
    const float s = box.getHeight() / 34.0f;
    const float artW = 23.0f * s;
    const juce::Point<float> origin(box.getCentreX() - artW * 0.5f, box.getY());
    auto pt = [&](float x, float y) { return juce::Point<float>(origin.x + x * s, origin.y + y * s); };

    const auto cavityCorner = pt(1.5f, 1.2f);
    const juce::Rectangle<float> cavityBox(cavityCorner.x, cavityCorner.y, 20.0f * s, 31.6f * s);
    juce::Path cavityPath;
    cavityPath.addEllipse(cavityBox);

    const float cx = cavityBox.getCentreX();
    const float cy = cavityBox.getCentreY();
    const float rx = cavityBox.getWidth() * 0.5f;
    const float ry = cavityBox.getHeight() * 0.5f;
    const float halfPi = juce::MathConstants<float>::halfPi;

    // lips: the cavity's own outline, split at its left and right extremes
    const auto lipType = [](float width) {
        return juce::PathStrokeType(width, juce::PathStrokeType::curved, juce::PathStrokeType::rounded);
    };
    juce::Path topLip, bottomLip, topInk, bottomInk;
    topLip.addCentredArc(cx, cy, rx, ry, 0.0f, -halfPi, halfPi, true);
    bottomLip.addCentredArc(cx, cy, rx, ry, 0.0f, halfPi, halfPi * 3.0f, true);
    lipType(2.2f * s).createStrokedPath(topInk, topLip);
    lipType(3.4f * s).createStrokedPath(bottomInk, bottomLip);

    // the glow the panel's drop-shadow(0 0 12px rgba(255,210,61,.28)) puts behind it
    {
        juce::Path glow(topInk);
        glow.addPath(bottomInk);
        juce::DropShadow(lip.withAlpha(0.28f), juce::roundToInt(12.0f * s), { 0, 0 })
            .drawForPath(g, glow);
    }

    g.setColour(cavity);
    g.fillPath(cavityPath);

    // tongue: <ellipse cx 11.5 cy 26.3 rx 5.1 ry 3> in #ff8a4a at 92%
    g.setColour(juce::Colour(0xffff8a4a).withAlpha(0.92f));
    g.fillEllipse(pt(6.4f, 23.3f).x, pt(6.4f, 23.3f).y, 10.2f * s, 6.0f * s);

    // teeth: M6.2 9.1 Q11.5 5.2 16.8 9.1, cream at 62%
    juce::Path teeth;
    teeth.startNewSubPath(pt(6.2f, 9.1f));
    teeth.quadraticTo(pt(11.5f, 5.2f), pt(16.8f, 9.1f));
    g.setColour(juce::Colour(0xfffff3c8).withAlpha(0.62f));
    g.strokePath(teeth, lipType(1.3f * s));

    g.setColour(lip);
    g.fillPath(topInk);
    g.fillPath(bottomInk);
}

juce::String pitchClassName(int pitchClass) {
    static const char* names[] = {"C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"};
    return names[((pitchClass % 12) + 12) % 12];
}

juce::String noteName(double midi) {
    if (midi <= 0.0) return "-";
    const int m = int(std::lround(midi));
    return pitchClassName(m) + juce::String(int(std::floor(m / 12)) - 1);
}

/* The value under a knob is a plain readout, not a field: no box, no border.
   The colours have to be in place before the text box label is created, hence
   this being called before setTextBoxStyle. */
/* What a knob prints. The unit always, and only the decimals the parameter's own
   step can use, so the widest string a range can produce still fits the box a
   small knob has room for: "-24 dB" and "200 ms", not "-24.00 dB" and
   "200.00 ms". Frequencies read in kHz past 1 k, as the panel's face does. The
   host's parameter text is a separate thing and stays as it was. */
juce::String compactValue(const voxatl::ParamSpec& spec, double v) {
    if (juce::String(spec.id) == "key") return pitchClassName(int(std::lround(v)));
    const juce::String unit(spec.unit);
    if (unit == "Hz")
        return v >= 1000.0 ? juce::String(v / 1000.0, 2) + " kHz"
                           : juce::String(int(std::lround(v))) + " Hz";
    int decimals = spec.interval >= 1.0f ? 0 : (spec.interval >= 0.1f ? 1 : 2);
    // A small box holds four characters of number, sign included: at that width
    // magnitude has to win over precision, so 100.18 ms prints as 100 ms and a
    // -23.9 dB trim as -24 dB rather than needing 67 px of a 59 px box. The value
    // is rounded as well as the count lowered, because juce::String(v, 0) still
    // shows a decimal for a value that has one.
    auto atDecimals = [v](int d) {
        const double scale = std::pow(10.0, double(d));
        return juce::String(std::round(v * scale) / scale, d);
    };
    while (decimals > 0 && atDecimals(decimals).length() > 4) --decimals;
    juce::String text = atDecimals(decimals);
    // a step's precision, not its padding: 200.00 ms prints as 200 ms while 0.35
    // still prints as 0.35, which is what lets the widest value fit a small box
    if (text.containsChar('.')) {
        while (text.endsWithChar('0')) text = text.dropLastCharacters(1);
        if (text.endsWithChar('.')) text = text.dropLastCharacters(1);
    }
    if (unit.isNotEmpty()) text += " " + unit;
    return text;
}

void styleValueBox(juce::Slider& slider) {
    slider.setTextBoxIsEditable(false);
    slider.setColour(juce::Slider::textBoxTextColourId, kInk);
    slider.setColour(juce::Slider::textBoxOutlineColourId, juce::Colours::transparentBlack);
    slider.setColour(juce::Slider::textBoxBackgroundColourId, juce::Colours::transparentBlack);
}

/* The EQ face's THRESH and RATIO faders land only on whole values. A drag, click,
   wheel notch, arrow key or double-click snaps to the nearest integer, while the
   host parameter keeps its own range so saved sessions and automation stay valid. */
class WholeStepSlider : public juce::Slider {
public:
    explicit WholeStepSlider(bool wholeValues) : whole(wholeValues) {}

    double snapValue(double attemptedValue, DragMode dragMode) override {
        if (! whole) return juce::Slider::snapValue(attemptedValue, dragMode);
        if (dragMode == DragMode::notDragging) {
            const double current = getValue();
            const double change = attemptedValue - current;
            const double unit = juce::jmax(getInterval(), 1.0e-9);
            if (std::abs(change) > 0.0 && std::abs(change) <= unit + 1.0e-6)
                return change > 0.0 ? std::floor(current) + 1.0 : std::ceil(current) - 1.0;
        }
        return std::round(attemptedValue);
    }

    bool keyPressed(const juce::KeyPress& key) override {
        if (! whole) return juce::Slider::keyPressed(key);
        if (key.getModifiers().isAnyModifierKeyDown()) return false;
        int direction = 0;
        if (key == juce::KeyPress::rightKey || key == juce::KeyPress::upKey) direction = 1;
        else if (key == juce::KeyPress::leftKey || key == juce::KeyPress::downKey) direction = -1;
        if (direction == 0) return false;
        const double current = getValue();
        setValue(direction > 0 ? std::floor(current) + 1.0 : std::ceil(current) - 1.0,
                 juce::sendNotificationSync);
        return true;
    }

    void mouseDoubleClick(const juce::MouseEvent& e) override {
        if (whole && isDoubleClickReturnEnabled()) {
            setValue(std::round(getDoubleClickReturnValue()), juce::sendNotificationSync);
            return;
        }
        juce::Slider::mouseDoubleClick(e);
    }

private:
    bool whole {false};
};

/* magnitude of the RBJ peaking biquad at f, in dB — the same maths
   src/ui/eqdisplay.js uses, so the response drawn here is the response the
   chain runs (Source/dsp/Biquad.h builds the same coefficients). */
double peakDb(double f, double sr, double f0, double q, double gainDb) {
    const double centre = std::isfinite(f0) ? f0 : 1000.0;
    const double qq = std::isfinite(q) ? q : 1.0;
    const double gain = std::isfinite(gainDb) ? gainDb : 0.0;
    const double w0 = (juce::MathConstants<double>::twoPi * juce::jlimit(10.0, sr * 0.49, centre)) / sr;
    const double cw = std::cos(w0);
    const double sw = std::sin(w0);
    const double A = std::pow(10.0, juce::jlimit(-24.0, 24.0, gain) / 40.0);
    const double al = sw / (2.0 * juce::jlimit(0.1, 20.0, qq));
    const double b0 = 1.0 + al * A, b1 = -2.0 * cw, b2 = 1.0 - al * A;
    const double a0 = 1.0 + al / A, a1 = -2.0 * cw, a2 = 1.0 - al / A;

    const double w = (juce::MathConstants<double>::twoPi * juce::jlimit(1.0, sr * 0.49, f)) / sr;
    const double c1 = std::cos(w), s1 = std::sin(w);
    const double c2 = std::cos(2.0 * w), s2 = std::sin(2.0 * w);
    const double numRe = b0 + b1 * c1 + b2 * c2;
    const double numIm = -(b1 * s1 + b2 * s2);
    const double denRe = a0 + a1 * c1 + a2 * c2;
    const double denIm = -(a1 * s1 + a2 * s2);
    const double mag = std::hypot(numRe, numIm) / juce::jmax(1e-9, std::hypot(denRe, denIm));
    return 20.0 * std::log10(juce::jmax(1e-9, mag));
}

constexpr double kFreqMin = 20.0;
constexpr double kFreqMax = 20000.0;

/* the EQ's dB window, used by the paint path and by the drags, so a node is
   grabbed where it is drawn rather than by a second copy of the mapping */
constexpr float kEqDbTop = 18.0f, kEqDbBottom = -42.0f;
float eqYForDb(double db, juce::Rectangle<float> plot) {
    const float t = float((juce::jlimit(double(kEqDbBottom), double(kEqDbTop), db) - kEqDbBottom)
                          / (double(kEqDbTop) - kEqDbBottom));
    return plot.getBottom() - t * plot.getHeight();
}
double eqDbForY(float y, juce::Rectangle<float> plot) {
    const float t = plot.getHeight() > 0.0f ? (plot.getBottom() - y) / plot.getHeight() : 0.0f;
    return double(kEqDbBottom)
         + double(juce::jlimit(0.0f, 1.0f, t)) * (double(kEqDbTop) - double(kEqDbBottom));
}
float logX(double hz, juce::Rectangle<float> area) {
    const double t = std::log(juce::jlimit(kFreqMin, kFreqMax, hz) / kFreqMin)
                   / std::log(kFreqMax / kFreqMin);
    return area.getX() + float(t) * area.getWidth();
}
double inverseLogX(float x, juce::Rectangle<float> area) {
    const double t = juce::jlimit(0.0, 1.0, double(x - area.getX()) / double(area.getWidth()));
    return kFreqMin * std::pow(kFreqMax / kFreqMin, t);
}

} // namespace

/* Thin-arc rotary in the panel's ink: one gold arc, no gradients, a small
   value line under it. */
class VoxAtlAudioProcessorEditor::Look : public juce::LookAndFeel_V4 {
public:
    Look() {
        setColour(juce::Label::textColourId, kInk);
        setColour(juce::Slider::textBoxTextColourId, kInk);
        setColour(juce::Slider::textBoxOutlineColourId, juce::Colours::transparentBlack);
        setColour(juce::Slider::textBoxBackgroundColourId, juce::Colours::transparentBlack);
        setColour(juce::Slider::textBoxHighlightColourId, kGold.withAlpha(0.3f));
        setColour(juce::ComboBox::backgroundColourId, kField);
        setColour(juce::ComboBox::textColourId, kInk);
        setColour(juce::ComboBox::outlineColourId, juce::Colour(0xff123c54));
        setColour(juce::ComboBox::arrowColourId, kInkSoft);
        setColour(juce::PopupMenu::backgroundColourId, kPanel);
        setColour(juce::PopupMenu::textColourId, kInk);
        setColour(juce::PopupMenu::highlightedBackgroundColourId, kGold.withAlpha(0.25f));
        setColour(juce::PopupMenu::highlightedTextColourId, kInk);
        setColour(juce::TextButton::buttonColourId, kBtnTop);
        setColour(juce::TextButton::textColourOffId, juce::Colour(0xffa9c8d9));
        setColour(juce::TextButton::textColourOnId, juce::Colour(0xffe6f4fb));
        setColour(juce::ToggleButton::textColourId, kInk);
        setColour(juce::ToggleButton::tickColourId, kGold);
        setColour(juce::ToggleButton::tickDisabledColourId, kDim);
    }

    /* The zoom pair's glyphs, set small enough to sit in a 22px chip without
       the base class ellipsising them. */
    juce::Font getTextButtonFont(juce::TextButton& button, int height) override {
        const auto id = button.getComponentID();
        if (id == "zoomIn" || id == "zoomOut" || id == "zoomReset")
            return juce::Font(juce::FontOptions(13.0f));
        if (id == "copyLog")
            return juce::Font(juce::FontOptions(11.5f));
        return juce::LookAndFeel_V4::getTextButtonFont(button, height);
    }

    /* The grip in the bottom-right corner: three chrome strokes in the panel's
       dim ink, gold while it is being pulled. Without it the rack looks fixed
       even when the host will let it be resized. */
    void drawCornerResizer(juce::Graphics& g, int w, int h,
                           bool isMouseOver, bool isMouseDragging) override {
        g.setColour((isMouseOver || isMouseDragging) ? kGold : juce::Colour(0xff4d7086));
        for (int i = 0; i < 3; ++i) {
            const float inset = 4.0f + float(i) * 4.0f;
            juce::Path stroke;
            stroke.startNewSubPath(float(w) - inset, float(h) - 2.0f);
            stroke.lineTo(float(w) - 2.0f, float(h) - inset);
            g.strokePath(stroke, juce::PathStrokeType(1.4f));
        }
    }

    /* The panel's `.fader`: an 18px sunken track with a colour fill and glow,
       and a chrome handle whose gradient is the CSS one stop for stop. A vertical
       slider puts its minimum at the bottom, so the fill grows upward. */
    void drawLinearSlider(juce::Graphics& g, int x, int y, int width, int height,
                          float sliderPos, float minPos, float maxPos,
                          juce::Slider::SliderStyle style, juce::Slider& slider) override {
        if (style != juce::Slider::LinearVertical) {
            juce::LookAndFeel_V4::drawLinearSlider(g, x, y, width, height, sliderPos,
                                                  minPos, maxPos, style, slider);
            return;
        }

        const auto colour = slider.findColour(juce::Slider::trackColourId);
        const float cx = float(x) + float(width) * 0.5f;
        juce::Rectangle<float> track(cx - 9.0f, float(y) + 2.0f, 18.0f, float(height) - 4.0f);
        juce::Path trackShape;
        trackShape.addRoundedRectangle(track, 3.0f);

        // .fader-track: linear-gradient(90deg, #020f18, #051f2d 45%, #020f18)
        juce::ColourGradient well(juce::Colour(0xff020f18), track.getX(), 0.0f,
                                  juce::Colour(0xff020f18), track.getRight(), 0.0f, false);
        well.addColour(0.45, juce::Colour(0xff051f2d));
        g.setGradientFill(well);
        g.fillPath(trackShape);
        g.setColour(juce::Colour(0xff103549));
        g.strokePath(trackShape, juce::PathStrokeType(1.0f));

        const float value = juce::jlimit(track.getY(), track.getBottom(), sliderPos);
        if (track.getBottom() - value > 1.0f) {
            auto fill = track.withTop(value).reduced(1.0f, 0.0f);
            // .fader-fill: the colour to rgba(255,255,255,.3), at 45%, with a glow
            juce::ColourGradient lit(colour, fill.getX(), fill.getY(),
                                     juce::Colours::white.withAlpha(0.3f),
                                     fill.getX(), fill.getBottom(), false);
            g.setGradientFill(lit);
            g.setOpacity(0.45f);
            juce::Path fillShape;
            fillShape.addRoundedRectangle(fill, 2.0f);
            juce::DropShadow(colour.withAlpha(0.9f), 9, { 0, 0 }).drawForPath(g, fillShape);
            g.fillPath(fillShape);
            g.setOpacity(1.0f);
        }

        juce::Rectangle<float> handle(cx - 15.0f, value - 5.5f, 30.0f, 11.0f);
        juce::Path handleShape;
        handleShape.addRoundedRectangle(handle, 2.0f);
        juce::DropShadow(juce::Colour(0xb3000000), 7, { 0, 3 }).drawForPath(g, handleShape);
        // named for the gradient it is: `chrome` is the editor's cached chassis image
        juce::ColourGradient chromeGradient(juce::Colour(0xffeaf5ff), handle.getX(), handle.getY(),
                                           juce::Colour(0xff7ba1b8), handle.getX(), handle.getBottom(), false);
        chromeGradient.addColour(0.42, juce::Colour(0xff9dbfd4));
        chromeGradient.addColour(0.62, juce::Colour(0xff3f6a80));
        g.setGradientFill(chromeGradient);
        g.fillPath(handleShape);
        g.setColour(juce::Colour(0xff02121c));
        g.strokePath(handleShape, juce::PathStrokeType(1.0f));
    }

    void drawRotarySlider(juce::Graphics& g, int x, int y, int width, int height,
                          float position, float startAngle, float endAngle,
                          juce::Slider&) override {
        const float size = float(std::min(width, height)) - 12.0f;
        const float cx = float(x) + float(width) * 0.5f;
        const float cy = float(y) + float(height) * 0.5f;
        const float radius = size * 0.5f;
        const float angle = startAngle + position * (endAngle - startAngle);

        juce::Path track;
        track.addCentredArc(cx, cy, radius, radius, 0.0f, startAngle, endAngle, true);
        g.setColour(kInk.withAlpha(0.13f));
        g.strokePath(track, juce::PathStrokeType(2.0f, juce::PathStrokeType::curved, juce::PathStrokeType::rounded));

        juce::Path filled;
        filled.addCentredArc(cx, cy, radius, radius, 0.0f, startAngle, angle, true);
        g.setColour(kGold);
        g.strokePath(filled, juce::PathStrokeType(2.4f, juce::PathStrokeType::curved, juce::PathStrokeType::rounded));

        const juce::Point<float> tip(cx + radius * std::sin(angle), cy - radius * std::cos(angle));
        g.setColour(kInk);
        g.fillEllipse(juce::Rectangle<float>(tip.x - 2.4f, tip.y - 2.4f, 4.8f, 4.8f));
    }

    /* A switch is one of the panel's `.btn` chips; switched on it becomes the
       gold pill the panel uses for a live control. */
    void drawToggleButton(juce::Graphics& g, juce::ToggleButton& b, bool over, bool down) override {
        auto area = b.getLocalBounds().toFloat().reduced(0.5f);
        const bool on = b.getToggleState();
        juce::Path chip;
        chip.addRoundedRectangle(area, 5.0f);

        if (on) {
            juce::ColourGradient gold(kGoldHigh, area.getX(), area.getY(),
                                      kGoldDeep, area.getX(), area.getBottom(), false);
            gold.addColour(0.45, kGold);
            g.setGradientFill(gold);
            g.fillPath(chip);
            g.setColour(kGoldHigh.withAlpha(0.9f));
        } else {
            juce::ColourGradient dark(kBtnTop, area.getX(), area.getY(),
                                      kBtnBottom, area.getX(), area.getBottom(), false);
            g.setGradientFill(dark);
            g.fillPath(chip);
            g.setColour(over ? juce::Colour(0xff2a6d91) : juce::Colour(0xff1a4a65));
        }
        g.strokePath(chip, juce::PathStrokeType(1.0f));
        if (down) {
            g.setColour(juce::Colours::black.withAlpha(0.22f));
            g.fillPath(chip);
        }

        g.setColour(on ? juce::Colour(0xff06131a) : juce::Colour(0xffa9c8d9));
        g.setFont(juce::FontOptions(on ? 10.0f : 9.5f, on ? juce::Font::bold : juce::Font::plain));
        g.drawText(b.getButtonText(), area, juce::Justification::centred, false);
    }

    /* Text buttons match the panel's `.btn`: a dark two-stop chip, hairline
       border, and a lighter border under the pointer. */
    void drawButtonBackground(juce::Graphics& g, juce::Button& b, const juce::Colour&,
                              bool over, bool down) override {
        auto area = b.getLocalBounds().toFloat().reduced(0.5f);
        juce::Path chip;
        chip.addRoundedRectangle(area, 6.0f);

        // `.btn-primary`: the panel's ENGAGE — gold while the chain is out, red
        // while it is in — with its dark drop edge
        if (b.getName() == "engage") {
            const bool chainIn = b.getToggleState();
            const auto high = chainIn ? juce::Colour(0xffff9b8a) : kGoldHigh;
            const auto low = chainIn ? juce::Colour(0xffb32a12) : juce::Colour(0xffd9a612);
            juce::Path edge(chip);
            g.setColour(chainIn ? juce::Colour(0xff7a1a08) : juce::Colour(0xff8a6204));
            g.fillPath(edge, juce::AffineTransform::translation(0.0f, 3.0f));
            juce::ColourGradient fill(high, area.getX(), area.getY(),
                                      low, area.getX(), area.getBottom(), false);
            fill.addColour(0.45, chainIn ? juce::Colour(0xffe8432a) : kGold);
            g.setGradientFill(fill);
            g.fillPath(chip);
            g.setColour(high);
            g.strokePath(chip, juce::PathStrokeType(1.0f));
            if (down) {
                g.setColour(juce::Colours::black.withAlpha(0.2f));
                g.fillPath(chip);
            }
            return;
        }

        juce::ColourGradient fill(kBtnTop, area.getX(), area.getY(),
                                  kBtnBottom, area.getX(), area.getBottom(), false);
        g.setGradientFill(fill);
        g.fillPath(chip);
        g.setColour(over ? juce::Colour(0xff2a6d91) : juce::Colour(0xff1a4a65));
        g.strokePath(chip, juce::PathStrokeType(1.0f));
        if (down) {
            g.setColour(juce::Colours::black.withAlpha(0.25f));
            g.fillPath(chip);
        }
    }

    void drawButtonText(juce::Graphics& g, juce::TextButton& b, bool, bool) override {
        if (b.getName() == "engage") {
            juce::GlyphArrangement run;
            const auto font = juce::Font(juce::FontOptions(handTypeface()).withHeight(13.0f));
            run.addLineOfText(font, b.getButtonText(), 0.0f, 0.0f);
            const auto ink = run.getBoundingBox(0, run.getNumGlyphs(), true);
            const auto area = b.getLocalBounds().toFloat();
            g.setColour(juce::Colour(0xff06131a));
            juce::GlyphArrangement placed;
            placed.addLineOfText(font, b.getButtonText(),
                                 area.getCentreX() - ink.getCentreX(),
                                 area.getCentreY() - ink.getCentreY());
            placed.draw(g);
            return;
        }
        juce::LookAndFeel_V4::drawButtonText(g, b, false, false);
    }
};

/* ---- SPECTRUM / ANALYSER -------------------------------------------------- */

VoxAtlAudioProcessorEditor::Scope::Scope(VoxAtlAudioProcessor& p) : proc(p) {
    re.assign(1024, 0.0f);
    im.assign(1024, 0.0f);
    for (int i = 0; i < 1024; ++i)
        window[(size_t) i] = 0.5f - 0.5f * std::cos(juce::MathConstants<float>::twoPi * float(i) / 1023.0f);
    bins.fill(-90.0f);
    setInterceptsMouseClicks(false, false);
}

void VoxAtlAudioProcessorEditor::Scope::tick() {
    const double sr = proc.sampleRateNow();
    sampleRate = sr > 0.0 ? float(sr) : 48000.0f;
    const int n = fft.size();

    std::array<float, 1024> block {};
    proc.copyScope(block.data(), n);
    float peak = 0.0f;
    for (int i = 0; i < n; ++i) peak = juce::jmax(peak, std::abs(block[(size_t) i]));
    silent = peak < 1.0e-5f;

    for (int i = 0; i < n; ++i) {
        re[(size_t) i] = block[(size_t) i] * window[(size_t) i];
        im[(size_t) i] = 0.0f;
    }
    fft.transform(re.data(), im.data(), false);

    for (int i = 1; i < 512; ++i) {
        const float mag = std::sqrt(re[(size_t) i] * re[(size_t) i] + im[(size_t) i] * im[(size_t) i])
                        * (2.0f / float(n));
        const float db = juce::jlimit(-90.0f, 0.0f, juce::Decibels::gainToDecibels(mag, -90.0f));
        // the panel's analyser smoothing: fast up, slow down reads as a display
        bins[(size_t) i] += (db - bins[(size_t) i]) * (db > bins[(size_t) i] ? 0.55f : 0.2f);
    }
}

float VoxAtlAudioProcessorEditor::Scope::levelAt(double hz) const {
    const int bin = int(hz * 1024.0 / double(sampleRate));
    if (bin < 1 || bin > 511) return -90.0f;
    return bins[(size_t) bin];
}

void VoxAtlAudioProcessorEditor::Scope::paint(juce::Graphics& g) {
    // `.scope-wrap`: #03121c under the CSS inset shadow, canvas #04141f -> #020c14
    auto area = getLocalBounds().toFloat();
    juce::Path frame;
    frame.addRoundedRectangle(area.reduced(0.5f), 9.0f);
    g.setColour(juce::Colour(0xff03121c));
    g.fillPath(frame);

    auto plot = area.reduced(1.5f).withTrimmedBottom(18.0f);
    juce::ColourGradient bg(juce::Colour(0xff04141f), plot.getX(), plot.getY(),
                            juce::Colour(0xff020c14), plot.getX(), plot.getBottom(), false);
    g.setGradientFill(bg);
    g.fillPath(frame);

    const float top = plot.getY() + 8.0f;
    const float bottom = plot.getBottom();
    const float height = bottom - top;
    auto yAt = [&](float db) {
        const float t = (juce::jlimit(-90.0f, 0.0f, db) - -90.0f) / 90.0f; // 0 at -90, 1 at 0
        return bottom - t * height;
    };

    auto param = [this](const char* id) { return proc.state().getRawParameterValue(id)->load(); };
    const double sr = double(sampleRate);

    // band zones and their crossover lines, as the panel's analyser draws them
    const double edges[5] = { kFreqMin, double(param("xf.0")), double(param("xf.1")),
                              double(param("xf.2")), kFreqMax };
    for (int i = 0; i < 4; ++i) {
        const float xa = logX(edges[i], plot);
        const float xb = logX(edges[i + 1], plot);
        g.setColour(kBand[i].withAlpha(0.07f));
        g.fillRect(juce::Rectangle<float>(xa, top, juce::jmax(0.0f, xb - xa), height));
        g.setColour(kBand[i].withAlpha(0.35f));
        g.fillRect(juce::Rectangle<float>(xa, top, juce::jmax(0.0f, xb - xa), 1.5f));
    }

    // grid: the panel's dB rows and frequency ticks
    g.setFont(monoFont(9.5f));
    for (int db = 0; db >= -90; db -= 18) {
        const float y = yAt(float(db));
        g.setColour(juce::Colour(0x382e7a9e));
        g.fillRect(plot.getX(), y, plot.getWidth(), 1.0f);
        g.setColour(juce::Colour(0xff4d7d99));
        g.drawText(juce::String(db), int(plot.getX()) + 3, int(y) - 12, 30, 12,
                   juce::Justification::centredLeft, false);
    }
    const double ticks[] = { 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000 };
    for (double f : ticks) {
        const float x = logX(f, plot);
        g.setColour(juce::Colour(0x382e7a9e));
        g.fillRect(x, top, 1.0f, height);
        const juce::String label = f >= 1000.0 ? juce::String(int(f / 1000.0)) + " k"
                                              : juce::String(int(f));
        g.setColour(juce::Colour(0xff4d7d99));
        g.drawText(label, int(x) + 2, int(plot.getBottom()) + 3, 30, 12,
                   juce::Justification::centredLeft, false);
    }
    g.setColour(juce::Colour(0xff4d7d99));
    g.drawText("20 Hz", int(plot.getX()) + 2, int(plot.getBottom()) + 3, 40, 12,
               juce::Justification::centredLeft, false);

    // the five crossovers the six bands are split on, each in the colour of the
    // band below it
    for (int i = 0; i < 5; ++i) {
        const float x = logX(double(param(("xf." + juce::String(i)).toRawUTF8())), plot);
        g.setColour(kBand[(size_t) i].withAlpha(0.5f));
        for (float y = top; y < top + height; y += 7.0f)
            g.fillRect(x, y, 1.0f, 3.0f);
    }

    if (silent) {
        g.setColour(juce::Colour(0x7380b4d2));
        g.setFont(monoFont(11.0f));
        g.drawText("ENGAGE INPUT TO ANALYSE", plot.toNearestInt().reduced(12, 0),
                   juce::Justification::centredLeft, false);
        return;
    }

    // the spectrum: one path per pixel column, filled and stroked with the
    // panel's blue -> teal -> gold -> ember gradient
    juce::Path trace;
    bool started = false;
    for (int i = 1; i < 512; ++i) {
        const double f = double(i) * sr / 1024.0;
        if (f < kFreqMin || f > kFreqMax) continue;
        const float x = logX(f, plot);
        const float y = yAt(bins[(size_t) i]);
        if (!started) { trace.startNewSubPath(x, y); started = true; }
        else trace.lineTo(x, y);
    }
    if (!started) return;

    juce::Path fill(trace);
    fill.lineTo(plot.getRight(), plot.getBottom());
    fill.lineTo(plot.getX(), plot.getBottom());
    fill.closeSubPath();

    juce::ColourGradient grad(juce::Colour(0xff2a63ff), plot.getX(), 0.0f,
                              juce::Colour(0xffff3d6e), plot.getRight(), 0.0f, false);
    grad.addColour(0.22, juce::Colour(0xff25cfc4));
    grad.addColour(0.48, juce::Colour(0xff9ff07a));
    grad.addColour(0.66, juce::Colour(0xffffd23d));
    grad.addColour(0.86, juce::Colour(0xffff7a4a));

    juce::Graphics::ScopedSaveState save(g);
    g.reduceClipRegion(frame);
    g.setGradientFill(grad);
    g.setOpacity(0.14f);
    g.fillPath(fill);
    g.setOpacity(0.5f);
    g.strokePath(trace, juce::PathStrokeType(1.2f));
}

/* ---- DYNAMIC EQ ----------------------------------------------------------- */

/* ---- the band chips -------------------------------------------------------- */

VoxAtlAudioProcessorEditor::BandChips::BandChips() {
    // the audit's handle on the band selection, as the BAND menu's was
    setComponentID("faceSelect");
    setMouseCursor(juce::MouseCursor::PointingHandCursor);
}

juce::Rectangle<int> VoxAtlAudioProcessorEditor::BandChips::chipAt(int index) const {
    const juce::Font font = monoFont(8.5f);
    int x = 0;
    for (int i = 0; i < 6; ++i) {
        const int width = int(std::ceil(textWidth(font, kBandNames[i]))) + 27;
        if (i == index) return { x, 0, width, kChipH };
        x += width + kChipGap;
    }
    return {};
}

int VoxAtlAudioProcessorEditor::BandChips::rowWidth() const {
    const juce::Font font = monoFont(8.5f);
    int width = 0;
    for (int i = 0; i < 6; ++i)
        width += int(std::ceil(textWidth(font, kBandNames[i]))) + 27 + (i > 0 ? kChipGap : 0);
    return width;
}

void VoxAtlAudioProcessorEditor::BandChips::setSelection(int index) {
    selected = juce::jlimit(0, 5, index);
    repaint();
}

void VoxAtlAudioProcessorEditor::BandChips::paint(juce::Graphics& g) {
    const juce::Font font = monoFont(8.5f);
    for (int i = 0; i < 6; ++i) {
        const auto chip = chipAt(i).toFloat();
        const bool lit = i == selected;
        if (lit) {
            // `.eq-chip.is-sel`'s box-shadow: 0 0 10px -2px var(--c)
            juce::Path shape;
            shape.addRoundedRectangle(chip, 4.0f);
            juce::DropShadow(kBand[(size_t) i].withAlpha(0.55f), 8, { 0, 0 }).drawForPath(g, shape);
        }
        g.setColour(juce::Colour(0xff04141f));
        g.fillRoundedRectangle(chip, 4.0f);
        g.setColour(lit ? kBand[(size_t) i] : juce::Colour(0xff123b52));
        g.drawRoundedRectangle(chip.reduced(0.5f), 4.0f, 1.0f);
        g.setColour(kBand[(size_t) i]);
        g.fillEllipse(chip.getX() + 7.0f, chip.getCentreY() - 2.5f, 5.0f, 5.0f);
        g.setColour(lit ? juce::Colour(0xffeaf6fd) : juce::Colour(0xff7d9fb3));
        g.setFont(font);
        g.drawText(kBandNames[i], int(chip.getX()) + 16, int(chip.getY()),
                   int(chip.getWidth()) - 20, int(chip.getHeight()),
                   juce::Justification::centredLeft, false);
    }
}

void VoxAtlAudioProcessorEditor::BandChips::mouseDown(const juce::MouseEvent& e) {
    for (int i = 0; i < 6; ++i)
        if (chipAt(i).contains(e.getPosition())) {
            setSelection(i);
            if (onPick) onPick(i);
            return;
        }
}

VoxAtlAudioProcessorEditor::EqCurve::EqCurve(VoxAtlAudioProcessor& p, Scope& s)
    : proc(p), scope(s) {
    setComponentID("eqCurve");
    bindParameters();
    // the nodes and the crossover ticks are grabbed here, so this component takes
    // the clicks; the knobs below are separate and are not passed through
    setInterceptsMouseClicks(true, false);
}

void VoxAtlAudioProcessorEditor::EqCurve::bindParameters() {
    // once per editor: the names are built here and never again
    for (int b = 0; b < 6; ++b) {
        const juce::String prefix = "bands." + juce::String(b) + ".";
        band[(size_t) b] = { proc.state().getRawParameterValue(prefix + "on"),
                             proc.state().getRawParameterValue(prefix + "gain"),
                             proc.state().getRawParameterValue(prefix + "freq"),
                             proc.state().getRawParameterValue(prefix + "q") };
    }
    for (int i = 0; i < 5; ++i)
        crossover[(size_t) i] = proc.state().getRawParameterValue("xf." + juce::String(i));
}

/* ---- the EQ window's own mouse -------------------------------------------
   A band node is dragged across for frequency and up and down for gain, and the
   five crossover ticks along the bottom for the splits. Grabbing one selects it
   as well, so the face below follows the hand instead of being a step that has
   to come first. */

juce::Point<float> VoxAtlAudioProcessorEditor::EqCurve::handlePoint(int index) const {
    const auto plot = getLocalBounds().toFloat().reduced(1.5f);
    const auto& b = band[(size_t) juce::jlimit(0, 5, index)];
    if (b.freq == nullptr || b.gain == nullptr) return {};
    return { logX(double(b.freq->load()), plot), eqYForDb(double(b.gain->load()), plot) };
}

juce::Point<float> VoxAtlAudioProcessorEditor::EqCurve::crossoverPoint(int index) const {
    const auto plot = getLocalBounds().toFloat().reduced(1.5f);
    const int i = juce::jlimit(0, 4, index);
    if (crossover[(size_t) i] == nullptr) return {};
    return { logX(double(crossover[(size_t) i]->load()), plot), plot.getBottom() - 6.0f };
}

int VoxAtlAudioProcessorEditor::EqCurve::hitHandle(juce::Point<float> p) const {
    for (int i = 0; i < 6; ++i)
        if (handlePoint(i).getDistanceFrom(p) <= 9.0f) return i;
    return -1;
}

int VoxAtlAudioProcessorEditor::EqCurve::hitCrossover(juce::Point<float> p) const {
    for (int i = 0; i < 5; ++i)
        if (crossoverPoint(i).getDistanceFrom(p) <= 9.0f) return i;
    return -1;
}

void VoxAtlAudioProcessorEditor::EqCurve::setParamValue(const juce::String& id, float value) {
    if (auto* param = proc.state().getParameter(id)) {
        const auto& range = param->getNormalisableRange();
        const float clamped = juce::jlimit(float(range.start), float(range.end), value);
        param->setValueNotifyingHost(param->convertTo0to1(clamped));
    }
}

void VoxAtlAudioProcessorEditor::EqCurve::openGesture(const juce::String& id) {
    if (auto* param = proc.state().getParameter(id)) {
        param->beginChangeGesture();
        dragging.push_back(param);
    }
}

void VoxAtlAudioProcessorEditor::EqCurve::beginBandGesture(int index) {
    const juce::String prefix = "bands." + juce::String(juce::jlimit(0, 5, index)) + ".";
    openGesture(prefix + "freq");
    openGesture(prefix + "gain");
}

void VoxAtlAudioProcessorEditor::EqCurve::beginCrossoverGesture(int index) {
    openGesture("xf." + juce::String(juce::jlimit(0, 4, index)));
}

void VoxAtlAudioProcessorEditor::EqCurve::setOnce(const juce::String& id, float value) {
    if (auto* param = proc.state().getParameter(id)) {
        param->beginChangeGesture();
        setParamValue(id, value);
        param->endChangeGesture();
    }
}

void VoxAtlAudioProcessorEditor::EqCurve::endDragGesture() {
    for (auto* param : dragging) param->endChangeGesture();
    dragging.clear();
}

VoxAtlAudioProcessorEditor::EqCurve::~EqCurve() {
    // a window closed mid-drag must not leave a host holding an open gesture
    endDragGesture();
}

void VoxAtlAudioProcessorEditor::EqCurve::pick(int selection) {
    selected = juce::jlimit(0, 5, selection);
    if (onPick) onPick(selected);
    repaint();
}

void VoxAtlAudioProcessorEditor::EqCurve::dragHandle(int index, juce::Point<float> to) {
    const auto plot = getLocalBounds().toFloat().reduced(1.5f);
    const int i = juce::jlimit(0, 5, index);
    // taking a band is what selects it, whether or not the hand then moves; only
    // when it changes, so a drag does not rebuild the face on every step
    if (selected != i) pick(i);
    const double hz = inverseLogX(to.x, plot);
    const double db = eqDbForY(to.y, plot);
    const juce::String prefix = "bands." + juce::String(i) + ".";
    setParamValue(prefix + "freq", float(std::round(hz)));
    setParamValue(prefix + "gain", float(std::round(db * 10.0) / 10.0));
    repaint();
}

/* One step of a drag, as mouseDrag takes it. The gesture opens on the step rather
   than on the press, so taking a node and letting go without moving it — a click
   that only picks the band — opens nothing for the host to close. */
void VoxAtlAudioProcessorEditor::EqCurve::dragFrom(int index, juce::Point<float> to) {
    if (dragging.empty()) beginBandGesture(index);
    dragHandle(index, to);
}

void VoxAtlAudioProcessorEditor::EqCurve::crossoverFrom(int index, juce::Point<float> to) {
    const int i = juce::jlimit(0, 4, index);
    if (crossover[(size_t) i] == nullptr) return;   // dragCrossover would write nothing
    if (dragging.empty()) beginCrossoverGesture(i);
    dragCrossover(i, to);
}

void VoxAtlAudioProcessorEditor::EqCurve::dragCrossover(int index, juce::Point<float> to) {
    const auto plot = getLocalBounds().toFloat().reduced(1.5f);
    const int i = juce::jlimit(0, 4, index);
    if (crossover[(size_t) i] == nullptr) return;
    // the splits keep their order and a 1.35x gap: a crossover pushed past its
    // neighbour would invert the band it defines
    const double below = i > 0 && crossover[(size_t) i - 1] != nullptr
                           ? double(crossover[(size_t) i - 1]->load()) * 1.35 : 40.0;
    const double above = i < 4 && crossover[(size_t) i + 1] != nullptr
                           ? double(crossover[(size_t) i + 1]->load()) / 1.35 : 16000.0;
    const double hz = juce::jlimit(below, juce::jmax(below + 1.0, above), inverseLogX(to.x, plot));
    setParamValue("xf." + juce::String(i), float(std::round(hz)));
    repaint();
}

void VoxAtlAudioProcessorEditor::EqCurve::nudgeQ(int index, int direction) {
    const int i = juce::jlimit(0, 5, index);
    const juce::String id = "bands." + juce::String(i) + ".q";
    const auto* raw = proc.state().getRawParameterValue(id);
    if (raw == nullptr || direction == 0) return;
    // a wheel notch is one complete change: there is no release to wait for
    setOnce(id, std::round((raw->load() + (direction > 0 ? 0.1f : -0.1f)) * 100.0f) / 100.0f);
    repaint();
}

void VoxAtlAudioProcessorEditor::EqCurve::takeHandle(int index) {
    dragKind = 0;
    dragIndex = juce::jlimit(0, 5, index);
    pick(dragIndex);          // taking a band is what selects it
}

void VoxAtlAudioProcessorEditor::EqCurve::takeCrossover(int index) {
    dragKind = 2;
    dragIndex = juce::jlimit(0, 4, index);
}

void VoxAtlAudioProcessorEditor::EqCurve::mouseDown(const juce::MouseEvent& e) {
    // a mouseUp that never arrives — a window hidden mid-drag — must not leave
    // the previous drag's gesture open for ever
    endDragGesture();
    if (const int h = hitHandle(e.position); h >= 0) {
        takeHandle(h);
        return;
    }
    if (const int x = hitCrossover(e.position); x >= 0) {
        takeCrossover(x);
        return;
    }
    dragKind = -1;
}

void VoxAtlAudioProcessorEditor::EqCurve::mouseDrag(const juce::MouseEvent& e) {
    if (dragKind == 0) dragFrom(dragIndex, e.position);
    else if (dragKind == 2) crossoverFrom(dragIndex, e.position);
}

void VoxAtlAudioProcessorEditor::EqCurve::mouseUp(const juce::MouseEvent&) {
    endDragGesture();
    dragKind = -1;
    dragIndex = -1;
}

void VoxAtlAudioProcessorEditor::EqCurve::mouseMove(const juce::MouseEvent& e) {
    const bool over = hitHandle(e.position) >= 0 || hitCrossover(e.position) >= 0;
    setMouseCursor(over ? juce::MouseCursor::PointingHandCursor : juce::MouseCursor::NormalCursor);
}

void VoxAtlAudioProcessorEditor::EqCurve::doubleClickHandle(int index) {
    // double-clicking a band isolates its range, as the panel does
    const auto* solo = proc.state().getRawParameterValue("solo");
    const int now = solo != nullptr ? int(std::lround(double(solo->load()))) : -1;
    // a double-click is one complete change, like a wheel notch
    setOnce("solo", float(now == index ? -1 : index));
    repaint();
}

void VoxAtlAudioProcessorEditor::EqCurve::mouseDoubleClick(const juce::MouseEvent& e) {
    const int h = hitHandle(e.position);
    if (h < 0) return;
    doubleClickHandle(h);
}

void VoxAtlAudioProcessorEditor::EqCurve::mouseWheelMove(const juce::MouseEvent& e,
                                                         const juce::MouseWheelDetails& wheel) {
    const int h = hitHandle(e.position);
    if (h < 0 || wheel.deltaY == 0.0f) return;
    nudgeQ(h, wheel.deltaY > 0.0f ? 1 : -1);
    pick(h);
}

double VoxAtlAudioProcessorEditor::EqCurve::responseAt(double hz) const {
    double db = 0.0;
    for (int b = 0; b < 6; ++b) {
        const auto& p = band[(size_t) b];
        if (p.on == nullptr || p.on->load() < 0.5f) continue;
        const float gain = p.gain->load();
        if (gain == 0.0f) continue;
        db += peakDb(hz, double(sampleRate), double(p.freq->load()), double(p.q->load()),
                     double(gain));
    }
    return db;
}

/* Ramer-Douglas-Peucker over an open polyline of screen points: keeps the ends
   and every point that carries more than `tolerance` pixels of shape, drops the
   rest. The work is capped, because the point count is what this exists to cut
   and a pathological frame must not cost more than the stroke it saves. */
/* The simplifier exists to make the stroke cheaper, so it may only spend a
   fraction of what the stroke costs. The price of a distance test and the price
   of the stroke are both measured on the frames before, so the budget follows
   the machine and the spectrum rather than a fixed guess: a smooth frame keeps a
   small budget, and a jagged one earns a bigger one only while it stays cheap. */
int VoxAtlAudioProcessorEditor::EqCurve::spectrumBudget(int count) const {
    if (spectrumStrokeMs <= 0.0 || spectrumSimplifyMs <= 0.0 || spectrumTestsSpent <= 0)
        return count * 8;                       // nothing measured yet
    const double perTest = spectrumSimplifyMs / double(spectrumTestsSpent);
    if (perTest <= 0.0) return count * 8;
    const int affordable = int((spectrumStrokeMs * 0.5) / perTest);
    return juce::jlimit(count * 4, count * 64, affordable);
}

int VoxAtlAudioProcessorEditor::EqCurve::simplifyPolyline(const juce::Point<float>* points, int count,
                                                         float tolerance, char* keep, int budget) {
    if (count < 3) {
        for (int i = 0; i < count; ++i) keep[i] = 1;
        return 0;
    }
    std::fill(keep, keep + count, 0);
    keep[0] = keep[count - 1] = 1;

    int stack[512];
    int top = 0;
    stack[top++] = 0;
    stack[top++] = count - 1;
    int spent = 0;
    bool ranOut = false;

    while (top > 0 && budget > 0) {
        const int last = stack[--top];
        const int first = stack[--top];
        const auto a = points[first], b = points[last];
        const auto span = b - a;
        const float length = span.getDistanceFromOrigin();
        float worst = -1.0f;
        int split = -1;
        int i = first + 1;
        for (; i < last && budget > 0; ++i) {
            --budget;
            ++spent;
            const auto p = points[i];
            const float distance = length > 1e-6f
                ? std::abs((p.x - a.x) * span.y - (p.y - a.y) * span.x) / length
                : p.getDistanceFromOrigin() - a.getDistanceFromOrigin();
            if (distance > worst) { worst = distance; split = i; }
        }
        if (i < last) ranOut = true;      // the budget, not the range, ended the scan
        if (split > 0 && worst > tolerance) {
            keep[split] = 1;
            if (top + 2 <= (int) std::size(stack)) {
                stack[top++] = first;
                stack[top++] = split;
                stack[top++] = split;
                stack[top++] = last;
            }
        }
    }
    if (ranOut) {
        // out of work: keep every point rather than drop ones never tested, so
        // the drawn line is never coarser than the stroke it was meant to save
        for (int i = 0; i < count; ++i) keep[i] = 1;
    }
    return spent;
}

void VoxAtlAudioProcessorEditor::EqCurve::refreshGrid() {
    const float pixels = juce::jmax(1.0f, getDesktopScaleFactor());
    gridCache = juce::Image(juce::Image::ARGB,
                            juce::jmax(1, juce::roundToInt(float(getWidth()) * pixels)),
                            juce::jmax(1, juce::roundToInt(float(getHeight()) * pixels)), true);
    juce::Graphics cg(gridCache);
    cg.addTransform(juce::AffineTransform::scale(pixels));
    paintGrid(cg);
}

void VoxAtlAudioProcessorEditor::EqCurve::refreshSpectrumColumns(float sr) {
    const auto plot = getLocalBounds().toFloat().reduced(1.5f);
    for (int i = 1; i < kSpectrumBins; ++i) {
        const double f = double(i) * double(sr) / 1024.0;
        const bool in = f >= kFreqMin && f <= kFreqMax;
        spectrumIn[(size_t) i] = in;
        spectrumX[(size_t) i] = in ? logX(f, plot) : 0.0f;
    }
    spectrumSr = sr;
}

void VoxAtlAudioProcessorEditor::EqCurve::paintGrid(juce::Graphics& g) {
    auto frame = getLocalBounds().toFloat();
    juce::Path shape;
    shape.addRoundedRectangle(frame.reduced(0.5f), 8.0f);
    g.setColour(juce::Colour(0xff03121c));
    g.fillPath(shape);

    auto plot = frame.reduced(1.5f);
    juce::ColourGradient bg(juce::Colour(0xff04141f), plot.getX(), plot.getY(),
                            juce::Colour(0xff020b12), plot.getX(), plot.getBottom(), false);
    g.setGradientFill(bg);
    g.fillPath(shape);

    constexpr float kDbTop = 18.0f, kDbBottom = -42.0f;
    auto yAt = [&](double db) {
        const float t = float((juce::jlimit(double(kDbBottom), double(kDbTop), db) - kDbBottom)
                              / (double(kDbTop) - kDbBottom));
        return plot.getBottom() - t * plot.getHeight();
    };

    // grid rows and frequency ticks, as the panel's EQ display draws them
    g.setFont(monoFont(9.5f));
    const int rows[] = { 18, 12, 6, 0, -6, -12, -18, -24, -30 };
    for (int db : rows) {
        const float y = yAt(db);
        g.setColour(db == 0 ? juce::Colour(0x5278bee1) : juce::Colour(0x2e286487));
        g.fillRect(plot.getX(), y, plot.getWidth(), 1.0f);
        g.setColour(db == 0 ? juce::Colour(0xff6f9ab4) : juce::Colour(0xff3f6a83));
        g.drawText(db == 0 ? juce::String("0 dB") : (db > 0 ? "+" : "") + juce::String(db),
                   int(plot.getX()) + 3, int(y) - 12, 40, 12, juce::Justification::centredLeft, false);
    }
    const double ticks[] = { 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000 };
    for (double f : ticks) {
        const float x = logX(f, plot);
        g.setColour(juce::Colour(0x2e286487));
        g.fillRect(x, plot.getY(), 1.0f, plot.getHeight());
        g.setColour(juce::Colour(0xff3f6a83));
        g.drawText(f >= 1000.0 ? juce::String(int(f / 1000.0)) + "k" : juce::String(int(f)),
                   int(x) + 2, int(plot.getBottom()) - 13, 30, 12,
                   juce::Justification::centredLeft, false);
    }
}

void VoxAtlAudioProcessorEditor::EqCurve::paint(juce::Graphics& g) {
    const double sr = proc.sampleRateNow() > 0.0 ? proc.sampleRateNow() : 48000.0;
    sampleRate = float(sr);

    if (!gridCache.isValid() || gridCache.getWidth() != juce::roundToInt(float(getWidth()) * juce::jmax(1.0f, getDesktopScaleFactor())))
        refreshGrid();
    g.drawImage(gridCache, getLocalBounds().toFloat());

    auto frame = getLocalBounds().toFloat();
    juce::Path shape;
    shape.addRoundedRectangle(frame.reduced(0.5f), 8.0f);
    auto plot = frame.reduced(1.5f);
    auto yAt = [&](double db) { return eqYForDb(db, plot); };

    // the analyser's bins behind the curve, faintly, as the panel shows them
    if (std::abs(spectrumSr - float(sr)) > 1e-3f) refreshSpectrumColumns(float(sr));
    {
        int count = 0;
        for (int i = 1; i < kSpectrumBins; ++i) {
            if (!spectrumIn[(size_t) i]) continue;
            const float y = yAt(scope.levelAt(double(i) * sr / 1024.0) + 60.0);   // -90..0 dB into the EQ's window
            spectrumPoints[(size_t) count++] = { spectrumX[(size_t) i], y };
        }
        // the stroke costs per segment, and the analyser hands over far more
        // columns than the drawn line needs: points that sit within a quarter
        // pixel of the line their neighbours already describe are dropped, so
        // the shape is the same but there is a fraction of the geometry to join
        constexpr float kSpectrumTolerance = 0.25f;   // pixels the line may move
        spectrumBudgetGiven = spectrumBudget(count);
        const auto simplifyStart = threadCpuSeconds();
        spectrumTestsSpent = simplifyPolyline(spectrumPoints.data(), count, kSpectrumTolerance,
                                             spectrumKeep.data(), spectrumBudgetGiven);
        const auto simplifyMs = (threadCpuSeconds() - simplifyStart) * 1000.0;
        spectrumSimplifyMs = spectrumSimplifyMs > 0.0 ? spectrumSimplifyMs * 0.8 + simplifyMs * 0.2
                                                      : simplifyMs;
        spectrum.clear();
        bool started = false;
        int drawn = 0;
        for (int i = 0; i < count; ++i) {
            if (spectrumKeep[(size_t) i] == 0) continue;
            const auto p = spectrumPoints[(size_t) i];
            if (!started) { spectrum.startNewSubPath(p); started = true; }
            else spectrum.lineTo(p);
            ++drawn;
        }
        spectrumColumns = count;
        spectrumKept = drawn;
        if (started) {
            g.setColour(juce::Colour(0xff25cfc4).withAlpha(0.16f));
            const auto strokeStart = threadCpuSeconds();
            g.strokePath(spectrum, juce::PathStrokeType(1.0f));
            const auto strokeMs = (threadCpuSeconds() - strokeStart) * 1000.0;
            spectrumStrokeMs = spectrumStrokeMs > 0.0 ? spectrumStrokeMs * 0.8 + strokeMs * 0.2
                                                      : strokeMs;
        }
    }

    // the five crossover ticks along the bottom, in the band-below colours
    for (int i = 0; i < 5; ++i) {
        if (crossover[(size_t) i] == nullptr) continue;
        const float x = logX(double(crossover[(size_t) i]->load()), plot);
        g.setColour(kBand[(size_t) i].withAlpha(0.45f));
        for (float y = plot.getY(); y < plot.getBottom() - 12.0f; y += 6.0f)
            g.fillRect(x, y, 1.0f, 2.0f);
    }

    // the summed response: filled to the 0 dB line, then stroked with its glow
    const int steps = juce::jlimit(80, 320, int(plot.getWidth() / 3.0f));
    juce::Path curvePath;
    for (int i = 0; i <= steps; ++i) {
        const float x = plot.getX() + plot.getWidth() * float(i) / float(steps);
        const double db = responseAt(inverseLogX(x, plot));
        const float y = yAt(db);
        if (i == 0) curvePath.startNewSubPath(x, y);
        else curvePath.lineTo(x, y);
    }
    juce::Path curveFill(curvePath);
    curveFill.lineTo(plot.getRight(), yAt(0.0));
    curveFill.lineTo(plot.getX(), yAt(0.0));
    curveFill.closeSubPath();

    juce::ColourGradient fillGrad(juce::Colour(0x33ffd23d), plot.getX(), plot.getY(),
                                  juce::Colour(0x293a7bf5), plot.getX(), plot.getBottom(), false);
    fillGrad.addColour(0.5, juce::Colour(0x1a25cfc4));
    g.setGradientFill(fillGrad);
    g.fillPath(curveFill);

    {
        juce::Graphics::ScopedSaveState save(g);
        g.reduceClipRegion(shape);
        juce::Path glow;
        juce::PathStrokeType(4.0f).createStrokedPath(glow, curvePath);
        g.setColour(kGold.withAlpha(0.45f));
        g.fillPath(glow);
        g.setColour(kGoldHigh);
        g.strokePath(curvePath, juce::PathStrokeType(1.8f));
    }

    // the band nodes, and the selected one larger
    for (int b = 0; b < 6; ++b) {
        const auto& p = band[(size_t) b];
        if (p.on == nullptr || p.freq == nullptr || p.gain == nullptr) continue;
        const bool on = p.on->load() != 0.0f;
        const float x = logX(double(p.freq->load()), plot);
        const float y = yAt(double(p.gain->load()));
        const float r = selected == b ? 6.5f : 4.5f;
        g.setColour(kBand[(size_t) b].withAlpha(on ? 1.0f : 0.35f));
        g.fillEllipse(x - r, y - r, r * 2.0f, r * 2.0f);
        g.setColour(juce::Colour(0xff04121c));
        g.fillEllipse(x - r * 0.45f, y - r * 0.45f, r * 0.9f, r * 0.9f);
    }

    // the selected band, read out at its node in the panel's own words:
    // "BAND 1 · 55 Hz · +0.0 dB · Q 0.70", in the band's colour
    {
        const int s = juce::jlimit(0, 5, selected);
        const auto& p = band[(size_t) s];
        if (p.freq != nullptr && p.gain != nullptr && p.q != nullptr) {
            const double hz = double(p.freq->load());
            const double gain = double(p.gain->load());
            const juce::String dot = juce::String::fromUTF8("\xc2\xb7");
            const juce::String freqText = hz >= 1000.0 ? juce::String(hz / 1000.0, 2) + " kHz"
                                                       : juce::String(juce::roundToInt(hz)) + " Hz";
            const juce::String gainText = juce::String(gain >= 0.0 ? "+" : "") + juce::String(gain, 1) + " dB";
            const juce::String text = juce::String("BAND") + " " + juce::String(s + 1)
                                    + " " + dot + " " + freqText
                                    + " " + dot + " " + gainText
                                    + " " + dot + " Q " + juce::String(double(p.q->load()), 2);
            const juce::Font font = monoFont(10.0f);
            const int width = juce::roundToInt(textWidth(font, text)) + 12;
            // above the node, but never off the window's own edges
            const int x = juce::jlimit(int(plot.getX()) + 2, int(plot.getRight()) - width - 2,
                                       int(logX(hz, plot)) - width / 2);
            const int y = juce::jlimit(int(plot.getY()) + 2, int(plot.getBottom()) - 22,
                                       int(yAt(gain)) - 28);
            const juce::Rectangle<int> box(x, y, width, 18);
            g.setColour(juce::Colour(0xe0031018));
            g.fillRect(box);
            g.setColour(kBand[(size_t) s]);
            g.drawRect(box, 1);
            g.setColour(juce::Colour(0xffe8f4fb));
            g.setFont(font);
            g.drawText(text, box.reduced(6, 0), juce::Justification::centredLeft, false);
        }
    }
}

/* ---- PITCH ROLL ----------------------------------------------------------- */

VoxAtlAudioProcessorEditor::PitchRoll::PitchRoll(VoxAtlAudioProcessor& p) : proc(p) {
    sung.fill(-1.0f);
    target.fill(-1.0f);
    setInterceptsMouseClicks(false, false);
}

void VoxAtlAudioProcessorEditor::PitchRoll::push(const voxatl::Telemetry& t) {
    pos = (pos + 1) % ticks;
    sung[(size_t) pos] = t.conf > 0.5f && t.midi > 0.5f ? t.midi + t.cents / 100.0f : -1.0f;
    target[(size_t) pos] = t.note > 0.5f ? t.note : -1.0f;
    filled = juce::jmin(ticks, filled + 1);
}

void VoxAtlAudioProcessorEditor::PitchRoll::paint(juce::Graphics& g) {
    auto area = getLocalBounds().toFloat();
    juce::Path frame;
    frame.addRoundedRectangle(area.reduced(0.5f), 8.0f);
    g.setColour(juce::Colour(0xff03121c));
    g.fillPath(frame);

    juce::ColourGradient bg(juce::Colour(0xff04141f), area.getX(), area.getY(),
                            juce::Colour(0xff031019), area.getX(), area.getBottom(), false);
    g.setGradientFill(bg);
    g.fillPath(frame);

    auto plot = area.reduced(1.5f).withTrimmedLeft(34.0f);
    // the panel keeps a keyboard under the lanes: the strip is a piano roll, not
    // a bare grid, and the keys say which notes are in the chosen key
    auto keys = plot.withTop(plot.getBottom() - juce::jlimit(20.0f, 34.0f, plot.getHeight() * 0.34f));
    plot = plot.withBottom(keys.getY() - 3.0f);

    // the lane range follows the take, with a floor of two octaves
    float lo = 200.0f, hi = 0.0f;
    for (int i = 0; i < filled; ++i) {
        const float v = sung[(size_t) ((pos - i + ticks * 2) % ticks)];
        if (v > 0.0f) { lo = juce::jmin(lo, v); hi = juce::jmax(hi, v); }
    }
    if (hi <= 0.0f) { lo = 55.0f; hi = 72.0f; }
    lo = std::floor(lo) - 2.0f;
    hi = std::ceil(hi) + 2.0f;
    if (hi - lo < 12.0f) { const float mid = 0.5f * (lo + hi); lo = mid - 6.0f; hi = mid + 6.0f; }

    auto yAt = [&](float midi) { return plot.getBottom() - (midi - lo) / (hi - lo) * plot.getHeight(); };

    // lanes: the panel tints the rows that belong to the key, and labels the Cs
    const int key = int(proc.state().getRawParameterValue("key")->load());
    const int scaleIndex = int(proc.state().getRawParameterValue("scale")->load());
    const auto mask = voxatl::scaleMask(key, voxatl::Scale(scaleIndex));
    for (int m = int(lo); m <= int(hi); ++m) {
        const float y = yAt(float(m));
        const int pc = ((m % 12) + 12) % 12;
        if (mask[(size_t) pc]) {
            g.setColour(juce::Colour(0x26ffd23d));
            g.fillRect(juce::Rectangle<float>(plot.getX(), y - 2.4f, plot.getWidth(), 4.8f));
        }
        g.setColour(pc == 0 ? juce::Colour(0x552ea0c8) : juce::Colour(0x141b4f6d));
        g.fillRect(plot.getX(), y, plot.getWidth(), 1.0f);
        if (pc == 0) {
            g.setColour(juce::Colour(0xffb7dff3));
            g.setFont(monoFont(10.5f));
            g.drawText(noteName(double(m)), int(area.getX()) + 2, int(y) - 8, 34, 15,
                       juce::Justification::centredLeft, false);
        }
    }

    // the sung pitch, oldest on the left, with the chain's target beneath it
    g.setColour(kGold.withAlpha(0.25f));
    for (int i = 0; i < filled; ++i) {
        const int index = (pos - i + ticks * 2) % ticks;
        const float v = target[(size_t) index];
        if (v <= 0.0f) continue;
        const float x = plot.getRight() - plot.getWidth() * float(i) / float(ticks);
        g.fillRect(x, yAt(v) - 1.0f, juce::jmax(1.0f, plot.getWidth() / float(ticks)), 2.0f);
    }

    juce::Path trace;
    bool started = false;
    for (int i = 0; i < filled; ++i) {
        const int index = (pos - i + ticks * 2) % ticks;
        const float v = sung[(size_t) index];
        const float x = plot.getRight() - plot.getWidth() * float(i) / float(ticks);
        if (v <= 0.0f) { started = false; continue; }
        if (!started) { trace.startNewSubPath(x, yAt(v)); started = true; }
        else trace.lineTo(x, yAt(v));
    }
    {
        juce::Graphics::ScopedSaveState save(g);
        g.reduceClipRegion(frame);
        juce::Path glow;
        juce::PathStrokeType(5.0f).createStrokedPath(glow, trace);
        g.setColour(kGold.withAlpha(0.28f));
        g.fillPath(glow);
        g.setColour(kGoldHigh);
        g.strokePath(trace, juce::PathStrokeType(1.8f));
    }

    // lock marks: where the target changed, in ember
    for (int i = 1; i < filled; ++i) {
        const int index = (pos - i + ticks * 2) % ticks;
        const int previous = (index - 1 + ticks) % ticks;
        const float a = target[(size_t) index], b = target[(size_t) previous];
        if (a <= 0.0f || b <= 0.0f || std::abs(a - b) < 0.01f) continue;
        const float x = plot.getRight() - plot.getWidth() * float(i) / float(ticks);
        g.setColour(kEmber.withAlpha(0.85f));
        g.fillEllipse(x - 2.0f, yAt(a) - 2.0f, 4.0f, 4.0f);
    }

    // ---- the keyboard, left to right as a real piano: gold keys are the notes
    // in this key, blue keys the rest, and the tonic carries an ember underline
    {
        auto isBlack = [](int m) {
            const int pc = ((m % 12) + 12) % 12;
            return pc == 1 || pc == 3 || pc == 6 || pc == 8 || pc == 10;
        };
        // the keyboard is the full 88-key piano, not the take's lane range
        // stretched across the panel: a two-octave take used to make every
        // white key more than a hundred pixels wide
        const int lowNote = 21, highNote = 108; // A0–C8
        int naturals = 0;
        for (int m = lowNote; m <= highNote; ++m) if (! isBlack(m)) ++naturals;
        if (naturals == 0 || keys.getWidth() <= 1.0f) return;
        const float natW = keys.getWidth() / float(naturals);
        auto inKey = [&](int m) { return mask[(size_t) (((m % 12) + 12) % 12)] != 0; };

        auto keyPath = [](juce::Path& p, float x, float y, float w, float h, float r,
                          bool tapered) {
            p.startNewSubPath(x + r, y);
            p.lineTo(x + w - r, y);
            p.quadraticTo(x + w, y, x + w, y + r);
            if (tapered) {
                p.lineTo(x + w * 0.92f, y + h);
                p.lineTo(x + w * 0.08f, y + h);
            } else {
                p.lineTo(x + w, y + h);
                p.lineTo(x, y + h);
            }
            p.lineTo(x, y + r);
            p.quadraticTo(x, y, x + r, y);
            p.closeSubPath();
        };

        int index = 0;
        for (int m = lowNote; m <= highNote; ++m) {
            if (isBlack(m)) { continue; }
            const float x = keys.getX() + float(index) * natW;
            const float kw = juce::jmax(1.0f, natW - 1.4f);
            const juce::Colour top = inKey(m) ? juce::Colour(0xffffe889) : juce::Colour(0xff2c62b8);
            const juce::Colour bottom = inKey(m) ? juce::Colour(0xffcf8a10) : juce::Colour(0xff3a74cf);
            juce::ColourGradient fill(top, x, keys.getY(), bottom, x, keys.getBottom(), false);
            g.setGradientFill(fill);
            juce::Path white;
            keyPath(white, x + 0.7f, keys.getY(), kw, keys.getHeight() - 1.0f, 2.0f, false);
            g.fillPath(white);
            // ivory rather than a solid paint chip: the key/scale colour still
            // reads, but the natural looks like a key you could play
            g.setColour(inKey(m) ? juce::Colour(0x30fff8e4) : juce::Colour(0x48e1f0ff));
            g.fillPath(white);
            g.setColour(juce::Colour(0x8c04121c));
            g.strokePath(white, juce::PathStrokeType(1.0f));
            // lit back edge and darker front lip: the key has depth instead of
            // reading as a flat rectangle
            g.setColour(inKey(m) ? juce::Colour(0x88fff4d6) : juce::Colour(0x40eaf6ff));
            g.fillRect(x + 1.7f, keys.getY() + 1.0f, juce::jmax(1.0f, natW - 3.4f), 1.0f);
            g.setColour(juce::Colour(0x3d030c13));
            g.fillRect(x + 1.2f, keys.getBottom() - 3.0f, juce::jmax(1.0f, natW - 2.4f), 1.0f);
            if (((m % 12) + 12) % 12 == key) {
                g.setColour(kEmber);
                g.fillRect(x + 3.0f, keys.getBottom() - 4.0f, juce::jmax(2.0f, natW - 6.0f), 2.0f);
            }
            if (((m % 12) + 12) % 12 == 0 && natW > 10.0f) {
                g.setColour(inKey(m) ? juce::Colour(0xee05131c) : juce::Colour(0xffd7eefa));
                g.setFont(monoFont(natW > 18.0f ? 9.5f : 8.0f));
                g.drawText(noteName(double(m)), int(x), int(keys.getBottom()) - 15, int(natW), 12,
                           juce::Justification::centred, false);
            }
            ++index;
        }

        // accidentals sit over the boundary their natural is on
        index = 0;
        for (int m = lowNote; m <= highNote; ++m) {
            if (! isBlack(m)) { ++index; continue; }
            const float bw = natW * 0.58f;
            const float bh = keys.getHeight() * 0.64f;
            const float x = keys.getX() + float(index) * natW - bw * 0.5f;
            g.setColour(juce::Colour(0x48000000));
            g.fillRoundedRectangle(x + 1.0f, keys.getY() + 1.5f, bw, bh, 2.5f);
            const juce::Colour top = inKey(m) ? juce::Colour(0xff6f5418) : juce::Colour(0xff132433);
            const juce::Colour bottom = inKey(m) ? juce::Colour(0xff1c1203) : juce::Colour(0xff02070c);
            juce::ColourGradient fill(top, x, keys.getY(), bottom, x, keys.getY() + bh, false);
            g.setGradientFill(fill);
            juce::Path black;
            keyPath(black, x, keys.getY(), bw, bh, 2.0f, true);
            g.fillPath(black);
            g.setColour(inKey(m) ? juce::Colour(0xfff0c84b) : juce::Colour(0xcc689bd6));
            g.strokePath(black, juce::PathStrokeType(inKey(m) ? 1.0f : 0.8f));
            g.setColour(juce::Colour(0x24ffffff));
            g.fillRect(x + 2.0f, keys.getY() + 1.0f, juce::jmax(1.0f, bw - 4.0f), 1.0f);
            if (((m % 12) + 12) % 12 == key) {
                g.setColour(kEmber);
                g.fillRect(x + 2.0f, keys.getY() + bh - 4.0f, juce::jmax(2.0f, bw - 4.0f), 2.5f);
            }
        }
    }
}

/* ---- LOCK LOG ------------------------------------------------------------- */

void VoxAtlAudioProcessorEditor::LockLog::add(const LockRow& row) {
    rows.insert(rows.begin(), row);
    if (rows.size() > 64) rows.pop_back();
    repaint();
}

void VoxAtlAudioProcessorEditor::LockLog::clear() {
    rows.clear();
    repaint();
}

void VoxAtlAudioProcessorEditor::LockLog::paint(juce::Graphics& g) {
    // the panel's dialog: a plate over the surface, its head, then the table
    paintPlate(g, getLocalBounds().toFloat());
    juce::Graphics::ScopedSaveState save(g);
    g.reduceClipRegion(getLocalBounds());

    drawDisplayLine(g, handFont(17.0f), "LOCK LOG",
                    { 23, 12, 200, 20 });
    g.setColour(juce::Colour(0xff6f9ab4));
    g.setFont(monoFont(8.5f));
    g.drawText(juce::String(int(rows.size())) + (rows.size() == 1 ? " lock" : " locks"),
               getWidth() - 210, 16, 100, 12, juce::Justification::centredRight, false);
    g.setColour(juce::Colour(0x8c1b4f6d));
    g.fillRect(23, 40, getWidth() - 46, 1);

    const int rowH = 17;
    int y = 50;
    g.setFont(monoFont(8.0f));
    const char* heads[] = { "TIME", "NOTE", "CENTS", "INTERVAL" };
    const int columns[] = { 24, 120, 320, 460 };
    for (int c = 0; c < 4; ++c) {
        g.setColour(juce::Colour(0xff5c7f97));
        g.drawText(heads[c], columns[c], y, 120, 12, juce::Justification::centredLeft, false);
    }
    y += rowH;

    if (rows.empty()) {
        g.setColour(juce::Colour(0xff6f9ab4));
        g.setFont(monoFont(9.0f));
        g.drawText("no targets yet: the log fills as the chain settles on notes",
                   24, y + 6, getWidth() - 48, 14, juce::Justification::centredLeft, false);
        return;
    }

    for (const auto& row : rows) {
        if (y + rowH > getHeight() - 12) break;
        g.setFont(monoFont(8.5f));
        g.setColour(kInk.withAlpha(0.86f));
        g.drawText(row.time, columns[0], y, 90, 12, juce::Justification::centredLeft, false);
        g.setColour(kGold);
        g.drawText(row.note, columns[1], y, 60, 12, juce::Justification::centredLeft, false);
        g.setColour(kInk);
        g.drawText(row.cents, columns[2], y, 80, 12, juce::Justification::centredLeft, false);
        g.setColour(juce::Colour(0xff8fb0c4));
        g.drawText(row.interval, columns[3], y, 90, 12, juce::Justification::centredLeft, false);
        y += rowH;
    }
}

/* ---- the editor ----------------------------------------------------------- */

namespace {
/* The size of the rack belongs to the person using it, not to the project, so it
   lives in the user's settings folder rather than in the plug-in state. */
juce::PropertiesFile& editorSettings() {
    static std::unique_ptr<juce::PropertiesFile> file;
    if (file == nullptr) {
        juce::PropertiesFile::Options options;
        options.applicationName = "VoxAtl";
        options.folderName = "VoxAtl";
        options.filenameSuffix = "settings";
        options.osxLibrarySubFolder = "Application Support";
        // the editor tests point this at a scratch file, so a test run never
        // rewrites the preference of whoever is at the machine
        if (const auto* scratch = std::getenv("VOXATL_EDITOR_SETTINGS"))
            file = std::make_unique<juce::PropertiesFile>(juce::File(scratch), options);
        else
            file = std::make_unique<juce::PropertiesFile>(options);
    }
    return *file;
}

int heightForWidth(int width) {
    return juce::roundToInt(float(width) * float(kEditorH) / float(kEditorW));
}

int rememberedWidth() {
    const int width = editorSettings().getIntValue("editorWidth", 0);
    return width > 0 ? juce::jlimit(kEditorW / 2, kEditorW * 2, width) : 0;
}
} // namespace

namespace {
    bool standInSet = false;
    juce::Rectangle<int> standInUser, standInTotal;
    double standInScale = 1.0;

    /* VOXATL_STANDIN_SCREEN=WxH stands a screen in through the environment, so
       the render tool and the live capture (which loads the built AU into another
       process) pin the opening size the same way. */
    void readStandInScreenFromEnv() {
        if (standInSet) return;
        const char* env = std::getenv("VOXATL_STANDIN_SCREEN");
        if (env == nullptr) return;
        int w = 0, h = 0;
        if (std::sscanf(env, "%dx%d", &w, &h) != 2 || w <= 0 || h <= 0) return;
        standInUser = { 0, 0, w, h };
        standInTotal = { 0, 0, w + 72, h + 167 };
        standInScale = 2.0;
        standInSet = true;
    }
}

juce::Rectangle<int> VoxAtlAudioProcessorEditor::fittingScreen() {
    readStandInScreenFromEnv();
    if (standInSet) return standInUser;
    const auto& displays = juce::Desktop::getInstance().getDisplays();
    const auto mouse = juce::Desktop::getMousePosition();
    auto* display = displays.getDisplayForRect({ mouse.x, mouse.y, 1, 1 });
    if (display == nullptr) display = displays.getPrimaryDisplay();
    return display != nullptr ? display->userArea : juce::Rectangle<int>();
}

int VoxAtlAudioProcessorEditor::widestOnScreen() const {
    const auto usable = fittingScreen();
    if (usable.isEmpty()) return kEditorW * 2;
    // 94% of the usable area leaves room for the host's window frame
    const int byWidth = juce::roundToInt(float(usable.getWidth()) * 0.94f);
    const int byHeight = juce::roundToInt(float(usable.getHeight()) * 0.94f)
                         * kEditorW / kEditorH;
    return juce::jlimit(kEditorW / 2, kEditorW * 2, juce::jmin(byWidth, byHeight));
}

int VoxAtlAudioProcessorEditor::defaultWidth() const {
    return juce::jmin(kEditorW, widestOnScreen());
}

void VoxAtlAudioProcessorEditor::logLine(const juce::String& body) {
    auto file = editorSettings().getFile().getSiblingFile("editor.log");
    // Append, rather than rewriting the file per line: a rewrite rewrote every
    // line ending and drifted a blank line between entries. The trim only runs
    // once the file is worth trimming.
    if (file.getSize() > 64 * 1024) {
        auto kept = juce::StringArray::fromLines(file.loadFileAsString());
        while (kept.size() > 200) kept.remove(0);
        file.replaceWithText(kept.joinIntoString("\n") + "\n");
        file = editorSettings().getFile().getSiblingFile("editor.log");
    }
    // binary append: exactly the bytes written, one LF per line, no translation.
    // The build leads every line: a log from an older plug-in is then obvious at
    // a glance instead of being read as a report on this one.
    const auto line = juce::String(VOXATL_VERSION) + "  "
                    + juce::Time::getCurrentTime().formatted("%Y-%m-%d %H:%M:%S") + "  " + body + "\n";
    std::ofstream out(file.getFullPathName().toStdString(), std::ios::binary | std::ios::app);
    out << line.toStdString();
}

juce::String VoxAtlAudioProcessorEditor::headerMicrocopy() {
    const juce::String dot = juce::String::fromUTF8("\xc2\xb7");
    return "PITCH " + dot + " DE-ESS " + dot + " DYNAMIC EQ " + dot + " v"
           + juce::String(VOXATL_VERSION);
}

juce::Colour VoxAtlAudioProcessorEditor::headerMicrocopyColour() {
    // the panel's #6d92a6 — the analyser legend's tone — at 0xaa, so the plate
    // reads through the print the way `.brand-sub` lets it
    return juce::Colour(0xaa6d92a6);
}

juce::Colour VoxAtlAudioProcessorEditor::headerSuiteColour() {
    // the panel's pale gold for the caption beside the wordmark, opaque: it is the
    // brand's own tone rather than the muted print underneath it
    return juce::Colour(0xfff0cf6b);
}

juce::Colour VoxAtlAudioProcessorEditor::headerChipColour() {
    // the panel's muted caption blue: the badges beside the status pill are
    // readouts, so they take the same tone the VOCAL SUITE caption is set in
    return juce::Colour(0xff8fb0c4);
}

juce::Colour VoxAtlAudioProcessorEditor::headerChipBorderColour() {
    // `.chip`'s hairline in the panel: a cool grey-blue at 40%, so the badge reads as
    // a plate on the bar rather than a block of colour
    return juce::Colour(0x661a4a65);
}

juce::Rectangle<int> VoxAtlAudioProcessorEditor::headerChipBox(int index) {
    const juce::Rectangle<int> top(kPad, kTopY, kEditorW - 2 * kPad, kTopH);
    // sized to the text each carries, so the zoom pair after STOP still fits
    static const int left[3] = { 602, 674, 734 };
    static const int wide[3] = { 66, 54, 62 };
    const int i = juce::jlimit(0, 2, index);
    return { top.getX() + left[i], top.getY() + 17, wide[i], 22 };
}

juce::Point<float> VoxAtlAudioProcessorEditor::eqHandlePoint(int index) const {
    return curve.handlePoint(index) + curve.getPosition().toFloat();
}

juce::Point<float> VoxAtlAudioProcessorEditor::eqCrossoverPoint(int index) const {
    return curve.crossoverPoint(index) + curve.getPosition().toFloat();
}

void VoxAtlAudioProcessorEditor::eqPressHandle(int index) {
    curve.takeHandle(index);
}

void VoxAtlAudioProcessorEditor::eqPressCrossover(int index) {
    curve.takeCrossover(index);
}

void VoxAtlAudioProcessorEditor::eqDragHandle(int index, juce::Point<float> to) {
    curve.dragFrom(index, to - curve.getPosition().toFloat());
}

void VoxAtlAudioProcessorEditor::eqDragCrossover(int index, juce::Point<float> to) {
    curve.crossoverFrom(index, to - curve.getPosition().toFloat());
}

void VoxAtlAudioProcessorEditor::eqNudgeQ(int index, int direction) {
    curve.nudgeQ(index, direction);
}

void VoxAtlAudioProcessorEditor::eqDoubleClickHandle(int index) {
    curve.doubleClickHandle(index);
}

void VoxAtlAudioProcessorEditor::eqEndDrag() {
    curve.endDragGesture();
}

int VoxAtlAudioProcessorEditor::eqSelection() const { return curve.selected; }

void VoxAtlAudioProcessorEditor::selectEqBand(int index) {
    const int selection = juce::jlimit(0, 5, index);
    curve.selected = selection;
    curve.repaint();
    chips.setSelection(selection);
    rebuildFace();
    syncSoloButton();
}

juce::Rectangle<int> VoxAtlAudioProcessorEditor::headerSuiteBox() {
    const juce::Rectangle<int> top(kPad, kTopY, kEditorW - 2 * kPad, kTopH);
    const float brandX = float(top.getX()) + 56.0f;
    const float brandWidth = glyphRunWidth(handFont(26.0f), "VOXATL");
    return { int(brandX + brandWidth + 12.0f), top.getY() + 11, 120, 14 };
}

juce::Rectangle<int> VoxAtlAudioProcessorEditor::headerMicrocopyBox() {
    const juce::Rectangle<int> top(kPad, kTopY, kEditorW - 2 * kPad, kTopH);
    const float brandX = float(top.getX()) + 56.0f;
    const float brandWidth = glyphRunWidth(handFont(26.0f), "VOXATL");
    return { int(brandX + brandWidth + 12.0f), top.getY() + 28, 220, 10 };
}

int VoxAtlAudioProcessorEditor::headerMicrocopyWidth() {
    return juce::roundToInt(glyphRunWidth(monoFont(7.0f), headerMicrocopy()));
}

juce::Point<float> VoxAtlAudioProcessorEditor::eqSpectrumCosts() const {
    return { float(curve.spectrumSimplifyMs), float(curve.spectrumStrokeMs) };
}

juce::Point<int> VoxAtlAudioProcessorEditor::eqSpectrumTests() const {
    return { curve.spectrumBudgetGiven, curve.spectrumTestsSpent };
}

juce::Point<int> VoxAtlAudioProcessorEditor::eqSpectrumGeometry() const {
    return { curve.spectrumColumns, curve.spectrumKept };
}

juce::String VoxAtlAudioProcessorEditor::clipboardReport(int* logLines) const {
    auto file = editorSettings().getFile().getSiblingFile("editor.log");
    juce::StringArray lines;
    lines.addLines(file.loadFileAsString());
    lines.removeEmptyStrings();
    while (lines.size() > 8) lines.remove(0);

    // a report needs to say which build, which screen and where the host put the
    // window before it says what the sizes were
    juce::StringArray text;
    const auto version = juce::String(VOXATL_VERSION);
    text.add("VoxAtl " + version + "  AU Vx01 VxAt  " + juce::SystemStats::getOperatingSystemName());
    // what the history was written by, beside what is running: a log left by
    // another build is then called out instead of being read as this one's
    if (lines.isEmpty()) {
        text.add("log empty");
    } else {
        const auto written = lines[lines.size() - 1].upToFirstOccurrenceOf("  ", false, false);
        text.add("log " + written + (written == version ? "  matches this build"
                                                        : "  STALE: not from this build"));
    }
    const auto area = getScreenBounds();
    const auto& displays = juce::Desktop::getInstance().getDisplays();
    if (standInSet) {
        // the same words a real screen gets: a report from a build machine should
        // read like any other, with the screen it was actually fitted to
        text.add("screen " + juce::String(standInUser.getWidth()) + "x"
                 + juce::String(standInUser.getHeight()) + " usable of "
                 + juce::String(standInTotal.getWidth()) + "x"
                 + juce::String(standInTotal.getHeight()) + ", scale "
                 + juce::String(standInScale, 2));
    } else if (auto* display = displays.getDisplayForRect(area)) {
        text.add("screen " + juce::String(display->userArea.getWidth()) + "x"
                 + juce::String(display->userArea.getHeight()) + " usable of "
                 + juce::String(display->totalArea.getWidth()) + "x"
                 + juce::String(display->totalArea.getHeight()) + ", scale "
                 + juce::String(display->scale, 2));
    } else {
        text.add("screen unknown");
    }
    text.add("window " + juce::String(area.getWidth()) + "x" + juce::String(area.getHeight())
             + " at " + juce::String(area.getX()) + "," + juce::String(area.getY())
             + "  editor " + juce::String(getWidth()) + "x" + juce::String(getHeight())
             + "  tick " + juce::String(tickCount));
    text.add("--- last " + juce::String(lines.size()) + " log line(s) ---");
    if (logLines != nullptr) *logLines = lines.size();
    text.addArray(lines);
    return text.joinIntoString("\n");
}

void VoxAtlAudioProcessorEditor::copyLog() {
    int copied = 0;
    const auto text = clipboardReport(&copied);
    juce::SystemClipboard::copyTextToClipboard(text);

    logLine("copied " + juce::String(copied) + " line(s) to the clipboard");
    copyLogButton.setButtonText("COPIED");
    juce::Component::SafePointer<VoxAtlAudioProcessorEditor> safe(this);
    juce::Timer::callAfterDelay(1500, [safe] {
        if (safe != nullptr) safe->copyLogButton.setButtonText("LOG");
    });
}

void VoxAtlAudioProcessorEditor::logSize() {
    juce::String window = "none";
    if (auto* peer = getPeer()) {
        const auto b = peer->getBounds();
        window = juce::String(b.getWidth()) + "x" + juce::String(b.getHeight())
               + " at " + juce::String(b.getX()) + "," + juce::String(b.getY());
    }
    const auto body = "editor " + juce::String(getWidth()) + "x" + juce::String(getHeight())
                    + "  window " + window
                    + "  fits " + juce::String(widestOnScreen()) + "px";
    if (body == lastSizeBody) return;
    lastSizeBody = body;
    // the tick count is the liveness signal: a frozen window logs the size and
    // then never counts again
    logLine(body + "  tick " + juce::String(tickCount));
}

void VoxAtlAudioProcessorEditor::rememberWidth() {
    auto& settings = editorSettings();
    if (settings.getIntValue("editorWidth", 0) == getWidth()) return;
    settings.setValue("editorWidth", getWidth());
    settings.saveIfNeeded();
}

VoxAtlAudioProcessorEditor::VoxAtlAudioProcessorEditor(VoxAtlAudioProcessor& p)
    : AudioProcessorEditor(&p), proc(p), scope(p), curve(p, scope), roll(p) {
    look = std::make_unique<Look>();
    setLookAndFeel(look.get());
    openedAt = juce::Time::getMillisecondCounterHiRes();
    const int startWidth = juce::jmin(rememberedWidth() > 0 ? rememberedWidth() : kEditorW,
                                      widestOnScreen());
    setSize(startWidth, heightForWidth(startWidth));
    // The rack keeps the panel's proportions at any size: a host can resize the
    // editor and the grip in its bottom-right corner does the same by hand, both
    // inside the same limits and both locked to the grid's shape.
    setResizable(true, true);
    setResizeLimits(kEditorW / 2, kEditorH / 2, kEditorW * 2, kEditorH * 2);
    if (auto* constrainer = getConstrainer())
        constrainer->setFixedAspectRatio(double(kEditorW) / double(kEditorH));

    // The hash of the editor sources this build compiled. It is published as the
    // component's ID so a built bundle can be checked against the sources it
    // came from: the plug-in links with LTO, so its objects are bitcode and a
    // literal search says nothing about whether a build is current.
    setComponentID(VOXATL_EDITOR_SHA);

    addAndMakeVisible(scope);
    addAndMakeVisible(curve);
    addAndMakeVisible(roll);
    addChildComponent(lockLog);
    lockLog.setVisible(false);
    lockLog.clearButton.onClick = [this] { lockLog.clear(); };
    lockLog.closeButton.onClick = [this] { lockLog.setVisible(false); repaint(); };
    lockLog.addAndMakeVisible(lockLog.clearButton);
    lockLog.addAndMakeVisible(lockLog.closeButton);

    addAndMakeVisible(loadButton);
    addAndMakeVisible(saveButton);
    addAndMakeVisible(resetButton);
    addAndMakeVisible(engageButton);
    addAndMakeVisible(stopButton);
    addAndMakeVisible(locksButton);
    addAndMakeVisible(faceToggleButton);
    zoomOutButton.setComponentID("zoomOut");
    zoomInButton.setComponentID("zoomIn");
    resetZoomButton.setComponentID("zoomReset");
    addAndMakeVisible(zoomOutButton);
    addAndMakeVisible(zoomInButton);
    addAndMakeVisible(resetZoomButton);
    copyLogButton.setComponentID("copyLog");
    copyLogButton.setTooltip("Copy the last eight lines of the size log");
    copyLogButton.onClick = [this] { copyLog(); };
    addAndMakeVisible(copyLogButton);
    // a quarter bigger or smaller a step, and the shape lock keeps the aspect
    resetZoomButton.onClick = [this] {
        setSize(defaultWidth(), heightForWidth(defaultWidth()));
        rememberWidth();
    };
    zoomOutButton.onClick = [this] { zoomBy(0.8f); };
    zoomInButton.onClick = [this] { zoomBy(1.25f); };
    addAndMakeVisible(chips);
    addAndMakeVisible(autoKeyButton);

    // the multiband's on/off and solo sit with the EQ band face: the compressor
    // is one section with the equaliser, not a second panel beside it
    mbOn = std::make_unique<juce::ToggleButton>("MB");
    mbOn->setComponentID("mbOn");
    addAndMakeVisible(*mbOn);
    mbOnAttachment = std::make_unique<juce::AudioProcessorValueTreeState::ButtonAttachment>(
        proc.state(), "mbOn", *mbOn);

    soloButton.setComponentID("solo");
    soloButton.onClick = [this] {
        if (auto* param = proc.state().getParameter("solo")) {
            const int band = juce::jlimit(0, 5, eqSelection());
            const int now = int(std::lround(value("solo")));
            const int want = now == band ? -1 : band;
            param->beginChangeGesture();
            param->setValueNotifyingHost(param->convertTo0to1(float(want)));
            param->endChangeGesture();
            syncSoloButton();
        }
    };
    addAndMakeVisible(soloButton);

    chips.onPick = [this](int index) { selectEqBand(index); };
    // the EQ window's nodes select what they drag, so the face follows the hand
    // rather than being a step that has to be taken first
    curve.onPick = [this](int selection) { selectEqBand(selection); };

    loadButton.onClick = [this] { loadBrowserPreset(); };
    saveButton.onClick = [this] { saveBrowserPreset(); };
    resetButton.onClick = [this] { proc.resetToDefaults(); };
    // the panel's ENGAGE/STOP pair: the chain in, the chain out
    engageButton.setClickingTogglesState(false);
    engageButton.onClick = [this] { setBool("bypass", false); };
    // the red chip is right from the first paint, not from the first timer tick
    engageButton.setToggleState(!boolValue("bypass"), juce::dontSendNotification);
    stopButton.onClick = [this] { setBool("bypass", true); };
    // the panel's STOP is plain white, not the dimmed ink the other chips use
    stopButton.setColour(juce::TextButton::textColourOffId, juce::Colours::white);
    stopButton.setColour(juce::TextButton::textColourOnId, juce::Colours::white);
    locksButton.onClick = [this] {
        lockLog.setVisible(!lockLog.isVisible());
        repaint();
    };
    faceToggleButton.onClick = [this] { setFaceOpen(!faceOpen); };
    autoKeyButton.onClick = [this] {
        // AUTO KEY: the panel takes the key from what it has been hearing
        const auto t = proc.telemetry();
        if (t.midi > 0.5f) {
            if (auto* param = proc.state().getParameter("key")) {
                const float pitchClass = float(int(std::lround(t.midi)) % 12);
                // one click, one complete gesture, so the host can undo it
                param->beginChangeGesture();
                param->setValueNotifyingHost(param->convertTo0to1(pitchClass));
                param->endChangeGesture();
            }
        }
    };

    limiterToggle = std::make_unique<juce::ToggleButton>("LIM");
    limiterToggle->setName("limiter");
    addAndMakeVisible(*limiterToggle);
    limiterAttachment = std::make_unique<juce::AudioProcessorValueTreeState::ButtonAttachment>(
        proc.state(), "limiter", *limiterToggle);

    // ---- AUTO-PITCH
    {
        const auto inner = panelInner(panelAt(0).area);
        addToggle("pitchOn", "ON", { inner.getRight() - 86, inner.getY() + 2, 34, kRowH });
        addToggle("formantOn", "KEEP", { inner.getRight() - 46, inner.getY() + 2, 46, kRowH });

        // the panel's own fader set, in its order: KEY, RETUNE, STRENGTH, FORMANT.
        // RETUNE carries the widest readout ("12.00 ms"), so its column is wider
        // and KEY's is narrower; together they still fill the panel's 214px.
        int x = inner.getX();
        struct FaderSpec { const char* id; const char* label; int width; };
        for (const auto& fader : { FaderSpec { "key", "KEY", 49 },
                                   FaderSpec { "retuneMs", "RETUNE", 61 },
                                   FaderSpec { "strength", "STRENGTH", kFaderW },
                                   FaderSpec { "formantSemis", "FORMANT", kFaderW } }) {
            addFader(fader.id, fader.label, { x, inner.getY() + 96, fader.width, kFaderH }, kGold);
            x += fader.width;
        }

        addChoice("scale", "SCALE", { inner.getX(), inner.getY() + 178, 214, 20 });
        addChoice("latencyMode", "LATENCY", { inner.getX(), inner.getY() + 202, 214, 20 });
    }

    // ---- DE-ESSER
    {
        const auto inner = panelInner(panelAt(2).area);
        addToggle("deessListen", "LISTEN", { inner.getRight() - 100, inner.getY() + 2, 58, kRowH });
        addToggle("deessOn", "ON", { inner.getRight() - 38, inner.getY() + 2, 38, kRowH });

        int x = inner.getX();
        for (const auto& fader : { std::pair<const char*, const char*> { "deessFreq", "FREQ" },
                                   { "deessThr", "THRESH" },
                                   { "deessRange", "RANGE" } }) {
            // the panel's own colours: FREQ gold, THRESH pale teal, RANGE violet
            const juce::Colour ink = juce::String(fader.first) == "deessThr" ? juce::Colour(0xff9fe8dc)
                                  : juce::String(fader.first) == "deessRange" ? juce::Colour(0xffa78bfa)
                                                                              : kGold;
            addFader(fader.first, fader.second, { x, inner.getY() + 40, kKnobW, 63 }, ink);
            x += kKnobStep;
        }
    }

    // ---- ENGINE (latency, oversampling and the output trims)
    {
        const auto inner = panelInner(panelAt(3).area);
        addChoice("oversample", "", { inner.getRight() - 58, inner.getY() + 2, 58, kRowH });

        const int widths[3] = { 60, 60, 60 };
        int x = inner.getX();
        const char* ids[3] = { "mix", "inGain", "outGain" };
        const char* labels[3] = { "MIX", "IN", "OUT" };
        for (int i = 0; i < 3; ++i) {
            addKnob(ids[i], labels[i], { x, inner.getY() + 44, widths[i], 52 });
            x += widths[i];
        }
    }

    rebuildFace();
    syncSoloButton();
    // the footer's limiter and reset are placed from the layout, and a host may
    // create the editor at the size it was given rather than resizing it
    resized();
    startTimerHz(30);
}

VoxAtlAudioProcessorEditor::~VoxAtlAudioProcessorEditor() {
    // the grip and the zoom chips both resize the rack; whichever was used last is
    // the size it reopens at
    rememberWidth();
    // the closing line closes the story the log tells: how long the editor lived
    // and how many times its timer ran while it did
    const double uptime = (juce::Time::getMillisecondCounterHiRes() - openedAt) / 1000.0;
    logLine("closed after " + juce::String(juce::roundToInt(uptime)) + "s  tick "
            + juce::String(tickCount) + "  editor " + juce::String(getWidth()) + "x"
            + juce::String(getHeight()));
    setLookAndFeel(nullptr);
}

bool VoxAtlAudioProcessorEditor::boolValue(const char* id) const {
    if (auto* v = proc.state().getRawParameterValue(id)) return v->load() > 0.5f;
    return false;
}

float VoxAtlAudioProcessorEditor::value(const char* id) const {
    if (auto* v = proc.state().getRawParameterValue(id)) return v->load();
    return 0.0f;
}

void VoxAtlAudioProcessorEditor::setBool(const char* id, bool on) {
    // a toggle click is a complete change, not an open gesture
    if (auto* param = proc.state().getParameter(id)) {
        param->beginChangeGesture();
        param->setValueNotifyingHost(on ? 1.0f : 0.0f);
        param->endChangeGesture();
    }
}

void VoxAtlAudioProcessorEditor::syncSoloButton() {
    const int band = juce::jlimit(0, 5, eqSelection());
    soloButton.setToggleState(int(std::lround(value("solo"))) == band,
                              juce::dontSendNotification);
}

void VoxAtlAudioProcessorEditor::addKnob(const juce::String& id, const juce::String& label,
                                          juce::Rectangle<int> area) {
    const auto* spec = specFor(id);
    auto caption = std::make_unique<Caption>();
    caption->setText(label, juce::dontSendNotification);
    caption->setFont(knobCaptionFont());
    caption->setColour(juce::Label::textColourId, kDim);
    caption->setJustificationType(juce::Justification::centred);
    caption->setBounds(area.getX(), area.getY() - 15, area.getWidth(), 14);
    addAndMakeVisible(*caption);

    auto slider = std::make_unique<juce::Slider>();
    slider->setName(id);
    slider->setSliderStyle(juce::Slider::RotaryVerticalDrag);
    styleValueBox(*slider);
    // true is isReadOnly: the box is a readout, so the rounded text it shows can
    // never be typed back into the value (setTextBoxStyle re-enables the box, so
    // this is the call that decides it, not styleValueBox)
    slider->setTextBoxStyle(juce::Slider::TextBoxBelow, true, area.getWidth(), 15);
    if (spec != nullptr) slider->setNormalisableRange(rangeFor(*spec));
    slider->setBounds(area);
    addAndMakeVisible(*slider);

    auto attachment = std::make_unique<juce::AudioProcessorValueTreeState::SliderAttachment>(
        proc.state(), id, *slider);

    sliders.push_back(std::move(slider));
    sliderLabels.push_back(std::move(caption));
    sliderAttachments.push_back(std::move(attachment));
    // last, so the box exists and the attachment has set a value to format
    if (spec != nullptr) {
        const auto s = *spec;
        auto& sliderRef = *sliders.back();
        sliderRef.textFromValueFunction = [s](double v) { return compactValue(s, v); };
        sliderRef.updateText();
    }
}

/* One of the panel's faders: a caption above, the track and chrome handle, the
   value under it. The caption and the value box are the knob's, so the two
   control types sit on the same baselines. */
void VoxAtlAudioProcessorEditor::addFader(const juce::String& id, const juce::String& label,
                                          juce::Rectangle<int> area, juce::Colour colour,
                                          bool face) {
    const auto* spec = specFor(id);
    auto caption = std::make_unique<Caption>();
    caption->setText(label, juce::dontSendNotification);
    caption->setFont(knobCaptionFont());
    caption->setColour(juce::Label::textColourId, kDim);
    caption->setJustificationType(juce::Justification::centred);
    caption->setBounds(area.getX(), area.getY() - 15, area.getWidth(), 14);
    addAndMakeVisible(*caption);

    const bool wholeSteps = id.endsWith(".thr") || id.endsWith(".ratio");
    auto slider = std::make_unique<WholeStepSlider>(wholeSteps);
    slider->setName(id);
    slider->setSliderStyle(juce::Slider::LinearVertical);
    slider->setColour(juce::Slider::trackColourId, colour);
    styleValueBox(*slider);
    slider->setTextBoxStyle(juce::Slider::TextBoxBelow, true, area.getWidth(), 15);
    if (spec != nullptr) slider->setNormalisableRange(rangeFor(*spec));
    slider->setBounds(area);
    addAndMakeVisible(*slider);

    auto attachment = std::make_unique<juce::AudioProcessorValueTreeState::SliderAttachment>(
        proc.state(), id, *slider);

    sliders.push_back(std::move(slider));
    sliderLabels.push_back(std::move(caption));
    sliderAttachments.push_back(std::move(attachment));
    // the band face's faders are thrown away and rebuilt per band, so they are
    // owned by the face's vectors rather than the rack's
    juce::Slider* placed = sliders.back().get();
    if (face) {
        faceSliders.push_back(std::move(sliders.back()));
        sliders.pop_back();
        faceLabels.push_back(std::move(sliderLabels.back()));
        sliderLabels.pop_back();
        faceAttachments.push_back(std::move(sliderAttachments.back()));
        sliderAttachments.pop_back();
    }
    if (spec != nullptr) {
        const auto s = *spec;
        auto& sliderRef = *placed;
        sliderRef.textFromValueFunction = [s](double v) { return compactValue(s, v); };
        sliderRef.updateText();
    }
}

void VoxAtlAudioProcessorEditor::addToggle(const juce::String& id, const juce::String& label,
                                           juce::Rectangle<int> area) {
    auto toggle = std::make_unique<juce::ToggleButton>(label);
    toggle->setName(id);
    toggle->setBounds(area);
    addAndMakeVisible(*toggle);
    toggleAttachments.push_back(std::make_unique<juce::AudioProcessorValueTreeState::ButtonAttachment>(
        proc.state(), id, *toggle));
    toggles.push_back(std::move(toggle));
}

/* The caption sits to the left of the menu, on the same line, so a menu in the
   switch row never pushes a caption up into the plate title. */
void VoxAtlAudioProcessorEditor::addChoice(const juce::String& id, const juce::String& label,
                                           juce::Rectangle<int> area) {
    const auto* spec = specFor(id);
    auto comboArea = area;

    if (label.isNotEmpty()) {
        const juce::Font captionFont(knobCaptionFont());
        const int captionWidth = juce::jmin(area.getWidth() - 40, textWidth(captionFont, label) + 6);
        auto caption = std::make_unique<Caption>();
        caption->setText(label, juce::dontSendNotification);
        caption->setFont(captionFont);
        caption->setColour(juce::Label::textColourId, kDim);
        caption->setJustificationType(juce::Justification::centredRight);
        caption->setBounds(area.getX(), area.getY() + 2, captionWidth, 16);
        addAndMakeVisible(*caption);
        sliderLabels.push_back(std::move(caption));
        comboArea = area.withTrimmedLeft(captionWidth + 4);
    }

    auto combo = std::make_unique<juce::ComboBox>();
    combo->setName(id);
    combo->setBounds(comboArea);
    if (spec != nullptr) {
        // the note names are a continuous parameter numbered 0..11, so the list
        // the host shows comes from displayChoices, not from spec->choices
        auto* keep = proc.state().getRawParameterValue("formantOn");
        const bool formantOn = keep == nullptr || keep->load() > 0.5f;
        const double sr = proc.sampleRateNow();
        int index = 0;
        for (const auto& c : voxatl::displayChoices(*spec)) {
            combo->addItem(displayChoice(id, juce::String(c), index, sr, formantOn), index + 1);
            ++index;
        }
    }
    addAndMakeVisible(*combo);
    comboAttachments.push_back(std::make_unique<juce::AudioProcessorValueTreeState::ComboBoxAttachment>(
        proc.state(), id, *combo));
    combos.push_back(std::move(combo));
}

/* The LATENCY menu's figures depend on the sample rate and on KEEP, and the menu
   is built once, so it is rewritten when either moves. changeItemText leaves the
   selection and the ComboBoxAttachment alone, which setItemListEntries would
   not. */
void VoxAtlAudioProcessorEditor::updateChoiceLabels() {
    const auto* spec = specFor("latencyMode");
    if (spec == nullptr) return;
    const double now = proc.sampleRateNow();
    const double sr = now > 0.0 ? now : 48000.0;
    auto* keep = proc.state().getRawParameterValue("formantOn");
    const bool formantOn = keep == nullptr || keep->load() > 0.5f;
    if (std::abs(sr - labelSampleRate) < 0.5 && formantOn == labelFormantOn) return;
    labelSampleRate = sr;
    labelFormantOn = formantOn;

    for (auto& combo : combos) {
        if (combo->getName() != "latencyMode") continue;
        int index = 0;
        for (const auto& c : voxatl::displayChoices(*spec)) {
            combo->changeItemText(index + 1, displayChoice("latencyMode", juce::String(c), index, sr, formantOn));
            ++index;
        }
        break;
    }
}

void VoxAtlAudioProcessorEditor::rebuildFace() {
    // Detach before deleting: a SliderAttachment that outlives its slider follows
    // a dangling reference when it is destroyed.
    faceAttachments.clear();
    faceOnAttachment.reset();

    for (auto& s : faceSliders) removeChildComponent(s.get());
    for (auto& l : faceLabels) removeChildComponent(l.get());
    if (faceOn != nullptr) removeChildComponent(faceOn.get());
    faceSliders.clear();
    faceLabels.clear();
    faceOn.reset();

    const int selection = juce::jlimit(0, 5, curve.selected);
    const juce::String prefix = "bands." + juce::String(selection) + ".";
    curve.selected = selection;
    chips.setSelection(selection);
    curve.repaint();

    const auto inner = panelInner(panelAt(4).area);
    const auto row = eqFaceRow(inner);

    // STATE: the band's own on/off, in the strip's first cell
    auto onToggle = std::make_unique<juce::ToggleButton>("ON");
    onToggle->setName(prefix + "on");
    onToggle->setBounds(row.state.getX() + 7, row.state.getY() + 22,
                        row.state.getWidth() - 14, 20);
    addAndMakeVisible(*onToggle);
    faceOnAttachment = std::make_unique<juce::AudioProcessorValueTreeState::ButtonAttachment>(
        proc.state(), prefix + "on", *onToggle);
    faceOn = std::move(onToggle);

    // the eight band values in the panel's own order, each a fader in its cell
    // and all of them in the selected band's colour
    const juce::Colour ink = kBand[(size_t) selection];
    const int count = juce::jmin(int(std::size(kFaceOrder)), int(row.cells.size()));
    for (int i = 0; i < count; ++i) {
        const auto& face = voxatl::kBandFaces[kFaceOrder[i]];
        const auto cell = row.cells[(size_t) i];
        // the caption sits above the fader, inside the cell, where the panel's
        // `.fader-label` does
        addFader(prefix + face.id, face.name,
                 { cell.getX() + 6, cell.getY() + 18, cell.getWidth() - 12,
                   cell.getHeight() - 21 }, ink, true);
    }

    // the face is rebuilt after a resize, so its new controls need the scale too
    applyUiScale();
}

void VoxAtlAudioProcessorEditor::setFaceOpen(bool open) {
    faceOpen = open;
    faceToggleButton.setToggleState(open, juce::dontSendNotification);
    for (auto& s : faceSliders) s->setVisible(open);
    for (auto& l : faceLabels) l->setVisible(open);
    if (faceOn != nullptr) faceOn->setVisible(open);
    // the cells are painted into the cached plate, so the strip coming or going
    // has to throw that cache away
    chrome = juce::Image();
    resized();
    repaint();
}

void VoxAtlAudioProcessorEditor::loadBrowserPreset() {
    auto chooser = std::make_shared<juce::FileChooser>("Load a VoxAtl preset (JSON)",
                                                      juce::File::getSpecialLocation(juce::File::userDocumentsDirectory),
                                                      "*.json");
    // the processor outlives the editor, so the callback holds it rather than
    // `this`: a host that closes the editor while the dialog is open would
    // otherwise run this against a destroyed object
    auto* processor = &proc;
    chooser->launchAsync(juce::FileBrowserComponent::openMode | juce::FileBrowserComponent::canSelectFiles,
                         [processor, chooser](const juce::FileChooser& fc) {
                             const auto file = fc.getResult();
                             if (file == juce::File {}) return;
                             // a preset that loads with a warning still has
                             // something to say — a mistyped option name was
                             // replaced by the first entry, and that is worth a
                             // dialog rather than a silent wrong setting
                             juce::String report;
                             const bool ok = processor->loadBrowserPreset(file.loadFileAsString(), report);
                             if (!ok || report.isNotEmpty())
                                 juce::AlertWindow::showMessageBoxAsync(
                                     ok ? juce::MessageBoxIconType::InfoIcon
                                        : juce::MessageBoxIconType::WarningIcon,
                                     "VoxAtl preset", report);
                         });
}

void VoxAtlAudioProcessorEditor::saveBrowserPreset() {
    auto chooser = std::make_shared<juce::FileChooser>("Save the current panel as a VoxAtl preset",
                                                      juce::File::getSpecialLocation(juce::File::userDocumentsDirectory)
                                                          .getChildFile("VoxAtl-preset.json"),
                                                      "*.json");
    auto* processor = &proc;
    chooser->launchAsync(juce::FileBrowserComponent::saveMode | juce::FileBrowserComponent::warnAboutOverwriting,
                         [processor, chooser](const juce::FileChooser& fc) {
                             const auto file = fc.getResult();
                             if (file == juce::File {}) return;
                             file.replaceWithText(processor->browserPresetJson());
                         });
}

void VoxAtlAudioProcessorEditor::paint(juce::Graphics& g) {
    if (!chrome.isValid() || chromeBounds != getLocalBounds()
        || std::abs(chromeScale - uiScale) > 1e-6f)
        refreshChrome();
    g.drawImage(chrome, getLocalBounds().toFloat());
    paintLive(g);
}

void VoxAtlAudioProcessorEditor::paintChrome(juce::Graphics& g) {
    paintChassis(g, { 0, 0, kEditorW, kEditorH });

    // ---- the top bar: `.topbar`'s plate, with its gold hairline beneath
    const juce::Rectangle<int> top(kPad, kTopY, kEditorW - 2 * kPad, kTopH);
    paintPlate(g, top.toFloat());
    {
        juce::ColourGradient hairline(juce::Colours::transparentBlack, float(top.getX()), 0.0f,
                                      juce::Colours::transparentBlack, float(top.getRight()), 0.0f, false);
        hairline.addColour(0.18, kGold.withAlpha(0.55f));
        hairline.addColour(0.50, kGoldHigh.withAlpha(0.55f));
        hairline.addColour(0.82, kGold.withAlpha(0.55f));
        g.setGradientFill(hairline);
        g.fillRect(float(top.getX()) + 2.0f, float(top.getBottom()) - 1.0f,
                   float(top.getWidth()) - 4.0f, 2.0f);
    }

    // the mark: the panel's gold tile with the mouth knocked out of it
    {
        const juce::Rectangle<float> tile(float(top.getX()) + 4.0f, float(top.getY()) + 6.0f, 44.0f, 44.0f);
        juce::Path shape;
        shape.addRoundedRectangle(tile, 12.0f);
        juce::DropShadow(kGold.withAlpha(0.30f), 9, { 0, 0 }).drawForPath(g, shape);
        juce::ColourGradient fill(kGoldHigh, tile.getX(), tile.getY(), kGold,
                                  tile.getX(), tile.getBottom(), false);
        g.setGradientFill(fill);
        g.fillPath(shape);
        const float glyphH = 28.0f;
        const float glyphW = glyphH * 23.0f / 34.0f;
        drawMouthGlyph(g, { tile.getCentreX() - glyphW * 0.5f, tile.getCentreY() - glyphH * 0.5f,
                            glyphW, glyphH },
                       juce::Colour(0xff05121b), juce::Colour(0xff05121b));
    }

    // VOXATL and its two captions, as the panel's `.brand-sub` sets them
    const float brandX = float(top.getX()) + 56.0f;
    {
        // the panel's drop-shadow(0 0 12px rgba(255,210,61,.28)) under the mark
        juce::GlyphArrangement glowRun;
        glowRun.addLineOfText(handFont(22.0f), "VOXATL", brandX, float(top.getY()) + 28.0f);
        juce::Path glowPath;
        glowRun.createPath(glowPath);
        juce::DropShadow(kGold.withAlpha(0.28f), 9, { 0, 0 }).drawForPath(g, glowPath);
    }
    const juce::String dot = juce::String::fromUTF8("\xc2\xb7");
    {
        // the panel sets the wordmark on a -2 degree tilt
        juce::Graphics::ScopedSaveState save(g);
        const float brandWidth = glyphRunWidth(handFont(26.0f), "VOXATL");
        g.addTransform(juce::AffineTransform::rotation(-0.0349f, brandX + brandWidth * 0.5f,
                                                      float(top.getY()) + 18.0f));
        g.setColour(kGold);
        drawDisplayLine(g, handFont(26.0f), "VOXATL",
                        { int(brandX), top.getY() + 3, 210, 30 });
    }
    g.setColour(headerSuiteColour());
    drawDisplayLine(g, handFont(10.5f), "VOCAL SUITE", headerSuiteBox());
    g.setColour(headerMicrocopyColour());
    g.setFont(monoFont(7.0f));
    // the build rides with the wordmark's microcopy: a host serving an old copy
    // of the plug-in then says so in its own window, with no log to open
    g.drawText(headerMicrocopy(), headerMicrocopyBox(),
               juce::Justification::centredLeft, false);


    // ---- the section plates
    for (const auto& panel : kPanels) {
        const auto area = panel.area;
        paintPlate(g, area.toFloat());
        g.setColour(panel.colour.withAlpha(0.6f));
        g.fillRect(area.getX() + 1, area.getY() + 12, 2, area.getHeight() - 24);
        g.setColour(panel.colour);
        paintPanelHead(g, panel);
    }

    // the analyser's legend, in the panel's four band colours
    {
        const auto& panel = panelAt(1);
        const auto inner = panelInner(panel.area);
        int x = inner.getRight();
        const char* names[4] = { "HIGH", "HI-MID", "LO-MID", "LOW" };
        g.setFont(monoFont(7.0f));
        for (int i = 3; i >= 0; --i) {
            const int w = textWidth(monoFont(7.0f), names[i]) + 12;
            x -= w;
            g.setColour(kBand[(size_t) i]);
            g.fillEllipse(float(x), float(inner.getY()) + 7.0f, 4.0f, 4.0f);
            g.setColour(juce::Colour(0xff6d92a6));
            g.drawText(names[i], x + 7, inner.getY() + 1, w, 14,
                       juce::Justification::centredLeft, false);
            x -= 8;
        }
    }

    // ---- the EQ face's cells: the panel's `.face-cell`, one plate per value,
    // painted here because the strip does not change between frames. The cell
    // captions live in them too; the values themselves are live.
    if (faceOpen) {
        const auto row = eqFaceRow(panelInner(panelAt(4).area));
        auto plate = [&g](juce::Rectangle<int> cell) {
            const auto area = cell.toFloat().reduced(0.5f);
            juce::ColourGradient fill(juce::Colour(0xff061a26), area.getX(), area.getY(),
                                      juce::Colour(0xff020d15), area.getX(), area.getBottom(), false);
            g.setGradientFill(fill);
            g.fillRoundedRectangle(area, 6.0f);
            g.setColour(juce::Colour(0xff103549));
            g.drawRoundedRectangle(area, 6.0f, 1.0f);
            // `.face-cell`'s inset: 0 1px 0 rgba(150, 210, 240, .05)
            g.setColour(juce::Colour(0x0da0d7f5));
            g.fillRect(area.getX() + 6.0f, area.getY() + 1.0f, area.getWidth() - 12.0f, 1.0f);
        };
        plate(row.state);
        for (const auto& cell : row.cells) plate(cell);
        plate(row.gr);

        // the two captions the strip paints itself: STATE and the reduction's
        g.setColour(juce::Colour(0xff567c92));
        g.setFont(monoFont(7.0f));
        g.drawText("STATE", row.state.getX() + 7, row.state.getY() + 5,
                   row.state.getWidth() - 14, 10, juce::Justification::centredLeft, false);
        g.drawText("GAIN REDUCTION", row.gr.getX() + 7, row.gr.getY() + 5,
                   row.gr.getWidth() - 14, 10, juce::Justification::centredLeft, false);
    }

    // ---- AUTO-PITCH's note plate
    {
        const auto inner = panelInner(panelAt(0).area);
        const juce::Rectangle<int> plate(inner.getX(), inner.getY() + 30, inner.getWidth(), 50);
        g.setColour(juce::Colour(0x59102739));
        g.fillRoundedRectangle(plate.toFloat(), 8.0f);
        g.setColour(juce::Colour(0x8c12415c));
        g.drawRoundedRectangle(plate.toFloat().reduced(0.5f), 8.0f, 1.0f);
    }

    // ---- the footer plate; its meters and figures are painted live
    {
        const juce::Rectangle<int> foot(kPad, kFootY, kEditorW - 2 * kPad, kFootH);
        paintPlate(g, foot.toFloat());
    }
}

/* The half of the rack that changes: the status pill and the readout badges,
   the note plate's figures, the de-esser's bite and gain reduction, the roll's
   meta line and the footer's meters. Only these rectangles are repainted on the
   timer, so a frame is one blit plus a few dozen glyph runs. */
void VoxAtlAudioProcessorEditor::paintLive(juce::Graphics& g) {
    juce::Graphics::ScopedSaveState liveLayer(g);
    g.addTransform(juce::AffineTransform::scale(uiScale)
                       .translated(float(uiOffset.x), float(uiOffset.y)));

    const juce::Rectangle<int> top(kPad, kTopY, kEditorW - 2 * kPad, kTopH);

    // status: the panel's `.status` group
    paintChip(g, { top.getX() + 384, top.getY() + 17, 84, 22 }, statusText,
              live ? kTeal : juce::Colour(0xff8fb0c4), live);
    g.setColour(juce::Colour(0xff6d92a6));
    g.setFont(monoFont(9.5f));
    g.drawText(statusDetail, top.getX() + 476, top.getY() + 20, 120, 16,
               juce::Justification::centredLeft, false);

    // the three readout badges, sized to the text they carry so the zoom pair
    // after STOP fits inside the bar's padding
    paintChip(g, headerChipBox(0), srText, headerChipColour());
    paintChip(g, headerChipBox(1), osText, headerChipColour());
    paintChip(g, headerChipBox(2), latText, headerChipColour());

    // ---- AUTO-PITCH's note plate
    {
        const auto inner = panelInner(panelAt(0).area);
        const juce::Rectangle<int> plate(inner.getX(), inner.getY() + 30, inner.getWidth(), 50);

        drawDisplayLine(g, handFont(26.0f), noteText, { plate.getX() + 8, plate.getY() + 4, 90, 32 });

        g.setFont(monoFont(8.5f));
        g.setColour(juce::Colour(0xff5c7f97));
        g.drawText("TARGET", plate.getX() + 100, plate.getY() + 5, 50, 11,
                   juce::Justification::centredLeft, false);
        g.setColour(kInk);
        g.setFont(monoFont(11.0f));
        g.drawText(targetText, plate.getX() + 148, plate.getY() + 2, 60, 14,
                   juce::Justification::centredLeft, false);
        g.setColour(kGoldHigh);
        g.setFont(monoFont(12.0f));
        g.drawText(centsText, plate.getX() + 100, plate.getY() + 16, 110, 15,
                   juce::Justification::centredLeft, false);

        // the cents track: zero in the middle, the marker where the voice sits
        const juce::Rectangle<float> track(float(plate.getX() + 100), float(plate.getY() + 35),
                                           float(plate.getWidth() - 110), 4.0f);
        g.setColour(kInk.withAlpha(0.12f));
        g.fillRect(track);
        g.setColour(kInk.withAlpha(0.28f));
        g.fillRect(track.getCentreX() - 0.5f, track.getY() - 2.0f, 1.0f, track.getHeight() + 4.0f);
        const float t = juce::jlimit(-1.0f, 1.0f, centsNow / 50.0f);
        const float mx = track.getCentreX() + t * track.getWidth() * 0.5f;
        g.setColour(kGold);
        g.fillRoundedRectangle(mx - 3.0f, track.getY() - 3.0f, 6.0f, track.getHeight() + 6.0f, 2.0f);
    }

    // ---- DE-ESSER's GR and BITE readouts
    {
        const auto inner = panelInner(panelAt(2).area);
        const int y = inner.getBottom() - 30;
        g.setFont(monoFont(8.5f));
        g.setColour(juce::Colour(0xff5c7f97));
        g.drawText("BITE", inner.getX(), y, 30, 11, juce::Justification::centredLeft, false);
        for (int i = 0; i < 4; ++i) {
            const float x = float(inner.getX() + 34 + i * 12);
            g.setColour(kBand[(size_t) 4].withAlpha(deessBite > 2000.0f + float(i) * 1500.0f ? 0.95f : 0.22f));
            g.fillRect(x, float(y) + 1.0f, 9.0f, 7.0f);
        }
        g.setColour(kInk);
        g.setFont(monoFont(10.0f));
        g.drawText(juce::String(deessBite, 0) + " Hz", inner.getX() + 86, y - 2, 60, 14,
                   juce::Justification::centredLeft, false);

        const int gy = y + 14;
        g.setColour(juce::Colour(0xff5c7f97));
        g.setFont(monoFont(8.5f));
        g.drawText("GR", inner.getX(), gy, 20, 11, juce::Justification::centredLeft, false);
        const juce::Rectangle<float> bar(float(inner.getX() + 24), float(gy) + 2.0f,
                                         float(inner.getWidth() - 70), 6.0f);
        g.setColour(kInk.withAlpha(0.10f));
        g.fillRoundedRectangle(bar, 3.0f);
        g.setColour(kTeal.withAlpha(0.9f));
        g.fillRoundedRectangle(bar.withWidth(bar.getWidth() * juce::jlimit(0.0f, 1.0f, deessGr / 24.0f)), 3.0f);
        g.setColour(kTeal);
        g.setFont(monoFont(10.0f));
        g.drawText(juce::String(deessGr, 1), inner.getRight() - 44, gy - 2, 44, 14,
                   juce::Justification::centredRight, false);
    }

    // ---- the EQ strip's gain reduction, under the selected band's faders
    if (faceOpen) {
        const auto row = eqFaceRow(panelInner(panelAt(4).area));
        const int band = juce::jlimit(0, 5, eqSelection());
        const float reduction = juce::jlimit(0.0f, 30.0f, gr[(size_t) band]);
        g.setColour(juce::Colour(0xffe8f4fb));
        g.setFont(monoFont(10.0f));
        g.drawText(juce::String(reduction, 1) + " dB", row.gr.getX() + 7, row.gr.getY() + 21,
                   row.gr.getWidth() - 14, 14, juce::Justification::centredLeft, false);
        const juce::Rectangle<float> bar(float(row.gr.getX() + 7), float(row.gr.getY() + 38),
                                         float(row.gr.getWidth() - 14), 5.0f);
        g.setColour(kInk.withAlpha(0.10f));
        g.fillRoundedRectangle(bar, 2.5f);
        g.setColour(kBand[(size_t) band]);
        g.fillRoundedRectangle(bar.withWidth(bar.getWidth()
                                                 * juce::jlimit(0.0f, 1.0f, reduction / 12.0f)),
                               2.5f);
    }

    // ---- the pitch roll's meta line
    {
        const auto inner = panelInner(panelAt(5).area);
        g.setFont(monoFont(9.0f));
        g.setColour(juce::Colour(0xff6d92a6));
        g.drawText(metaText, inner.getX() + 90, inner.getY() + 2, inner.getWidth() - 250, 16,
                   juce::Justification::centredRight, false);
    }

    // ---- the footer's IN/OUT meters, peaks and loudness
    {
        const juce::Rectangle<int> foot(kPad, kFootY, kEditorW - 2 * kPad, kFootH);
        const auto inner = foot.reduced(11, 8);

        g.setFont(monoFont(8.5f));
        g.setColour(juce::Colour(0xff5c7f97));

        auto meter = [&](int x, const char* label, float db) {
            g.setColour(juce::Colour(0xff5c7f97));
            g.drawText(label, x, inner.getY() + 4, 24, 12, juce::Justification::centredLeft, false);
            const juce::Rectangle<float> bar(float(x + 26), float(inner.getY() + 6), 116.0f, 8.0f);
            g.setColour(kInk.withAlpha(0.10f));
            g.fillRoundedRectangle(bar, 4.0f);
            const float frac = juce::jlimit(0.0f, 1.0f, (db + 60.0f) / 60.0f);
            juce::ColourGradient lit(kTeal, bar.getX(), 0.0f, kGold, bar.getRight(), 0.0f, false);
            lit.addColour(0.7, juce::Colour(0xff9ff07a));
            juce::Graphics::ScopedSaveState save(g);
            g.reduceClipRegion(bar.withWidth(bar.getWidth() * frac).toNearestInt());
            g.setGradientFill(lit);
            g.fillRoundedRectangle(bar, 4.0f);
        };
        meter(inner.getX(), "IN", inDb);
        meter(inner.getX() + 152, "OUT", outDb);

        g.setColour(juce::Colour(0xff6d92a6));
        g.setFont(monoFont(9.5f));
        g.drawText(pkText, inner.getX() + 304, inner.getY() + 0, 130, 14,
                   juce::Justification::centredLeft, false);
        g.setColour(kCool);
        g.drawText(lufsText, inner.getX() + 304, inner.getY() + 15, 130, 14,
                   juce::Justification::centredLeft, false);

        g.setColour(kGold);
        g.setFont(monoFont(9.5f));
        g.drawText(limText, inner.getX() + 452, inner.getY() + 15, 70, 14,
                   juce::Justification::centredLeft, false);
    }
}

/* The static half, built once at the display's pixel density on the same grid
   transform the live half uses, so the two line up to the pixel. */
void VoxAtlAudioProcessorEditor::refreshChrome() {
    const float pixels = juce::jmax(1.0f, getDesktopScaleFactor());
    chrome = juce::Image(juce::Image::ARGB,
                         juce::jmax(1, juce::roundToInt(float(getWidth()) * pixels)),
                         juce::jmax(1, juce::roundToInt(float(getHeight()) * pixels)), true);
    juce::Graphics cg(chrome);
    cg.fillAll(juce::Colour(0xff02090f));   // margins outside the grid, if a host makes any
    cg.addTransform(juce::AffineTransform::scale(pixels * uiScale)
                        .translated(pixels * float(uiOffset.x), pixels * float(uiOffset.y)));
    paintChrome(cg);
    chromeBounds = getLocalBounds();
    chromeScale = uiScale;
}

juce::Rectangle<int> VoxAtlAudioProcessorEditor::liveRect(juce::Rectangle<int> design) const {
    return design.toFloat()
        .transformedBy(juce::AffineTransform::scale(uiScale)
                           .translated(float(uiOffset.x), float(uiOffset.y)))
        .getSmallestIntegerContainer();
}

/* What the timer dirties: the readouts, never the plates. */
void VoxAtlAudioProcessorEditor::repaintLive() {
    repaint(liveRect({ kPad, kTopY, kEditorW - 2 * kPad, kTopH }));
    repaint(liveRect({ 25, 116, 214, 50 }));      // AUTO-PITCH note plate
    repaint(liveRect({ 1001, 181, 214, 50 }));    // DE-ESSER bite and GR
    // the EQ strip's gain reduction, which is a live reading like the two above
    if (faceOpen) repaint(liveRect(eqFaceRow(panelInner(panelAt(4).area)).gr));
    repaint(liveRect({ 25, 634, 1174, 26 }));     // PITCH ROLL meta line, right aligned
    repaint(liveRect({ kPad, kFootY, kEditorW - 2 * kPad, kFootH }));
}

void VoxAtlAudioProcessorEditor::resized() {
    uiScale = juce::jmin(float(getWidth()) / float(kEditorW),
                         float(getHeight()) / float(kEditorH));
    if (uiScale <= 0.0f) uiScale = 1.0f;
    // a host can hand us a window that is not the grid's shape; the rack keeps
    // its proportions and sits in the middle of whatever margin is left over
    uiOffset = { juce::jmax(0, (getWidth() - juce::roundToInt(float(kEditorW) * uiScale)) / 2),
                 juce::jmax(0, (getHeight() - juce::roundToInt(float(kEditorH) * uiScale)) / 2) };

    const auto innerTop = juce::Rectangle<int>(kPad + 16, kTopY + 2, kEditorW - 2 * kPad - 32, kTopH - 4);
    loadButton.setBounds(innerTop.getRight() - 398, kTopY + 19, 62, 24);
    saveButton.setBounds(innerTop.getRight() - 330, kTopY + 19, 62, 24);
    engageButton.setName("engage");
    engageButton.setBounds(innerTop.getRight() - 262, kTopY + 16, 100, 28);
    stopButton.setBounds(innerTop.getRight() - 156, kTopY + 19, 74, 24);
    zoomOutButton.setBounds(stopButton.getRight() + 4, kTopY + 20, 22, 22);
    zoomInButton.setBounds(zoomOutButton.getRight() + 4, kTopY + 20, 22, 22);
    // `1x` goes back to the grid's own width, whatever was remembered
    resetZoomButton.setBounds(zoomInButton.getRight() + 4, kTopY + 20, 26, 22);

    const auto pitchInner = panelInner(panelAt(0).area);
    autoKeyButton.setBounds(pitchInner.getX(), pitchInner.getY() + 228, 84, 20);

    const auto scopeInner = panelInner(panelAt(1).area);
    scope.setBounds(scopeInner.getX(), scopeInner.getY() + 24, scopeInner.getWidth(),
                    scopeInner.getHeight() - 24);

    const auto eqInner = panelInner(panelAt(4).area);
    const auto faceRow = eqFaceRow(eqInner);
    // the head, right to left: FACE, MB, SOLO, then the six band chips
    faceToggleButton.setBounds(eqInner.getRight() - 60, eqInner.getY() + 2, 64, kRowH - 2);
    if (mbOn != nullptr)
        mbOn->setBounds(eqInner.getRight() - 128, eqInner.getY() + 2, 54, kRowH);
    // the compressor's switches sit in the same head as the band face
    soloButton.setBounds(eqInner.getRight() - 192, eqInner.getY() + 2, 56, kRowH - 2);
    const int chipsW = chips.rowWidth();
    chips.setBounds(eqInner.getRight() - 200 - chipsW, eqInner.getY() + 1, chipsW, kChipH);
    if (faceOn != nullptr)
        faceOn->setBounds(faceRow.state.getX() + 7, faceRow.state.getY() + 22,
                          faceRow.state.getWidth() - 14, 20);

    // with the face open the curve stops above the strip; shut, it takes the room
    const int curveTop = eqInner.getY() + 30;
    const int curveBottom = faceOpen ? faceRow.state.getY() - kFaceGap
                                     : eqInner.getBottom() - 4;
    curve.setBounds(eqInner.getX(), curveTop, eqInner.getWidth(), curveBottom - curveTop);

    const auto rollInner = panelInner(panelAt(5).area);
    locksButton.setBounds(rollInner.getRight() - 64, rollInner.getY() + 1, 64, kRowH);
    roll.setBounds(rollInner.getX(), rollInner.getY() + 26, rollInner.getWidth(),
                   rollInner.getHeight() - 26);

    const auto footInner = juce::Rectangle<int>(kPad + 11, kFootY + 8, kEditorW - 2 * kPad - 22, kFootH - 16);
    copyLogButton.setBounds(footInner.getX() + 528, footInner.getY() + 4, 56, kRowH);
    if (limiterToggle != nullptr) {
        limiterToggle->setBounds(footInner.getX() + 620, footInner.getY() + 4, 54, kRowH);
        resetButton.setBounds(footInner.getRight() - 74, footInner.getY() + 2, 74, 22);
    }

    if (lockLog.isVisible()) {
        lockLog.setBounds(kPad, kEqY, kEditorW - 2 * kPad, kEqH + 8 + kRollH);
        lockLog.clearButton.setBounds(lockLog.getWidth() - 186, 14, 62, 20);
        lockLog.closeButton.setBounds(lockLog.getWidth() - 116, 14, 62, 20);
    }

    // a drag fires resized() many times; the timer writes at most one line a
    // tick, and only when the size actually changed
    sizeLogPending = true;

    applyUiScale();

    // Test-only hook: the live capture asks the editor where its visible
    // zoomOut control sits, so it clicks the control rather than a remembered
    // pixel. The file holds "centreX centreY width height" in editor coordinates.
    if (const char* path = std::getenv("VOXATL_EDITOR_ZOOM_TARGET")) {
        if (*path != '\0') {
            const auto area = getLocalArea(&zoomOutButton, zoomOutButton.getLocalBounds().toFloat());
            if (area.getWidth() > 0.0f && area.getHeight() > 0.0f) {
                juce::File(path).replaceWithText(
                    juce::String(area.getCentreX(), 2) + " "
                    + juce::String(area.getCentreY(), 2) + " "
                    + juce::String(area.getWidth(), 2) + " "
                    + juce::String(area.getHeight(), 2) + "\n");
            }
        }
    }
}

void VoxAtlAudioProcessorEditor::zoomBy(float factor) {
    const int minWidth = kEditorW / 2;
    const int maxWidth = juce::jmin(kEditorW * 2, widestOnScreen());
    const int width = juce::jlimit(minWidth, maxWidth, juce::roundToInt(float(getWidth()) * factor));
    setSize(width, heightForWidth(width));
    rememberWidth();
}

void VoxAtlAudioProcessorEditor::applyUiScale() {
    const auto transform = juce::AffineTransform::scale(uiScale)
                               .translated(float(uiOffset.x), float(uiOffset.y));
    for (auto* child : getChildren())
        // the host's own grip is positioned in editor coordinates, not the grid
        if (dynamic_cast<juce::ResizableCornerComponent*>(child) == nullptr)
            child->setTransform(transform);
}

void VoxAtlAudioProcessorEditor::logLock(const voxatl::Telemetry& t) {
    LockRow row;
    row.time = juce::Time::getCurrentTime().formatted("%H:%M:%S");
    row.note = noteName(double(t.note));
    row.cents = juce::String(t.cents >= 0.0f ? "+" : "") + juce::String(t.cents, 1) + " c";
    row.interval = lastNote > 0.5f
        ? juce::String((t.note - lastNote) >= 0.0f ? "+" : "") + juce::String(t.note - lastNote, 0) + " st"
        : juce::String("-");
    lockLog.add(row);
    lastNote = t.note;
}

void VoxAtlAudioProcessorEditor::timerCallback() {
    // the turn is counted before anything is logged, so a line written on the
    // first turn carries tick 1 rather than reading as a timer that never ran
    ++tickCount;
    // A host cannot drive every resize the same way: JUCE's AU v2 view wrapper
    // does not pass a host-initiated size change to the editor, and a VST3 host
    // rounds the locked minimum to 620x416. The live capture asks the editor
    // itself to take the checked-in resized size through this test-only hook,
    // after it has captured the opening view.
    if (const char* request = std::getenv("VOXATL_EDITOR_RESIZE")) {
        int w = 0, h = 0, used = 0;
        if (std::sscanf(request, "%dx%d%n", &w, &h, &used) == 2
            && request[used] == '\0'
            && w > 0 && h > 0
            && (w != getWidth() || h != getHeight()))
            setSize(w, h);
    }
    if (sizeLogPending) {
        sizeLogPending = false;
        logSize();
    }
    // a heartbeat every 10 s: a heartbeat in the log means the editor's message
    // loop is running, so a host window that looks frozen can be told apart from
    // an editor that never got a chance to run
    const double uptime = (juce::Time::getMillisecondCounterHiRes() - openedAt) / 1000.0;
    if (uptime - lastHeartbeat >= 10.0) {
        lastHeartbeat = uptime;
        logLine("alive " + juce::String(juce::roundToInt(uptime)) + "s  tick "
                + juce::String(tickCount) + "  editor " + juce::String(getWidth()) + "x"
                + juce::String(getHeight()));
    }
    const auto t = proc.telemetry();
    scope.tick();
    roll.push(t);

    const double sr = proc.sampleRateNow();
    // the LATENCY menu names each mode by the figure above it, so it follows the
    // sample rate and KEEP rather than staying frozen at construction
    updateChoiceLabels();
    srText = sr > 0.0 ? juce::String(sr / 1000.0, 1) + " kHz" : juce::String("--- kHz");
    osText = juce::String(t.oversample) + "x OS";
    // the chip shows what the host is compensating for. The chain's own figure
    // is only published once audio has run through it, so an editor opened on a
    // stopped transport used to read 0.0 ms.
    const double latencyMs = sr > 0.0 ? double(proc.getLatencySamples()) / sr * 1000.0 : 0.0;
    latText = juce::String(latencyMs, 1) + " ms";

    inDb = juce::Decibels::gainToDecibels(t.inPeak, -100.0f);
    outDb = juce::Decibels::gainToDecibels(t.outPeak, -100.0f);
    live = inDb > -60.0f;
    statusText = live ? "LIVE" : "IDLE";
    statusDetail = live ? "chain running" : "no signal";

    noteText = t.midi > 0.5f ? noteName(double(t.midi)) : juce::String(juce::CharPointer_UTF8("\xe2\x80\x94"));
    targetText = t.note > 0.5f ? noteName(double(t.note)) : juce::String(juce::CharPointer_UTF8("\xe2\x80\x94"));
    centsNow = t.midi > 0.5f ? t.cents : 0.0f;
    centsText = t.midi > 0.5f
        ? juce::String(t.cents >= 0.0f ? "+" : "") + juce::String(t.cents, 1) + " c"
        : juce::String(juce::CharPointer_UTF8("\xe2\x80\x94"));

    lufsDb = t.lufs;
    lufsText = juce::String(t.lufs, 1) + " LUFS-S";
    pkText = "PK " + juce::String(inDb, 0) + " / " + juce::String(outDb, 0);
    limGr = t.limGr;
    limText = "LIM " + juce::String(t.limGr, 1);
    deessGr = t.deessGr;
    deessBite = t.biteHz;
    for (int i = 0; i < 6; ++i) gr[(size_t) i] = t.gr[(size_t) i];

    const juce::String dot = juce::String::fromUTF8("\xc2\xb7");
    metaText = proc.state().getParameter("key")->getCurrentValueAsText() + " "
             + proc.state().getParameter("scale")->getCurrentValueAsText().toUpperCase()
             + " " + dot + " formant " + proc.state().getParameter("formantSemis")->getCurrentValueAsText()
             + " st " + dot + " 12 s window";

    if (t.note > 0.5f && std::abs(t.note - lastNote) > 0.01f) logLock(t);

    engageButton.setToggleState(!boolValue("bypass"), juce::dontSendNotification);
    syncSoloButton();

    curve.repaint();
    scope.repaint();
    roll.repaint();
    repaintLive();
}

void VoxAtlAudioProcessorEditor::tickNow() { timerCallback(); }
