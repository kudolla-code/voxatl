/* Opens a built plug-in's own editor in a real window and captures what it
   paints, so a shipped bundle can be looked at without a DAW — and, given a
   checked-in shot, holds the two together.

   Why this exists: `Component::createComponentSnapshot` on a hosted plug-in's
   editor returns blank, because the plug-in draws into a native view that JUCE
   does not own — a snapshot of the JUCE component sees only the host's
   background. Caching the window's content view with AppKit does see those
   pixels. The window belongs to this process, so no screen-recording permission
   is involved (and nothing deprecated is used).

   Usage: plugin_editor_capture <bundle> <out.png> [<checked-in.png> [<diff.png>]]
          plugin_editor_capture <bundle> <out.png> <checked-in.png> <diff.png>
                                <resized.png> <resized-checked-in.png> <resized-diff.png>
          plugin_editor_capture --hold <live.png> <checked-in.png> [<diff.png>]
          plugin_editor_capture --timeout-test zoom|resize [waiting|success]
          plugin_editor_capture --zoom-target-test

   `--hold` runs the comparison alone, on two files, with no bundle and no window:
   the rule below is what the packaging job's verdict rests on, and this is how a
   machine with no display can ask it (tools/editor_hold_test.sh does).
   `--zoom-target-test` checks offscreen that the capture finds a nested zoom-out
   control by its component ID, maps its centre through the wrapper transforms,
   falls back to the hosted native-view zoom-out report when the host tree has
   none, refuses a missing or hidden control, and reads or refuses the report.
   `--timeout-test` drives the real wait branch with a plain component and a probe
   clock, so tools/editor_hold_test.sh can check the timeout, still-waiting and
   success cases without a window or a sleep. Without a case the clock sits at the
   5000 ms limit; `waiting` stops one millisecond before it with the editor at its
   opening size, and `success` stops one millisecond before it with the editor
   already at the target size. A test that ends without a timeout or a success
   names the wait and exits 1 instead of hanging.

   On a mismatch (exit 3), the optional difference path receives a same-size
   picture: the live capture dimmed, with every pixel past kCellVisible painted
   bright red. A geometry refusal (exit 7) writes no difference image because the
   two pictures cannot be overlaid.

   With a checked-in shot the capture is compared against it, because the image
   the documentation shows is an offscreen render of the sources while the file
   users open draws through a native view: nothing else in the tree compares the
   two. The editor must open on the 1240x831 grid the shots are rendered at, not
   at whatever size the host's screen allows: the capture stands in the same
   pinned screen the render tool uses, so every run compares the same geometry.
   The capture is written at the view's point size (not its backing pixels), and
   a picture of another size is refused, not rescaled. When a resized checked-in
   shot is also given, the same live editor is first clicked on the top bar's `-`
   zoom chip through the host window and must reach 992x665, then it is asked to
   resize itself to the rack's 620x415 minimum grid through the editor's
   VOXATL_EDITOR_RESIZE hook and captured again; both sizes are compared without
   a rescale, so a resize that broke the layout is named at the size where it
   happened. The rule is on a grid of cell means rather than on the offscreen
   comparison's two steps per channel; `kCellVisible` is that number.

   The bundle is only a name for what to open. macOS reaches an Audio Unit by
   description, not by path, so the registrar answers with whichever installed
   copy declares that id. This process can see what it opened, because dyld names
   every image it mapped: the image this load added must be the named bundle's
   own binary, or the tool refuses the load with exit 6 — the same rule
   `host_test` makes on the code it measures.

   Exit: 0 matched, 1 could not capture, 2 usage, 3 did not match, 4 no display,
   5 a checked-in shot cannot be read, 6 the load resolved to another copy, 7
   the geometry differs (the editor did not open on the 1240x831 grid, the
   zoom-out control did not reach 992x665, it did not resize to 620x415, or the
   live and checked-in shots have different sizes). A refusal never compares a
   rescaled picture, so nothing is blamed on the drawing. */
#include <juce_audio_utils/juce_audio_utils.h>
#include <juce_gui_extra/juce_gui_extra.h>

#import <AppKit/AppKit.h>

#include <mach-o/dyld.h>

#include <cmath>
#include <cstdio>
#include <cstdlib>

namespace {

/* The screen the live capture pins its editor to, in the same WxH units
   editor_snapshot's stand-in takes. 1440x900 usable is tall enough for the
   rack to fit the whole grid: widestOnScreen() returns 1262, so the editor's
   opening width is its own 1240 and the window opens 1240x831 on every machine,
   the geometry of the checked-in shots. Without it a runner's smaller screen
   opens the editor at 954x639, which the capture refuses instead of comparing. */
constexpr int kPinnedScreenW = 1440, kPinnedScreenH = 900;
constexpr int kGridW = 1240, kGridH = 831;
constexpr int kResizedW = kGridW / 2, kResizedH = kGridH / 2;
/* One press of the top bar's `-` chip takes the 1240x831 grid to 992x665. Its
   22x22 box is found by the component ID "zoomOut", and the centre of its area
   is clicked, so moving the chip cannot leave the capture clicking empty space. */
constexpr int kZoomOutW = 992, kZoomOutH = 665;
constexpr int kResizePollMs = 50;
constexpr int kResizeTimeoutMs = 5000;

int pixelStep(juce::Colour a, juce::Colour b) {
    return std::max({ std::abs(int(a.getRed())   - int(b.getRed())),
                      std::abs(int(a.getGreen()) - int(b.getGreen())),
                      std::abs(int(a.getBlue())  - int(b.getBlue())) });
}

/* A capture that is one flat colour means the plug-in's view did not draw into
   the cached representation; better to say so than to save a black rectangle. */
bool looksBlank(const juce::File& file) {
    const auto image = juce::ImageFileFormat::loadFrom(file);
    if (!image.isValid()) return true;
    const juce::Image::BitmapData pixels(image, juce::Image::BitmapData::readOnly);
    const auto first = pixels.getPixelColour(0, 0);
    for (int y = 0; y < image.getHeight(); y += 5)
        for (int x = 0; x < image.getWidth(); x += 5)
            if (pixels.getPixelColour(x, y) != first) return false;
    return true;
}

bool writePng(const juce::Image& image, const juce::File& out) {
    out.deleteFile();
    juce::FileOutputStream stream(out);
    juce::PNGImageFormat writer;
    return stream.openedOk() && writer.writeImageToStream(image, stream);
}

bool captureWithAppKit(juce::Component& component, const juce::File& out, juce::String& how) {
    auto* peer = component.getPeer();
    if (peer == nullptr) return false;
    auto* view = (NSView*) peer->getNativeHandle();
    if (view == nil) return false;

    NSWindow* window = [view window];
    NSView* content = window != nil ? [window contentView] : view;
    if (content == nil) return false;

    const NSRect rect = [content bounds];
    NSBitmapImageRep* rep = [content bitmapImageRepForCachingDisplayInRect:rect];
    if (rep == nil) return false;
    [content cacheDisplayInRect:rect toBitmapImageRep:rep];

    NSData* png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    if (png == nil) return false;
    const int pointW = (int) std::lround(rect.size.width);
    const int pointH = (int) std::lround(rect.size.height);
    const auto encoded = juce::MemoryBlock(png.bytes, png.length);
    auto image = juce::ImageFileFormat::loadFrom(encoded.getData(), encoded.getSize());
    if (!image.isValid()) return false;
    how = "cacheDisplay " + juce::String((int) [rep pixelsWide]) + "x"
          + juce::String((int) [rep pixelsHigh]);
    // AppKit caches at the display's backing scale: 2x on a Retina Mac, 1x on
    // the runner. The shots are 1x points, so the capture is written at the
    // view's point size; both runs then hold up the same geometry rather than
    // a Retina capture being rescaled by a different factor from the runner's.
    if (image.getWidth() != pointW || image.getHeight() != pointH) {
        image = image.rescaled(pointW, pointH, juce::Graphics::highResamplingQuality);
        how += " -> " + juce::String(pointW) + "x" + juce::String(pointH) + " points";
    }
    return writePng(image, out);
}

/* Every image of this bundle's name dyld has mapped, in load order. Snapshot it
   before the load: the difference is the image this instantiation opened, so a
   copy that was already mapped cannot answer for it. */
juce::StringArray imagesNamed(const juce::String& bundleName) {
    juce::StringArray out;
    const uint32_t images = _dyld_image_count();
    for (uint32_t i = 0; i < images; ++i) {
        const char* const name = _dyld_get_image_name(i);
        if (name == nullptr) continue;
        const auto path = juce::File(name).getFullPathName();
        if (path.contains("/" + bundleName + "/")) out.add(path);
    }
    return out;
}

/* The binary this load mapped from the named bundle, or empty with `problem` set
   to what the load mapped instead. A pass therefore names the file that drew the
   picture, not just the path it was asked for. */
juce::String loadedBinaryOrProblem(const juce::File& bundle, const juce::StringArray& before,
                                   juce::String& problem) {
    const auto macos = bundle.getChildFile("Contents").getChildFile("MacOS");
    juce::String loaded;
    juce::StringArray foreign;
    for (const auto& path : imagesNamed(bundle.getFileName())) {
        if (before.contains(path)) continue;
        if (juce::File(path).getParentDirectory() == macos) loaded = path;
        else foreign.add(path);
    }
    if (! foreign.isEmpty()) {
        problem = "this load mapped " + foreign.joinIntoString(", ") + " instead";
        return {};
    }
    if (loaded.isEmpty()) {
        problem = "this load mapped no binary from the named bundle ("
                  + bundle.getFullPathName() + ")";
        return {};
    }
    return loaded;
}

/* The step a reader can see, and the number of cells allowed past it. A cell of
   the sixteenth-by-sixteenth grid is judged on one number — its mean — because the
   antialiasing a resample moves is an edge effect, and averaging it into a cell
   leaves the arrangement of panels and their colours, which is what a shot is of.
   Measured on this tree's bundle: the right shot leaves every cell within 5, a
   different window state at the same size puts 14 past it, a picture of something
   else hundreds. */
constexpr int kCellVisible = 24;
constexpr int kCellsAllowed = 2;

/* The cells decide; the pixel sums are reported beside them because they say how
   the picture moved — a moved panel changes few pixels a lot, a shifted one many a
   little — and a reader diagnosing a failure wants both. */
struct Held {
    long long differing = 0, total = 0;
    int worst = 0;
    double meanStep = 0.0;
    int cellWorst = 0, cellsOff = 0, cells = 0;
};

Held holdAgainst(const juce::Image& live, const juce::Image& shot) {
    Held h;
    // reportHeld refuses differing sizes before this runs, so both pictures are
    // on the same grid and there is no full-picture rescale to hide a difference.
    const juce::Image::BitmapData a(live, juce::Image::BitmapData::readOnly);
    const juce::Image::BitmapData b(shot, juce::Image::BitmapData::readOnly);
    h.total = (long long) a.width * a.height;
    long long moved = 0;
    for (int y = 0; y < a.height; ++y)
        for (int x = 0; x < a.width; ++x) {
            const auto pa = a.getPixelColour(x, y), pb = b.getPixelColour(x, y);
            const int step = pixelStep(pa, pb);
            if (step > kCellVisible) ++h.differing;
            h.worst = std::max(h.worst, step);
            moved += step;
        }
    h.meanStep = h.total == 0 ? 0.0 : double(moved) / double(h.total);

    const int gw = std::max(1, shot.getWidth() / 16), gh = std::max(1, shot.getHeight() / 16);
    const juce::Image gridLive = live.rescaled(gw, gh, juce::Graphics::highResamplingQuality);
    const juce::Image gridShot = shot.rescaled(gw, gh, juce::Graphics::highResamplingQuality);
    const juce::Image::BitmapData ga(gridLive, juce::Image::BitmapData::readOnly);
    const juce::Image::BitmapData gb(gridShot, juce::Image::BitmapData::readOnly);
    for (int y = 0; y < gh; ++y)
        for (int x = 0; x < gw; ++x) {
            const auto pa = ga.getPixelColour(x, y), pb = gb.getPixelColour(x, y);
            const int step = pixelStep(pa, pb);
            ++h.cells;
            if (step > kCellVisible) ++h.cellsOff;
            h.cellWorst = std::max(h.cellWorst, step);
        }
    return h;
}

/* A reader's picture of the failure: the live capture dimmed so the window is
   still recognisable, with the pixels past the visible step painted bright red.
   The threshold is the same kCellVisible the verdict uses. */
bool writeHighlightedDiff(const juce::Image& live, const juce::Image& shot, const juce::File& file) {
    if (live.getWidth() != shot.getWidth() || live.getHeight() != shot.getHeight()) return false;
    juce::Image diff(juce::Image::ARGB, live.getWidth(), live.getHeight(), true);
    const juce::Image::BitmapData a(live, juce::Image::BitmapData::readOnly);
    const juce::Image::BitmapData b(shot, juce::Image::BitmapData::readOnly);
    const juce::Image::BitmapData d(diff, juce::Image::BitmapData::writeOnly);
    for (int y = 0; y < a.height; ++y)
        for (int x = 0; x < a.width; ++x) {
            const auto pa = a.getPixelColour(x, y), pb = b.getPixelColour(x, y);
            if (pixelStep(pa, pb) > kCellVisible) {
                d.setPixelColour(x, y, juce::Colour(0xffff0000));
            } else {
                d.setPixelColour(x, y, juce::Colour::fromRGB(
                    (juce::uint8) ((int(pa.getRed()) * 3) / 10),
                    (juce::uint8) ((int(pa.getGreen()) * 3) / 10),
                    (juce::uint8) ((int(pa.getBlue()) * 3) / 10)));
            }
        }
    return writePng(diff, file);
}

/* The verdict, said the same way whether the picture came from a window or from a
   file: one sentence a reader can act on, plus the status the step reads. */
int reportHeld(const juce::Image& live, const juce::Image& shot, const juce::File& shotFile,
               const juce::File& capture, const juce::File& diffFile) {
    if (live.getWidth() != shot.getWidth() || live.getHeight() != shot.getHeight()) {
        std::fprintf(stderr,
                     "%s: the live capture is %dx%d and the checked-in shot is %dx%d, "
                     "so their geometry differs and nothing was compared; the capture "
                     "does not rescale to hide a size difference\n",
                     shotFile.getFileName().toRawUTF8(), live.getWidth(), live.getHeight(),
                     shot.getWidth(), shot.getHeight());
        return 7;
    }
    const auto h = holdAgainst(live, shot);
    const double share = h.total == 0 ? 100.0 : 100.0 * double(h.differing) / double(h.total);
    if (h.cellsOff <= kCellsAllowed) {
        std::printf("held to %s: %d of %d cells differ by a visible step (worst %d of "
                    "255), so this is the editor it shows\n",
                    shotFile.getFileName().toRawUTF8(), h.cellsOff, h.cells, h.cellWorst);
        return 0;
    }
    std::fprintf(stderr,
                 "%s: %d of %d cells differ by a visible step (worst %d of 255) against "
                 "a limit of %d, so the shipped editor is not the one shown; %lld of "
                 "%lld px differ (%.2f%%, mean %.1f). The capture is %s\n",
                 shotFile.getFileName().toRawUTF8(), h.cellsOff, h.cells, h.cellWorst,
                 kCellsAllowed, h.differing, h.total, share, h.meanStep,
                 capture.getFullPathName().toRawUTF8());
    if (diffFile != juce::File {}) {
        if (writeHighlightedDiff(live, shot, diffFile))
            std::printf("wrote highlighted difference %s\n", diffFile.getFullPathName().toRawUTF8());
        else
            std::fprintf(stderr, "the highlighted difference could not be written to %s\n",
                         diffFile.getFullPathName().toRawUTF8());
    }
    return 3;
}

/* One capture and the optional shot it is held to. The opening and resized
   captures share this so neither is validated or compared by different rules. */
struct ShotCheck {
    juce::File out, held, diff;
    juce::Image shot;

    bool load(const char* what) {
        shot = juce::ImageFileFormat::loadFrom(held);
        if (!shot.isNull()) return true;
        std::fprintf(stderr, "%s is not a PNG the %s can be held to, so nothing was compared\n",
                     held.getFullPathName().toRawUTF8(), what);
        return false;
    }
};

/* True when the editor wrapper and the host window's content view have both
   followed a resize to w by h points. */
bool hostWindowAt(juce::Component& component, int w, int h) {
    if (component.getWidth() != w || component.getHeight() != h) return false;
    auto* peer = component.getPeer();
    if (peer == nullptr) return false;
    auto* view = (NSView*) peer->getNativeHandle();
    NSWindow* host = view != nil ? [view window] : nil;
    NSView* content = host != nil ? [host contentView] : nil;
    if (content == nil) return false;
    const NSRect bounds = [content bounds];
    return (int) std::lround(bounds.size.width) == w
        && (int) std::lround(bounds.size.height) == h;
}

/* Send a real left click through the host window at a point in the editor
   wrapper's top-left coordinates. The app must be active and the window key,
   and the run loop has to turn between mouse down and up so the hosted
   plug-in can handle the asynchronous down before the up arrives. AppKit
   hit-tests the window's view tree, so the click lands on the plug-in's own
   control inside the AU or VST3 wrapper. */
bool clickThroughHostWindow(juce::Component& component, float x, float y, juce::String& problem) {
    auto* peer = component.getPeer();
    if (peer == nullptr) {
        problem = "the editor has no peer";
        return false;
    }
    auto* view = (NSView*) peer->getNativeHandle();
    NSWindow* host = view != nil ? [view window] : nil;
    if (view == nil || host == nil) {
        problem = "the editor has no host window";
        return false;
    }
    if (![NSApp isActive]) [NSApp activateIgnoringOtherApps:YES];
    if (![host isKeyWindow]) [host makeKeyAndOrderFront:nil];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.15]];
    const NSPoint where = [view convertPoint:NSMakePoint(x, y) toView:nil];
    const NSTimeInterval when = [[NSProcessInfo processInfo] systemUptime];
    const NSInteger number = [host windowNumber];
    NSEvent* down = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                        location:where
                                   modifierFlags:0
                                       timestamp:when
                                    windowNumber:number
                                         context:nil
                                     eventNumber:0
                                      clickCount:1
                                        pressure:1.0f];
    NSEvent* up = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                                      location:where
                                 modifierFlags:0
                                     timestamp:when + 0.01
                                  windowNumber:number
                                       context:nil
                                   eventNumber:1
                                    clickCount:1
                                      pressure:0.0f];
    if (down == nil || up == nil) {
        problem = "the host window could not build the click events";
        return false;
    }
    [host sendEvent:down];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    [host sendEvent:up];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    return true;
}

/* The chip the capture clicks, the centre of its visible area in the editor
   wrapper's coordinates. */
struct ZoomTarget {
    juce::Rectangle<float> area;
    juce::Point<float> centre;
};

juce::Component* findVisibleComponentWithID(juce::Component& parent, const juce::String& id) {
    for (auto* child : parent.getChildren()) {
        if (!child->isVisible()) continue;
        if (child->getComponentID() == id) return child;
        if (auto* found = findVisibleComponentWithID(*child, id)) return found;
    }
    return nullptr;
}

/* A hosted bundle has its own copy of JUCE's state, so its editor tree is not
   visible on this side of the bundle. With VOXATL_EDITOR_ZOOM_TARGET set, the
   editor writes its visible zoomOut area in its own top-left coordinates:
   "centreX centreY width height". At the pinned opening the plug-in view fills
   the host wrapper view, so those coordinates are the host wrapper's too. This
   report is the native-view fallback when the host's component tree has no
   zoomOut control. */
bool parseReportedZoomTarget(const juce::String& report, ZoomTarget& target,
                             juce::String& problem) {
    const auto bytes = report.trim().toStdString();
    float cx = 0.0f, cy = 0.0f, w = 0.0f, h = 0.0f;
    int used = 0;
    if (bytes.empty()
        || std::sscanf(bytes.c_str(), "%f %f %f %f %n", &cx, &cy, &w, &h, &used) != 4
        || used <= 0 || bytes[(size_t) used] != '\0'
        || !std::isfinite(cx) || !std::isfinite(cy)
        || !std::isfinite(w) || !std::isfinite(h)
        || w <= 0.0f || h <= 0.0f) {
        problem = "the editor's zoomOut report is not four valid numbers";
        return false;
    }
    target = { { cx - w * 0.5f, cy - h * 0.5f, w, h }, { cx, cy } };
    return true;
}

bool readReportedZoomTarget(const juce::File& file, ZoomTarget& target,
                            juce::String& problem) {
    if (!file.existsAsFile()) {
        problem = "the editor did not write its zoomOut report to " + file.getFullPathName();
        return false;
    }
    if (!parseReportedZoomTarget(file.loadFileAsString(), target, problem)) {
        problem += " in " + file.getFullPathName();
        return false;
    }
    return true;
}

bool findZoomOutTarget(juce::Component& root, const juce::File& nativeViewReport,
                       ZoomTarget& target, juce::String& problem) {
    if (auto* control = findVisibleComponentWithID(root, "zoomOut")) {
        const auto area = root.getLocalArea(control, control->getLocalBounds().toFloat());
        if (area.getWidth() > 0.0f && area.getHeight() > 0.0f) {
            target = { area, area.getCentre() };
            return true;
        }
        problem = "the zoomOut control has no area in the editor";
    } else {
        problem = "no visible component has the component ID \"zoomOut\"";
    }
    // The hosted AU/VST3 editor lives in a native view with its own JUCE state,
    // so fall back to the area that editor reported for its native view.
    if (nativeViewReport != juce::File {})
        return readReportedZoomTarget(nativeViewReport, target, problem);
    return false;
}

/* The offscreen check for the zoom-out lookup: finds the control by ID through
   nested transforms, or by the hosted native-view report when the host tree
   has none, and checks the centre the live capture clicks. */
int runZoomTargetTest() {
    int checks = 0, failures = 0;
    const auto line = [&](bool ok, const char* what, const juce::String& detail) {
        ++checks;
        if (!ok) ++failures;
        std::printf("zoom target: %s %s%s\n", ok ? "ok  " : "FAIL", what,
                    detail.isEmpty() ? "" : (" (" + detail + ")").toRawUTF8());
    };
    const auto near = [](float a, float b) { return std::abs(a - b) < 0.01f; };
    const auto targetLine = [&](const ZoomTarget& target) {
        return juce::String(target.centre.x, 1) + "," + juce::String(target.centre.y, 1);
    };

    {
        juce::Component root, wrapper, inner;
        root.setSize(1240, 831);
        wrapper.setBounds(0, 0, 1240, 831);
        inner.setBounds(0, 0, 1240, 831);
        juce::TextButton zoomOut;
        zoomOut.setComponentID("zoomOut");
        zoomOut.setBounds(1132, 31, 22, 22);
        inner.addAndMakeVisible(zoomOut);
        wrapper.addAndMakeVisible(inner);
        root.addAndMakeVisible(wrapper);

        ZoomTarget target;
        juce::String problem;
        const bool ok = findZoomOutTarget(root, juce::File {}, target, problem);
        const bool atCentre = ok && near(target.centre.x, 1143.0f) && near(target.centre.y, 42.0f);
        line(atCentre, "finds a nested zoomOut control and its centre",
             ok ? targetLine(target) : "not found: " + problem);
    }

    {
        juce::Component root, inner;
        root.setSize(1020, 720);
        inner.setSize(1240, 831);
        inner.setTransform(juce::AffineTransform::scale(0.8f).translated(10.0f, 20.0f));
        juce::TextButton zoomOut;
        zoomOut.setComponentID("zoomOut");
        zoomOut.setBounds(1132, 31, 22, 22);
        inner.addAndMakeVisible(zoomOut);
        root.addAndMakeVisible(inner);

        ZoomTarget target;
        juce::String problem;
        const bool ok = findZoomOutTarget(root, juce::File {}, target, problem);
        const bool atCentre = ok && near(target.centre.x, 924.4f) && near(target.centre.y, 53.6f);
        line(atCentre, "maps a scaled and translated zoomOut control to its visible centre",
             ok ? targetLine(target) : "not found: " + problem);
    }

    {
        juce::Component root;
        root.setSize(1240, 831);
        juce::TextButton hidden;
        hidden.setComponentID("zoomOut");
        hidden.setBounds(1132, 31, 22, 22);
        root.addAndMakeVisible(hidden);
        hidden.setVisible(false);

        ZoomTarget target;
        juce::String problem;
        const bool ok = findZoomOutTarget(root, juce::File {}, target, problem);
        line(!ok && problem.contains("no visible component has the component ID \"zoomOut\""),
             "refuses an editor whose only zoomOut control is hidden",
             ok ? "a hidden control was found" : problem);
    }

    {
        // A hosted AU/VST3 wrapper has no zoomOut control in the host's JUCE
        // tree; the editor reports the centre from its own native view.
        juce::Component hostRoot;
        hostRoot.setSize(1240, 831);
        auto report = juce::File::createTempFile(".txt");
        report.replaceWithText("1143.0 42.0 22 22\n");

        ZoomTarget target;
        juce::String problem;
        const bool ok = findZoomOutTarget(hostRoot, report, target, problem);
        report.deleteFile();
        const bool atCentre = ok && near(target.centre.x, 1143.0f) && near(target.centre.y, 42.0f)
            && near(target.area.getWidth(), 22.0f) && near(target.area.getHeight(), 22.0f);
        line(atCentre, "falls back to the native-view zoomOut report and uses its centre",
             ok ? targetLine(target) : "not found: " + problem);
    }

    {
        ZoomTarget target;
        juce::String problem;
        const bool ok = parseReportedZoomTarget("1143 42 oops 22", target, problem);
        line(!ok && problem.contains("four valid numbers"),
             "refuses a malformed editor zoomOut report",
             ok ? "accepted a bad report" : problem);
    }

    std::printf("zoom target  %d checks, %d failures\n", checks, failures);
    return failures == 0 ? 0 : 1;
}

int captureState(juce::Component& component, const ShotCheck& check, const juce::String& size) {
    juce::String how;
    if (!captureWithAppKit(component, check.out, how)) {
        std::fprintf(stderr, "capture failed at %s\n", size.toRawUTF8());
        return 1;
    }
    if (looksBlank(check.out)) {
        std::fprintf(stderr, "capture at %s is a flat colour: the plug-in's view did not draw\n",
                     size.toRawUTF8());
        std::printf("wrote %s  (%s, blank)\n", check.out.getFullPathName().toRawUTF8(),
                    how.toRawUTF8());
        return 1;
    }
    std::printf("wrote %s  (%s)\n", check.out.getFullPathName().toRawUTF8(), how.toRawUTF8());
    if (check.held == juce::File {}) return 0;
    const auto live = juce::ImageFileFormat::loadFrom(check.out);
    if (live.isNull()) {
        std::fprintf(stderr, "the capture at %s will not load back, so it cannot be held to %s\n",
                     size.toRawUTF8(), check.held.getFileName().toRawUTF8());
        return 1;
    }
    return reportHeld(live, check.shot, check.held, check.out, check.diff);
}

enum class CaptureWait { none, zoomOut, resizeHook };

class CaptureApp : public juce::JUCEApplication, private juce::Timer {
public:
    const juce::String getApplicationName() override { return "plugin_editor_capture"; }
    const juce::String getApplicationVersion() override { return "1.0"; }

    void initialise(const juce::String&) override {
        const auto args = juce::StringArray::fromTokens(getCommandLineParameters(), true);
        if (args.size() > 0 && args[0] == "--zoom-target-test") {
            if (args.size() != 1) {
                printUsage();
                finish(2);
                return;
            }
            finish(runZoomTargetTest());
            return;
        }
        if (args.size() < 2 || args.size() > 7) {
            printUsage();
            finish(2);
            return;
        }

        if (args[0] == "--timeout-test") {
            const bool isStage = args[1] == "zoom" || args[1] == "resize";
            const bool isCase = args.size() == 2
                || (args.size() == 3 && (args[2] == "waiting" || args[2] == "success"));
            if (!isStage || !isCase) {
                printUsage();
                finish(2);
                return;
            }
            timeoutTest = true;
            const bool success = args.size() == 3 && args[2] == "success";
            const bool waiting = args.size() == 3 && args[2] == "waiting";
            waitFor = args[1] == "zoom" ? CaptureWait::zoomOut : CaptureWait::resizeHook;
            editor = std::make_unique<juce::Component>();
            if (success)
                editor->setSize(waitFor == CaptureWait::zoomOut ? kZoomOutW : kResizedW,
                                waitFor == CaptureWait::zoomOut ? kZoomOutH : kResizedH);
            else
                editor->setSize(kGridW, kGridH);
            resizeRequest = juce::String(kResizedW) + "x" + juce::String(kResizedH);
            waitStartedAt = 0.0;
            probeNowMs = success || waiting ? kResizeTimeoutMs - 1 : kResizeTimeoutMs;
            timerCallback();
            if (! finished) {
                const int elapsed = (int) (probeNowMs - waitStartedAt);
                std::fprintf(stderr,
                             "the timeout test ended with the %s wait still waiting at %d of "
                             "%d ms, so neither its timeout nor its target fired\n",
                             waitFor == CaptureWait::zoomOut ? "zoom-out control" : "editor resize",
                             elapsed, kResizeTimeoutMs);
                finish(1);
            }
            return;
        }

        // Two files and nothing else: no bundle is loaded and no window is opened,
        // so this answers on a machine with no display, which is where a rule
        // measured on one machine has to be asked again. One file is a usage
        // error rather than a read of an argument that is not there.
        if (args[0] == "--hold") {
            if (args.size() < 3 || args.size() > 4) {
                printUsage();
                finish(2);
                return;
            }
            const juce::File liveFile { args[1] }, shotFile { args[2] };
            const juce::File diffFile { args.size() == 4 ? args[3] : juce::String {} };
            const auto shotImage = juce::ImageFileFormat::loadFrom(shotFile);
            if (shotImage.isNull()) {
                std::fprintf(stderr, "%s is not a PNG the capture can be held to, so "
                                     "nothing was compared\n",
                             shotFile.getFullPathName().toRawUTF8());
                finish(5);
                return;
            }
            const auto liveImage = juce::ImageFileFormat::loadFrom(liveFile);
            if (liveImage.isNull()) {
                std::fprintf(stderr, "%s is not a PNG to hold against it\n",
                             liveFile.getFullPathName().toRawUTF8());
                finish(1);
                return;
            }
            finish(reportHeld(liveImage, shotImage, shotFile, liveFile, diffFile));
            return;
        }

        if (args.size() == 5 || args.size() == 6) {
            printUsage();
            finish(2);
            return;
        }

        const juce::File bundle { args[0] };
        const bool checkResized = args.size() == 7;
        opened.out = juce::File { args[1] };
        if (args.size() >= 3) {
            opened.held = juce::File { args[2] };
            if (!opened.load("capture")) {
                finish(5);
                return;
            }
        }
        if (args.size() >= 4) opened.diff = juce::File { args[3] };
        if (checkResized) {
            resized.out = juce::File { args[4] };
            resized.held = juce::File { args[5] };
            resized.diff = juce::File { args[6] };
            if (!resized.load("resized capture")) {
                finish(5);
                return;
            }
        }
        if (juce::Desktop::getInstance().getDisplays().getPrimaryDisplay() == nullptr) {
            std::fprintf(stderr, "no display: a plug-in's editor cannot be opened here\n");
            finish(4);
            return;
        }

        // Pin the screen the loaded AU fits its editor to, and point the editor's
        // settings at a scratch file so a remembered width cannot move the
        // opening off the grid either. The screen is the editor's own
        // VOXATL_STANDIN_SCREEN hook, the same one editor_snapshot uses.
        const auto pinnedScreen = juce::String(kPinnedScreenW) + "x" + juce::String(kPinnedScreenH);
        ::setenv("VOXATL_STANDIN_SCREEN", pinnedScreen.toRawUTF8(), 1);
        scratchDir = juce::File::getSpecialLocation(juce::File::tempDirectory)
                         .getChildFile("voxatl-capture-settings-"
                                       + juce::String(juce::Random::getSystemRandom().nextInt()));
        scratchDir.createDirectory();
        ::setenv("VOXATL_EDITOR_SETTINGS",
                 scratchDir.getChildFile("VoxAtl.settings").getFullPathName().toRawUTF8(), 1);
        zoomTargetReport = scratchDir.getChildFile("zoom-target.txt");
        ::setenv("VOXATL_EDITOR_ZOOM_TARGET",
                 zoomTargetReport.getFullPathName().toRawUTF8(), 1);

        juce::AudioPluginFormatManager formats;
        formats.addDefaultFormats();

        const auto imagesBefore = imagesNamed(bundle.getFileName());
        juce::String error, formatName, loaded;
        for (int i = 0; i < formats.getNumFormats(); ++i) {
            auto* format = formats.getFormat(i);
            if (!format->fileMightContainThisPluginType(bundle.getFullPathName())) continue;
            juce::OwnedArray<juce::PluginDescription> types;
            format->findAllTypesForFile(types, bundle.getFullPathName());
            if (types.isEmpty()) continue;
            instance = formats.createPluginInstance(*types[0], 48000.0, 512, error);
            if (instance == nullptr) {
                std::fprintf(stderr, "%s: instantiate failed: %s\n", format->getName().toRawUTF8(),
                             error.toRawUTF8());
                finish(1);
                return;
            }
            // Another registered copy answers for the same id, so the load is
            // checked before anything is drawn rather than after a comparison
            // that would be about another build.
            juce::String problem;
            loaded = loadedBinaryOrProblem(bundle, imagesBefore, problem);
            if (loaded.isEmpty()) {
                std::fprintf(stderr, "%s: %s, so nothing here is a picture of this "
                                     "bundle; macOS resolves a plug-in by description, "
                                     "not by path, and that copy is the one it knows\n",
                             bundle.getFullPathName().toRawUTF8(), problem.toRawUTF8());
                finish(6);
                return;
            }
            formatName = format->getName();
            break;
        }
        if (instance == nullptr) {
            std::fprintf(stderr, "no host format claimed %s\n", bundle.getFileName().toRawUTF8());
            finish(1);
            return;
        }

        instance->setPlayConfigDetails(2, 2, 48000.0, 512);
        instance->prepareToPlay(48000.0, 512);
        editor.reset(instance->createEditorIfNeeded());
        if (editor == nullptr) {
            std::fprintf(stderr, "the bundle reports no editor\n");
            finish(1);
            return;
        }

        window = std::make_unique<juce::DocumentWindow>("VoxAtl host",
                                                        juce::Colour(0xff03101a),
                                                        juce::DocumentWindow::closeButton);
        window->setUsingNativeTitleBar(true);
        window->setContentNonOwned(editor.get(), true);
        window->centreWithSize(editor->getWidth(), editor->getHeight());
        window->setVisible(true);
        window->toFront(true);
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp activateIgnoringOtherApps:YES];

        std::printf("loaded %s, the bundle named\n", loaded.toRawUTF8());
        std::printf("%s: editor %dx%d, %d child components\n", formatName.toRawUTF8(),
                    editor->getWidth(), editor->getHeight(),
                    (int) editor->getNumChildComponents());
        if (editor->getWidth() != kGridW || editor->getHeight() != kGridH) {
            std::fprintf(stderr,
                         "the editor opened at %dx%d, not the pinned %dx%d grid the "
                         "checked-in shots use, so the capture would compare another "
                         "geometry\n",
                         editor->getWidth(), editor->getHeight(), kGridW, kGridH);
            finish(7);
            return;
        }
        std::printf("pinned opening %dx%d with the %dx%d stand-in screen\n",
                    editor->getWidth(), editor->getHeight(), kPinnedScreenW, kPinnedScreenH);

        // the plug-in finishes attaching its view and starting its timer asynchronously
        const juce::String openingSize = juce::String(kGridW) + "x" + juce::String(kGridH);
        const juce::String resizedSize = juce::String(kResizedW) + "x" + juce::String(kResizedH);
        juce::Timer::callAfterDelay(2200, [this, checkResized, openingSize, resizedSize] {
            if (editor == nullptr) {
                finish(1);
                return;
            }

            const int openedStatus = captureState(*editor, opened, openingSize);
            if (!checkResized) {
                finish(openedStatus);
                return;
            }

            // First drive the user-facing `-` zoom control through the host
            // window, then let the editor itself take the checked-in 620x415
            // size through VOXATL_EDITOR_RESIZE.
            ZoomTarget zoomTarget;
            juce::String problem;
            if (!findZoomOutTarget(*editor, zoomTargetReport, zoomTarget, problem)
                || !clickThroughHostWindow(*editor, zoomTarget.centre.x, zoomTarget.centre.y,
                                           problem)) {
                std::fprintf(stderr, "could not click the zoom-out control through the host "
                                     "window: %s\n", problem.toRawUTF8());
                finish(1);
                return;
            }
            std::printf("clicked zoom-out control at %0.1f,%0.1f (centre of its %0.1fx%0.1f area)\n",
                        zoomTarget.centre.x, zoomTarget.centre.y,
                        zoomTarget.area.getWidth(), zoomTarget.area.getHeight());
            resizeRequest = resizedSize;
            resizeOpenedStatus = openedStatus;
            waitStartedAt = juce::Time::getMillisecondCounterHiRes();
            waitFor = CaptureWait::zoomOut;
            startTimer(kResizePollMs);
        });
    }

    void shutdown() override {
        window.reset();
        editor.reset();
        instance.reset();
        ::unsetenv("VOXATL_EDITOR_ZOOM_TARGET");
        if (scratchDir != juce::File {}) scratchDir.deleteRecursively();
    }

private:
    void timerCallback() override {
        if (editor == nullptr) {
            finish(1);
            return;
        }
        const int w = editor->getWidth(), h = editor->getHeight();
        const auto now = timeoutTest ? probeNowMs : juce::Time::getMillisecondCounterHiRes();
        if (waitFor == CaptureWait::zoomOut) {
            const bool zoomReached = timeoutTest ? (w == kZoomOutW && h == kZoomOutH)
                                                 : hostWindowAt(*editor, kZoomOutW, kZoomOutH);
            if (zoomReached) {
                std::printf("zoom-out control resized editor %dx%d -> %dx%d\n",
                            kGridW, kGridH, w, h);
                if (timeoutTest) {
                    finish(0);
                    return;
                }
                ::setenv("VOXATL_EDITOR_RESIZE", resizeRequest.toRawUTF8(), 1);
                waitFor = CaptureWait::resizeHook;
                waitStartedAt = now;
                return;
            }
            if (now - waitStartedAt >= kResizeTimeoutMs) {
                std::fprintf(stderr,
                             "timed out after %d ms waiting for the zoom-out control through "
                             "the host window to resize the editor to %dx%d; it is still "
                             "%dx%d, so the capture would compare another geometry\n",
                             kResizeTimeoutMs, kZoomOutW, kZoomOutH, w, h);
                finish(7);
            }
            return;
        }
        if (waitFor == CaptureWait::resizeHook) {
            if (w == kResizedW && h == kResizedH) {
                std::printf("resized editor %dx%d\n", w, h);
                if (timeoutTest) {
                    finish(0);
                    return;
                }
                const int resizedStatus = captureState(*editor, resized, resizeRequest);
                finish(resizeOpenedStatus != 0 ? resizeOpenedStatus : resizedStatus);
                return;
            }
            if (now - waitStartedAt >= kResizeTimeoutMs) {
                std::fprintf(stderr,
                             "timed out after %d ms waiting for the editor to resize to the pinned "
                             "%dx%d scaled grid; it is still %dx%d after VOXATL_EDITOR_RESIZE=%s, "
                             "so the capture would compare another geometry\n",
                             kResizeTimeoutMs, kResizedW, kResizedH, w, h,
                             resizeRequest.toRawUTF8());
                finish(7);
            }
        }
    }

    static void printUsage() {
        std::fprintf(stderr,
                     "usage: plugin_editor_capture <bundle> <out.png> [<checked-in.png> [<diff.png>]]\n"
                     "       plugin_editor_capture <bundle> <out.png> <checked-in.png> <diff.png>\n"
                     "                             <resized.png> <resized-checked-in.png> <resized-diff.png>\n"
                     "       plugin_editor_capture --hold <live.png> <checked-in.png> [<diff.png>]\n"
                     "       plugin_editor_capture --timeout-test zoom|resize [waiting|success]\n"
                     "       plugin_editor_capture --zoom-target-test\n");
    }

    void finish(int code) {
        finished = true;
        stopTimer();
        setApplicationReturnValue(code);
        quit();
    }

    std::unique_ptr<juce::AudioPluginInstance> instance;
    std::unique_ptr<juce::Component> editor;
    std::unique_ptr<juce::DocumentWindow> window;
    ShotCheck opened, resized;
    juce::File scratchDir;
    juce::File zoomTargetReport;
    juce::String resizeRequest;
    double waitStartedAt = 0.0;
    int resizeOpenedStatus = 0;
    CaptureWait waitFor = CaptureWait::none;
    bool timeoutTest = false;
    double probeNowMs = 0.0;
    bool finished = false;
};

} // namespace

START_JUCE_APPLICATION(CaptureApp)
