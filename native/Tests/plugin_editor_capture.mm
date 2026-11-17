/* Opens a built plug-in's own editor in a real window and captures what it
   paints, so a shipped bundle can be looked at without a DAW.

   Why this exists: `Component::createComponentSnapshot` on a hosted plug-in's
   editor returns blank, because the plug-in draws into a native view that JUCE
   does not own — a snapshot of the JUCE component sees only the host's
   background. Caching the window's content view with AppKit does see those
   pixels. The window belongs to this process, so no screen-recording permission
   is involved (and nothing deprecated is used).

   Usage: plugin_editor_capture <bundle> <out.png> */
#include <juce_audio_utils/juce_audio_utils.h>
#include <juce_gui_extra/juce_gui_extra.h>

#import <AppKit/AppKit.h>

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

class CaptureApp : public juce::JUCEApplication {
public:
    const juce::String getApplicationName() override { return "plugin_editor_capture"; }
    const juce::String getApplicationVersion() override { return "1.0"; }

    void initialise(const juce::String&) override {
        const auto args = juce::StringArray::fromTokens(getCommandLineParameters(), true);
        if (args.size() < 2) {
            std::fprintf(stderr, "usage: plugin_editor_capture <bundle> <out.png>\n");
            finish(2);
            return;
        }

        const juce::File bundle { args[0] };
        out = juce::File { args[1] };

        juce::AudioPluginFormatManager formats;
        formats.addDefaultFormats();

        juce::String error;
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
            finish(0);
        });
    }

    void shutdown() override {
        window.reset();
        editor.reset();
        instance.reset();
    }

private:
    void finish(int code) {
        setApplicationReturnValue(code);
        quit();
    }

    std::unique_ptr<juce::AudioPluginInstance> instance;
    std::unique_ptr<juce::AudioProcessorEditor> editor;
    std::unique_ptr<juce::DocumentWindow> window;
    juce::File out;
    juce::String formatName;
};

} // namespace

START_JUCE_APPLICATION(CaptureApp)
