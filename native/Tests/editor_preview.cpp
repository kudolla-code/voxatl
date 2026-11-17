/* Opens the plug-in editor in a real window so it can be looked at without a
   DAW. Development aid only: it is not part of the shipped app or plug-ins. */
#include <juce_gui_extra/juce_gui_extra.h>

#include "../Source/PluginProcessor.h"
#include "../Source/PluginEditor.h"

class PreviewApp : public juce::JUCEApplication {
public:
    const juce::String getApplicationName() override { return "VoxAtl Editor Preview"; }
    const juce::String getApplicationVersion() override { return "1.0"; }

    void initialise(const juce::String&) override {
        proc = std::make_unique<VoxAtlAudioProcessor>();
        proc->prepareToPlay(48000.0, 512);

        if (auto* editor = proc->createEditor()) {
            const auto size = editor->getBounds();
            window = std::make_unique<juce::DocumentWindow>(
                "VoxAtl \xe2\x80\x94 editor", juce::Colour(0xff03101a),
                juce::DocumentWindow::allButtons);
            window->setUsingNativeTitleBar(true);
            window->setContentOwned(editor, true);
            window->centreWithSize(size.getWidth(), size.getHeight());
            window->setResizable(false, false);
            window->setVisible(true);
        } else {
            juce::Logger::outputDebugString("no editor");
        }
    }

    void shutdown() override {
        window.reset();
        proc.reset();
    }

    void systemRequestedQuit() override { quit(); }

private:
    std::unique_ptr<VoxAtlAudioProcessor> proc;
    std::unique_ptr<juce::DocumentWindow> window;
};

START_JUCE_APPLICATION(PreviewApp)
