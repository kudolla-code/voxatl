/*
  ==============================================================================

    The tests start JUCE's GUI layer only where there is a session to put it in.

    A build machine runs packaging over ssh with no window server, and none of
    these tests puts a window on a screen: they paint into images the test owns,
    open plug-in editors offscreen and drive timers by hand. Starting the GUI
    layer there is a dependency on something the machine does not have, so the
    tests ask CoreGraphics whether a session exists and, when it does not, run
    without it.

    Which way a run went is printed once, as a `gui:` line, so a packaging log
    from a build machine says so rather than leaving a person to guess why a
    window was never fitted to a screen. VOXATL_NO_GUI_INIT=1 forces the same
    start on a desk with a display, which is how the path gets checked on one.

  ==============================================================================
*/

#pragma once

#include <juce_gui_basics/juce_gui_basics.h>

#include <cstdio>
#include <cstdlib>
#include <memory>

#if JUCE_MAC
 #include <CoreGraphics/CoreGraphics.h>
#endif

/* Whether this process can reach a window server at all. CoreGraphics answers
   the question the way the OS asks it: a process launched outside a GUI session
   gets no dictionary back. */
inline bool windowServerReachable() {
   #if JUCE_MAC
    if (CFDictionaryRef session = CGSessionCopyCurrentDictionary()) {
        CFRelease(session);
        return true;
    }
    return false;
   #else
    return juce::Desktop::getInstance().getDisplays().getPrimaryDisplay() != nullptr;
   #endif
}

class TestGuiLayer {
public:
    TestGuiLayer() {
        wanted = windowServerReachable() && std::getenv("VOXATL_NO_GUI_INIT") == nullptr;
        if (wanted) layer = std::make_unique<juce::ScopedJuceInitialiser_GUI>();
        std::printf("gui:   %s\n", wanted ? "a window server is reachable, JUCE's GUI layer is up"
                                          : "no window server, starting without JUCE's GUI layer");
        std::fflush(stdout);
    }

    bool started() const { return layer != nullptr; }

private:
    std::unique_ptr<juce::ScopedJuceInitialiser_GUI> layer;
    bool wanted = false;
};
