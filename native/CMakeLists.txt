cmake_minimum_required(VERSION 3.22)

# Both have to be decided before project(): CMake creates its own cache entries
# for them there, and a `set(... CACHE ...)` afterwards does not replace what is
# already cached. That is how the plug-ins spent a while claiming macOS 14.0 as
# their minimum while this file said 12.0 — the cache held "", clang filled in
# the SDK's default, and `otool -l` showed a floor two releases above the one the
# README promises.
if (NOT CMAKE_OSX_DEPLOYMENT_TARGET)
    set(CMAKE_OSX_DEPLOYMENT_TARGET "12.0" CACHE STRING "Minimum macOS version")
endif()
# A plug-in is loaded by whatever host is open, so the shipped bundles carry both
# slices: Intel Macs run x86_64, Apple Silicon runs arm64 natively instead of
# being pushed through Rosetta. Override for one architecture with
# -DCMAKE_OSX_ARCHITECTURES=x86_64.
if (NOT CMAKE_OSX_ARCHITECTURES)
    set(CMAKE_OSX_ARCHITECTURES "x86_64;arm64" CACHE STRING "Architectures to build")
endif()

project(VoxAtl VERSION 1.0.0 LANGUAGES C CXX)

# The version the editor reports from its LOG chip: one place, so the report and
# the bundle's Info.plist cannot disagree.
add_compile_definitions(VOXATL_VERSION="${PROJECT_VERSION}")

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Reproducible builds. Two build directories of the same sources differ only in the
# paths clang records — in __FILE__, in debug info, and in the working directory it
# names — so both roots are mapped to fixed names (-ffile-prefix-map is clang's
# debug-plus-macro map). Apple's ar also stamps every archive member with the
# current time unless ZERO_AR_DATE is set; make and ninja run that command in their
# own environment, so the variable rides on the archive rule rather than being set
# here.
add_compile_options(
    "-ffile-prefix-map=${CMAKE_SOURCE_DIR}=/voxatl"
    "-ffile-prefix-map=${CMAKE_BINARY_DIR}=/voxatl-build")
# ar dates the members it writes and ranlib dates the symbol table it adds; both
# honour ZERO_AR_DATE, so both rules carry it. The rest of each rule is CMake's own
# default, kept so extra ar flags still reach the command.
foreach (lang IN ITEMS C CXX)
    set(CMAKE_${lang}_ARCHIVE_CREATE
        "<CMAKE_COMMAND> -E env ZERO_AR_DATE=1 <CMAKE_AR> qc <TARGET> <LINK_FLAGS> <OBJECTS>")
    set(CMAKE_${lang}_ARCHIVE_FINISH
        "<CMAKE_COMMAND> -E env ZERO_AR_DATE=1 <CMAKE_RANLIB> <TARGET>")
endforeach ()

# JUCE is fetched next to this file by bootstrap.sh (README: third_party/JUCE,
# tag 8.0.4); say how to get it rather than leaving add_subdirectory's error.
if (NOT EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/third_party/JUCE/CMakeLists.txt")
    message(FATAL_ERROR "JUCE 8.0.4 is missing: run `bash bootstrap.sh` from native/ first")
endif()
add_subdirectory(third_party/JUCE)

# The editor sources' hash, compiled into every target that builds the editor.
# The plug-in links juce_recommended_lto_flags, so its objects are LLVM bitcode:
# searching them for editor literals proves nothing, because there are none to
# find. A 64-character hash is kept verbatim by the optimiser instead, so
# `Tools/editor_stamp.py check <bundle>` can prove a shipped bundle was built from
# these sources. tools/build-dmg.sh runs that check on every DMG it makes.
set(VOXATL_EDITOR_STAMP "${CMAKE_CURRENT_BINARY_DIR}/generated/EditorStamp.h")
add_custom_command(
    OUTPUT "${VOXATL_EDITOR_STAMP}"
    COMMAND python3 "${CMAKE_CURRENT_SOURCE_DIR}/Tools/editor_stamp.py"
            write "${VOXATL_EDITOR_STAMP}"
    DEPENDS
        Source/PluginEditor.cpp
        Source/PluginEditor.h
        Tools/editor_stamp.py
    COMMENT "Stamping the editor sources"
    VERBATIM)


# The shared sources' hash, compiled in beside the editor stamp and checked against
# every bundle a build leaves. The editor stamp covers PluginEditor.cpp/.h only;
# everything else both formats compile — the chain, the processor, the DSP headers
# — had nothing saying which sources a bundle came from, and that is the hole an
# incremental build fell through: the icon dressing re-signed the VST3 bundle
# before CMake compared it with the objects, the stale binary looked newer than
# the sources it had never been built from, and that format's link was skipped
# while the AU relinked. `Tools/code_stamp.py check` is what reads the answer back
# out of a bundle, and the target below depends on this stamp so a change to any
# shared source is a link input, not only an object mtime.
set(VOXATL_CODE_STAMP "${CMAKE_CURRENT_BINARY_DIR}/generated/CodeStamp.h")
# The list is a glob so a file added under Source/ is stamped without a second
# place to keep in step; the tool derives the same list itself, which is what makes
# a build's answer and packaging's answer the same answer.
file(GLOB_RECURSE VOXATL_CODE_SOURCES CONFIGURE_DEPENDS
    "${CMAKE_CURRENT_SOURCE_DIR}/Source/*.cpp"
    "${CMAKE_CURRENT_SOURCE_DIR}/Source/*.h")
add_custom_command(
    OUTPUT "${VOXATL_CODE_STAMP}"
    COMMAND python3 "${CMAKE_CURRENT_SOURCE_DIR}/Tools/code_stamp.py"
            write "${VOXATL_CODE_STAMP}"
    DEPENDS
        ${VOXATL_CODE_SOURCES}
        Tools/code_stamp.py
    COMMENT "Stamping the shared sources"
    VERBATIM)


# The editor's one display face, compiled into the plug-in so the wordmark needs
# no font file alongside it and no font installed on the machine. The web panel
# keeps its own copies (OFL / Apache 2.0) in assets/fonts for the browser, which
# is why the files stay in the repo after the plug-in stops embedding them.
# Where `tools/build-dmg.sh` leaves the bundles it checked: the literal guard reads
# them when they are there, so the folded record is enforced on every build and not
# only at packaging time.
get_filename_component(VOXATL_PACKAGED "${CMAKE_CURRENT_SOURCE_DIR}/../dist/plugins" ABSOLUTE)

juce_add_binary_data(VoxAtlFonts
    SOURCES ../assets/fonts/PermanentMarker-Regular.ttf)

# AAX is Pro Tools' format. Its SDK is proprietary, but the JUCE checkout
# bootstrap.sh pins carries a copy of it (AAX/SDK, under Avid's licence) and JUCE's
# CMake uses that copy on its own, so the format needs nothing downloaded. It stays
# off by default because Pro Tools loads only a PACE-signed plug-in, which takes
# tools and a certificate from Avid's developer programme.
option(VOXATL_BUILD_AAX "Build VoxAtl.aaxplugin too, for Pro Tools" OFF)
# A cache entry rather than a plain variable, so `cmake -L` and the GUI list the
# escape hatch beside the option that uses it; empty is the bundled copy.
set(AAX_SDK_PATH "" CACHE PATH "AAX SDK folder instead of the bundled copy")
set(VOXATL_FORMATS AU VST3)
if (VOXATL_BUILD_AAX)
    if (AAX_SDK_PATH)
        # Another copy than the bundled one; juceaide stops on a folder that is not.
        juce_set_aax_sdk_path("${AAX_SDK_PATH}")
    endif()
    list(APPEND VOXATL_FORMATS AAX)
elseif (AAX_SDK_PATH)
    # Silently ignored without the option, which reads as "the AAX bundle was
    # built against this SDK" to whoever passed it. Said at configure time, where
    # the flags that caused it are still in front of them.
    message(WARNING
        "AAX_SDK_PATH is set (\"${AAX_SDK_PATH}\") but VOXATL_BUILD_AAX is OFF, so "
        "no AAX bundle is built and this path is never read: add "
        "-DVOXATL_BUILD_AAX=ON to build one.")
endif()

# The two AAX fields are written out rather than left to JUCE, which would use
# the bundle id for one and no category for the other: Pro Tools keys a plug-in's
# saved state to the identifier, so it has to be this project's own choice and it
# must not move once a session has saved the plug-in, and the category is the menu
# the plug-in appears under. VoxAtl is a whole vocal chain, so it belongs under
# Effect rather than under the EQ or Dynamics it contains.
juce_add_plugin(VoxAtl
    COMPANY_NAME "VoxAtl"
    BUNDLE_ID "local.voxatl.plugin"
    PLUGIN_MANUFACTURER_CODE VxAt
    PLUGIN_CODE Vx01
    PRODUCT_NAME "VoxAtl"
    FORMATS ${VOXATL_FORMATS}
    AU_MAIN_TYPE kAudioUnitType_Effect
    AAX_IDENTIFIER local.voxatl.aax
    AAX_CATEGORY Effect
    VST3_CATEGORIES Fx Vocal
    IS_SYNTH FALSE
    NEEDS_MIDI_INPUT FALSE
    NEEDS_MIDI_OUTPUT FALSE
    IS_MIDI_EFFECT FALSE
    EDITOR_WANTS_KEYBOARD_FOCUS TRUE
    COPY_PLUGIN_AFTER_BUILD FALSE
    HARDENED_RUNTIME_ENABLED FALSE)

target_sources(VoxAtl PRIVATE
    "${VOXATL_EDITOR_STAMP}"
    "${VOXATL_CODE_STAMP}"
    Source/PluginProcessor.cpp
    Source/PluginProcessor.h
    Source/PluginEditor.cpp
    Source/PluginEditor.h
    Source/dsp/VoiceChain.cpp
    Source/dsp/VoiceChain.h
    Source/dsp/Biquad.h
    Source/dsp/ChainParams.h
    Source/dsp/SameValue.h
    Source/dsp/DeEsser.h
    Source/dsp/Envelope.h
    Source/dsp/FFT.h
    Source/dsp/FormantStage.h
    Source/dsp/Halfband.h
    Source/dsp/LR4.h
    Source/dsp/Multiband.h
    Source/dsp/PitchDetector.h
    Source/dsp/PitchShifter.h
    Source/dsp/Tuner.h)

target_include_directories(VoxAtl PRIVATE Source "${CMAKE_CURRENT_BINARY_DIR}/generated")

target_compile_definitions(VoxAtl PUBLIC
    JUCE_WEB_BROWSER=0
    JUCE_USE_CURL=0
    JUCE_VST3_CAN_REPLACE_VST2=0
    JUCE_DISPLAY_SPLASH_SCREEN=0
    JUCE_REPORT_APP_USAGE=0)

target_link_libraries(VoxAtl PRIVATE
    VoxAtlFonts
    juce::juce_audio_utils
    juce::juce_gui_extra
    PUBLIC
    juce::juce_recommended_config_flags
    juce::juce_recommended_warning_flags)

# LTO is what turns a short string that is only copied into a juce::String into
# machine-code immediates. `-DVOXATL_NO_LTO=ON` builds the same Release plug-in
# without it, which is how those strings can be seen as data; anything shipped
# keeps the optimiser.
option(VOXATL_NO_LTO "Build the plug-in without link-time optimisation (diagnostics)" OFF)
if (NOT VOXATL_NO_LTO)
    target_link_libraries(VoxAtl PUBLIC juce::juce_recommended_lto_flags)
endif()

if (APPLE)
    # juceaide leaves CFBundleIconFile empty and copies no .icns, so the bundles
    # opened in Finder as a blank page; the drawing the app carries is copied in and
    # named, and then the bundle is ad-hoc signed, because macOS 14 will not list an
    # unsigned Audio Unit with its registrar and a host would not see it. Both steps
    # hang off the format's own target, so a build of one format alone still leaves
    # a bundle a host can load.
    set(VOXATL_ICON "${CMAKE_CURRENT_SOURCE_DIR}/../dist/icon/VoxAtl.icns")
    if (NOT EXISTS "${VOXATL_ICON}")
        message(FATAL_ERROR "${VOXATL_ICON} is missing: run `bash bootstrap.sh` from native/ first")
    endif()
    # The icon tool's fixtures run before any bundle is dressed — that is what
    # failed before: a configure leaves an empty CFBundleIconFile and the bundle
    # opens as a blank page. A change that stops naming the icon now fails the
    # build that would have dressed it, not the packaging run's icon gate later.
    add_custom_target(bundle_icon_guard
        COMMAND python3 "${CMAKE_CURRENT_SOURCE_DIR}/Tools/test_bundle_icon.py"
        # The dressing script that signs what it dresses is held to the rule the
        # relink depends on: a before-build run leaves a bundle that needs nothing
        # alone, signature and timestamps with it.
        COMMAND python3 "${CMAKE_CURRENT_SOURCE_DIR}/Tools/test_dress_bundle.py"
        DEPENDS
            Tools/bundle_icon.py
            Tools/test_bundle_icon.py
            Tools/dress_bundle.py
            Tools/test_dress_bundle.py
        COMMENT "Checking the bundle dressing against the states a build leaves"
        VERBATIM)
    # One dressing step, at the two moments a bundle can need it: after a link,
    # when it exists for the first time with juceaide's empty CFBundleIconFile, and
    # before a build, when a configure has rewritten that plist without relinking.
    # The same command serves both, so the paths cannot drift; the directory test
    # makes the before-build run a no-op on a tree with no bundle, and the
    # after-link run always finds one.
    foreach (format IN LISTS VOXATL_FORMATS)
        # JUCE knows where it put the bundle — every format here is a CFBundle —
        # so asking the target beats spelling the path and extension out again.
        # The two moments are the same command with the part that decides whether
        # to sign spelled out: a before-build run leaves a bundle that already
        # names its icon untouched (codesign would rewrite the binary, and a
        # bundle newer than its objects is a link CMake skips), an after-link run
        # always signs, because the link replaced the binary that was signed.
        set(dress
            COMMAND python3 "${CMAKE_CURRENT_SOURCE_DIR}/Tools/dress_bundle.py"
                "$<TARGET_BUNDLE_DIR:VoxAtl_${format}>" --icns "${VOXATL_ICON}")
        add_custom_command(TARGET VoxAtl_${format} POST_BUILD ${dress} --after-link
            COMMENT "Giving the ${format} bundle its icon and an ad-hoc signature"
            VERBATIM)
        # A shared-source change is a link input as well as an object change: the
        # stamp is rewritten when any file under Source/ moves, so this format
        # relinks even when a re-signed bundle looks newer than its objects.
        set_target_properties(VoxAtl_${format} PROPERTIES
            LINK_DEPENDS "${VOXATL_CODE_STAMP}")
        # And the binary that link produced has to carry the hash it was linked
        # from; a stamp that never reached the bundle fails where it was made.
        add_custom_command(TARGET VoxAtl_${format} POST_BUILD
            COMMAND python3 "${CMAKE_CURRENT_SOURCE_DIR}/Tools/code_stamp.py"
                    check "$<TARGET_BUNDLE_DIR:VoxAtl_${format}>"
            COMMENT "Checking the ${format} bundle carries the sources it was linked from"
            VERBATIM)
        add_custom_target(VoxAtl_dress_${format} ${dress} --before-build
            COMMENT "Re-dressing the ${format} bundle after a configure"
            VERBATIM)
        add_dependencies(VoxAtl_dress_${format} bundle_icon_guard)
        add_dependencies(VoxAtl_${format} VoxAtl_dress_${format})
    endforeach()
    # The AAX bundle is the one format nothing else can open: Pro Tools loads no
    # copy without PACE's signature, so no run here can try it. tools/
    # aax_validate.py reads what Pro Tools reads instead — the .aaxplugin name, both
    # slices, the minimum macOS their headers need, the version the plist reports,
    # the icon, the identifier in the binary, the category in the defines, the ACF
    # exports and the signature — and it rides the format's own link, so
    # every command that writes the bundle judges it: --target VoxAtl_AAX,
    # VoxAtl_All (which depends on this target) and a plain build alike. It runs
    # after the dressing above, because a configure rewrites the plist with no
    # CFBundleIconFile and the icon check would fail on a bundle that is otherwise
    # fine. --allow-adhoc is passed because the signature a build leaves is the
    # ad-hoc one: PACE wrapping is tools/sign-aax.sh's step, and a bundle meant for
    # Pro Tools is checked without the flag, where the ad-hoc signature fails it.
    # --record writes the hash it read beside the bundle, and tools/sign-aax.sh
    # signs only a bundle that still hashes to that line: the signature cannot
    # land on a bundle this guard never read, and a rebuild between the two is a
    # refusal rather than a signature over something nobody checked.
    if (VOXATL_BUILD_AAX)
        add_custom_command(TARGET VoxAtl_AAX POST_BUILD
            COMMAND python3 "${CMAKE_CURRENT_SOURCE_DIR}/../tools/aax_validate.py"
                    --allow-adhoc --record "$<TARGET_BUNDLE_DIR:VoxAtl_AAX>"
            COMMENT "Checking the AAX bundle this build just linked"
            VERBATIM)
    endif()

    # The per-format check above runs only when a format links, and the failure
    # this guard exists for is a link that did not happen: a stale bundle keeps its
    # old binary, and no POST_BUILD command runs to look at it. This reads whatever
    # bundles the build left once both formats are done, so a tree holding one
    # format from other sources fails the build instead of looking finished. The
    # tool's own fixtures run here too — it is the thing that says a bundle is
    # current, and a reader that stopped finding the hash would pass everything.
    set(VOXATL_CODE_BUNDLES
        "$<TARGET_BUNDLE_DIR:VoxAtl_AU>"
        "$<TARGET_BUNDLE_DIR:VoxAtl_VST3>")
    if (VOXATL_BUILD_AAX)
        list(APPEND VOXATL_CODE_BUNDLES "$<TARGET_BUNDLE_DIR:VoxAtl_AAX>")
    endif()
    add_custom_target(code_stamp_guard ALL
        COMMAND python3 "${CMAKE_CURRENT_SOURCE_DIR}/Tools/test_code_stamp.py"
        COMMAND python3 "${CMAKE_CURRENT_SOURCE_DIR}/Tools/code_stamp.py" check
                ${VOXATL_CODE_BUNDLES}
        DEPENDS
            VoxAtl_AU
            VoxAtl_VST3
            Tools/code_stamp.py
            Tools/test_code_stamp.py
        COMMENT "Checking both bundles carry the hash of this tree's sources"
        VERBATIM)
    if (VOXATL_BUILD_AAX)
        add_dependencies(code_stamp_guard VoxAtl_AAX)
    endif()
endif()

# The DSP core has no JUCE dependency, so it can be built and exercised on its
# own: `cmake --build build --target chain_test && ./build/chain_test`.
add_executable(chain_test Tests/chain_test.cpp Source/dsp/VoiceChain.cpp)
target_include_directories(chain_test PRIVATE Source)
target_compile_features(chain_test PRIVATE cxx_std_17)

# Compares the plug-in chain with the browser chain: reads the recording and the
# reference output written by tools/render-web-chain.js and diffs them sample by
# sample. JUCE-free, like chain_test.
add_executable(render_compare Tests/render_compare.cpp Source/dsp/VoiceChain.cpp)
target_include_directories(render_compare PRIVATE Source)
target_compile_features(render_compare PRIVATE cxx_std_17)

# CPU cost and real-time headroom per rate, oversampling factor and latency
# mode. The baseline is specific to this machine and build flags, so this is a
# development guard rather than a target every build runs; `--update` records
# a new one deliberately.
add_executable(cpu_bench Tests/cpu_bench.cpp Source/dsp/VoiceChain.cpp)
target_include_directories(cpu_bench PRIVATE Source)
target_compile_features(cpu_bench PRIVATE cxx_std_17)
target_compile_definitions(cpu_bench PRIVATE
    VOXATL_CPU_BASELINE="${CMAKE_CURRENT_SOURCE_DIR}/Tests/cpu_baseline.txt")

add_custom_target(cpu_bench_guard
    COMMAND $<TARGET_FILE:cpu_bench>
    DEPENDS cpu_bench
    COMMENT "Checking chain CPU cost against Tests/cpu_baseline.txt"
    VERBATIM)

# The property tests do not notice when a different sound reaches the same
# levels and pitch. This renders every factory program at three host rates and
# all three oversampling factors, and holds the actual PCM to a checked-in
# fingerprint. It is a separate target rather than an ALL guard because a
# reviewed DSP change has to regenerate the reference deliberately.
add_executable(golden_audio_test Tests/golden_audio_test.cpp Source/dsp/VoiceChain.cpp)
target_include_directories(golden_audio_test PRIVATE Source)
target_compile_features(golden_audio_test PRIVATE cxx_std_17)
target_compile_definitions(golden_audio_test PRIVATE
    VOXATL_GOLDEN_FILE="${CMAKE_CURRENT_SOURCE_DIR}/Tests/golden_audio.txt")

# Both halves of the sound regression: native references and the exact
# native-versus-Web-Audio render comparison. tools/build-dmg.sh builds and runs
# the same two binaries in its gate, so a release cannot skip them; this target is
# for a development tree, and needs JavaScriptCore's jsc shell for the browser half.
add_custom_target(golden_audio_guard
    COMMAND golden_audio_test
    COMMAND ${CMAKE_COMMAND} -E env RENDER_COMPARE=$<TARGET_FILE:render_compare>
        ${CMAKE_CURRENT_SOURCE_DIR}/Tests/render_compare.sh
        ${CMAKE_CURRENT_BINARY_DIR}/golden-web
    DEPENDS golden_audio_test render_compare
    COMMENT "Checking golden factory renders and native/Web Audio parity"
    VERBATIM)

# The parameter-ID guard. AUv2 keys saved automation by a hash of the parameter
# ID, so renaming an ID orphans every saved lane for it — this fails the build if
# an ID that has shipped disappears. Adding one is safe and only reported.
add_executable(param_ids Tests/param_ids.cpp)
target_include_directories(param_ids PRIVATE Source)
target_compile_features(param_ids PRIVATE cxx_std_17)

add_custom_target(param_id_guard ALL
    COMMAND param_ids "${CMAKE_CURRENT_SOURCE_DIR}/Tests/param_ids.txt"
    DEPENDS param_ids
    COMMENT "Checking the shipped parameter contract: IDs, ranges, units"
    VERBATIM)

# The manifest's row rule is written twice, in this target's C++ and in
# Tools/param_manifest.py, because neither side can load the other. Left to
# comments the two could disagree about which lines are rows, and then the guard
# and the README figures would describe different contracts, so both are handed
# the same awkward manifest on every build.
add_custom_target(param_id_rows_guard ALL
    COMMAND python3 "${CMAKE_CURRENT_SOURCE_DIR}/Tools/test_param_rows.py"
        "$<TARGET_FILE:param_ids>"
        "${CMAKE_CURRENT_SOURCE_DIR}/Tests/param_ids.txt"
    DEPENDS
        param_ids
        Tools/test_param_rows.py
        Tools/param_manifest.py
    COMMENT "Checking param_ids and param_manifest.py read the manifest's rows the same way"
    VERBATIM)

# The README repeats the option lists for people, and `param_id_guard` only holds
# the manifest to the built bundles — nothing made the documentation agree with
# either. A rename in the plug-in then left the README quoting a word the plug-in
# no longer answers to, which is worse than no table: it tells you to type
# something that falls to the first entry without a word. This reads the two files
# against each other on every build.
add_custom_target(readme_options_guard ALL
    COMMAND python3 "${CMAKE_CURRENT_SOURCE_DIR}/Tools/readme_options.py"
        "${CMAKE_CURRENT_SOURCE_DIR}/README.md"
        "${CMAKE_CURRENT_SOURCE_DIR}/Tests/param_ids.txt"
    COMMENT "Checking the README's option and typed-text tables against param_ids.txt"
    VERBATIM)

# The count gate's own safety net. Dropping the state or AU-and-VST3 suite from
# its anchor table leaves a README figure that nothing checks, while the prose
# still reads correctly; the test plants that omission and fails unless the tool
# reports it. Runs on every build because the table can be edited at any time.
add_custom_target(readme_counts_guard ALL
    COMMAND python3 "${CMAKE_CURRENT_SOURCE_DIR}/Tools/test_readme_counts.py"
    DEPENDS
        Tools/readme_counts.py
        Tools/test_readme_counts.py
        Tools/param_manifest.py
    COMMENT "Checking the README count gate rejects a figure no suite anchors"
    VERBATIM)

# tools/aax_validate.py keeps its own copies of the identifier, the category, the
# slices, the deployment target and the version, because a copy of that script can
# check a bundle on a Mac with no source tree. A copy that stops matching this
# file is invisible: the validator and the build agree with each other while both
# disagree with what Pro Tools reads, and a bundle passes a check that describes a
# plug-in this tree no longer makes. The validator asks the question itself, so the
# guard and the fixture test are the same code, and either side changing fails the
# build that follows.
add_custom_target(aax_constants_guard ALL
    COMMAND python3 "${CMAKE_CURRENT_SOURCE_DIR}/../tools/aax_validate.py" --check-constants
    DEPENDS
        "${CMAKE_CURRENT_SOURCE_DIR}/../tools/aax_validate.py"
        CMakeLists.txt
    COMMENT "Checking the AAX validator's constants against the values this file builds with"
    VERBATIM)

# The literal manifest must describe the editor that exists. `literals` checks the
# lines it is given, so without this a string added to the editor would go
# unguarded, and a line whose string was deleted would pass for ever.
add_custom_target(editor_literal_guard ALL
    # Point it at the last packaged bundles as well when they are there: that is
    # where the folded record can be checked without a new build, and it costs
    # nothing before the first packaging run.
    # --stamp keeps a passing scan in the build tree: the folded set depends on the
    # reader, the manifest and the record, so when none of them has changed since a
    # scan that passed there is nothing new to fold, and an ordinary build stays
    # fast. The manifest is in that key because a literal added there is a question
    # the cached scan never asked.
    COMMAND python3 "${CMAKE_CURRENT_SOURCE_DIR}/Tools/editor_stamp.py" audit
        --if-present --skip-stale
        --stamp "${CMAKE_CURRENT_BINARY_DIR}/editor_folded.stamp"
        "${VOXATL_PACKAGED}/VoxAtl.component"
        "${VOXATL_PACKAGED}/VoxAtl.vst3"
    # the reader's shapes are fixtures: the shipping build only uses one of them
    COMMAND python3 "${CMAKE_CURRENT_SOURCE_DIR}/Tools/editor_stamp.py" selftest
    DEPENDS
        Source/PluginEditor.cpp
        Source/PluginEditor.h
        Tests/editor_literals.txt
        Tools/editor_stamp.py
    COMMENT "Checking every editor literal is accounted for in Tests/editor_literals.txt"
    VERBATIM)

# A minimal host: loads the built AU and VST3 through JUCE's plugin formats the
# way a DAW does, renders audio, checks latency and lists the parameters. It
# links no plugin sources — it loads the bundles from disk — but it does take the
# editor stamp, so `--ranges` can refuse a bundle that was built from other
# editor sources even when the dump is taken by hand rather than by
# tools/build-dmg.sh.
juce_add_console_app(host_test PRODUCT_NAME "host_test")
target_sources(host_test PRIVATE
    "${VOXATL_EDITOR_STAMP}"
    Tests/host_test.cpp)
target_include_directories(host_test PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/generated")
target_compile_definitions(host_test PRIVATE
    JUCE_PLUGINHOST_AU=1
    JUCE_PLUGINHOST_VST3=1
    JUCE_PLUGINHOST_VST=0
    JUCE_WEB_BROWSER=0
    JUCE_USE_CURL=0
    JUCE_STANDALONE_APPLICATION=1)
target_link_libraries(host_test PRIVATE
    juce::juce_audio_utils
    juce::juce_gui_extra
    juce::juce_recommended_config_flags)

# Opens a built plug-in's editor in a real window and captures it with AppKit.
# Component::createComponentSnapshot cannot see a hosted editor — the plug-in
# draws into a native view — so this is how a shipped bundle's UI is checked
# without a DAW. A development tool; nothing ships from it.
juce_add_gui_app(plugin_editor_capture PRODUCT_NAME "plugin_editor_capture")
target_sources(plugin_editor_capture PRIVATE Tests/plugin_editor_capture.mm)
target_compile_definitions(plugin_editor_capture PRIVATE
    JUCE_PLUGINHOST_AU=1
    JUCE_PLUGINHOST_VST3=1
    JUCE_PLUGINHOST_VST=0
    JUCE_WEB_BROWSER=0
    JUCE_USE_CURL=0)
target_link_libraries(plugin_editor_capture PRIVATE
    juce::juce_audio_utils
    juce::juce_gui_extra
    juce::juce_recommended_config_flags)

# The preset bridge needs the real processor (APVTS, JSON), so this target links
# the plugin sources but is a plain console app — no host required.
juce_add_console_app(preset_test PRODUCT_NAME "preset_test")
target_sources(preset_test PRIVATE
    "${VOXATL_EDITOR_STAMP}"
    Tests/preset_test.cpp
    Source/PluginProcessor.cpp
    Source/PluginEditor.cpp
    Source/dsp/VoiceChain.cpp)
target_include_directories(preset_test PRIVATE Source "${CMAKE_CURRENT_BINARY_DIR}/generated")
target_compile_definitions(preset_test PRIVATE
    JUCE_WEB_BROWSER=0
    JUCE_USE_CURL=0
    JUCE_STANDALONE_APPLICATION=1)
target_link_libraries(preset_test PRIVATE
    VoxAtlFonts
    juce::juce_audio_utils
    juce::juce_gui_extra
    juce::juce_recommended_config_flags)

# Real-time safety: processBlock is called with the allocator, the mutex family
# and the file calls interposed, and the run fails if the audio thread made any
# of them. An offline render cannot show this — the samples come out right
# either way — so this is its own target rather than another reading of the
# output. Links the plugin sources like preset_test, because the callback is
# what is under test, not a bundle.
juce_add_console_app(rt_safety_test PRODUCT_NAME "rt_safety_test")
target_sources(rt_safety_test PRIVATE
    "${VOXATL_EDITOR_STAMP}"
    Tests/rt_safety_test.cpp
    Source/PluginProcessor.cpp
    Source/PluginEditor.cpp
    Source/dsp/VoiceChain.cpp)
target_include_directories(rt_safety_test PRIVATE Source "${CMAKE_CURRENT_BINARY_DIR}/generated")
target_compile_definitions(rt_safety_test PRIVATE
    JUCE_WEB_BROWSER=0
    JUCE_USE_CURL=0
    JUCE_STANDALONE_APPLICATION=1)
target_link_libraries(rt_safety_test PRIVATE
    VoxAtlFonts
    juce::juce_audio_utils
    juce::juce_gui_extra
    juce::juce_recommended_config_flags)
# The failure report names the frame that allocated, through dladdr, which only
# sees the dynamic symbol table. Without this a real defect inside the callback
# reads "start+0x775" — true, and useless to whoever has to fix it.
target_link_options(rt_safety_test PRIVATE "LINKER:-export_dynamic")

# Renders the editor offscreen and audits its layout: no window, no host. A
# snapshot PNG per band face plus a list of overlapping or clipped controls.
juce_add_console_app(editor_snapshot PRODUCT_NAME "editor_snapshot")
target_sources(editor_snapshot PRIVATE
    "${VOXATL_EDITOR_STAMP}"
    Tests/editor_snapshot.cpp
    Source/PluginProcessor.cpp
    Source/PluginEditor.cpp
    Source/dsp/VoiceChain.cpp)
target_include_directories(editor_snapshot PRIVATE Source "${CMAKE_CURRENT_BINARY_DIR}/generated")
target_compile_definitions(editor_snapshot PRIVATE
    JUCE_WEB_BROWSER=0
    JUCE_USE_CURL=0
    JUCE_STANDALONE_APPLICATION=1
    # The audit drives posted control messages itself, as a window's event loop
    # would: a ToggleButton's Return is a command, and a ComboBox's selection is
    # an async notification. The console test has no application loop, so it runs
    # short dispatch slices while it holds the input open.
    JUCE_MODAL_LOOPS_PERMITTED=1)
target_link_libraries(editor_snapshot PRIVATE
    VoxAtlFonts
    juce::juce_audio_utils
    juce::juce_gui_extra
    juce::juce_recommended_config_flags)

# Opens the editor in a real window so it can be inspected without a DAW. A
# development tool: it is never shipped and no bundle is built from it.
juce_add_gui_app(editor_preview PRODUCT_NAME "editor_preview")
target_sources(editor_preview PRIVATE
    "${VOXATL_EDITOR_STAMP}"
    Tests/editor_preview.cpp
    Source/PluginProcessor.cpp
    Source/PluginEditor.cpp
    Source/dsp/VoiceChain.cpp)
target_include_directories(editor_preview PRIVATE Source "${CMAKE_CURRENT_BINARY_DIR}/generated")
target_compile_definitions(editor_preview PRIVATE
    JUCE_WEB_BROWSER=0
    JUCE_USE_CURL=0
    JUCE_STANDALONE_APPLICATION=1)
target_link_libraries(editor_preview PRIVATE
    VoxAtlFonts
    juce::juce_audio_utils
    juce::juce_gui_extra
    juce::juce_recommended_config_flags)

if (TARGET VoxAtl_All)
    # `cmake --build build --target VoxAtl_All` builds the plug-ins; the guard has
    # to run with them, not only on a bare `cmake --build build`
    add_dependencies(VoxAtl_All param_id_guard param_id_rows_guard editor_literal_guard
        readme_options_guard readme_counts_guard aax_constants_guard code_stamp_guard)
endif()
