/* Opens a built plug-in's own editor in a real window and captures what it
   paints, so a shipped bundle can be looked at without a DAW — and, given a
   checked-in shot, holds the two together.

   Why this exists: `Component::createComponentSnapshot` on a hosted plug-in's
   editor returns blank, because the plug-in draws into a native view that JUCE
   does not own — a snapshot of the JUCE component sees only the host's
   background. Caching the window's content view with AppKit does see those
   pixels. The window belongs to this process, so no screen-recording permission
   is involved (and nothing deprecated is used).

   Usage: plugin_editor_capture <bundle> <out.png> [<checked-in.png>]
          plugin_editor_capture --hold <live.png> <checked-in.png>

   `--hold` runs the comparison alone, on two files, with no bundle and no window:
   the rule below is what the packaging job's verdict rests on, and this is how a
   machine with no display can ask it (tools/editor_hold_test.sh does).

   With a checked-in shot the capture is compared against it, because the image
   the documentation shows is an offscreen render of the sources while the file
   users open draws through a native view: nothing else in the tree compares the
   two. The editor opens at whatever size the screen allows — the same rack,
   uniformly scaled (1143x766 against a 1240x831 shot here) — so the capture is
   brought to the shot's size and compared there. Resampling moves every antialiased
   edge, so the rule is on a grid of cell means rather than on the offscreen
   comparison's two steps per channel; `kCellVisible` is that number.

   The bundle is only a name for what to open. macOS reaches an Audio Unit by
   description, not by path, so the registrar answers with whichever installed
   copy declares that id: a system-wide copy, or one an earlier install left, is
   what loads. This process can see what it really opened, because dyld names the
   image it mapped, and a picture of some other build proves nothing. So the
   image this instantiation added has to be the named bundle's own binary, and a
   load that resolved elsewhere is refused — the same rule `host_test` makes on
   the code it measures.

   Exit: 0 matched, 1 could not capture, 2 usage, 3 did not match, 4 no display,
   5 the checked-in shot cannot be read, 6 the description resolved to another
   copy. A missing or unreadable shot is its own status: it means nothing was
   compared, so the step can blame the file rather than the editor. Exit 6 is the
   same kind of refusal: the editor was not looked at, because the file that drew
   it is not the one named. */
#include <juce_audio_utils/juce_audio_utils.h>
#include <juce_gui_extra/juce_gui_extra.h>

#import <AppKit/AppKit.h>

#include <mach-o/dyld.h>

#include <vector>

namespace {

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
    if (![png writeToFile:@(out.getFullPathName().toRawUTF8()) atomically:YES]) return false;

    how = "cacheDisplay " + juce::String((int) [rep pixelsWide]) + "x"
          + juce::String((int) [rep pixelsHigh]);
    return true;
}

/* The files a bundle keeps its code in, in the same order the tooling looks:
   Contents/MacOS when it holds anything, then Contents, then the bundle itself.
   Kept in step with Tools/editor_stamp.py's `binaries` and host_test's copy,
   because all three answer the same question about the same bundle. */
std::vector<juce::File> bundleBinaries(const juce::File& bundle) {
    std::vector<juce::File> found;
    for (const char* inner : { "Contents/MacOS", "Contents" }) {
        const auto dir = bundle.getChildFile(inner);
        if (! dir.isDirectory()) continue;
        for (const auto& entry : juce::RangedDirectoryIterator(dir, false, "*",
                                                              juce::File::findFiles))
            found.push_back(entry.getFile());
        if (! found.empty()) return found;
    }
    return found;
}

/* Every image of this bundle's name dyld has mapped, in load order. Snapshot it
   around createPluginInstance: the difference is the image this instantiation
   opened, so a copy that was already mapped cannot answer for it. */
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

/* The code that was opened instead of the bundle named, or empty when the bundle
   is what loaded. With nothing new mapped the instance reused code that was
   already there, and the only proof left is that the named bundle's own binary is
   among the images — a twin elsewhere is a different path and does not answer. */
juce::String whatWasLoadedInsteadOf(const juce::File& bundle, const juce::StringArray& before,
                                    const juce::StringArray& after) {
    const auto binaries = bundleBinaries(bundle);
    auto belongsToBundle = [&binaries](const juce::String& path) {
        const juce::File image(path);
        for (const auto& binary : binaries)
            if (image == binary) return true;
        return false;
    };

    juce::StringArray added;
    for (const auto& path : after)
        if (! before.contains(path)) added.add(path);

    if (! added.isEmpty()) {
        juce::StringArray foreign;
        for (const auto& path : added)
            if (! belongsToBundle(path)) foreign.add(path);
        if (foreign.isEmpty()) return {};
        return foreign.joinIntoString(", ");
    }

    if (after.isEmpty()) return "no VoxAtl code is loaded in this process";
    for (const auto& path : after)
        if (belongsToBundle(path)) return {};
    return after.joinIntoString(", ");
}

/* The binary this load mapped, for the line the step reads: a pass has to name
   the file that drew the picture, not just the path it was asked for. */
juce::String loadedBinaryOf(const juce::File& bundle) {
    const auto binaries = bundleBinaries(bundle);
    for (const auto& path : imagesNamed(bundle.getFileName()))
        for (const auto& binary : binaries)
            if (juce::File(path) == binary) return path;
    return {};
}

/* The step a reader can see, and the number of cells allowed past it. A cell of
   the sixteenth-by-sixteenth grid is judged on one number — its mean — because the
   antialiasing a resample moves is an edge effect, and averaging it into a cell
   leaves the arrangement of panels and their colours, which is what a shot is of.
   Measured on this tree's bundle: the right shot leaves every cell within 6, a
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
    const auto scaled = (live.getWidth() == shot.getWidth() && live.getHeight() == shot.getHeight())
                            ? live
                            : live.rescaled(shot.getWidth(), shot.getHeight(),
                                            juce::Graphics::highResamplingQuality);
    const juce::Image::BitmapData a(scaled, juce::Image::BitmapData::readOnly);
    const juce::Image::BitmapData b(shot, juce::Image::BitmapData::readOnly);
    h.total = (long long) a.width * a.height;
    long long moved = 0;
    for (int y = 0; y < a.height; ++y)
        for (int x = 0; x < a.width; ++x) {
            const auto pa = a.getPixelColour(x, y), pb = b.getPixelColour(x, y);
            const int step = std::max({ std::abs(int(pa.getRed())   - int(pb.getRed())),
                                        std::abs(int(pa.getGreen()) - int(pb.getGreen())),
                                        std::abs(int(pa.getBlue())  - int(pb.getBlue())) });
            if (step > kCellVisible) ++h.differing;
            h.worst = std::max(h.worst, step);
            moved += step;
        }
    h.meanStep = h.total == 0 ? 0.0 : double(moved) / double(h.total);

    const int gw = std::max(1, shot.getWidth() / 16), gh = std::max(1, shot.getHeight() / 16);
    const juce::Image gridLive = scaled.rescaled(gw, gh, juce::Graphics::highResamplingQuality);
    const juce::Image gridShot = shot.rescaled(gw, gh, juce::Graphics::highResamplingQuality);
    const juce::Image::BitmapData ga(gridLive, juce::Image::BitmapData::readOnly);
    const juce::Image::BitmapData gb(gridShot, juce::Image::BitmapData::readOnly);
    for (int y = 0; y < gh; ++y)
        for (int x = 0; x < gw; ++x) {
            const auto pa = ga.getPixelColour(x, y), pb = gb.getPixelColour(x, y);
            const int step = std::max({ std::abs(int(pa.getRed())   - int(pb.getRed())),
                                        std::abs(int(pa.getGreen()) - int(pb.getGreen())),
                                        std::abs(int(pa.getBlue())  - int(pb.getBlue())) });
            ++h.cells;
            if (step > kCellVisible) ++h.cellsOff;
            h.cellWorst = std::max(h.cellWorst, step);
        }
    return h;
}

/* The verdict, said the same way whether the picture came from a window or from a
   file: one sentence a reader can act on, plus the status the step reads. */
int reportHeld(const juce::Image& live, const juce::Image& shot, const juce::File& shotFile,
               const juce::File& capture) {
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
    return 3;
}

class CaptureApp : public juce::JUCEApplication {
public:
    const juce::String getApplicationName() override { return "plugin_editor_capture"; }
    const juce::String getApplicationVersion() override { return "1.0"; }

    void initialise(const juce::String&) override {
        const auto args = juce::StringArray::fromTokens(getCommandLineParameters(), true);
        if (args.size() < 2 || args.size() > 3) {
            printUsage();
            finish(2);
            return;
        }

        // Two files and nothing else: no bundle is loaded and no window is opened,
        // so this answers on a machine with no display, which is where a rule
        // measured on one machine has to be asked again. One file is a usage
        // error rather than a read of an argument that is not there.
        if (args[0] == "--hold") {
            if (args.size() != 3) {
                printUsage();
                finish(2);
                return;
            }
            const juce::File liveFile { args[1] }, shotFile { args[2] };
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
            finish(reportHeld(liveImage, shotImage, shotFile, liveFile));
            return;
        }

        const juce::File bundle { args[0] };
        out = juce::File { args[1] };
        if (args.size() == 3) {
            held = juce::File { args[2] };
            shot = juce::ImageFileFormat::loadFrom(held);
            if (shot.isNull()) {
                std::fprintf(stderr, "%s is not a PNG the capture can be held to, so "
                                     "nothing was compared\n",
                             held.getFullPathName().toRawUTF8());
                finish(5);
                return;
            }
        }
        if (juce::Desktop::getInstance().getDisplays().getPrimaryDisplay() == nullptr) {
            std::fprintf(stderr, "no display: a plug-in's editor cannot be opened here\n");
            finish(4);
            return;
        }

        juce::AudioPluginFormatManager formats;
        formats.addDefaultFormats();

        juce::String error;
        for (int i = 0; i < formats.getNumFormats(); ++i) {
            auto* format = formats.getFormat(i);
            if (!format->fileMightContainThisPluginType(bundle.getFullPathName())) continue;
            juce::OwnedArray<juce::PluginDescription> types;
            format->findAllTypesForFile(types, bundle.getFullPathName());
            if (types.isEmpty()) continue;
            const auto imagesBefore = imagesNamed(bundle.getFileName());
            instance = formats.createPluginInstance(*types[0], 48000.0, 512, error);
            const auto imagesAfter = imagesNamed(bundle.getFileName());
            if (instance == nullptr) {
                std::fprintf(stderr, "%s: instantiate failed: %s\n", format->getName().toRawUTF8(),
                             error.toRawUTF8());
                finish(1);
                return;
            }
            // The description resolved to some file, and the picture below is of
            // that editor: another registered copy answers for the same id, so the
            // load is checked before anything is drawn rather than after a
            // comparison that would be about another build.
            if (const auto instead = whatWasLoadedInsteadOf(bundle, imagesBefore, imagesAfter);
                instead.isNotEmpty()) {
                std::fprintf(stderr,
                             "%s: the registrar opened %s instead, so nothing here is a "
                             "picture of this bundle; macOS picks an Audio Unit by "
                             "description, and that file is the copy it knows\n",
                             bundle.getFullPathName().toRawUTF8(), instead.toRawUTF8());
                finish(6);
                return;
            }
            loaded = loadedBinaryOf(bundle);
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

        std::printf("loaded %s, the bundle named\n",
                    (loaded.isNotEmpty() ? loaded : bundle.getFullPathName()).toRawUTF8());
        std::printf("%s: editor %dx%d, %d child components\n", formatName.toRawUTF8(),
                    editor->getWidth(), editor->getHeight(),
                    (int) editor->getNumChildComponents());


        // the plug-in finishes attaching its view and starting its timer asynchronously
        juce::Timer::callAfterDelay(2200, [this] {
            if (editor == nullptr) {
                finish(1);
                return;
            }

            juce::String how;
            if (!captureWithAppKit(*editor, out, how)) {
                std::fprintf(stderr, "capture failed\n");
                finish(1);
                return;
            }
            if (looksBlank(out)) {
                std::fprintf(stderr, "capture is a flat colour: the plug-in's view did not draw\n");
                std::printf("wrote %s  (%s, blank)\n", out.getFullPathName().toRawUTF8(),
                            how.toRawUTF8());
                finish(1);
                return;
            }
            std::printf("wrote %s  (%s)\n", out.getFullPathName().toRawUTF8(), how.toRawUTF8());

            if (held == juce::File {}) {
                finish(0);
                return;
            }
            const auto live = juce::ImageFileFormat::loadFrom(out);
            if (live.isNull()) {
                std::fprintf(stderr, "the capture will not load back, so it cannot be held to %s\n",
                             held.getFileName().toRawUTF8());
                finish(1);
                return;
            }
            finish(reportHeld(live, shot, held, out));
        });
    }

    void shutdown() override {
        window.reset();
        editor.reset();
        instance.reset();
    }

private:
    static void printUsage() {
        std::fprintf(stderr,
                     "usage: plugin_editor_capture <bundle> <out.png> [<checked-in.png>]\n"
                     "       plugin_editor_capture --hold <live.png> <checked-in.png>\n");
    }

    void finish(int code) {
        setApplicationReturnValue(code);
        quit();
    }

    std::unique_ptr<juce::AudioPluginInstance> instance;
    std::unique_ptr<juce::AudioProcessorEditor> editor;
    std::unique_ptr<juce::DocumentWindow> window;
    juce::File out;
    juce::File held;
    juce::Image shot;
    juce::String formatName;
    juce::String loaded;
};

} // namespace

START_JUCE_APPLICATION(CaptureApp)
