/* Renders the plug-in editor offscreen and audits its layout: it writes a PNG of
   each band face and prints every problem it can find mechanically — children
   spilling out of their parent, controls overlapping each other, label text that
   does not fit, text boxes outside their slider, and controls sitting across the
   painted section plates. The audit runs on the 1240x831 design grid, the
   620x415 scaled minimum, every distinct size the zoom chips reach, and the
   off-aspect 1500x1500 host size, so a layout problem outside the design grid is
   caught at the size where it appears.

   Usage: editor_snapshot [<out-dir>]
          editor_snapshot --verify  [<image-dir>]   render afresh and compare each
                                                    shot with its checked-in PNG
          editor_snapshot --refresh [<image-dir>]   write the fresh renders over
                                                    them, saying how far each one
                                                    moved (after a reviewed change)

   <image-dir> defaults to the working directory, which is the repository root
   when the checked-in copies are the ones being checked.

   The copies are a reference per architecture. AppKit's text rasteriser rounds
   glyph edges differently on arm64 — the same editor put down 118 of 1,030,440
   pixels of editor-band1.png four steps apart on a macos-15 arm64 runner — so a
   set recorded on x86_64 called an arm64 render wrong on every one of the sixteen
   shots. A tolerance wide enough to cover that would also hide a real change of
   the same size, so each architecture is held to the pictures recorded on it, the
   way native/Tests/golden_audio.txt holds each architecture to its own lines. The
   x86_64 renders are the pictures the documentation shows and stay at the root;
   another architecture's live in an `editor-<arch>` folder beside them, and a
   machine whose folder is missing fails once, naming the folder and the command
   that records it, rather than sixteen times like an editor change.
   `--refresh` writes only the running architecture's set. A verify also compares
   the two sets with a tolerance wide enough for that glyph rounding, so a
   pixel-only change refreshed on one architecture cannot leave the other set
   stale while the exact check still holds each set to its own pixels.
   Each set also carries its provenance, written by `--refresh`: `editor-provenance.txt`
   at the root for x86_64 and `provenance.txt` inside `editor-<arch>/` for another
   architecture, naming the macOS version/build and runner image that drew it. A
   verify checks that before the pixel comparison so an OS or runner image change
   produces one clear message instead of sixteen unexplained pixel failures; on a
   machine with no GitHub runner image (`local`) it checks the file is present and
   complete but does not compare the runner's values.
   VOXATL_SHOT_ARCH asks the binary about another architecture's folder, and
   VOXATL_RUNNER_IMAGE_DATA points currentProvenance at another imagedata.json, for
   the tests. */
#include <juce_audio_processors/juce_audio_processors.h>
#include <juce_gui_extra/juce_gui_extra.h>

#include "../Source/PluginProcessor.h"
#include "../Source/PluginEditor.h"
#include "../Source/dsp/VoiceChain.h" /* targetLatency: what the menu must read */

#include "TestGuiLayer.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <map>
#include <string>
#include <vector>

namespace {

int problems = 0;

/* A refresh is the one write over the checked-in copies, so it is also the one
   place a wrong render becomes the picture of record. It reports, per shot, how
   far what it is about to write is from the copy it replaces, and counts the
   three cases here so the summary can say what the run moved. `refreshing` is set
   once the arguments are read, before the first render. */
bool refreshing = false;
int refreshedChanged = 0, refreshedUnchanged = 0, refreshedNew = 0;

struct Plates { const char* title; juce::Rectangle<int> area; };
/* the painted plates, in the editor's own layout: a control that leaves one of
   these rectangles is crossing a panel edge */
const Plates kPlates[] = {
    {"AUTO-PITCH", {14, 75, 236, 280}},
    {"SPECTRUM / ANALYSER", {260, 75, 720, 280}},
    {"DE-ESSER", {990, 75, 236, 156}},
    {"ENGINE", {990, 239, 236, 116}},
    {"DYNAMIC EQ", {14, 363, 1212, 252}},
    {"PITCH ROLL", {14, 623, 1212, 126}},
};

std::string describe(const juce::Component& c) {
    std::string s = c.getName().isNotEmpty() ? c.getName().toStdString() : std::string(typeid(c).name());
    // names are unhelpful on stock components, so prefer their visible text
    if (auto* label = dynamic_cast<const juce::Label*>(&c))
        s = "Label(\"" + label->getText().toStdString() + "\")";
    else if (auto* toggle = dynamic_cast<const juce::ToggleButton*>(&c))
        s = "Toggle(\"" + toggle->getButtonText().toStdString() + "\")";
    else if (auto* slider = dynamic_cast<const juce::Slider*>(&c))
        s = "Slider(" + slider->getName().toStdString() + ")";
    else if (dynamic_cast<const juce::ComboBox*>(&c) != nullptr)
        s = "ComboBox";
    else if (dynamic_cast<const juce::TextButton*>(&c) != nullptr)
        s = "TextButton(\"" + c.getName().toStdString() + "\")";
    const auto b = c.getBounds();
    return s + " [" + std::to_string(b.getX()) + "," + std::to_string(b.getY()) + " "
         + std::to_string(b.getWidth()) + "x" + std::to_string(b.getHeight()) + "]";
}

void report(const std::string& what) {
    ++problems;
    std::printf("  PROBLEM  %s\n", what.c_str());
}

/* What a parameter reports while a host listens: b = a gesture began, c = a value
   changed, e = a gesture ended. The editor writes its parameters directly, so the
   begin/end calls it makes are only visible here. */
struct GestureLog final : juce::AudioProcessorParameter::Listener {
    struct Event { char kind; int index; };
    std::vector<Event> events;
    void parameterValueChanged (int index, float) override
    { events.push_back ({'c', index}); }
    void parameterGestureChanged (int index, bool starting) override
    { events.push_back ({starting ? 'b' : 'e', index}); }
};

/* A window normally turns a click into a MouseEvent and calls the component's
   handler. These tests have no window, so they build the same event and call the
   same handler; the position and the down-position are what the component reads
   during the drag. */
juce::MouseEvent makeMouseEvent(juce::Component& target, juce::Point<float> position,
                                juce::Point<float> downPosition, bool dragged,
                                juce::ModifierKeys modifiers = {}, int clicks = 1) {
    const auto now = juce::Time::getCurrentTime();
    return { juce::Desktop::getInstance().getMainMouseSource(), position, modifiers,
             juce::MouseInputSource::defaultPressure,
             juce::MouseInputSource::defaultOrientation,
             juce::MouseInputSource::defaultRotation,
             juce::MouseInputSource::defaultTiltX,
             juce::MouseInputSource::defaultTiltY,
             &target, &target, now, downPosition, now, clicks, dragged };
}

void sendMouseDown(juce::Component& target, juce::Point<float> position) {
    target.mouseDown(makeMouseEvent(target, position, position, false));
}

void sendMouseDrag(juce::Component& target, juce::Point<float> from, juce::Point<float> to) {
    target.mouseDrag(makeMouseEvent(target, to, from, true));
}

void sendMouseUp(juce::Component& target, juce::Point<float> position) {
    target.mouseUp(makeMouseEvent(target, position, position, false));
}

void sendMouseDoubleClick(juce::Component& target, juce::Point<float> position) {
    target.mouseDoubleClick(makeMouseEvent(target, position, position, false, {}, 2));
}

void sendMouseWheel(juce::Component& target, juce::Point<float> position, float deltaY) {
    juce::MouseWheelDetails wheel;
    wheel.deltaX = 0.0f;
    wheel.deltaY = deltaY;
    wheel.isReversed = false;
    wheel.isSmooth = false;
    target.mouseWheelMove(makeMouseEvent(target, position, position, false), wheel);
}

float singleLineWidth(const juce::Font& font, const juce::String& text) {
    if (text.isEmpty()) return 0.0f;
    juce::TextLayout layout;
    juce::AttributedString as(text);
    as.setFont(font);
    layout.createLayout(as, 5000.0f);
    return layout.getWidth();
}

/* Everything a user can touch, plus the captions, in one flat list with their
   bounds relative to the editor. Float bounds keep the transform's exact
   subpixel edges, so rounding a scaled control outward cannot make two
   neighbours that only touch appear to overlap. */
struct Entry { juce::Rectangle<float> bounds; std::string label; };
template <typename T>
std::vector<T*> collect(juce::Component& root) {
    std::vector<T*> out;
    std::function<void(juce::Component&)> walk = [&](juce::Component& parent) {
        for (int i = 0; i < parent.getNumChildComponents(); ++i) {
            auto* child = parent.getChildComponent(i);
            if (auto* typed = dynamic_cast<T*>(child)) out.push_back(typed);
            walk(*child);
        }
    };
    walk(root);
    return out;
}

std::vector<Entry> flatten(juce::Component& root) {
    std::vector<Entry> out;
    std::function<void(juce::Component&)> walk = [&](juce::Component& parent) {
        for (int i = 0; i < parent.getNumChildComponents(); ++i) {
            auto* child = parent.getChildComponent(i);
            if (!child->isVisible()) continue;
            out.push_back({root.getLocalArea(child, child->getLocalBounds().toFloat()),
                           describe(*child)});
            // a control's own internals (text box, menu label) are part of it
            const bool opaque = dynamic_cast<juce::Slider*>(child) != nullptr
                             || dynamic_cast<juce::ComboBox*>(child) != nullptr
                             || dynamic_cast<juce::ToggleButton*>(child) != nullptr
                             || dynamic_cast<juce::TextButton*>(child) != nullptr;
            if (!opaque) walk(*child);
        }
    };
    walk(root);
    return out;
}

void audit(juce::Component& root, const char* title) {
    std::printf("\n== %s (%dx%d)\n", title, root.getWidth(), root.getHeight());

    // Every top-level child is drawn through the editor's single scale
    // transform, so its own bounds are in design coordinates. The checks below
    // use root coordinates, where the host actually draws the rack: a resize
    // can round two neighbours onto the same pixel or move a control across a
    // plate edge, and that is only visible at the size being audited.
    const auto entries = flatten(root);

    // The painted plates are written in design coordinates too. Map them into
    // root coordinates through the same transform as the controls so a scaled
    // or centred rack compares like with like.
    juce::Component* designRef = nullptr;
    for (auto* child : root.getChildren())
        if (dynamic_cast<juce::ResizableCornerComponent*>(child) == nullptr) {
            designRef = child;
            break;
        }
    const auto plateInRoot = [&](juce::Rectangle<int> design) {
        if (designRef == nullptr) return design.toFloat();
        return root.getLocalArea(designRef,
                                 design.translated(-designRef->getX(), -designRef->getY()).toFloat());
    };

    // 1. each child inside its parent
    std::function<void(juce::Component&)> containment = [&](juce::Component& parent) {
        for (int i = 0; i < parent.getNumChildComponents(); ++i) {
            auto* child = parent.getChildComponent(i);
            if (!child->isVisible()) continue;
            if (dynamic_cast<juce::Slider*>(&parent) != nullptr) continue;
            const auto b = parent.getLocalArea(child, child->getLocalBounds().toFloat());
            const auto local = parent.getLocalBounds().toFloat();
            if (!local.expanded(0.01f).contains(b)) {
                report(describe(parent) + " does not contain " + describe(*child)
                       + " (overhang " + std::to_string(int(std::ceil(b.getRight() - local.getRight())))
                       + " right, " + std::to_string(int(std::ceil(b.getBottom() - local.getBottom())))
                       + " bottom)");
            }
            containment(*child);
        }
    };
    containment(root);

    // 2. controls overlapping each other
    for (size_t i = 0; i < entries.size(); ++i)
        for (size_t j = i + 1; j < entries.size(); ++j) {
            const auto a = entries[i].bounds, b = entries[j].bounds;
            if (!a.intersects(b)) continue;
            const auto shared = a.getIntersection(b);
            // subpixel touches are rounding, not a control drawn over another
            if (shared.getWidth() < 0.5f || shared.getHeight() < 0.5f) continue;
            report(entries[i].label + " overlaps " + entries[j].label + " by "
                   + std::to_string(int(std::lround(shared.getWidth()))) + "x"
                   + std::to_string(int(std::lround(shared.getHeight()))));
        }

    // 3. text that does not fit
    for (auto* c : collect<juce::Label>(root)) {
        const auto needed = singleLineWidth(c->getFont(), c->getText());
        const float available = float(c->getWidth()) - 2.0f;
        if (needed > available)
            report(describe(*c) + " text needs " + std::to_string(int(needed + 0.5f))
                   + "px but has " + std::to_string(int(available)) + "px");
        juce::TextLayout layout;
        juce::AttributedString as(c->getText());
        as.setFont(c->getFont());
        layout.createLayout(as, float(c->getWidth()));
        if (layout.getHeight() > float(c->getHeight()) + 0.5f)
            report(describe(*c) + " text wraps to " + std::to_string(int(layout.getHeight()))
                   + "px in a " + std::to_string(c->getHeight()) + "px label");
    }
    for (auto* t : collect<juce::ToggleButton>(root)) {
        juce::Font f(juce::FontOptions(10.0f, juce::Font::bold));
        const auto needed = singleLineWidth(f, t->getButtonText());
        if (needed > float(t->getWidth()) - 4.0f)
            report(describe(*t) + " text needs " + std::to_string(int(needed + 0.5f))
                   + "px but has " + std::to_string(t->getWidth() - 4) + "px");
    }
    for (auto* cb : collect<juce::ComboBox>(root)) {
        const juce::Font f(juce::FontOptions(12.0f));
        const auto needed = singleLineWidth(f, cb->getText().isEmpty() ? "OVERSAMPLE" : cb->getText());
        if (needed > float(cb->getWidth()) - 26.0f)
            report(describe(*cb) + " shows \"" + cb->getText().toStdString() + "\" needing "
                   + std::to_string(int(needed + 0.5f)) + "px, has "
                   + std::to_string(cb->getWidth() - 26) + "px");
    }

    // 4. text boxes inside their sliders, and sliders with no room to draw
    for (auto* s : collect<juce::Slider>(root)) {
        if (s->getTextBoxPosition() == juce::Slider::NoTextBox) continue;
        const auto tb = s->getTextBoxPosition();
        const int textHeight = (tb == juce::Slider::TextBoxBelow || tb == juce::Slider::TextBoxAbove) ? 15 : 0;
        if (s->getHeight() < textHeight + 24)
            report(describe(*s) + " has " + std::to_string(s->getHeight() - textHeight)
                   + "px for its rotary above a " + std::to_string(textHeight) + "px text box");
    }

    // 5. controls crossing a painted plate edge
    for (const auto& e : entries)
        for (const auto& plate : kPlates) {
            const auto b = e.bounds;
            const auto area = plateInRoot(plate.area);
            if (!b.intersects(area)) continue;
            if (!area.expanded(0.01f).contains(b))
                report(e.label + " crosses the " + plate.title + " plate edge");
        }
}

/* Every render this run wrote, in the order it wrote them: the verify compares
   these with the checked-in copies, so a shot's name lives at the call that
   draws it rather than in a second list that has to be kept in step. */
std::vector<juce::String> writtenShots;

/* The machine and runner image that drew a set. AppKit's glyph rounding can
   change with the macOS build or runner image, so a new machine can turn every
   checked-in shot stale at once; the metadata lets verify say that instead of
   printing sixteen pixel counts that look like an editor change. */
struct Provenance {
    juce::String osVersion, osBuild, image, imageVersion;
};

juce::String plistString(const juce::String& plist, const juce::String& key) {
    const auto tag = "<key>" + key + "</key>";
    const auto at = plist.indexOf(tag);
    if (at < 0) return {};
    const auto open = plist.indexOf(at + tag.length(), "<string>");
    if (open < 0) return {};
    const auto start = open + 8;
    const auto close = plist.indexOf(start, "</string>");
    if (close < 0) return {};
    return plist.substring(start, close).trim();
}

Provenance currentProvenance() {
    Provenance p;
    const auto plist = juce::File("/System/Library/CoreServices/SystemVersion.plist").loadFileAsString();
    p.osVersion = plistString(plist, "ProductVersion");
    p.osBuild = plistString(plist, "ProductBuildVersion");
    juce::File imageDataFile("/Users/runner/imagedata.json");
    if (const char* overridden = std::getenv("VOXATL_RUNNER_IMAGE_DATA"))
        if (*overridden != '\0') imageDataFile = juce::File(overridden);
    // The runner writes an array of groups, each with a detail string; the Runner
    // Image detail carries `Image: <label>` and `Version: <version>` on its lines.
    const auto imageData = juce::JSON::parse(imageDataFile.loadFileAsString());
    if (const auto* groups = imageData.getArray()) {
        for (const auto& group : *groups) {
            if (group.getProperty("group", "").toString() != "Runner Image") continue;
            for (const auto& raw : juce::StringArray::fromLines(
                     group.getProperty("detail", "").toString())) {
                const auto line = raw.trim();
                if (line.startsWith("Image: ")) p.image = line.substring(7).trim();
                else if (line.startsWith("Version: ")) p.imageVersion = line.substring(9).trim();
            }
        }
    }
    if (p.image.isEmpty()) p.image = "local";
    if (p.imageVersion.isEmpty()) p.imageVersion = "none";
    return p;
}

Provenance readProvenance(const juce::File& file) {
    Provenance p;
    if (!file.existsAsFile()) return p;
    for (const auto& raw : juce::StringArray::fromLines(file.loadFileAsString())) {
        const auto line = raw.trim();
        if (line.isEmpty() || line.startsWith("#")) continue;
        const auto colon = line.indexOfChar(':');
        if (colon <= 0) continue;
        const auto key = line.substring(0, colon).trim();
        const auto value = line.substring(colon + 1).trim();
        if (key == "macOS version") p.osVersion = value;
        else if (key == "macOS build") p.osBuild = value;
        else if (key == "runner image") p.image = value;
        else if (key == "runner image version") p.imageVersion = value;
    }
    return p;
}

juce::String provenanceName(const std::string& shotArch) {
    return shotArch == "x86_64" ? "editor-provenance.txt" : "provenance.txt";
}

juce::File provenanceFile(const juce::File& shotSet, const std::string& shotArch) {
    return shotSet.getChildFile(provenanceName(shotArch));
}

juce::String provenanceLabel(const juce::File& shotSet, const std::string& shotArch) {
    const auto name = provenanceName(shotArch);
    return shotArch == "x86_64" ? name : shotSet.getFileName() + "/" + name;
}

/* Returns the one problem that blocks pixel comparison, or empty when the set
   records a complete provenance that agrees with this runner. A local machine
   has no runner image to compare, so its file is checked for completeness only. */
juce::String provenanceProblem(const juce::File& shotSet, const std::string& shotArch) {
    const auto file = provenanceFile(shotSet, shotArch);
    const auto label = provenanceLabel(shotSet, shotArch);
    if (!file.existsAsFile())
        return label + " is missing, so this set does not record the macOS version and runner"
                       " image that made it; record it on this machine with `editor_snapshot --refresh`";
    const auto recorded = readProvenance(file);
    if (recorded.osVersion.isEmpty() || recorded.osBuild.isEmpty()
        || recorded.image.isEmpty() || recorded.imageVersion.isEmpty())
        return label + " does not record macOS version, macOS build, runner image and runner image"
                       " version; record it on this machine with `editor_snapshot --refresh`";
    const auto current = currentProvenance();
    if (current.image == "local") {
        std::printf("provenance: %s is present and complete (a local machine has no runner image to compare)\n",
                    label.toRawUTF8());
        return {};
    }
    if (recorded.osVersion != current.osVersion || recorded.osBuild != current.osBuild
        || recorded.image != current.image || recorded.imageVersion != current.imageVersion)
        return label + " records macOS " + recorded.osVersion + " (" + recorded.osBuild
             + ") on runner image " + recorded.image + " " + recorded.imageVersion
             + ", but this run is macOS " + current.osVersion + " (" + current.osBuild
             + ") on runner image " + current.image + " " + current.imageVersion
             + "; an OS or runner image change can change glyph rendering, so the shots were not"
               " compared pixel for pixel; refresh them with `editor_snapshot --refresh` after"
               " looking at the fresh render";
    std::printf("provenance: %s matches this run (macOS %s (%s), runner image %s %s)\n",
                label.toRawUTF8(), current.osVersion.toRawUTF8(), current.osBuild.toRawUTF8(),
                current.image.toRawUTF8(), current.imageVersion.toRawUTF8());
    return {};
}

/* Defined below with the verify's comparison, which counts the same pixels: the
   writer asks it what it is about to replace. */
std::string shotChange(const juce::Image& fresh, const juce::Image& kept);

void snapshot(juce::Component& editor, const juce::File& file,
              juce::Rectangle<int> area = {}, float scale = 1.0f) {
    const auto bounds = area.isEmpty() ? editor.getLocalBounds() : area;
    const auto image = editor.createComponentSnapshot(bounds, true, scale);
    // Read the copy before deleting it: this is the only report anyone gets on a
    // refresh, because a regression that renders consistently wrong draws the
    // same picture every run and the next verify would agree with it.
    juce::String replaced;
    if (refreshing) {
        if (!file.existsAsFile()) {
            replaced = ", no copy was there to compare";
            ++refreshedNew;
        } else {
            const auto kept = juce::ImageFileFormat::loadFrom(file);
            if (kept.isNull()) {
                replaced = ", the copy it replaces will not decode as a PNG";
                ++refreshedChanged;
            } else {
                const auto change = shotChange(image, kept);
                replaced = ", " + juce::String(change);
                if (change == "unchanged") ++refreshedUnchanged; else ++refreshedChanged;
            }
        }
    }
    file.deleteFile();
    juce::FileOutputStream out(file);
    juce::PNGImageFormat png;
    const bool ok = out.openedOk() && png.writeImageToStream(image, out);
    std::printf("\nsnapshot %s: %s (%dx%d)%s\n", file.getFullPathName().toRawUTF8(),
                ok ? "written" : "FAILED", image.getWidth(), image.getHeight(),
                replaced.toRawUTF8());
    writtenShots.push_back(file.getFileName());
    if (!ok) ++problems;
}

/* Two renders of the same editor on the same machine are the same picture, so a
   difference is the editor having changed since the screenshot was taken — or a
   screenshot taken from another build. Two steps per channel are allowed for a
   rasteriser that rounds differently; past that the checked-in image is showing
   something the editor no longer draws. Pixels rather than bytes, because a PNG
   is free to compress the same picture two ways. */
constexpr int kShotTolerance = 2;

/* The two sets were rendered on different architectures, so their pixels are close
   but not equal where AppKit rounds glyph edges. Across this tree's sixteen shots
   the largest step between the sets is 5 of 255, and the largest share of pixels
   past the exact verify's 2-step tolerance is about 1.0%. A refreshed pixel-only
   change is a real editor change, not rounding: allow up to 8 of 255 on any one
   pixel and at most 2% of pixels past 2. A visible change past 8 fails anywhere;
   a broad small shift fails by share, even when every pixel stays under 8. */
constexpr int kSetPixelTolerance = 8;
constexpr double kSetChangedShare = 0.02;

struct SetDiff {
    long long changed = 0, total = 0;
    int worst = 0;
};

/* The count behind both the verify's refusal and the refresh's report: the pixel
   loop is the expensive part of either, and the two differ only in how they say
   it. A size change is not a count at all, so it is carried as the only fact
   there is. */
struct ShotDiff {
    bool sameSize = true;
    int keptWidth = 0, keptHeight = 0, freshWidth = 0, freshHeight = 0;
    long long differing = 0, total = 0;
    int worst = 0;
};

ShotDiff diffShots(const juce::Image& fresh, const juce::Image& kept) {
    ShotDiff d;
    d.keptWidth = kept.getWidth();
    d.keptHeight = kept.getHeight();
    d.freshWidth = fresh.getWidth();
    d.freshHeight = fresh.getHeight();
    if (fresh.getWidth() != kept.getWidth() || fresh.getHeight() != kept.getHeight()) {
        d.sameSize = false;
        return d;
    }
    const juce::Image::BitmapData a(fresh, juce::Image::BitmapData::readOnly);
    const juce::Image::BitmapData b(kept, juce::Image::BitmapData::readOnly);
    d.total = (long long) a.width * a.height;
    for (int y = 0; y < a.height; ++y)
        for (int x = 0; x < a.width; ++x) {
            const auto pa = a.getPixelColour(x, y), pb = b.getPixelColour(x, y);
            const int step = std::max({ std::abs(int(pa.getRed())   - int(pb.getRed())),
                                        std::abs(int(pa.getGreen()) - int(pb.getGreen())),
                                        std::abs(int(pa.getBlue())  - int(pb.getBlue())),
                                        std::abs(int(pa.getAlpha()) - int(pb.getAlpha())) });
            if (step > kShotTolerance) {
                ++d.differing;
                d.worst = std::max(d.worst, step);
            }
        }
    return d;
}

/* The same count between the two architectures' checked-in sets, for the tolerant
   cross-set check. The size is checked before this is called; here every pixel is
   counted, not only the ones past the exact tolerance, because the share of the
   picture that moved is the second half of the rule. */
SetDiff diffSetShots(const juce::Image& here, const juce::Image& there) {
    SetDiff d;
    const juce::Image::BitmapData a(here, juce::Image::BitmapData::readOnly);
    const juce::Image::BitmapData b(there, juce::Image::BitmapData::readOnly);
    d.total = (long long) a.width * a.height;
    for (int y = 0; y < a.height; ++y)
        for (int x = 0; x < a.width; ++x) {
            const auto pa = a.getPixelColour(x, y), pb = b.getPixelColour(x, y);
            const int step = std::max({ std::abs(int(pa.getRed())   - int(pb.getRed())),
                                        std::abs(int(pa.getGreen()) - int(pb.getGreen())),
                                        std::abs(int(pa.getBlue())  - int(pb.getBlue())),
                                        std::abs(int(pa.getAlpha()) - int(pb.getAlpha())) });
            d.worst = std::max(d.worst, step);
            if (step > kShotTolerance) ++d.changed;
        }
    return d;
}

std::string shotDifference(const juce::Image& fresh, const juce::Image& kept) {
    const auto d = diffShots(fresh, kept);
    if (!d.sameSize)
        return "is " + std::to_string(d.keptWidth) + "x" + std::to_string(d.keptHeight)
             + " and the editor now renders " + std::to_string(d.freshWidth) + "x"
             + std::to_string(d.freshHeight);
    // any difference is the checked-in image showing a picture the editor no
    // longer draws; the count and the worst step are what a reader needs to see
    if (d.differing == 0) return {};
    return std::to_string(d.differing) + " of " + std::to_string(d.total)
         + " px differ (by up to " + std::to_string(d.worst) + " of 255)";
}

/* What a refresh is about to write over, in the words the line beside it can
   carry: the share of the picture that moved as well as the count, because the
   question a refresh asks is whether this is the change that was meant. A
   consistently wrong render is the one drift the verify can never catch after
   the write, so this line is the only thing that can say so before it. */
std::string shotChange(const juce::Image& fresh, const juce::Image& kept) {
    const auto d = diffShots(fresh, kept);
    if (!d.sameSize)
        return "was " + std::to_string(d.keptWidth) + "x" + std::to_string(d.keptHeight)
             + ", this render is " + std::to_string(d.freshWidth) + "x"
             + std::to_string(d.freshHeight);
    if (d.differing == 0) return "unchanged";
    const double share = 100.0 * double(d.differing) / double(d.total == 0 ? 1 : d.total);
    char percent[16];
    std::snprintf(percent, sizeof percent, "%.1f%%", share);
    return std::to_string(d.differing) + " of " + std::to_string(d.total)
         + " px differ (" + percent + ", by up to " + std::to_string(d.worst) + " of 255)";
}

/* What a run of ink on a plate is made of. Each inked pixel's step off its own row
   of plate is compared with the step a palette tone asks for over that same plate:
   the best fit between the two is how much of the colour the rasteriser put down,
   and what is left after taking that out is the lean — how far the ink is from the
   tone, whatever the glyph coverage was. A header set in another palette entry
   leans; one drawn too faintly is short. Both are unreadable in a way the length
   and position of the run cannot see, so the same reading is taken of both lines in
   the header rather than two copies of the arithmetic drifting apart. */
struct InkReading {
    int pixels {0};
    int firstX {-1}, lastX {-1}, firstY {-1}, lastY {-1};
    double cover {0.0};
    double lean {1.0};
};

InkReading readInk(const juce::Image& shot, juce::Colour palette) {
    const double full = double(palette.getFloatAlpha());
    double addR = 0.0, addG = 0.0, addB = 0.0;   // the step the pixels took
    double askR = 0.0, askG = 0.0, askB = 0.0;   // the step the palette asks for
    InkReading out;
    for (int y = 0; y < shot.getHeight(); ++y) {
        float darkest = 1.0f;
        int plateX = 0;
        for (int x = 0; x < shot.getWidth(); ++x) {
            const float bright = shot.getPixelAt(x, y).getBrightness();
            if (bright < darkest) { darkest = bright; plateX = x; }
        }
        const auto plate = shot.getPixelAt(plateX, y);
        for (int x = 0; x < shot.getWidth(); ++x) {
            const auto px = shot.getPixelAt(x, y);
            if (px.getBrightness() < darkest + 0.05f) continue;
            ++out.pixels;
            if (out.firstX < 0) out.firstX = x;
            out.lastX = x;
            if (out.firstY < 0) out.firstY = y;
            out.lastY = y;
            addR += double(px.getFloatRed())   - double(plate.getFloatRed());
            addG += double(px.getFloatGreen()) - double(plate.getFloatGreen());
            addB += double(px.getFloatBlue())  - double(plate.getFloatBlue());
            askR += full * (double(palette.getFloatRed())   - double(plate.getFloatRed()));
            askG += full * (double(palette.getFloatGreen()) - double(plate.getFloatGreen()));
            askB += full * (double(palette.getFloatBlue())  - double(plate.getFloatBlue()));
        }
    }
    const double wantSq = askR * askR + askG * askG + askB * askB;
    out.cover = wantSq > 0.0 ? (addR * askR + addG * askG + addB * askB) / wantSq : 0.0;
    const double took = std::sqrt(addR * addR + addG * addG + addB * addB);
    const double restR = addR - out.cover * askR;
    const double restG = addG - out.cover * askG;
    const double restB = addB - out.cover * askB;
    const double rest = std::sqrt(restR * restR + restG * restG + restB * restB);
    out.lean = took > 0.0 ? rest / took : 1.0;
    return out;
}

/* The same reading for a hairline. A chip's border is one pixel at 40%, far below
   the step that separates a glyph from its plate, so instead of looking for ink
   above each row's darkest pixel it takes the two rows apart: the border's row and
   the fill three pixels in, column by column, and asks whether what the border adds
   leans the way its palette tone does. The fill is the background, so a border is
   read even where the plate behind it is nearly the same darkness. */
/* The arithmetic every frame reading shares: how much of the palette's stroke a
   line carries (cover) and how far the colour it does carry sits off that stroke
   (lean). One accumulator so the straight edges and the corners cannot drift
   apart in what they mean. */
struct EdgeFit {
    double addR {0.0}, addG {0.0}, addB {0.0};
    double askR {0.0}, askG {0.0}, askB {0.0};
    int pixels {0};
};

/* minCosine keeps samples whose step leans along the palette's tone and drops the
   rest. It is scale-invariant, so a faint arc still counts — its step is a short
   step in the right direction — while a neighbouring piece of chrome drawn in
   some other hue does not. At a corner that matters: the chip's own boundary
   against the plate puts ink inside the corner's patch, and without this the
   sample floor could never be reached there however invisible the arc was. */
void addEdgeSample(EdgeFit& fit, juce::Colour px, juce::Colour fill, juce::Colour palette,
                   double minCosine = 0.0) {
    if (px == fill) return;   // nothing was stroked at this sample
    const double full = double(palette.getFloatAlpha());
    if (minCosine > 0.0) {
        const double sr = double(px.getFloatRed())   - double(fill.getFloatRed());
        const double sg = double(px.getFloatGreen()) - double(fill.getFloatGreen());
        const double sb = double(px.getFloatBlue())  - double(fill.getFloatBlue());
        const double pr = full * (double(palette.getFloatRed())   - double(fill.getFloatRed()));
        const double pg = full * (double(palette.getFloatGreen()) - double(fill.getFloatGreen()));
        const double pb = full * (double(palette.getFloatBlue())  - double(fill.getFloatBlue()));
        const double step = std::sqrt(sr * sr + sg * sg + sb * sb);
        const double want = std::sqrt(pr * pr + pg * pg + pb * pb);
        const double cosine = step > 0.0 && want > 0.0 ? (sr * pr + sg * pg + sb * pb) / (step * want) : 0.0;
        if (cosine < minCosine) return;   // ink, but not this hairline's
    }
    ++fit.pixels;
    fit.addR += double(px.getFloatRed())   - double(fill.getFloatRed());
    fit.addG += double(px.getFloatGreen()) - double(fill.getFloatGreen());
    fit.addB += double(px.getFloatBlue())  - double(fill.getFloatBlue());
    fit.askR += full * (double(palette.getFloatRed())   - double(fill.getFloatRed()));
    fit.askG += full * (double(palette.getFloatGreen()) - double(fill.getFloatGreen()));
    fit.askB += full * (double(palette.getFloatBlue())  - double(fill.getFloatBlue()));
}

InkReading finishEdge(const EdgeFit& fit) {
    InkReading out;
    out.pixels = fit.pixels;
    out.lean = 1.0;
    const double wantSq = fit.askR * fit.askR + fit.askG * fit.askG + fit.askB * fit.askB;
    out.cover = wantSq > 0.0 ? (fit.addR * fit.askR + fit.addG * fit.askG + fit.addB * fit.askB) / wantSq
                             : 0.0;
    const double took = std::sqrt(fit.addR * fit.addR + fit.addG * fit.addG + fit.addB * fit.addB);
    const double restR = fit.addR - out.cover * fit.askR;
    const double restG = fit.addG - out.cover * fit.askG;
    const double restB = fit.addB - out.cover * fit.askB;
    const double rest = std::sqrt(restR * restR + restG * restG + restB * restB);
    out.lean = took > 0.0 ? rest / took : 1.0;
    return out;
}

InkReading readEdge(const juce::Image& shot, int edge, int fill, bool vertical, juce::Colour palette) {
    EdgeFit fit;
    const int across = vertical ? shot.getHeight() : shot.getWidth();
    const int limit = vertical ? shot.getWidth() : shot.getHeight();
    if (edge < 0 || edge >= limit || fill < 0 || fill >= limit) {
        InkReading empty;
        empty.lean = 1.0;
        return empty;
    }
    for (int i = 0; i < across; ++i) {
        const auto px = vertical ? shot.getPixelAt(edge, i) : shot.getPixelAt(i, edge);
        const auto bg = vertical ? shot.getPixelAt(fill, i) : shot.getPixelAt(i, fill);
        addEdgeSample(fit, px, bg, palette);
    }
    return finishEdge(fit);
}

/* The four rounded corners. A corner arc cannot be compared with a line three
   pixels inside the chip the way a straight edge can — at a corner that line is
   still the corner — so each sample's reference is the chip's own fill at the
   same angle, 2.5 px in along the arc's radius. Samples start 15° into each
   quarter arc so the joins with the straight runs stay out of the reading. */
InkReading readCorner(const juce::Image& shot, juce::Rectangle<float> chip, int corner,
                      juce::Colour palette) {
    constexpr float radius = 5.0f;      // paintChip's rounding
    constexpr float inset = 2.5f;       // where the fill reference sits, inside the stroke
    constexpr int kSamples = 13;
    EdgeFit fit;
    const float sx = (corner == 0 || corner == 3) ? -1.0f : 1.0f;
    const float sy = corner < 2 ? -1.0f : 1.0f;
    const juce::Point<float> centre { sx < 0.0f ? chip.getX() + radius : chip.getRight() - radius,
                                      sy < 0.0f ? chip.getY() + radius : chip.getBottom() - radius };
    for (int k = 0; k < kSamples; ++k) {
        const double t = (15.0 + 60.0 * k / double(kSamples - 1)) * juce::MathConstants<double>::pi / 180.0;
        const float px = centre.x + sx * radius * float(std::cos(t));
        const float py = centre.y + sy * radius * float(std::sin(t));
        // the fill reference, 2.5 px in along the radius — far enough inside the
        // stroke that whichever pixel it rounds to is chip, not hairline
        const float ix = centre.x + sx * (radius - inset) * float(std::cos(t));
        const float iy = centre.y + sy * (radius - inset) * float(std::sin(t));
        const auto pixel = [&](float fx, float fy) {
            const int x = juce::jlimit(0, shot.getWidth() - 1, int(std::floor(fx + 0.5f)));
            const int y = juce::jlimit(0, shot.getHeight() - 1, int(std::floor(fy + 0.5f)));
            return shot.getPixelAt(x, y);
        };
        const auto fill = pixel(ix, iy);
        // a 1 px stroke on an arc lands between pixels, so take the most-stroked
        // of the four the arc point falls between rather than one rounded guess:
        // the plate just outside deviates the other way and never wins this
        const auto toward = [&](juce::Colour c) {
            return (double(c.getFloatRed()) - double(fill.getFloatRed()))
                       * (double(palette.getFloatRed()) - double(fill.getFloatRed()))
                 + (double(c.getFloatGreen()) - double(fill.getFloatGreen()))
                       * (double(palette.getFloatGreen()) - double(fill.getFloatGreen()))
                 + (double(c.getFloatBlue()) - double(fill.getFloatBlue()))
                       * (double(palette.getFloatBlue()) - double(fill.getFloatBlue()));
        };
        juce::Colour best = fill;
        double bestScore = 0.0;
        for (float fx : { std::floor(px), std::ceil(px) })
            for (float fy : { std::floor(py), std::ceil(py) }) {
                const auto c = pixel(fx, fy);
                const double score = toward(c);
                if (score > bestScore) { bestScore = score; best = c; }
            }
        // 0.85 is ~32 degrees: anti-aliasing only ever shortens the palette's own
        // step, so a real arc sample points almost exactly along it, while the
        // chrome that leans off the tone (80% lean, ~53 degrees) falls outside
        addEdgeSample(fit, best, fill, palette, 0.85);
    }
    return finishEdge(fit);
}

} // namespace

int main(int argc, char** argv) {
    std::setvbuf(stdout, nullptr, _IONBF, 0);  // keep the audit visible if anything crashes

    // the editor is audited offscreen, so this asks for no window server (see
    // TestGuiLayer.h); the first line of the log says which way it went
    TestGuiLayer gui;

    // Three ways in: render into a folder (what the packaging run does), hold the
    // checked-in screenshots to a fresh render, or rewrite them after a reviewed
    // editor change. The folder is where the PNGs live — the repository root, where
    // the checked-in copies sit.
    // One mode and at most one folder, which is what the usage says: a second of
    // either is a typo, and choosing for it would answer a different question —
    // `--verify --refresh` would write over the copies just asked about.
    const auto usage = [] {
        std::printf("usage: editor_snapshot [<out-dir>] | --verify [<image-dir>] | --refresh [<image-dir>]\n");
        return 2;
    };
    bool verify = false, refresh = false, haveDir = false;
    juce::File shotDir = juce::File::getCurrentWorkingDirectory();
    for (int i = 1; i < argc; ++i) {
        const juce::String arg(argv[i]);
        if (arg == "--verify" || arg == "--refresh") {
            if (verify || refresh) return usage();
            if (arg == "--verify") verify = true; else refresh = true;
        } else if (arg.startsWith("-") || haveDir) {
            return usage();
        } else {
            shotDir = juce::File(arg);
            haveDir = true;
        }
    }
    refreshing = refresh;

    // Which set of pictures this machine is held to. The compile-time answer is
    // the machine the arithmetic of a rasteriser runs on — a universal build's
    // x86_64 slice has __aarch64__ undefined — and the environment hook lets one
    // machine ask about the other's folder.
    std::string shotArch = "x86_64";
#if defined(__aarch64__) || defined(__arm64__)
    shotArch = "arm64";
#endif
    if (const char* forced = std::getenv("VOXATL_SHOT_ARCH"))
        if (*forced != '\0') shotArch = forced;
    // An x86_64 render is the picture the docs show, so it stays where it is; any
    // other architecture's set is a folder beside the root's, named for it.
    juce::File shotSet = shotDir;
    if ((verify || refresh) && shotArch != "x86_64")
        shotSet = shotDir.getChildFile("editor-" + juce::String(shotArch));

    // A verify renders where nobody reads, so a failing run can point at the
    // images that were just drawn without having written over the ones it is
    // asking about. A refresh renders straight into the folder, which is the
    // overwrite; a plain run renders where it was told, as it always has. Only
    // the folder being rendered into is created: a verify that made the folder
    // it was asking about would answer with an empty one.
    juce::File outDir = (verify || refresh) ? shotSet : shotDir;
    if (verify) {
        // VOXATL_SHOT_FRESH names that folder instead of a random one. A runner
        // ends with the machine, so a red CI run that printed a pixel count and
        // left the render in /tmp would have nothing for anyone to look at; the
        // editor job points this at a path its failure step uploads.
        const auto named = juce::SystemStats::getEnvironmentVariable("VOXATL_SHOT_FRESH", {});
        outDir = named.isNotEmpty()
                     ? juce::File(named)
                     : juce::File::getSpecialLocation(juce::File::tempDirectory)
                           .getChildFile("voxatl-editor-shots-"
                                         + juce::String(juce::Random::getSystemRandom().nextInt()));
    }
    outDir.createDirectory();

    // The editor keeps the rack's width in the user's settings folder; point that
    // at a scratch file so a test run leaves the real preference alone.
    const auto scratchDir = juce::File::getSpecialLocation(juce::File::tempDirectory)
                                .getChildFile("voxatl-editor-settings-"
                                              + juce::String(juce::Random::getSystemRandom().nextInt()));
    scratchDir.createDirectory();
    const auto scratchSettings = scratchDir.getChildFile("VoxAtl.settings");
    scratchSettings.deleteFile();
    ::setenv("VOXATL_EDITOR_SETTINGS", scratchSettings.getFullPathName().toRawUTF8(), 1);

    VoxAtlAudioProcessor processor;
    processor.prepareToPlay(48000.0, 512);

    // ---- the screen the window fits itself to. A build machine has no display at
    // all; rather than skip the fitting there, stand a laptop screen in and hold
    // the opening to it — the same arithmetic picks the size either way.
    // VOXATL_STANDIN_SCREEN=1440x815 does the same on a desk with a display, which
    // is how this path is checked on a machine that has one.
    int standInW = 0, standInH = 0;
    bool usingStandIn = false;
    const char* standInReason = "no display in this session";
    {
        const auto& displays = juce::Desktop::getInstance().getDisplays();
        if (const char* env = std::getenv("VOXATL_STANDIN_SCREEN")) {
            if (std::sscanf(env, "%dx%d", &standInW, &standInH) == 2 && standInW > 0 && standInH > 0) {
                usingStandIn = true;
                standInReason = "asked for by VOXATL_STANDIN_SCREEN";
            }
        }
        if (!usingStandIn && displays.displays.isEmpty()) {
            // this Mac's usable area, in the shape of an ordinary laptop panel:
            // 1440x815 of 1512x982 at 2x
            standInW = 1440;
            standInH = 815;
            usingStandIn = true;
        }
        if (usingStandIn) {
            // The editor reads the stand-in from the environment too, so the
            // opened size is the same in this tool and in the live capture that
            // loads the built AU in another process.
            const auto screen = std::to_string(standInW) + "x" + std::to_string(standInH);
            ::setenv("VOXATL_STANDIN_SCREEN", screen.c_str(), 1);
            std::printf("screen: standing in %dx%d usable (%s)\n", standInW, standInH, standInReason);
        }
    }

    std::unique_ptr<juce::AudioProcessorEditor> editor(processor.createEditor());
    if (editor == nullptr) { std::printf("no editor\n"); return 1; }

    // What this machine offers: a build box reaches here over ssh with no display
    // and no pasteboard, and the audit still has to run. Saying which session it
    // was makes a log from either kind readable, rather than leaving a human to
    // guess why the window was never fitted to a screen.
    {
        const auto& displays = juce::Desktop::getInstance().getDisplays();
        const int screens = displays.displays.size();
        std::printf("session: %s, %s, fitted to %s\n",
                    screens > 0 ? (juce::String(screens) + " display(s)").toStdString().c_str() : "no display",
                    juce::SystemClipboard::getTextFromClipboard().isNotEmpty() || screens > 0
                        ? "a pasteboard to hand the report to" : "no pasteboard, the report is only checked here",
                    usingStandIn ? ("the " + std::to_string(standInW) + "x" + std::to_string(standInH)
                                    + " stood-in screen").c_str() : "the real screen");
    }
    // The LATENCY menu must name the figure the host is told. It once printed the
    // shifter's grain alone — 21.3 ms for NORMAL at 48 kHz — while the chain
    // reported 2049 samples (42.7 ms) with KEEP on; both now come from
    // targetLatency, and this reads the built menu back to prove it.
    {
        juce::ComboBox* latencyCombo = nullptr;
        for (auto* cb : collect<juce::ComboBox>(*editor))
            if (cb->getName() == "latencyMode") latencyCombo = cb;
        if (latencyCombo == nullptr) {
            report("the editor has no LATENCY menu");
        } else {
            const double sr = processor.sampleRateNow() > 0.0 ? processor.sampleRateNow() : 48000.0;
            auto* keepParam = processor.state().getRawParameterValue("formantOn");
            const bool formantOn = keepParam == nullptr || keepParam->load() > 0.5f;
            if (latencyCombo->getNumItems() != 3)
                report("the LATENCY menu lists " + std::to_string(latencyCombo->getNumItems())
                       + " modes, not 3");
            for (int i = 0; i < latencyCombo->getNumItems(); ++i) {
                const juce::String text = latencyCombo->getItemText(i);
                const double shown = text.fromFirstOccurrenceOf("(", false, false)
                                         .upToFirstOccurrenceOf(" ", false, false).getDoubleValue();
                const int samples = voxatl::VoiceChain::targetLatency(
                    sr, latencyCombo->getItemId(i) - 1, formantOn);
                const double want = double(samples) / sr * 1000.0;
                if (shown <= 0.0 || std::fabs(shown - want) > 0.06)
                    report("LATENCY item \"" + text.toStdString() + "\" reads "
                           + std::to_string(shown) + " ms but that mode is "
                           + std::to_string(want) + " ms at " + std::to_string(int(sr)) + " Hz");
                else
                    std::printf("  latency menu: %s = %d samples\n", text.toStdString().c_str(), samples);
            }
        }
    }

    // the rack opens at the grid's size or the largest that fits this screen,
    // whichever is smaller; the layout audit below is the grid's own audit
    const int openedW = editor->getWidth(), openedH = editor->getHeight();
    std::printf("opened %dx%d (grid 1240x831)\n", openedW, openedH);

    // a window fitted to a screen has to sit inside it, with room for the host's
    // frame, and never below the rack's minimum
    if (usingStandIn) {
        const int wPct = openedW * 100 / juce::jmax(1, standInW);
        const int hPct = openedH * 100 / juce::jmax(1, standInH);
        std::printf("fit:   %d%% of the stand-in's width and %d%% of its height\n", wPct, hPct);
        if (openedW > standInW * 95 / 100)
            report("on a " + std::to_string(standInW) + " px screen the window opened " + std::to_string(openedW) + " wide");
        if (openedH > standInH * 95 / 100)
            report("on a " + std::to_string(standInH) + " px screen the window opened " + std::to_string(openedH) + " tall");
        if (openedW < 620 || openedH < 415)   // the rack's smallest size
            report("the window opened below the rack's minimum on the stand-in: "
                   + std::to_string(openedW) + "x" + std::to_string(openedH));
        auto* stood = dynamic_cast<VoxAtlAudioProcessorEditor*>(editor.get());
        // the report a person would copy has to name the screen it was fitted to,
        // so a size from a build machine is not read as one from a desk
        const auto stoodIn = "screen " + std::to_string(standInW) + "x" + std::to_string(standInH);
        if (stood != nullptr && !stood->clipboardReport().contains(stoodIn))
            report("a report from a session with a stood-in screen does not name it ("
                   + stoodIn + ")");
    }
    editor->setSize(1240, 831);
    editor->setVisible(true);
    // fixed timer turns give the header readouts their text: there is no message
    // loop in a console app, and a turn count does not depend on machine speed
    if (auto* ed = dynamic_cast<VoxAtlAudioProcessorEditor*>(editor.get())) {
        for (int i = 0; i < 3; ++i) ed->tickNow();
    } else {
        report("the editor cannot be given fixed timer turns for its opening readouts");
    }

    audit(*editor, "band 1");
    snapshot(*editor, outDir.getChildFile("editor-band1.png"));
    // one crop per section, so a section can be checked on its own
    snapshot(*editor, outDir.getChildFile("editor-header.png"), {11, 11, 1212, 56}, 2.0f);

    // ---- the header names the build. Checked against the string the header
    // draws itself, so the version cannot drop out of the window while a crop
    // still looks fine: the text is one value, and it has to fit its box.
    {
        auto* ed = dynamic_cast<VoxAtlAudioProcessorEditor*>(editor.get());
        const auto microcopy = VoxAtlAudioProcessorEditor::headerMicrocopy();
        const int width = VoxAtlAudioProcessorEditor::headerMicrocopyWidth();
        const auto version = "v" + juce::String(VOXATL_VERSION);
        std::printf("header: \"%s\" (%d px of the 220 the header gives it)\n",
                    microcopy.toStdString().c_str(), width);
        if (!microcopy.contains(version))
            report("the header's microcopy does not name the build (" + version.toStdString() + ")");
        if (!microcopy.endsWith(" " + version))
            report("the build is not the last thing in the header's microcopy");
        if (width > 220)
            report("the header's microcopy no longer fits its box: " + std::to_string(width) + " px");
        if (ed == nullptr)
            report("the editor is not the editor type the header check expects");
    }

    // ---- and the same words against the pixels. A string that says "v1.0.0" is
    // no use if the header does not put it on the plate, so the row is measured
    // where it lands: the length of the ink has to match the length the string
    // asks for, and it has to reach the right-hand end of its box, which is where
    // the version sits. A header that draws the label and loses the build fails.
    {
        const auto box = VoxAtlAudioProcessorEditor::headerMicrocopyBox();
        const int expected = VoxAtlAudioProcessorEditor::headerMicrocopyWidth();
        if (editor->getWidth() != 1240 || editor->getHeight() != 831) {
            // the box is in grid coordinates; only on the grid is it the same as
            // a component rectangle
            report("the header pixel check needs the editor on its 1240x831 grid, not "
                   + std::to_string(editor->getWidth()) + "x" + std::to_string(editor->getHeight()));
        } else {
            const auto strip = box.expanded(2, 1).getIntersection(editor->getLocalBounds());
            const auto shot = editor->createComponentSnapshot(strip, true, 1.0f);

            // ink against the plate it sits on: the plate carries a vertical
            // gradient, so every row is measured against its own background.
            // Each inked pixel's step off that plate is the one the header's ink
            // colour asks for, shortened by however much of the glyph the
            // rasteriser covered: so the tint is read from where the step points
            // and the strength from how long it is. Ink set in another palette
            // entry leans the step the wrong way, and ink drawn too faintly or
            // too weakly covered leaves it too short — both are unreadable in a
            // way the length of the run alone cannot see.
            // the palette tone the header is held to, spelled out here rather than
            // read back from the editor: the check is that the header uses this
            // tone, and a colour compared against its own accessor would agree with
            // itself however far it drifted
            const auto palette = juce::Colour(0xaa6d92a6);
            const auto inkColour = VoxAtlAudioProcessorEditor::headerMicrocopyColour();
            const auto reading = readInk(shot, palette);
            const int ink = reading.pixels;
            const int firstX = reading.firstX;
            const int lastX = reading.lastX;
            const int firstY = reading.firstY;
            const int lastY = reading.lastY;
            const int run = ink > 0 ? lastX - firstX + 1 : 0;
            const int tall = ink > 0 ? lastY - firstY + 1 : 0;
            // where the run starts, measured from the box's own left edge: the strip
            // was widened by 2 px on each side to catch an overhanging glyph
            const int inset = ink > 0 ? firstX - 2 : -1;
            std::printf("header: the pixels carry %d ink px, %d px long and %d tall "
                        "(the string measures %d), starting %d px in, %s\n",
                        ink, run, tall, expected, inset,
                        run >= expected - 8 ? "reaching the version" : "SHORT of the version");

            if (ink < 60)
                report("the header's microcopy is not drawn: " + std::to_string(ink) + " ink px");
            if (run < expected - 8)
                report("the drawn microcopy runs " + std::to_string(run) + " px, short of the "
                       + std::to_string(expected) + " px its text needs");
            if (run > expected + 8)
                report("the drawn microcopy runs " + std::to_string(run) + " px, past the "
                       + std::to_string(expected) + " px its text needs");
            // the words belong at the left edge of their box. A run of the right
            // length in the wrong place is still a header nobody can read there.
            if (ink > 0 && (inset < -1 || inset > 6))
                report("the drawn microcopy starts " + std::to_string(inset)
                       + " px from the left edge of its box");
            if (tall < 3 || tall > 12)
                report("the drawn microcopy is " + std::to_string(tall) + " px tall, which is not a 7 px line");

            // the tint and the strength come back from readInk: the fit is the
            // share of the colour the rasteriser put down, the lean is what is left
            // over — how far the ink is from the palette tone, independent of how
            // much of each glyph was covered
            const double cover = reading.cover;
            const double lean = reading.lean;
            const auto tone = [](juce::Colour c) {
                return juce::String::toHexString(int(c.getARGB() & 0xffffff)).toStdString();
            };
            std::printf("header: the ink is #%s at 0x%02x over the plate, %0.0f%% of the strength "
                        "the palette's #%s at 0x%02x gives and %0.1f%% off its tint\n",
                        tone(inkColour).c_str(), int(inkColour.getAlpha()),
                        100.0 * cover, tone(palette).c_str(), int(palette.getAlpha()),
                        100.0 * lean);

            if (ink >= 60 && cover < 0.30)
                report("the header's microcopy is drawn at " + std::to_string(int(100.0 * cover))
                       + "% of the strength the palette's ink gives, so it is barely on the plate");
            if (ink >= 60 && cover > 1.10)
                report("the header's microcopy is drawn at " + std::to_string(int(100.0 * cover))
                       + "% of the strength the palette's ink gives, which is heavier than its alpha");
            if (ink >= 60 && lean > 0.06)
                report("the header's microcopy is drawn " + std::to_string(int(100.0 * lean + 0.5))
                       + "% off the palette's #6d92a6");
        }
    }

    // ---- and where it sits vertically, measured against the caption above it. The
    // two are a pair — a small caption and the smaller print under it — so what is
    // checked is their relationship rather than a remembered y: drift either way
    // closes or opens the gap, and a microcopy that climbs into the caption stops
    // being two bands of ink at all.
    if (editor->getWidth() != 1240 || editor->getHeight() != 831) {
        // the boxes below are grid coordinates; the check above says why that has
        // to be the size, and one report of it is enough
    } else {
        const auto caption = VoxAtlAudioProcessorEditor::headerSuiteBox();
        const auto microcopy = VoxAtlAudioProcessorEditor::headerMicrocopyBox();
        const auto region = juce::Rectangle<int>(microcopy.getX() - 2, caption.getY() - 1,
                                                 140, microcopy.getBottom() + 2 - caption.getY() + 1);
        const auto shot = editor->createComponentSnapshot(region, true, 1.0f);

        std::vector<std::pair<int, int>> bands;   // rows carrying ink, first to last
        int opened = -1;
        for (int y = 0; y < shot.getHeight(); ++y) {
            float darkest = 1.0f;
            for (int x = 0; x < shot.getWidth(); ++x)
                darkest = juce::jmin(darkest, shot.getPixelAt(x, y).getBrightness());
            bool inked = false;
            for (int x = 0; x < shot.getWidth() && !inked; ++x)
                inked = shot.getPixelAt(x, y).getBrightness() > darkest + 0.05f;
            if (inked) {
                if (opened < 0) opened = y;
            } else if (opened >= 0) {
                bands.push_back({ opened, y - 1 });
                opened = -1;
            }
        }
        if (opened >= 0) bands.push_back({ opened, shot.getHeight() - 1 });

        std::printf("header: %d band(s) of ink between the caption and the microcopy",
                    int(bands.size()));
        for (auto& band : bands) std::printf(" [%d..%d]", band.first, band.second);
        std::printf("\n");

        if (bands.size() != 2) {
            report("the microcopy no longer sits clear of the VOCAL SUITE caption: "
                   + std::to_string(bands.size()) + " band(s) of ink between them");
        } else {
            const int gap = bands[1].first - bands[0].second - 1;
            // where the microcopy's first ink lands inside its own box, which is what
            // a "vertical drift" would change without touching the caption
            const int inset = bands[1].first + region.getY() - microcopy.getY();
            std::printf("header: %d px between the caption's ink and the microcopy's, "
                        "which starts %d px into its box\n", gap, inset);
            if (gap < 6 || gap > 14)
                report("the microcopy sits " + std::to_string(gap)
                       + " px under the VOCAL SUITE caption instead of 10");
            if (inset < 1 || inset > 5)
                report("the microcopy's ink starts " + std::to_string(inset)
                       + " px into its box, not at its top");
        }
    }
    // ---- and the caption above it is held to its own tone the same way. VOCAL SUITE
    // is gold and the microcopy is muted blue, and each has to be the colour the
    // panel sets it in: swapping one for another palette entry leaves both readable
    // and in the right place, which is exactly what the position checks cannot see.
    // The strip starts at the box's own left edge rather than 2 px outside it, so the
    // wordmark's gold — which overhangs its run by about a pixel — cannot be read as
    // the caption's ink.
    if (editor->getWidth() == 1240 && editor->getHeight() == 831) {
        const auto caption = VoxAtlAudioProcessorEditor::headerSuiteBox();
        const auto strip = juce::Rectangle<int>(caption.getX(), caption.getY() - 1,
                                                caption.getWidth(), caption.getHeight() + 2)
                               .getIntersection(editor->getLocalBounds());
        const auto shot = editor->createComponentSnapshot(strip, true, 1.0f);
        const auto palette = juce::Colour(0xfff0cf6b);
        const auto inkColour = VoxAtlAudioProcessorEditor::headerSuiteColour();
        const auto reading = readInk(shot, palette);
        const auto tone = [](juce::Colour c) {
            return juce::String::toHexString(int(c.getARGB() & 0xffffff)).toStdString();
        };
        std::printf("header: VOCAL SUITE is #%s at 0x%02x over the plate, %0.0f%% of the strength "
                    "the palette's #%s at 0x%02x gives and %0.1f%% off its tint (%d ink px)\n",
                    tone(inkColour).c_str(), int(inkColour.getAlpha()),
                    100.0 * reading.cover, tone(palette).c_str(), int(palette.getAlpha()),
                    100.0 * reading.lean, reading.pixels);

        if (reading.pixels < 40)
            report("the VOCAL SUITE caption is not drawn: " + std::to_string(reading.pixels) + " ink px");
        else {
            if (reading.cover < 0.30)
                report("the VOCAL SUITE caption is drawn at " + std::to_string(int(100.0 * reading.cover))
                       + "% of the strength the palette's ink gives, so it is barely on the plate");
            if (reading.cover > 1.10)
                report("the VOCAL SUITE caption is drawn at " + std::to_string(int(100.0 * reading.cover))
                       + "% of the strength the palette's ink gives, which is heavier than its alpha");
            if (reading.lean > 0.06)
                report("the VOCAL SUITE caption is drawn " + std::to_string(int(100.0 * reading.lean + 0.5))
                       + "% off the palette's #f0cf6b");
        }
    }
    // ---- and the three badges beside them: SR, oversampling and latency. They are
    // the header's smallest readouts, drawn in the same muted blue as the VOCAL
    // SUITE caption, so a badge that drifts into another palette tone — or fades
    // until it is only a shape — is a readout nobody can use, and nothing about the
    // length or position of a chip would notice. Each strip is inset past the chip's
    // own border, which is stroked in a bluer grey, so what is measured is the text
    // and only the text.
    if (editor->getWidth() == 1240 && editor->getHeight() == 831) {
        const char* chips[3] = { "SR", "OS", "latency" };
        const auto palette = juce::Colour(0xff8fb0c4);
        const auto inkColour = VoxAtlAudioProcessorEditor::headerChipColour();
        const auto borderTone = juce::Colour(0x661a4a65);
        const auto inkBorder = VoxAtlAudioProcessorEditor::headerChipBorderColour();
        const auto tone = [](juce::Colour c) {
            return juce::String::toHexString(int(c.getARGB() & 0xffffff)).toStdString();
        };
        for (int i = 0; i < 3; ++i) {
            const auto box = VoxAtlAudioProcessorEditor::headerChipBox(i);
            const auto strip = box.reduced(3, 4).getIntersection(editor->getLocalBounds());
            const auto shot = editor->createComponentSnapshot(strip, true, 1.0f);
            const auto reading = readInk(shot, palette);
            std::printf("header: the %s badge is #%s at 0x%02x over its chip, %0.0f%% of the "
                        "strength the palette's #%s at 0x%02x gives and %0.1f%% off its tint "
                        "(%d ink px)\n",
                        chips[i], tone(inkColour).c_str(), int(inkColour.getAlpha()),
                        100.0 * reading.cover, tone(palette).c_str(), int(palette.getAlpha()),
                        100.0 * reading.lean, reading.pixels);
            const std::string badge = std::string("the ") + chips[i] + " badge";
            if (reading.pixels < 20)
                report(badge + " does not draw its text: " + std::to_string(reading.pixels) + " ink px");
            else {
                if (reading.cover < 0.30)
                    report(badge + " is drawn at " + std::to_string(int(100.0 * reading.cover))
                           + "% of the strength the palette's ink gives, so it is barely on its chip");
                if (reading.cover > 1.10)
                    report(badge + " is drawn at " + std::to_string(int(100.0 * reading.cover))
                           + "% of the strength the palette's ink gives, which is heavier than its alpha");
                if (reading.lean > 0.06)
                    report(badge + " is drawn " + std::to_string(int(100.0 * reading.lean + 0.5))
                           + "% off the palette's #8fb0c4");
            }

            // and the hairline around it, on all four sides: each edge's line
            // against the fill three pixels inside it, so the plate behind the chip
            // never enters the comparison and a 40% stroke is still readable. The
            // strips are inset past the rounded corners, where the fill would be the
            // plate rather than the chip. One edge drawn in another tone fails on
            // its own, which is the point of reading them apart.
            struct Side {
                const char* name;
                juce::Rectangle<int> strip;
                int edge, fill;
                bool vertical;
            };
            const Side sides[4] = {
                { "top",    { box.getX() + 8, box.getY() - 1,       box.getWidth() - 16, 4 }, 1, 3, false },
                { "bottom", { box.getX() + 8, box.getBottom() - 5,  box.getWidth() - 16, 6 }, 4, 1, false },
                { "left",   { box.getX() - 1, box.getY() + 8,       4, box.getHeight() - 16 }, 1, 3, true },
                { "right",  { box.getRight() - 5, box.getY() + 8,   6, box.getHeight() - 16 }, 4, 1, true },
            };
            std::vector<InkReading> edges(4);
            for (int s = 0; s < 4; ++s) {
                const auto strip = sides[s].strip.getIntersection(editor->getLocalBounds());
                const auto shot = editor->createComponentSnapshot(strip, true, 1.0f);
                edges[(size_t) s] = readEdge(shot, sides[s].edge, sides[s].fill,
                                            sides[s].vertical, borderTone);
                const std::string where = badge + "'s " + sides[s].name + " border";
                const auto& edge = edges[(size_t) s];
                if (edge.pixels < (sides[s].vertical ? 4 : 20))
                    report(where + " is not drawn: " + std::to_string(edge.pixels)
                           + " line(s) carry it");
                else {
                    // a 1 px stroke centred on the box's edge covers two lines at
                    // half each, so about half the colour is what a border at its
                    // own alpha reads here; fainter or heavier is a changed alpha
                    if (edge.cover < 0.35)
                        report(where + " is drawn at " + std::to_string(int(100.0 * edge.cover))
                               + "% of the stroke the palette's hairline puts down, so it has faded into the chip");
                    if (edge.cover > 0.70)
                        report(where + " is drawn at " + std::to_string(int(100.0 * edge.cover))
                               + "% of the stroke the palette's hairline puts down, which is heavier than its alpha");
                    if (edge.lean > 0.10)
                        report(where + " is drawn " + std::to_string(int(100.0 * edge.lean + 0.5))
                               + "% off the palette's #1a4a65");
                }
            }
            // and the four rounded corners, each read against the fill at its own
            // angle — the straight edges' strips stop short of them, so a corner
            // recoloured on its own would otherwise pass untouched
            const char* cornerNames[4] = { "top-left", "top-right", "bottom-right", "bottom-left" };
            const auto cornerStrip = juce::Rectangle<int>(box.getX() - 2, box.getY() - 2,
                                                          box.getWidth() + 4, box.getHeight() + 4)
                                          .getIntersection(editor->getLocalBounds());
            const auto cornerShot = editor->createComponentSnapshot(cornerStrip, true, 1.0f);
            const juce::Rectangle<float> chipInShot { float(box.getX() - cornerStrip.getX()),
                                                      float(box.getY() - cornerStrip.getY()),
                                                      float(box.getWidth()), float(box.getHeight()) };
            std::vector<InkReading> corners(4);
            for (int c = 0; c < 4; ++c) {
                corners[(size_t) c] = readCorner(cornerShot, chipInShot, c, borderTone);
                const std::string where = badge + "'s " + cornerNames[c] + " corner";
                const auto& corner = corners[(size_t) c];
                if (corner.pixels < 6)
                    report(where + " is not drawn: " + std::to_string(corner.pixels)
                           + " sample(s) carry the stroke");
                else {
                    // an arc crosses its pixel more fully than a straight edge's two
                    // half-covered rows, so a corner at the palette's own alpha reads
                    // 67-75%, not the 48-52% the sides read
                    if (corner.cover < 0.50)
                        report(where + " carries " + std::to_string(int(100.0 * corner.cover))
                               + "% of the stroke the palette's hairline puts down, so it has faded into the chip");
                    if (corner.cover > 0.90)
                        report(where + " carries " + std::to_string(int(100.0 * corner.cover))
                               + "% of the stroke, which is heavier than its alpha");
                    if (corner.lean > 0.12)
                        report(where + " is drawn " + std::to_string(int(100.0 * corner.lean + 0.5))
                               + "% off the palette's #1a4a65");
                }
            }
            double cornerLow = 1.0, cornerHigh = 0.0, cornerLean = 0.0;
            for (const auto& c : corners) {
                cornerLow = juce::jmin(cornerLow, c.cover);
                cornerHigh = juce::jmax(cornerHigh, c.cover);
                cornerLean = juce::jmax(cornerLean, c.lean);
            }
            std::printf("header: the %s badge's border is #%s at 0x%02x, %0.0f/%0.0f/%0.0f/%0.0f%% "
                        "of its stroke on top/bottom/left/right, %0.0f-%0.0f%% round its corners, "
                        "and at most %0.1f%% off the palette's #%s\n",
                        chips[i], tone(inkBorder).c_str(), int(inkBorder.getAlpha()),
                        100.0 * edges[0].cover, 100.0 * edges[1].cover,
                        100.0 * edges[2].cover, 100.0 * edges[3].cover,
                        100.0 * cornerLow, 100.0 * cornerHigh,
                        100.0 * juce::jmax(juce::jmax(edges[0].lean, edges[1].lean),
                                          juce::jmax(juce::jmax(edges[2].lean, edges[3].lean), cornerLean)),
                        tone(borderTone).c_str());
        }
    }
    // ---- the EQ window takes the mouse. Six band grab points and the five
    // crossover ticks are aimed at where they are drawn, and a drag has to move
    // the parameter its handle stands for, select the band for the face, and keep
    // the splits in order. The drags are the events a window delivers to the
    // editor's own mouse handlers, so this checks the path a hand takes rather
    // than a copy of it.
    if (editor->getWidth() == 1240 && editor->getHeight() == 831) {
        auto* ed = dynamic_cast<VoxAtlAudioProcessorEditor*>(editor.get());
        if (ed == nullptr) {
            report("the editor is not the editor type the EQ drag check expects");
        } else {
            auto raw = [&](const std::string& id) {
                const auto* p = processor.state().getRawParameterValue(juce::String(id));
                return p != nullptr ? double(p->load()) : -9999.0;
            };
            auto put = [&](const std::string& id, double v) {
                if (auto* p = processor.state().getParameter(juce::String(id)))
                    p->setValueNotifyingHost(p->convertTo0to1(float(v)));
            };

            // six handles, each drawn: a handle with no node is a dead rectangle
            const int handles = VoxAtlAudioProcessorEditor::kEqHandles;
            std::vector<juce::Point<float>> at;
            for (int i = 0; i < handles; ++i) at.push_back(ed->eqHandlePoint(i));
            int drawn = 0;
            for (int i = 0; i < handles; ++i) {
                const auto box = juce::Rectangle<float>(at[(size_t) i].x - 7.0f, at[(size_t) i].y - 7.0f,
                                                        15.0f, 15.0f)
                                     .getSmallestIntegerContainer()
                                     .getIntersection(editor->getLocalBounds());
                const auto shot = editor->createComponentSnapshot(box, true, 1.0f);
                float darkest = 1.0f;
                for (int y = 0; y < shot.getHeight(); ++y)
                    for (int x = 0; x < shot.getWidth(); ++x)
                        darkest = juce::jmin(darkest, shot.getPixelAt(x, y).getBrightness());
                int lit = 0;
                for (int y = 0; y < shot.getHeight(); ++y)
                    for (int x = 0; x < shot.getWidth(); ++x)
                        if (shot.getPixelAt(x, y).getBrightness() > darkest + 0.06f) ++lit;
                if (lit >= 10) ++drawn;
                else report("EQ handle " + std::to_string(i + 1) + " is not drawn at "
                            + std::to_string(int(at[(size_t) i].x)) + ","
                            + std::to_string(int(at[(size_t) i].y)) + ": "
                            + std::to_string(lit) + " lit px around it");
            }
            if (handles != 6)
                report("the EQ window offers " + std::to_string(handles) + " handles, not six");

            // the six band handles run low to high across the window, so a handle
            // sitting on another band's frequency is caught by the order alone
            for (int i = 0; i + 1 < handles; ++i)
                if (!(at[(size_t) i].x < at[(size_t) i + 1].x))
                    report("EQ handle " + std::to_string(i + 1) + " does not sit left of handle "
                           + std::to_string(i + 2) + ", so a band is drawn at the wrong frequency");

            // A drag is one host edit, and that is the part a parameter-API check
            // cannot vouch for: host_test opens and closes the gesture itself, so
            // it would pass with a node whose drag never told the host anything.
            // So the events a window would deliver go to the eqCurve component
            // itself — press, steps, release — and the parameters it writes are
            // listened to: one begin on the first step, its changes, one end on
            // release, and nothing at all for a press that never moves.
            //
            // One lookup and one set of points for both halves of this section:
            // the gesture checks and the drag-range checks below aim at the same
            // nodes through the same component.
            auto* surface = editor->findChildWithID("eqCurve");
            if (surface == nullptr)
                report("the EQ window has no eqCurve component to send mouse events to");
            auto bandPoint = [&](int index) {
                return surface->getLocalPoint(editor.get(), ed->eqHandlePoint(index));
            };
            auto crossoverPoint = [&](int index) {
                return surface->getLocalPoint(editor.get(), ed->eqCrossoverPoint(index));
            };
            {
                GestureLog log;

                auto params = processor.getParameters();
                for (auto* p : params) p->addListener(&log);
                auto idOf = [&](int index) -> std::string {
                    if (index < 0 || index >= params.size()) return "?";
                    if (auto* withId = dynamic_cast<juce::AudioProcessorParameterWithID*>(params[index]))
                        return withId->getParameterID().toStdString();
                    return "?";
                };

                auto checkNothing = [&](const std::string& what, const std::function<void()>& act) {
                    log.events.clear();
                    act();
                    if (!log.events.empty())
                        report(what + " sent " + std::to_string(log.events.size())
                               + " event(s) to the host, but changed nothing");
                };

                // Per parameter, the letters it reported. One begin, its changes,
                // one end is one edit; a bare begin/end pair is a host entry for
                // an edit that did not happen, and a change with no begin is a
                // value that escaped its gesture.
                auto checkGesture = [&](const std::string& what,
                                        const std::vector<std::string>& want,
                                        const std::function<void()>& act) {
                    log.events.clear();
                    act();

                    std::map<std::string, std::string> shapes;
                    int begins = 0, changes = 0, ends = 0;
                    for (const auto& e : log.events) {
                        if (e.kind == 'b') ++begins;
                        else if (e.kind == 'e') ++ends;
                        else ++changes;
                        shapes[idOf(e.index)] += e.kind;
                    }
                    for (const auto& entry : shapes) {
                        const auto& shape = entry.second;
                        const bool oneEdit = shape.front() == 'b' && shape.back() == 'e'
                                                 && std::count(shape.begin(), shape.end(), 'b') == 1
                                                 && std::count(shape.begin(), shape.end(), 'e') == 1
                                                 && std::count(shape.begin(), shape.end(), 'c') >= 1;
                        if (!oneEdit)
                            report(what + "'s gesture on " + entry.first + " is \"" + shape
                                   + "\", not one begin, its changes, one end");
                    }
                    // exactly the parameters the case is about, so a drag that told
                    // the host about a band it did not move is caught too
                    bool same = shapes.size() == want.size();
                    for (const auto& id : want)
                        if (shapes.find(id) == shapes.end()) same = false;
                    if (!same) {
                        std::string touched, expected;
                        for (const auto& entry : shapes)
                            touched += (touched.empty() ? "" : ", ") + entry.first;
                        for (const auto& id : want)
                            expected += (expected.empty() ? "" : ", ") + id;
                        report(what + " touched " + (touched.empty() ? "no parameter" : touched)
                               + " instead of " + expected);
                    }
                    std::printf("%s: %d begin, %d change(s), %d end\n",
                                what.c_str(), begins, changes, ends);
                };

                if (surface != nullptr) {
                    const int band = 3;               // the drags below leave this band alone
                    const std::string freqId = "bands." + std::to_string(band) + ".freq";
                    const std::string gainId = "bands." + std::to_string(band) + ".gain";
                    const double wasFreq = raw(freqId), wasGain = raw(gainId);

                    // a click that takes a node and lets go without moving it is not an
                    // edit: the gesture opens on the first step, so nothing is sent
                    checkNothing("a click on band " + std::to_string(band + 1) + " with no drag", [&] {
                        const auto at = bandPoint(band);
                        sendMouseDown(*surface, at);
                        sendMouseUp(*surface, at);
                    });
                    checkGesture("the band drag", {freqId, gainId}, [&] {
                        const auto start = bandPoint(band);
                        sendMouseDown(*surface, start);
                        for (int step = 1; step <= 3; ++step)
                            sendMouseDrag(*surface, start, start - juce::Point<float>(8.0f * float(step),
                                                                                  12.0f * float(step)));
                        sendMouseUp(*surface, start - juce::Point<float>(24.0f, 36.0f));
                    });
                    put(freqId, wasFreq);
                    put(gainId, wasGain);

                    // A crossover tick is a single parameter and the same gesture shape:
                    // begin on the first drag step, its changes, end on release.
                    const double wasSplit = raw("xf.0");
                    checkGesture("the crossover tick drag", {"xf.0"}, [&] {
                        const auto start = crossoverPoint(0);
                        sendMouseDown(*surface, start);
                        sendMouseDrag(*surface, start, start + juce::Point<float>(18.0f, 0.0f));
                        sendMouseUp(*surface, start + juce::Point<float>(18.0f, 0.0f));
                    });
                    put("xf.0", wasSplit);

                    // A wheel notch and a double-click have no release: each is one
                    // complete begin, change and end; a notch carrying no delta is not
                    // an edit at all and sends nothing.
                    const std::string qId = "bands." + std::to_string(band) + ".q";
                    const double wasQ = raw(qId);
                    checkGesture("the wheel notch", {qId}, [&] {
                        sendMouseWheel(*surface, bandPoint(band), 0.5f);
                    });
                    put(qId, wasQ);
                    checkNothing("a wheel notch with no delta", [&] {
                        sendMouseWheel(*surface, bandPoint(band), 0.0f);
                    });

                    const double wasSolo = raw("solo");
                    checkGesture("the double-click", {"solo"}, [&] {
                        sendMouseDoubleClick(*surface, bandPoint(band));
                    });
                    put("solo", wasSolo);
                }

                for (auto* p : params) p->removeListener(&log);
            }

            if (surface != nullptr) {
                // a drag across takes the band to the frequency under the mouse, and
                // taking it is also what selects it for the face below
                const float wasBand2 = float(raw("bands.1.freq"));
                const float targetHz = float(raw("bands.2.freq"));
                const auto from = bandPoint(1);
                const auto to = bandPoint(2);
                sendMouseDown(*surface, from);
                sendMouseDrag(*surface, from, { to.x, from.y });
                sendMouseUp(*surface, { to.x, from.y });
                const float nowBand2 = float(raw("bands.1.freq"));
                const int picked = ed->eqSelection();
                std::printf("eq: %d of %d handles drawn, band 2 dragged %.0f -> %.0f Hz (aiming at %.0f), "
                            "selection %d\n", drawn, handles, wasBand2, nowBand2, targetHz, picked);
                if (std::abs(nowBand2 - targetHz) > 0.02f * targetHz + 2.0f)
                    report("dragging band 2 across took it to " + std::to_string(int(nowBand2))
                           + " Hz instead of the " + std::to_string(int(targetHz)) + " Hz under the mouse");
                if (picked != 1)
                    report("dragging a band left the face on " + std::to_string(picked + 1)
                           + " instead of following the hand to band 2");

                // up and down is gain, and the parameter's own range still holds
                const float wasGain = float(raw("bands.0.gain"));
                const auto band1 = bandPoint(0);
                sendMouseDown(*surface, band1);
                sendMouseDrag(*surface, band1, { band1.x, band1.y - 30.0f });
                sendMouseUp(*surface, { band1.x, band1.y - 30.0f });
                const float gainUp = float(raw("bands.0.gain"));
                if (!(gainUp > wasGain))
                    report("dragging band 1 up did not raise its gain (" + std::to_string(wasGain)
                           + " -> " + std::to_string(gainUp) + " dB)");
                if (gainUp < -18.0f || gainUp > 18.0f)
                    report("a dragged band gain left its range: " + std::to_string(gainUp) + " dB");

                // the sixth band is dragged across for its frequency too — the fifth
                // crossover makes it a real band, not a float riding the sum
                const float wasTop = float(raw("bands.5.freq"));
                const auto topAt = bandPoint(5);
                sendMouseDown(*surface, topAt);
                sendMouseDrag(*surface, topAt, { topAt.x - 40.0f, topAt.y });
                sendMouseUp(*surface, { topAt.x - 40.0f, topAt.y });
                const float topNow = float(raw("bands.5.freq"));
                if (!(topNow < wasTop * 0.95f))
                    report("dragging band 6 40 px left moved it from " + std::to_string(int(wasTop))
                           + " to " + std::to_string(int(topNow)) + " Hz");

                // and a split cannot be dragged past the one above it
                const float otherSplit = float(raw("xf.1"));
                const auto split = crossoverPoint(0);
                // far enough right that the neighbour limit is what stops it, in
                // the coordinates the press arrived in
                const auto far = split.withX(split.x + 2000.0f);
                sendMouseDown(*surface, split);
                sendMouseDrag(*surface, split, far);
                sendMouseUp(*surface, far);
                const float splitNow = float(raw("xf.0"));
                if (splitNow > otherSplit / 1.35f + 2.0f)
                    report("split 1 was dragged to " + std::to_string(int(splitNow))
                           + " Hz, past the " + std::to_string(int(otherSplit / 1.35f))
                           + " Hz its neighbour allows");
                std::printf("eq: band 6 %.0f -> %.0f Hz, split 1 held at %.0f Hz (neighbour allows %.0f)\n",
                            wasTop, topNow, splitNow, otherSplit / 1.35f);

                // put the panel back: the checks after this one look at the curve
                put("bands.1.freq", wasBand2);
                put("bands.0.gain", wasGain);
                put("bands.5.freq", wasTop);
                put("xf.0", 80.0);
            }
        }
    }

    // ---- every face's value box, at the widest text that face can print. The
    // generic fit check above only measures the strings the editor happens to be
    // showing: a longer one can exist only at a parameter's extreme ("+18.0 dB",
    // "20.00 kHz", "1200 ms"), and a face built for defaults would never show it.
    // Each face is opened the way a hand opens it — by taking its node — and
    // every parameter it prints is driven to both ends and to zero.
    if (editor->getWidth() == 1240 && editor->getHeight() == 831) {
        auto* ed = dynamic_cast<VoxAtlAudioProcessorEditor*>(editor.get());
        if (ed != nullptr) {
            auto rawOf = [&](const std::string& id) {
                const auto* p = processor.state().getRawParameterValue(juce::String(id));
                return p != nullptr ? double(p->load()) : 0.0;
            };
            auto put = [&](const std::string& id, double v) {
                if (auto* p = processor.state().getParameter(juce::String(id)))
                    p->setValueNotifyingHost(p->convertTo0to1(float(v)));
            };
            int boxes = 0, readings = 0, stringsTried = 0;
            double tightest = 0.0;
            std::string tightestAt;
            auto measureBox = [&](const juce::String& id) {
                for (auto* slider : collect<juce::Slider>(*editor)) {
                    if (slider->getName() != id) continue;
                    for (auto* label : collect<juce::Label>(*slider)) {
                        // the value box is the label showing the slider's own text
                        if (label->getText() != slider->getTextFromValue(slider->getValue())) continue;
                        const auto needed = singleLineWidth(label->getFont(), label->getText());
                        const float available = float(label->getWidth()) - 2.0f;
                        ++boxes;
                        ++readings;
                        const double fill = available > 0.0f ? double(needed / available) : 9.0;
                        if (fill > tightest) { tightest = fill; tightestAt = id.toStdString() + " \"" + label->getText().toStdString() + "\""; }
                        if (needed > available)
                            report("the value box for " + id.toStdString() + " at \""
                                   + label->getText().toStdString() + "\" needs "
                                   + std::to_string(int(needed + 0.5f)) + "px but has "
                                   + std::to_string(int(available)) + "px");
                    }
                }
            };
            // Not just the ends: the widest string a range can print can sit in
            // the middle of it. A sign and a fraction can appear only in between
            // ("-0.5 dB" is wider than "-24 dB"), and a value crossing a power of
            // ten changes its width ("9.5 kHz" against "10.0 kHz"). Every
            // candidate is snapped to the parameter's own step and deduped by the
            // text it prints, so the sweep measures distinct strings, not values.
            auto drive = [&](const std::string& id, const voxatl::ParamSpec& spec) {
                const double lo = double(spec.min), hi = double(spec.max), step = double(spec.interval);
                std::vector<double> candidates { lo, hi, 0.0, 0.5 * (lo + hi) };
                for (int k = 1; k < 8; ++k)
                    candidates.push_back(lo + (hi - lo) * double(k) / 8.0);
                for (double decade : { 0.01, 0.1, 1.0, 10.0, 100.0, 1000.0, 10000.0 }) {
                    candidates.push_back(decade);
                    candidates.push_back(-decade);
                    candidates.push_back(decade * 0.999);
                    candidates.push_back(decade * 1.001);
                }
                if (step > 0.0)
                    for (double v : { -1.5 * step, -0.5 * step, 0.5 * step, 1.5 * step,
                                      lo + 0.5 * step, hi - 0.5 * step })
                        candidates.push_back(v);

                // the text is asked of the slider rather than recomputed here: a
                // second copy of the formatter in the test could drift from the
                // one the editor draws
                auto boxText = [&](const juce::String& sid) {
                    for (auto* s : collect<juce::Slider>(*editor))
                        if (s->getName() == sid) return s->getTextFromValue(s->getValue());
                    return juce::String();
                };
                const double saved = rawOf(id);
                std::vector<juce::String> seen;
                for (double v : candidates) {
                    if (v < lo || v > hi) continue;
                    if (step > 0.0) v = lo + std::round((v - lo) / step) * step;
                    put(id, juce::jlimit(lo, hi, v));
                    const auto text = boxText(juce::String(id));
                    if (text.isEmpty() || std::find(seen.begin(), seen.end(), text) != seen.end()) continue;
                    seen.push_back(text);
                    measureBox(juce::String(id));
                }
                put(id, saved);
                ++stringsTried;
            };

            for (int band = 0; band < 6; ++band) {
                const std::string base = "bands." + std::to_string(band) + ".";
                const float wasFreq = float(rawOf(base + "freq"));
                const float wasGain = float(rawOf(base + "gain"));
                ed->eqPressHandle(band);                           // opens this band's face
                for (const auto& face : voxatl::kBandFaces) {
                    const voxatl::ParamSpec faceSpec { base + face.id, std::string(face.name),
                                                       voxatl::ParamKind::continuous,
                                                       face.min, face.max, 0.0f, face.interval,
                                                       std::string(face.unit), {}, face.log };
                    drive(base + face.id, faceSpec);
                }
                put(base + "freq", wasFreq);
                put(base + "gain", wasGain);
            }
            // the knobs that are on screen whatever face is open
            for (const auto& spec : voxatl::parameterSpecs()) {
                if (spec.kind != voxatl::ParamKind::continuous) continue;
                if (spec.id.rfind("bands.", 0) == 0 || spec.id.rfind("xf.", 0) == 0) continue;
                drive(spec.id, spec);
            }
            ed->eqPressHandle(0);                                   // leave the first face open
            std::printf("value boxes: %d distinct string(s) over %d reading(s) and %d box(es), the "
                        "fullest being %s at %0.0f%%\n",
                        stringsTried, readings, boxes, tightestAt.c_str(), 100.0 * tightest);

            // ---- the value box is a readout, not a field. Rounding the text to
            // fit the box is only correct while the value behind it keeps every
            // digit: a knob that shows "-24 dB" while it holds -23.9 is right, one
            // that snaps to -24 on a click, a drag or a redraw is not. inGain is
            // the case that rounds, so it is the one driven here.
            {
                const juce::String id("inGain");
                juce::Slider* knob = nullptr;
                for (auto* s : collect<juce::Slider>(*editor))
                    if (s->getName() == id) knob = s;
                auto* param = processor.state().getParameter(id);
                if (knob == nullptr || param == nullptr) {
                    report("the inGain knob or its parameter is missing, so the readout cannot be checked");
                } else {
                    int steps = 0, kept = 0;
                    const double held = -23.9;                     // prints as -24 dB
                    const auto rawNow = [&] { return rawOf(id.toStdString()); };

                    put(id.toStdString(), held);                   // 1. host automation
                    ++steps;
                    if (std::abs(rawNow() - held) < 1e-4) ++kept;
                    else report("host automation to -23.9 dB left the parameter at "
                                + juce::String(rawNow(), 3).toStdString());
                    ++steps;                                       // 2. the knob is showing that value
                    if (std::abs(knob->getValue() - rawNow()) < 1e-4) ++kept;
                    else report("the inGain knob reads " + juce::String(knob->getValue(), 3).toStdString()
                                + " dB while its parameter holds " + juce::String(rawNow(), 3).toStdString());

                    const auto shown = knob->getTextFromValue(knob->getValue());
                    if (shown != "-24 dB")
                        report("the inGain box shows \"" + shown.toStdString()
                               + "\" where the rounded readout is \"-24 dB\"");

                    knob->updateText();                            // 2. a redraw, as the timer does it
                    ++steps;
                    if (std::abs(rawNow() - held) < 1e-4) ++kept;
                    else report("redrawing the readout changed the parameter to "
                                + juce::String(rawNow(), 3).toStdString());

                    ++steps;                                       // 3. the box is not a field
                    if (! knob->isTextBoxEditable()) ++kept;
                    else report("the inGain value box is editable, so its rounded text could be committed");

                    // 4. a click and a drag, through the slider's own handlers
                    const double before = knob->getValue();
                    const auto centre = knob->getLocalBounds().toFloat().getCentre();
                    const juce::MouseEvent down(juce::Desktop::getInstance().getMainMouseSource(),
                                                centre, juce::ModifierKeys(), 1.0f, 0.0f, 0.0f, 0.0f, 0.0f,
                                                knob, knob, juce::Time::getCurrentTime(), centre,
                                                juce::Time::getCurrentTime(), 1, false);
                    knob->mouseDown(down);
                    const auto dragged = down.withNewPosition(centre + juce::Point<float>(0.0f, -6.0f));
                    knob->mouseDrag(dragged);
                    knob->mouseUp(dragged);
                    ++steps;
                    const double after = rawNow();
                    const bool moved = std::abs(after - before) > 1e-6;
                    const bool fractional = std::abs(after - std::round(after)) > 1e-6;
                    if (std::abs(knob->getValue() - after) > 1e-4)
                        report("after the drag the inGain knob reads "
                               + juce::String(knob->getValue(), 3).toStdString()
                               + " dB while its parameter holds " + juce::String(after, 3).toStdString());
                    if (moved && fractional) ++kept;
                    else report("a 6 px drag on the inGain knob left " + juce::String(after, 3).toStdString()
                                + " dB, " + (moved ? "which is on the readout's rounded grid" : "unmoved"));

                    const auto hostText = param->getCurrentValueAsText();   // 5. the host's text
                    ++steps;
                    if (hostText != shown) ++kept;
                    else report("the host's parameter text has been compacted to the readout ("
                                + hostText.toStdString() + ")");

                    std::printf("readout: %d of %d kept the parameter's own value — host automation, the knob "
                                "agreeing with it, a redraw, a non-editable box, a drag and the host text "
                                "(box showed \"%s\", host says \"%s\")\n",
                                kept, steps, shown.toStdString().c_str(), hostText.toStdString().c_str());
                }
            }
        }
    }
    snapshot(*editor, outDir.getChildFile("editor-mark.png"), {18, 17, 44, 44}, 6.0f);
    snapshot(*editor, outDir.getChildFile("editor-pitch.png"), {14, 75, 236, 280}, 3.0f);
    snapshot(*editor, outDir.getChildFile("editor-scope.png"), {260, 75, 720, 280}, 2.0f);
    snapshot(*editor, outDir.getChildFile("editor-deess.png"), {990, 75, 236, 156}, 4.0f);
    snapshot(*editor, outDir.getChildFile("editor-engine.png"), {990, 239, 236, 116}, 4.0f);
    snapshot(*editor, outDir.getChildFile("editor-eq.png"), {14, 363, 1212, 252}, 2.0f);
    snapshot(*editor, outDir.getChildFile("editor-roll.png"), {14, 623, 1212, 126}, 2.0f);
    snapshot(*editor, outDir.getChildFile("editor-foot.png"), {14, 757, 1212, 62}, 2.0f);
    snapshot(*editor, outDir.getChildFile("editor-wordmark.png"), {60, 12, 220, 44}, 3.0f);
    snapshot(*editor, outDir.getChildFile("editor-mouth.png"), {18, 17, 44, 44}, 8.0f);

    // the strip is rebuilt for another band: the chips, the STATE cell and the
    // eight faders all follow the selection without a resize
    if (auto* ed = dynamic_cast<VoxAtlAudioProcessorEditor*>(editor.get())) ed->selectEqBand(4);
    audit(*editor, "float lo");
    snapshot(*editor, outDir.getChildFile("editor-floatlo.png"));

    // ---- the rack rescales: 1240x831 is the design grid, and a host that opens
    // the editor at another size gets the same layout, scaled, with the panel's
    // proportions locked so no section can grow out of shape
    if (!editor->isResizable())
        report("the editor does not let the host resize it");
    if (const auto* constrainer = editor->getConstrainer()) {
        const double ratio = constrainer->getFixedAspectRatio();
        if (std::abs(ratio - 1240.0 / 831.0) > 0.001)
            report("the aspect lock is " + std::to_string(ratio) + ", not the grid's 1240:831");
    } else {
        report("the editor has no constrainer, so a resize would not keep its shape");
    }

    juce::Slider* keyFader = nullptr;
    for (auto* s : collect<juce::Slider>(*editor))
        if (s->getName() == "key") keyFader = s;

    editor->setSize(620, 415);
    const float expected = juce::jmin(620.0f / 1240.0f, 415.0f / 831.0f);
    if (keyFader == nullptr) {
        report("no KEY fader to measure the rescaled rack with");
    } else {
        const auto design = keyFader->getBounds();
        const auto drawn = editor->getLocalArea(keyFader, keyFader->getLocalBounds());
        const int wantX = int(std::lround(float(design.getX()) * expected));
        const int wantW = int(std::lround(float(design.getWidth()) * expected));
        if (std::abs(drawn.getX() - wantX) > 2 || std::abs(drawn.getWidth() - wantW) > 2)
            report("at 620x415 the KEY fader is drawn at " + std::to_string(drawn.getX()) + ","
                   + std::to_string(drawn.getWidth()) + " instead of the design's "
                   + std::to_string(wantX) + "," + std::to_string(wantW) + " scaled");
    }
    audit(*editor, "scaled min");
    snapshot(*editor, outDir.getChildFile("editor-scaled.png"));

    // ---- a host that ignores the lock (1500x1500) still gets the whole rack:
    // scaled to fit the shorter side and centred in the rest, never cropped
    editor->setSize(1500, 1500);
    if (keyFader != nullptr) {
        const auto design = keyFader->getBounds();
        const float scale = juce::jmin(1500.0f / 1240.0f, 1500.0f / 831.0f);
        const int offX = juce::jmax(0, (1500 - int(std::lround(1240.0f * scale))) / 2);
        const int offY = juce::jmax(0, (1500 - int(std::lround(831.0f * scale))) / 2);
        const auto drawn = editor->getLocalArea(keyFader, keyFader->getLocalBounds());
        const int wantX = offX + int(std::lround(float(design.getX()) * scale));
        const int wantY = offY + int(std::lround(float(design.getY()) * scale));
        if (std::abs(drawn.getX() - wantX) > 2 || std::abs(drawn.getY() - wantY) > 2)
            report("at 1500x1500 the KEY fader is drawn at " + std::to_string(drawn.getX()) + ","
                   + std::to_string(drawn.getY()) + " instead of the centred "
                   + std::to_string(wantX) + "," + std::to_string(wantY));
    }
    audit(*editor, "square");
    snapshot(*editor, outDir.getChildFile("editor-square.png"));
    editor->setSize(openedW, openedH);

    // ---- the fitted opening size: every plate inside the editor through the scale
    {
        int outside = 0;
        for (int i = 0; i < editor->getNumChildComponents(); ++i) {
            auto* c = editor->getChildComponent(i);
            if (c == nullptr || !c->isVisible()) continue;
            if (dynamic_cast<juce::ResizableCornerComponent*>(c) != nullptr) continue;
            const auto mapped = c->getBounds().toFloat().transformedBy(c->getTransform());
            if (!editor->getLocalBounds().toFloat().expanded(1.0f).contains(mapped)) ++outside;
        }
        std::printf("fit:   %dx%d on this screen, %d plate(s) outside the editor\n",
                    openedW, openedH, outside);
        if (outside > 0)
            report(std::to_string(outside) + " plate(s) fall outside the editor at its opening size");
    }

    // ---- the top bar's zoom buttons: the fallback for a host window that hides
    // the corner grip, driving the same grid one step bigger or smaller
    {
        auto* zoomIn = dynamic_cast<juce::Button*>(editor->findChildWithID("zoomIn"));
        auto* zoomOut = dynamic_cast<juce::Button*>(editor->findChildWithID("zoomOut"));
        auto* resetZoom = dynamic_cast<juce::Button*>(editor->findChildWithID("zoomReset"));
        if (zoomIn == nullptr || zoomOut == nullptr || resetZoom == nullptr) {
            report("the top bar is missing one of the zoom chips");
        } else {
            // the rack opens at 1240 px or the largest that fits this screen,
            // whichever is smaller; everything below is relative to that
            std::vector<std::pair<int, int>> auditedZoomSizes;
            const auto auditZoomSize = [&](const char* title) {
                const std::pair<int, int> size { editor->getWidth(), editor->getHeight() };
                // the grid and the minimum were already audited at their sizes
                if (size == std::make_pair(620, 415) || size == std::make_pair(1240, 831)) return;
                if (std::find(auditedZoomSizes.begin(), auditedZoomSizes.end(), size) != auditedZoomSizes.end())
                    return;
                auditedZoomSizes.push_back(size);
                audit(*editor, title);
            };
            const int opened = editor->getWidth();
            zoomOut->onClick();
            const int smaller = editor->getWidth();
            auditZoomSize("zoom out");
            zoomIn->onClick();
            const int again = editor->getWidth();
            std::printf("zoom:  opened %d, - %d, + %d px wide\n", opened, smaller, again);
            if (smaller >= opened)
                report("the - chip did not shrink the rack (" + std::to_string(opened) + " -> "
                       + std::to_string(smaller) + ")");
            if (again <= smaller)
                report("the + chip did not grow the rack back (" + std::to_string(smaller) + " -> "
                       + std::to_string(again) + ")");
            if (std::abs(again - opened) > 2)
                report("+ after - landed at " + std::to_string(again) + " px, not the "
                       + std::to_string(opened) + " px it started from");

            // 1x is the one-step way back, wherever the rack has got to
            zoomIn->onClick();
            zoomIn->onClick();
            const int far = editor->getWidth();
            auditZoomSize("zoom in");
            resetZoom->onClick();
            std::printf("reset: far %d -> %d px (opened at %d)\n", far, editor->getWidth(), opened);
            if (editor->getWidth() != opened)
                report("the 1x chip left the rack at " + std::to_string(editor->getWidth())
                       + " px, not the " + std::to_string(opened) + " px it opens at");

            // the rest of the ladder down to the minimum, auditing every new
            // size the chips reach rather than only one step either side
            int lastW = editor->getWidth();
            for (int step = 0; step < 8; ++step) {
                zoomOut->onClick();
                const int w = editor->getWidth();
                if (w == lastW) break;
                auditZoomSize("zoom out");
                lastW = w;
            }
            resetZoom->onClick();
            if (editor->getWidth() != opened)
                report("the 1x chip left the rack at " + std::to_string(editor->getWidth())
                       + " px after walking the zoom ladder down, not the "
                       + std::to_string(opened) + " px it opens at");
        }
    }

    // ---- the size log: what the plug-in was actually given, for a host that
    // opens the window somewhere awkward
    {
        if (auto* ed = dynamic_cast<VoxAtlAudioProcessorEditor*>(editor.get())) ed->tickNow();
        const auto log = scratchSettings.getSiblingFile("editor.log");
        const auto text = log.loadFileAsString();
        const auto want = "editor " + juce::String(editor->getWidth()) + "x"
                        + juce::String(editor->getHeight());
        std::printf("log:   %s, %d line(s), %s\n", log.getFullPathName().toRawUTF8(),
                    text.trim().isEmpty() ? 0 : juce::StringArray::fromLines(text.trim()).size(),
                    text.contains(want) ? "the current size is in it" : "MISSING the current size");
        if (!text.contains(want))
            report("the size log does not record " + want.toStdString());
        // the line also carries the timer's tick count: it proves the editor's
        // message loop ran, which is how a frozen host window is spotted
        const auto lines = juce::StringArray::fromLines(text.trim());
        const auto last = lines.isEmpty() ? juce::String() : lines[lines.size() - 1];
        const int ticks = last.fromFirstOccurrenceOf("tick ", false, false).getIntValue();
        std::printf("log:   last line tick %d (%s)\n", ticks,
                    ticks > 0 ? "the timer counted" : "the timer never ran");
        if (ticks <= 0)
            report("the size log does not show the timer running (tick " + std::to_string(ticks) + ")");

        // every line leads with the build, so a log from an older plug-in cannot
        // be mistaken for a report on this one
        const auto version = juce::String(VOXATL_VERSION) + "  ";
        int older = 0;
        for (auto& line : lines)
            if (!line.startsWith(version)) ++older;
        std::printf("log:   %d of %d line(s) lead with the build version\n",
                    lines.size() - older, lines.size());
        if (older > 0)
            report(std::to_string(older) + " log line(s) do not lead with the build version");
    }

    // ---- the log chip: the last lines go to the clipboard, so a report needs
    // no Terminal. The text is checked where it is built, so the contents are
    // checked in a session with no pasteboard too — only the handoff itself needs
    // a clipboard, and that is probed rather than assumed.
    {
        auto* copyLog = dynamic_cast<juce::Button*>(editor->findChildWithID("copyLog"));
        auto* ed = dynamic_cast<VoxAtlAudioProcessorEditor*>(editor.get());
        if (copyLog == nullptr) {
            report("the footer has no log chip");
        } else if (ed == nullptr) {
            report("the editor is not the type the log chip check expects");
        } else {
            bool pasteboard = true;
            {
                const auto probe = "voxatl-probe-" + juce::String(juce::Random::getSystemRandom().nextInt(1000000));
                juce::SystemClipboard::copyTextToClipboard(probe);
                pasteboard = juce::SystemClipboard::getTextFromClipboard() == probe;
            }

            const auto text = ed->clipboardReport();
            std::printf("log:   report %s (%d chars)%s\n",
                        text.contains("editor ") ? "has the size lines" : "MISSING the size lines",
                        text.length(), pasteboard ? "" : "  [no pasteboard in this session]");
            if (!text.contains("editor "))
                report("the log report does not carry the size lines");
            for (auto* wanted : { "VoxAtl ", "screen ", "window ", "tick " })
                if (!text.contains(wanted))
                    report(std::string("the log report is missing \"") + wanted + "\"");
            std::printf("log:   report head:\n%s\n", text.upToFirstOccurrenceOf("--- last", false, false).toStdString().c_str());
            if (!text.contains("matches this build"))
                report("the report does not say the log matches this build");

            // a log left by another build must be called out, not silently mixed in
            auto logFile = scratchSettings.getSiblingFile("editor.log");
            const auto before = logFile.loadFileAsString();
            logFile.appendText("0.0.1  2020-01-01 00:00:00  editor 620x415  window 620x415 at 0,0  fits 1145px  tick 1\n");
            const auto stale = ed->clipboardReport();
            std::printf("log:   a log from another build is %s\n",
                        stale.contains("STALE: not from this build") ? "called out" : "NOT called out");
            if (!stale.contains("log 0.0.1") || !stale.contains("STALE: not from this build"))
                report("a log written by another build is not flagged in the report");
            logFile.replaceWithText(before);   // leave the rest of the checks their real log

            // the chip itself: it acknowledges the click either way, and where a
            // pasteboard exists the words have to actually arrive on it
            copyLog->onClick();
            if (copyLog->getButtonText() != "COPIED")
                report("the log chip did not acknowledge the copy (says \"" + copyLog->getButtonText().toStdString() + "\")");
            if (pasteboard) {
                const auto copied = juce::SystemClipboard::getTextFromClipboard();
                if (!copied.contains("VoxAtl ") || !copied.contains("window ")
                    || !copied.contains("--- last"))
                    report("the log chip did not put the report on the clipboard");
            } else {
                std::printf("log:   clipboard handoff skipped: this session has no pasteboard\n");
            }
        }
    }

    // ---- with real audio: the analyser has to leave its silent state, and the
    // meters and readouts have to follow the signal. This is the "does it keep
    // up" half of a session; whether a drag feels smooth is a human judgement
    {
        const auto scopeArea = juce::Rectangle<int> { 260, 75, 720, 280 };
        const auto silentShot = editor->createComponentSnapshot(scopeArea, true, 1.0f);

        juce::AudioBuffer<float> buffer(2, 512);
        juce::MidiBuffer midi;
        for (int b = 0; b < 40; ++b) {
            for (int i = 0; i < 512; ++i) {
                const auto t = double(b * 512 + i) / 48000.0;
                const float v = 0.2f * float(std::sin(2.0 * juce::MathConstants<double>::twoPi * 220.0 * t));
                buffer.setSample(0, i, v);
                buffer.setSample(1, i, v);
            }
            processor.processBlock(buffer, midi);
        }
        // the timer is what reads the analyser ring and runs the FFT, and its
        // smoothing is eased per turn: four turns is enough for its fast attack
        // to show a steady tone, and asking for exactly four makes two runs draw
        // the same trace, which waiting on the timer thread did not
        if (auto* timed = dynamic_cast<VoxAtlAudioProcessorEditor*>(editor.get())) {
            for (int i = 0; i < 4; ++i) timed->tickNow();
        } else {
            report("the editor cannot be given a timer turn to settle the analyser");
        }

        const auto playingShot = editor->createComponentSnapshot(scopeArea, true, 1.0f);
        int differing = 0;
        {
            const juce::Image::BitmapData a(silentShot, juce::Image::BitmapData::readOnly);
            const juce::Image::BitmapData b(playingShot, juce::Image::BitmapData::readOnly);
            for (int y = 0; y < a.height; ++y)
                for (int x = 0; x < a.width; ++x)
                    if (a.getPixelColour(x, y) != b.getPixelColour(x, y)) ++differing;
        }
        const double share = double(differing) / double(juce::jmax(1, silentShot.getWidth() * silentShot.getHeight()));
        std::printf("audio: %d analyser pixels redrawn after 0.4 s of 220 Hz (%.1f%%)\n", differing, share * 100.0);
        if (share < 0.02)
            report("the analyser did not react to audio (" + std::to_string(share * 100.0) + "% of its pixels changed)");
        snapshot(*editor, outDir.getChildFile("editor-audio.png"));
    }

    // ---- broadband noise: the spectrum's simplifier has to cope with a jagged
    // frame, not just a tone's smooth hump
    {
        auto* ed = dynamic_cast<VoxAtlAudioProcessorEditor*>(editor.get());
        auto* curve = editor->findChildWithID("eqCurve");
        if (ed == nullptr || curve == nullptr) {
            report("the editor's EQ display cannot be found to check its spectrum");
        } else {
            const auto toneShot = curve->createComponentSnapshot(curve->getLocalBounds(), false, 1.0f);
            const auto toneGeometry = ed->eqSpectrumGeometry();
            const auto toneCosts = ed->eqSpectrumCosts();
            const auto toneTests = ed->eqSpectrumTests();
            const int toneKept = toneGeometry.y, toneColumns = toneGeometry.x;

            juce::Random random(7);
            juce::AudioBuffer<float> buffer(2, 512);
            juce::MidiBuffer midi;
            for (int b = 0; b < 40; ++b) {
                for (int i = 0; i < 512; ++i) {
                    const float v = 0.2f * (random.nextFloat() * 2.0f - 1.0f);
                    buffer.setSample(0, i, v);
                    buffer.setSample(1, i, v);
                }
                processor.processBlock(buffer, midi);
            }
            // the same fixed four turns as the tone, so the noise trace is drawn
            // by a turn count rather than by how fast the machine sleeps
            for (int i = 0; i < 4; ++i) ed->tickNow();

            const auto noiseShot = curve->createComponentSnapshot(curve->getLocalBounds(), false, 1.0f);
            // let the adaptive budget settle over a few frames before reading it:
            // it is priced from the frame before
            for (int i = 0; i < 6; ++i)
                curve->createComponentSnapshot(curve->getLocalBounds(), false, 1.0f);
            const auto noiseGeometry = ed->eqSpectrumGeometry();
            const auto costs = ed->eqSpectrumCosts();
            const int noiseKept = noiseGeometry.y, noiseColumns = noiseGeometry.x;
            int differing = 0;
            {
                const juce::Image::BitmapData a(toneShot, juce::Image::BitmapData::readOnly);
                const juce::Image::BitmapData b(noiseShot, juce::Image::BitmapData::readOnly);
                for (int y = 0; y < juce::jmin(a.height, b.height); ++y)
                    for (int x = 0; x < juce::jmin(a.width, b.width); ++x)
                        if (a.getPixelColour(x, y) != b.getPixelColour(x, y)) ++differing;
            }
            const bool simplified = noiseKept < noiseColumns;
            std::printf("spectrum: %d point(s) kept of %d with a tone, %d of %d with noise (%s, "
                        "%d pixel(s) of the plate changed)\n",
                        toneKept, toneColumns, noiseKept, noiseColumns,
                        simplified ? "simplified" : "jagged enough that it is kept in full", differing);
            // a tone must compress; a jagged frame may keep every point, but never
            // more than it was given, and never by dropping untested geometry
            if (toneKept >= toneColumns)
                report("the tone's spectrum was not simplified (" + std::to_string(toneKept)
                       + " of " + std::to_string(toneColumns) + " points kept)");
            if (noiseColumns < 300)
                report("the noise frame gave the spectrum only " + std::to_string(noiseColumns) + " columns");
            if (noiseKept > noiseColumns)
                report("the noise frame drew more points than it was given (" + std::to_string(noiseKept)
                       + " of " + std::to_string(noiseColumns) + ")");
            if (differing < 200)
                report("the noise did not visibly change the EQ display's spectrum");

            // the budget's one rule: the simplification may not cost more than
            // the stroke it exists to make cheaper
            const auto noiseTests = ed->eqSpectrumTests();
            std::printf("spectrum: with a tone the budget was %d test(s) and %d were spent "
                        "(%.3f ms for a %.3f ms stroke); with noise %d budgeted, %d spent "
                        "(%.3f ms for a %.3f ms stroke)\n",
                        toneTests.x, toneTests.y, (double) toneCosts.x, (double) toneCosts.y,
                        noiseTests.x, noiseTests.y, (double) costs.x, (double) costs.y);
            if (costs.x > costs.y)
                report("the spectrum's simplification cost more than the stroke it saves ("
                       + std::to_string(costs.x) + " ms against " + std::to_string(costs.y) + " ms)");
        }
    }

    // ---- the rack reopens at the width it was left at, in a fresh editor
    {
        auto* zoomIn = dynamic_cast<juce::Button*>(editor->findChildWithID("zoomIn"));
        if (zoomIn == nullptr) {
            report("the top bar has no + button to leave the rack at a size with");
        } else {
            zoomIn->onClick();
            const int left = editor->getWidth();

            // ---- a window closed with a drag still open must not leave the host
            // holding a gesture: a mouseUp that never arrives is exactly what the
            // face's destructor is for. The drag is opened here, the editor is
            // destroyed, and the listener is taken off only afterwards — so the
            // ends it saw can only be the destructor's.
            GestureLog destroyLog;
            auto params = processor.getParameters();
            for (auto* p : params) p->addListener(&destroyLog);
            if (auto* ed = dynamic_cast<VoxAtlAudioProcessorEditor*>(editor.get())) {
                const int band = 4;
                const auto grab = ed->eqHandlePoint(band);
                ed->eqPressHandle(band);
                ed->eqDragHandle(band, { grab.x - 6.0f, grab.y - 9.0f });
            } else {
                report("the editor is not the editor type the destroy-during-drag check expects");
            }
            int endsBefore = 0;
            for (const auto& e : destroyLog.events) if (e.kind == 'e') ++endsBefore;
            if (endsBefore != 0)
                report("the drag closed " + std::to_string(endsBefore)
                       + " gesture(s) before the window was destroyed");
            editor.reset();                       // the destructor writes the preference
            for (auto* p : params) p->removeListener(&destroyLog);

            std::vector<std::string> shapes(params.size());
            for (const auto& e : destroyLog.events)
                if (e.index >= 0 && e.index < int(shapes.size()))
                    shapes[(size_t) e.index] += e.kind;

            int gestures = 0, changes = 0;
            for (size_t i = 0; i < shapes.size(); ++i) {
                const auto& shape = shapes[i];
                changes += int(std::count(shape.begin(), shape.end(), 'c'));
                if (shape.empty()) continue;
                ++gestures;
                if (shape.front() != 'b' || shape.back() != 'e'
                    || std::count(shape.begin(), shape.end(), 'b') != 1
                    || std::count(shape.begin(), shape.end(), 'e') != 1)
                    report("destroying the editor closed parameter " + std::to_string(i)
                           + " as \"" + shape + "\", not one begin, its changes, one end");
            }
            if (gestures == 0)
                report("the drag opened no gesture, so destroying the editor cannot be checked for closing one");
            if (changes == 0)
                report("the drag changed no value, so there was no edit for the destroyed editor to close");
            std::printf("eq gesture: destroying the editor closed %d open gesture(s) over %d change(s)\n",
                        gestures, changes);

            editor.reset(processor.createEditor());
            const int reopened = editor != nullptr ? editor->getWidth() : 0;
            std::printf("memory: left at %d px, a new editor opened at %d px\n", left, reopened);
            const auto logText = scratchSettings.getSiblingFile("editor.log").loadFileAsString();
            const bool closed = logText.contains("closed after ");
            std::printf("log:   %s the closing line\n", closed ? "has" : "MISSING");
            if (!closed)
                report("the size log has no closing line for the editor that was destroyed");
            if (reopened != left)
                report("a new editor opened at " + std::to_string(reopened) + " px, not the "
                       + std::to_string(left) + " px the last one was left at");
        }
    }
    // ---- the live capture's resize hook: VOXATL_EDITOR_RESIZE=WxH asks the
    // editor to take that size on its next timer turn. Valid sizes must move the
    // editor; malformed, empty, trailing-character and non-positive values, or
    // no value, must leave it where it was. The offscreen timer turn checks both
    // without a display.
    if (auto* ed = dynamic_cast<VoxAtlAudioProcessorEditor*>(editor.get())) {
        auto checkHook = [&](const char* value, int wantW, int wantH) {
            if (value == nullptr) ::unsetenv("VOXATL_EDITOR_RESIZE");
            else ::setenv("VOXATL_EDITOR_RESIZE", value, 1);
            ed->setSize(1240, 831);
            ed->tickNow();
            const int w = ed->getWidth(), h = ed->getHeight();
            const std::string shown = value == nullptr
                ? "(unset)" : "\"" + std::string(value) + "\"";
            std::printf("resize hook: %s -> %dx%d (wanted %dx%d)\n",
                        shown.c_str(), w, h, wantW, wantH);
            if (w != wantW || h != wantH)
                report("VOXATL_EDITOR_RESIZE=" + shown + " left the editor at "
                       + std::to_string(w) + "x" + std::to_string(h)
                       + " instead of " + std::to_string(wantW) + "x"
                       + std::to_string(wantH));
        };
        checkHook("620x415", 620, 415);
        checkHook("992x665", 992, 665);
        const char* ignored[] = { "", "620x415junk", "0x415", nullptr };
        for (const char* value : ignored)
            checkHook(value, 1240, 831);
    } else {
        report("the editor is not the editor type the resize hook check expects");
    }

    // ---- the live capture's zoomOut target hook: with VOXATL_EDITOR_ZOOM_TARGET
    // set, resized() reports the visible centre and area of the zoomOut control
    // in editor coordinates, including the scaled minimum.
    if (auto* ed = dynamic_cast<VoxAtlAudioProcessorEditor*>(editor.get())) {
        const auto file = scratchSettings.getSiblingFile("zoom-target.txt");
        file.deleteFile();
        ::setenv("VOXATL_EDITOR_ZOOM_TARGET", file.getFullPathName().toRawUTF8(), 1);
        ed->setSize(620, 415);
        auto* control = ed->findChildWithID("zoomOut");
        const auto drawn = control != nullptr
            ? ed->getLocalArea(control, control->getLocalBounds().toFloat())
            : juce::Rectangle<float>();
        const auto text = file.loadFileAsString().trim();
        float cx = 0.0f, cy = 0.0f, w = 0.0f, h = 0.0f;
        const bool parsed = std::sscanf(text.toRawUTF8(), "%f %f %f %f", &cx, &cy, &w, &h) == 4;
        std::printf("zoom target hook: \"%s\"\n", text.toStdString().c_str());
        if (!parsed || control == nullptr
            || std::abs(cx - drawn.getCentreX()) > 0.05f
            || std::abs(cy - drawn.getCentreY()) > 0.05f
            || std::abs(w - drawn.getWidth()) > 0.05f
            || std::abs(h - drawn.getHeight()) > 0.05f)
            report("VOXATL_EDITOR_ZOOM_TARGET did not report the visible zoomOut area (wrote \""
                   + text.toStdString() + "\")");
        ::unsetenv("VOXATL_EDITOR_ZOOM_TARGET");
        file.deleteFile();
        ed->setSize(1240, 831);
    } else {
        report("the editor is not the editor type the zoom target hook check expects");
    }

    // Each set records the machine and runner image that drew it. Do this after
    // the snapshots, so the file only lands beside pictures this run wrote, and
    // before the verification branch below, where it is checked.
    if (refresh) {
        const auto p = currentProvenance();
        const auto file = provenanceFile(shotSet, shotArch);
        const auto text = "# Written by `editor_snapshot --refresh`; checked by `editor_snapshot --verify`.\n"
                          "macOS version: " + p.osVersion + "\n"
                          "macOS build: " + p.osBuild + "\n"
                          "runner image: " + p.image + "\n"
                          "runner image version: " + p.imageVersion + "\n";
        if (file.replaceWithText(text, false, false, "\n")) {
            std::printf("\nprovenance %s: macOS %s (%s), runner image %s %s\n",
                        file.getFullPathName().toRawUTF8(), p.osVersion.toRawUTF8(),
                        p.osBuild.toRawUTF8(), p.image.toRawUTF8(), p.imageVersion.toRawUTF8());
        } else {
            report("could not write " + file.getFullPathName().toStdString()
                   + " with the macOS version and runner image that drew this set");
        }
    }

    ::unsetenv("VOXATL_EDITOR_SETTINGS");
    scratchSettings.deleteFile();
    scratchDir.deleteRecursively();

    // Counted apart from `problems`: a disagreement between the two sets is not a
    // layout fault, and the count this run prints over the sixteen shots has to
    // stay about the sixteen shots.
    int setProblems = 0;
    bool provenanceBlocked = false;

    // ---- the checked-in screenshots, against what this run drew. These are
    // images a reviewer looks at; an editor change that moves a knob makes them a
    // picture of an editor nobody has, and nothing about a layout audit notices,
    // because the new layout is a fine layout. So the last thing a verify does is
    // look.
    if (verify) {
        std::printf("\n== checked-in shots (%s, %s)\n", shotArch.c_str(),
                    shotSet.getFullPathName().toRawUTF8());
        int matched = 0;
        // A machine with no set of its own has nothing to compare, so this is one
        // failure that names what is missing rather than sixteen that read like an
        // editor change. The renders above are still worth having: they are what
        // the folder is recorded from, on the machine that drew them.
        const bool noSet = !shotSet.isDirectory();
        if (noSet)
            report("there is no editor-" + shotArch + " folder in "
                   + shotDir.getFullPathName().toStdString() + ", so nothing recorded on "
                   + shotArch + " is checked in for this run to compare with; record it on an "
                   + shotArch + " Mac with `editor_snapshot --refresh`");
        // An OS or runner image update can change AppKit's glyph rounding, which
        // would turn all sixteen shots into pixel problems with no hint that one
        // update caused them. Check the recorded provenance first and, on a
        // mismatch, report it once and leave the fresh render un-compared.
        if (!noSet) {
            const auto problem = provenanceProblem(shotSet, shotArch);
            if (problem.isNotEmpty()) {
                std::printf("  PROBLEM  %s\n", problem.toRawUTF8());
                provenanceBlocked = true;
            }
        }
        for (const auto& name : writtenShots) {
            if (noSet || provenanceBlocked) break;
            const auto fresh = outDir.getChildFile(name);
            const auto kept = shotSet.getChildFile(name);
            if (!kept.existsAsFile()) {
                report(name.toStdString() + " has no checked-in copy; write one with `editor_snapshot --refresh`");
                continue;
            }
            if (!fresh.existsAsFile()) {
                report(name.toStdString() + " was not written by this run, so it cannot be checked");
                continue;
            }
            const auto drawn = juce::ImageFileFormat::loadFrom(fresh);
            const auto stored = juce::ImageFileFormat::loadFrom(kept);
            if (drawn.isNull() || stored.isNull()) {
                report(name.toStdString() + " will not decode as a PNG, so it cannot be checked");
                continue;
            }
            const auto why = shotDifference(drawn, stored);
            if (why.empty()) {
                ++matched;
                std::printf("  %s  matches\n", name.toRawUTF8());
            } else {
                report(name.toStdString() + " " + why
                       + "; refresh it with `editor_snapshot --refresh`");
            }
        }
        // and the other direction: an editor-*.png no render writes is a
        // screenshot with nothing behind it, which would stay checked in as long
        // as nobody looked
        for (const auto& file : shotSet.findChildFiles(juce::File::findFiles, false, "editor-*.png")) {
            const auto name = file.getFileName();
            bool drawn = false;
            for (const auto& known : writtenShots) drawn = drawn || name == known;
            if (!drawn)
                report(name.toStdString() + " is a checked-in editor screenshot no render writes, so nothing keeps it honest");
        }

        // ---- the two sets have to hold the same names, the same sizes, and
        // pictures of the same editor within glyph rounding. A refresh records
        // only the running architecture's set, so a missing name, a resized
        // window, or a pixel-only change left behind in the other set is caught
        // here; each architecture's exact verify still holds its own set pixel
        // for pixel. editor-audio.png is the exception: its size follows the
        // screen, so its size difference is reported and its pixels are skipped.
        const juce::File otherSet = shotArch == "x86_64"
                                        ? shotDir.getChildFile("editor-arm64")
                                        : shotDir;
        auto setLabel = [&shotDir](const juce::File& set) {
            return set == shotDir ? juce::String("the root's set") : set.getFileName() + "/";
        };
        const auto ownFiles = shotSet.findChildFiles(juce::File::findFiles, false, "editor-*.png");
        const auto otherFiles = otherSet.findChildFiles(juce::File::findFiles, false, "editor-*.png");
        if (!shotSet.isDirectory()) {
            // The running machine's own set is missing; the failure above names it.
        } else if (!otherSet.isDirectory() || otherFiles.isEmpty()) {
            std::printf("sets: %s has no editor screenshots, so its names and sizes cannot be"
                        " compared with %s\n",
                        setLabel(otherSet).toRawUTF8(), setLabel(shotSet).toRawUTF8());
        } else {
            juce::StringArray names;
            for (const auto& file : ownFiles) names.addIfNotAlreadyThere(file.getFileName());
            for (const auto& file : otherFiles) names.addIfNotAlreadyThere(file.getFileName());
            names.sort(true);
            for (const auto& name : names) {
                const auto mine = shotSet.getChildFile(name);
                const auto theirs = otherSet.getChildFile(name);
                if (!mine.existsAsFile() || !theirs.existsAsFile()) {
                    std::printf("  PROBLEM  %s is in %s and not in %s, so the two sets are not"
                                " the same pictures; record the missing one on a machine of"
                                " that architecture with `editor_snapshot --refresh`\n",
                                name.toRawUTF8(),
                                setLabel(mine.existsAsFile() ? shotSet : otherSet).toRawUTF8(),
                                setLabel(mine.existsAsFile() ? otherSet : shotSet).toRawUTF8());
                    ++setProblems;
                    continue;
                }
                const auto here = juce::ImageFileFormat::loadFrom(mine);
                const auto there = juce::ImageFileFormat::loadFrom(theirs);
                if (here.isNull() || there.isNull()) {
                    std::printf("  PROBLEM  %s will not decode as a PNG in %s\n",
                                name.toRawUTF8(),
                                setLabel(here.isNull() ? shotSet : otherSet).toRawUTF8());
                    ++setProblems;
                    continue;
                }
                // editor-audio.png is a live audio state fitted to the screen,
                // so it can differ between machines in both size and a small
                // readout; each architecture's exact verify still compares it
                // with its own copy. Report any difference here, do not count it.
                if (name == "editor-audio.png") {
                    if (here.getWidth() != there.getWidth() || here.getHeight() != there.getHeight()) {
                        std::printf("sets: %s is %dx%d in %s and %dx%d in %s; its size follows the"
                                    " screen, so it is reported rather than counted\n",
                                    name.toRawUTF8(), here.getWidth(), here.getHeight(),
                                    setLabel(shotSet).toRawUTF8(), there.getWidth(),
                                    there.getHeight(), setLabel(otherSet).toRawUTF8());
                    } else {
                        const auto d = diffSetShots(here, there);
                        const double share = d.total == 0 ? 0.0 : double(d.changed) / double(d.total);
                        if (d.worst > kSetPixelTolerance || share > kSetChangedShare) {
                            std::printf("sets: %s differs between the root's set and editor-arm64/"
                                        " in its audio state: worst %d of 255 (limit %d), %lld of"
                                        " %lld px past %d (%.2f%%, limit %.2f%%), reported rather"
                                        " than counted\n",
                                        name.toRawUTF8(), d.worst, kSetPixelTolerance, d.changed,
                                        d.total, kShotTolerance, 100.0 * share,
                                        100.0 * kSetChangedShare);
                        }
                    }
                    continue;
                }
                if (here.getWidth() == there.getWidth() && here.getHeight() == there.getHeight()) {
                    const auto d = diffSetShots(here, there);
                    const double share = d.total == 0 ? 0.0 : double(d.changed) / double(d.total);
                    if (d.worst > kSetPixelTolerance || share > kSetChangedShare) {
                        std::printf("  PROBLEM  %s differs between the root's set and editor-arm64/"
                                    " beyond glyph rounding: worst %d of 255 (limit %d), %lld of"
                                    " %lld px past %d (%.2f%%, limit %.2f%%); a refresh records one"
                                    " architecture's set, so record the stale set on that"
                                    " architecture with `editor_snapshot --refresh`\n",
                                    name.toRawUTF8(), d.worst, kSetPixelTolerance, d.changed,
                                    d.total, kShotTolerance, 100.0 * share,
                                    100.0 * kSetChangedShare);
                        ++setProblems;
                    }
                    continue;
                }
                std::printf("  PROBLEM  %s is %dx%d in %s and %dx%d in %s, so the two sets are"
                            " pictures of different windows; a refresh records one"
                            " architecture's set, so record the other on that machine\n",
                            name.toRawUTF8(), here.getWidth(), here.getHeight(),
                            setLabel(shotSet).toRawUTF8(), there.getWidth(),
                            there.getHeight(), setLabel(otherSet).toRawUTF8());
                ++setProblems;
            }
            std::printf("sets: %d name(s) in %s and %s, %d problem(s) between them\n",
                        names.size(), setLabel(shotSet).toRawUTF8(),
                        setLabel(otherSet).toRawUTF8(), setProblems);
        }

        if (provenanceBlocked)
            std::printf("shots: not compared pixel for pixel because provenance does not match this run\n");
        else
            std::printf("shots: %d of %d checked-in image(s) match the editor\n",
                        matched, int(writtenShots.size()));
        if (problems == 0 && setProblems == 0 && !provenanceBlocked) {
            outDir.deleteRecursively();
        } else {
            std::printf("the fresh render is in %s\n", outDir.getFullPathName().toRawUTF8());
        }
    } else if (refresh) {
        std::printf("\nshots: refreshed %d %s checked-in image(s) in %s"
                    " (%d changed, %d unchanged, %d new)\n",
                    int(writtenShots.size()), shotArch.c_str(),
                    shotSet.getFullPathName().toRawUTF8(),
                    refreshedChanged, refreshedUnchanged, refreshedNew);
    }

    std::printf("\n%d layout problem(s)\n", problems);
    if (provenanceBlocked)
        std::printf("provenance does not match this run\n");
    if (setProblems > 0)
        std::printf("%d problem(s) between the two sets' names, sizes and pixels\n", setProblems);
    return problems == 0 && setProblems == 0 && !provenanceBlocked ? 0 : 1;
}
